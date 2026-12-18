#property strict
#property version   "1.00"
#property description "Experimental PA-Sweep v1. Closed-candle sweep and MSS EA."

#include <Trade/Trade.mqh>
CTrade trade;

enum ENUM_PA_DIRECTION { PA_BUY=0, PA_SELL=1 };
enum ENUM_EXEC_STATE { EXEC_NONE=0, EXEC_READY=1, EXEC_SUBMITTING=2, EXEC_UNCERTAIN=3 };

input bool   InpEnableTrading=false;       // Explicitly enable for tester/demo/live
input bool   InpAllowBuy=true;
input bool   InpAllowSell=true;
input long   InpMagic=251501;
input int    InpSwingStrength=3;
input int    InpSetupExpiryBars=12;
input double InpRiskPercent=0.25;
input double InpRewardRisk=1.5;            // Compare 1.5 and 2.0 in separate tests
input int    InpATRPeriod=14;
input double InpATRBuffer=0.10;
input double InpMaxDailyLossPercent=1.0;   // 0 disables
input double InpMaxDrawdownPercent=10.0;   // Persistent equity peak; 0 disables
input int    InpMaxSpreadPoints=0;         // 0 uses per-asset default
input int    InpDeviationPoints=20;
input double InpEstimatedCommissionPerLot=0.0; // Round-turn account-currency estimate; configure broker cost before testing
input bool   InpBlockForeignPositions=true; // Include manual/other-EA positions on this symbol
input int    InpMaxExecutionAttempts=3;     // Bounded signal execution attempts
input int    InpRetryIntervalSeconds=30;
input int    InpExecutionWindowMinutes=5;
input int    InpMaxRecoveryBars=1000;        // Maximum closed M15 candles replayed after restart
input bool   InpUseTradingHours=false;
input int    InpStartHour=0;
input int    InpEndHour=24;
input long   InpManualRecoveryId=0;        // Manual recovery: set to the recovery lock ID printed in the log, reload the EA, then reset to 0

// Independent defaults; override only after checking the broker's symbol specs.
input int    InpXAU_MaxSpreadPoints=80;
input int    InpBTC_MaxSpreadPoints=2500;
input int    InpXAU_DeviationPoints=20;
input int    InpBTC_DeviationPoints=100;
input double InpXAU_RiskPercent=0.25;
input double InpBTC_RiskPercent=0.25;
input double InpXAU_ATRBuffer=0.10;
input double InpBTC_ATRBuffer=0.10;

struct SetupState {
   bool active;
   ENUM_PA_DIRECTION direction;
   double sweep_extreme;
   double break_level;
   datetime sweep_time;
   datetime break_time;
   int age;
   bool mss_confirmed;
   datetime signal_time;
   ENUM_EXEC_STATE execution_state;
   int attempt_count;
   datetime next_attempt_time;
   datetime execution_deadline;
   datetime request_time;
   ulong order_ticket;
   double expected_volume;
   double expected_sl;
   double expected_tp;
};
SetupState setup;
datetime last_m15_bar=0;
datetime last_consumed_signal=0;
datetime last_processed_m15=0;
double peak_equity=0;
int atr_handle=INVALID_HANDLE;
string state_prefix;
string daily_base_key;
string daily_date_key;
string daily_marker_key;
string daily_recovery_lock_key;
int active_state_slot=-1;
long state_generation=0;
bool persistence_ready=true;
bool daily_first_run_allowed=false;
bool recovery_pending=true;
bool identity_valid=true;
bool peak_state_valid=true;

// Single-instance lock, manual recovery lock, and reconciliation guards.
string instance_lock_path="";
int    instance_lock_handle=INVALID_HANDLE;
long   instance_lock_owner=0;
datetime instance_lease_until=0;
bool   instance_lock_held=false;
long   lock_login=0, lock_server_hash=0, lock_symbol_hash=0, lock_magic=0, lock_terminal_hash=0;
bool   recovery_locked=false;
datetime last_reconcile_log_time=0;
const int RECOVERY_REASON_CORRUPT_STATE=1;
const int RECOVERY_REASON_UNRESOLVED_EXECUTION=2;
const int RECOVERY_REASON_MAGIC_NAMESPACE=3;
const int INSTANCE_LEASE_SECONDS=15;
const int INSTANCE_HEARTBEAT_SECONDS=5;
const int STATE_MAX_AGE=1000000;
const int STATE_MAX_ATTEMPTS=1000000;
string recovery_id_key="", recovery_reason_key="", recovery_time_key="", recovery_signal_key="";

double EffectiveRiskPercent() {
   if(StringFind(_Symbol,"XAU")>=0) return InpXAU_RiskPercent;
   if(StringFind(_Symbol,"BTC")>=0) return InpBTC_RiskPercent;
   return InpRiskPercent;
}
double EffectiveATRBuffer() {
   if(StringFind(_Symbol,"XAU")>=0) return InpXAU_ATRBuffer;
   if(StringFind(_Symbol,"BTC")>=0) return InpBTC_ATRBuffer;
   return InpATRBuffer;
}

int EffectiveSpreadLimit() {
   if(InpMaxSpreadPoints>0) return InpMaxSpreadPoints;
   if(StringFind(_Symbol,"XAU")>=0) return InpXAU_MaxSpreadPoints;
   if(StringFind(_Symbol,"BTC")>=0) return InpBTC_MaxSpreadPoints;
   return 50;
}
int EffectiveDeviation() {
   if(StringFind(_Symbol,"XAU")>=0) return InpXAU_DeviationPoints;
   if(StringFind(_Symbol,"BTC")>=0) return InpBTC_DeviationPoints;
   return InpDeviationPoints;
}

bool NewBar(ENUM_TIMEFRAMES tf,datetime &stamp) {
   datetime t[1]; if(CopyTime(_Symbol,tf,0,1,t)!=1) return false;
   if(t[0]==stamp) return false; stamp=t[0]; return true;
}

bool IsSwingHigh(const MqlRates &r[],int i,int strength) {
   for(int k=1;k<=strength;k++) if(r[i].high<=r[i-k].high || r[i].high<r[i+k].high) return false;
   return true;
}
bool IsSwingLow(const MqlRates &r[],int i,int strength) {
   for(int k=1;k<=strength;k++) if(r[i].low>=r[i-k].low || r[i].low>r[i+k].low) return false;
   return true;
}

// Returns the latest two confirmed pivots, ordered newest first in series arrays.
int GetPivots(ENUM_TIMEFRAMES tf,bool highs,double &newest,double &previous,int min_shift=1,int start_shift=0) {
   MqlRates r[]; ArraySetAsSeries(r,true);
   int need=300; int n=CopyRates(_Symbol,tf,start_shift,need,r);
   if(n<2*InpSwingStrength+10) return 0;
   int found=0;
   for(int i=InpSwingStrength+min_shift;i<n-InpSwingStrength;i++) {
      bool yes=highs?IsSwingHigh(r,i,InpSwingStrength):IsSwingLow(r,i,InpSwingStrength);
      if(!yes) continue;
      if(found==0) { newest=highs?r[i].high:r[i].low; found=1; }
      else { previous=highs?r[i].high:r[i].low; return 2; }
   }
   return found;
}

bool GetLatestPivot(ENUM_TIMEFRAMES tf,bool highs,int min_shift,double &price,datetime &pivot_time,int start_shift=0) {
   MqlRates r[]; ArraySetAsSeries(r,true);
   int n=CopyRates(_Symbol,tf,start_shift,300,r);
   if(n<2*InpSwingStrength+10) return false;
   for(int i=InpSwingStrength+min_shift;i<n-InpSwingStrength;i++) {
      bool yes=highs?IsSwingHigh(r,i,InpSwingStrength):IsSwingLow(r,i,InpSwingStrength);
      if(yes) { price=highs?r[i].high:r[i].low; pivot_time=r[i].time; return true; }
   }
   return false;
}

string SlotKey(int slot,string field) { return state_prefix+field+IntegerToString(slot); }
string StateKey(string suffix) { return state_prefix+suffix; }

bool ReadGV(string key,double &value) {
   if(!GlobalVariableCheck(key)) return false;
   value=GlobalVariableGet(key);
   return MathIsValidNumber(value);
}
bool WriteGV(string key,double value) {
   if(!MathIsValidNumber(value)) return false;
   return GlobalVariableSet(key,value)>0;
}

bool ReadStateSlot(int slot,long &generation,bool load_into_globals=true) {
   double v,g,a,d,p,l,t,b,n,m,s,e,q,y,z,u,o,c,r;
   if(!ReadGV(SlotKey(slot,"V"),v) || v!=1.0 || !ReadGV(SlotKey(slot,"G"),g)) return false;
   if(g<1 || g>9007199254740991.0 || g!=MathFloor(g)) return false;
   generation=(long)g;
   if(!ReadGV(SlotKey(slot,"A"),a) || !ReadGV(SlotKey(slot,"D"),d) || !ReadGV(SlotKey(slot,"P"),p) || !ReadGV(SlotKey(slot,"L"),l) || !ReadGV(SlotKey(slot,"T"),t) || !ReadGV(SlotKey(slot,"B"),b) || !ReadGV(SlotKey(slot,"N"),n) || !ReadGV(SlotKey(slot,"M"),m) || !ReadGV(SlotKey(slot,"S"),s) || !ReadGV(SlotKey(slot,"E"),e) || !ReadGV(SlotKey(slot,"Q"),q) || !ReadGV(SlotKey(slot,"Y"),y) || !ReadGV(SlotKey(slot,"Z"),z) || !ReadGV(SlotKey(slot,"U"),u) || !ReadGV(SlotKey(slot,"O"),o) || !ReadGV(SlotKey(slot,"C"),c) || !ReadGV(SlotKey(slot,"R"),r)) return false;
   // Bounds below are absolute sanity limits, not current input values. Changing EA inputs
   // must not invalidate an existing snapshot or erase in-flight execution knowledge.
   if(generation<1 || g!=(double)generation || generation>9007199254740991 || (a!=0.0 && a!=1.0) || (int)d<PA_BUY || (int)d>PA_SELL || d!=(double)(int)d || p<0 || l<0 || t<0 || t!=(double)(long)t || b<0 || b!=(double)(long)b || n<0 || n>STATE_MAX_AGE || n!=(double)(int)n || (m!=0.0 && m!=1.0) || s<0 || s!=(double)(long)s || e<EXEC_NONE || e>EXEC_UNCERTAIN || e!=(double)(int)e || q<0 || q>STATE_MAX_ATTEMPTS || q!=(double)(int)q || y<0 || y!=(double)(long)y || z<0 || z!=(double)(long)z || u<0 || u!=(double)(long)u || o<0 || o>9007199254740991.0 || o!=(double)(ulong)o || c<0 || c!=(double)(long)c || r<0 || r!=(double)(long)r) return false;
   if(a==1.0 && (p<=0 || l<=0 || t<=0 || b<=0 || b>=t)) return false;
   if(a==1.0 && (r<t || (m==0.0 && e!=EXEC_NONE))) return false;
   if(m==1.0 && (a==0.0 || s<=0 || e==EXEC_NONE || z<=0 || (e>=EXEC_SUBMITTING && u<=0))) return false;
   if(m==1.0 && (s<=t || s<=b || s>r || c>=s || z<s)) return false;
   if(c>r) return false;
   // Optional R8 expected-execution fields. Old snapshots without these keys stay valid.
   double xv=0,kv=0,jv=0;
   bool has_x=GlobalVariableCheck(SlotKey(slot,"X")), has_k=GlobalVariableCheck(SlotKey(slot,"K")), has_j=GlobalVariableCheck(SlotKey(slot,"J"));
   if(has_x || has_k || has_j) {
      if(!has_x || !has_k || !has_j) return false;
      if(!ReadGV(SlotKey(slot,"X"),xv) || !ReadGV(SlotKey(slot,"K"),kv) || !ReadGV(SlotKey(slot,"J"),jv)) return false;
      if(xv<0 || xv>9007199254740991.0 || kv<0 || jv<0) return false;
      if(xv==0.0 && (kv!=0.0 || jv!=0.0)) return false;
      if(xv>0.0 && (kv<=0.0 || jv<=0.0)) return false;
   }
   if(!load_into_globals) return true;
   setup.active=(a==1.0); setup.direction=(ENUM_PA_DIRECTION)(int)d;
   setup.sweep_extreme=p; setup.break_level=l; setup.sweep_time=(datetime)t; setup.break_time=(datetime)b; setup.age=(int)n;
   setup.mss_confirmed=(m==1.0); setup.signal_time=(datetime)s; setup.execution_state=(ENUM_EXEC_STATE)(int)e;
   setup.attempt_count=(int)q; setup.next_attempt_time=(datetime)y; setup.execution_deadline=(datetime)z;
   setup.request_time=(datetime)u; setup.order_ticket=(ulong)o; last_consumed_signal=(datetime)c; last_processed_m15=(datetime)r;
   setup.expected_volume=xv; setup.expected_sl=kv; setup.expected_tp=jv;
   return true;
}

long MaxValidSlotGeneration() {
   long g0=0,g1=0,max_gen=0;
   if(ReadStateSlot(0,g0,false) && g0>max_gen) max_gen=g0;
   if(ReadStateSlot(1,g1,false) && g1>max_gen) max_gen=g1;
   return max_gen;
}

bool SaveSetupState() {
   int slot=(active_state_slot==0?1:0);
   if(!WriteGV(SlotKey(slot,"V"),0.0)) { persistence_ready=false; Print("PA-Sweep: cannot invalidate inactive state slot; persistence blocked."); return false; }
   long max_valid=MaxValidSlotGeneration();
   if(state_generation>max_valid) max_valid=state_generation;
   long next_generation=max_valid+1;
   bool ok=true;
   ok=WriteGV(SlotKey(slot,"G"),(double)next_generation) && ok;
   ok=WriteGV(SlotKey(slot,"A"),setup.active?1.0:0.0) && ok;
   ok=WriteGV(SlotKey(slot,"D"),(double)setup.direction) && ok;
   ok=WriteGV(SlotKey(slot,"P"),setup.sweep_extreme) && ok;
   ok=WriteGV(SlotKey(slot,"L"),setup.break_level) && ok;
   ok=WriteGV(SlotKey(slot,"T"),(double)setup.sweep_time) && ok;
   ok=WriteGV(SlotKey(slot,"B"),(double)setup.break_time) && ok;
   ok=WriteGV(SlotKey(slot,"N"),(double)setup.age) && ok;
   ok=WriteGV(SlotKey(slot,"M"),setup.mss_confirmed?1.0:0.0) && ok;
   ok=WriteGV(SlotKey(slot,"S"),(double)setup.signal_time) && ok;
   ok=WriteGV(SlotKey(slot,"E"),(double)setup.execution_state) && ok;
   ok=WriteGV(SlotKey(slot,"Q"),(double)setup.attempt_count) && ok;
   ok=WriteGV(SlotKey(slot,"Y"),(double)setup.next_attempt_time) && ok;
   ok=WriteGV(SlotKey(slot,"Z"),(double)setup.execution_deadline) && ok;
   ok=WriteGV(SlotKey(slot,"U"),(double)setup.request_time) && ok;
   ok=WriteGV(SlotKey(slot,"O"),(double)setup.order_ticket) && ok;
   ok=WriteGV(SlotKey(slot,"C"),(double)last_consumed_signal) && ok;
   ok=WriteGV(SlotKey(slot,"R"),(double)last_processed_m15) && ok;
   ok=WriteGV(SlotKey(slot,"X"),setup.expected_volume) && ok;
   ok=WriteGV(SlotKey(slot,"K"),setup.expected_sl) && ok;
   ok=WriteGV(SlotKey(slot,"J"),setup.expected_tp) && ok;
   if(!ok || !WriteGV(SlotKey(slot,"V"),1.0)) {
      persistence_ready=false; Print("PA-Sweep: state snapshot write failed; new orders blocked."); return false;
   }
   GlobalVariablesFlush(); active_state_slot=slot; state_generation=next_generation;
   persistence_ready=(identity_valid && peak_state_valid);
   return true;
}

bool HasAnyStateSlotField() {
   string fields[]={"V","G","A","D","P","L","T","B","N","M","S","E","Q","Y","Z","U","O","C","R","X","K","J"};
   for(int s=0;s<2;s++) for(int i=0;i<ArraySize(fields);i++) if(GlobalVariableCheck(SlotKey(s,fields[i]))) return true;
   return false;
}

bool HasPriorStateEvidence(bool ignore_recovery_lock=false) {
   if(GlobalVariableCheck(StateKey("H"))) return true;
   string legacy="PS."+_Symbol+"."+IntegerToString(InpMagic)+".A";
   if(GlobalVariableCheck(legacy)) return true;
   if(!ignore_recovery_lock && (GlobalVariableCheck(recovery_id_key) || GlobalVariableCheck(recovery_reason_key) || GlobalVariableCheck(recovery_time_key) || GlobalVariableCheck(recovery_signal_key))) return true;
   return HasAnyStateSlotField();
}

enum ENUM_STATE_LOAD_RESULT { STATE_LOAD_NONE=0, STATE_LOAD_OK=1, STATE_LOAD_CORRUPT=2 };

ENUM_STATE_LOAD_RESULT LoadSetupState(string &detail,bool ignore_recovery_lock_evidence=false) {
   detail="";
   long g0=0,g1=0;
   bool slot0_present=GlobalVariableCheck(SlotKey(0,"V"));
   bool slot1_present=GlobalVariableCheck(SlotKey(1,"V"));
   bool any_slot_field=HasAnyStateSlotField();
   bool prior_evidence=HasPriorStateEvidence(ignore_recovery_lock_evidence);
   bool valid0=ReadStateSlot(0,g0), valid1=ReadStateSlot(1,g1);
   bool state_found=(slot0_present || slot1_present || any_slot_field);
   if(!valid0 && !valid1) {
      if(state_found) { detail="persisted state slots are missing or failed validation"; return STATE_LOAD_CORRUPT; }
      if(prior_evidence) { detail="persisted state slots are missing but prior state evidence exists"; return STATE_LOAD_CORRUPT; }
      detail="no persisted state";
      return STATE_LOAD_NONE;
   }
   // ReadStateSlot loads into globals. Re-read the selected slot after selecting generation.
   int selected=(valid1 && (!valid0 || g1>g0)?1:0); long selected_generation=0;
   if(!ReadStateSlot(selected,selected_generation)) { detail="selected state snapshot failed validation"; return STATE_LOAD_CORRUPT; }
   active_state_slot=selected; state_generation=selected_generation;
   if(selected==0 && slot1_present) Print("PA-Sweep: note: state slot 1 is invalid or older; slot 0 generation ",state_generation," selected.");
   if(selected==1 && slot0_present) Print("PA-Sweep: note: state slot 0 is invalid or older; slot 1 generation ",state_generation," selected.");
   if(setup.execution_state==EXEC_SUBMITTING) {
      setup.execution_state=EXEC_UNCERTAIN;
      setup.next_attempt_time=TimeCurrent()+InpRetryIntervalSeconds;
      if(!SaveSetupState()) { detail="restored in-flight request as uncertain but could not persist the transition"; return STATE_LOAD_OK; }
      Print("PA-Sweep: restored an in-flight request as uncertain; reconciliation is required and no automatic retry will be sent.");
   } else Print("PA-Sweep: restored state snapshot generation ",state_generation,"; last processed M15=",TimeToString(last_processed_m15),", pending signal=",(setup.mss_confirmed?TimeToString(setup.signal_time):"none"));
   return STATE_LOAD_OK;
}

// Recovery lock: 0 = no lock, 1 = valid active lock, 2 = present but corrupt.
int ReadRecoveryLock(long &lock_id,int &reason,datetime &stamp,datetime &signal_time) {
   lock_id=0; reason=0; stamp=0; signal_time=0;
   bool has_id=GlobalVariableCheck(recovery_id_key);
   bool has_other=GlobalVariableCheck(recovery_reason_key) || GlobalVariableCheck(recovery_time_key) || GlobalVariableCheck(recovery_signal_key);
   if(!has_id && !has_other) return 0;
   double idv=0,rv=0,tv=0,sv=0;
   if(!has_id || !ReadGV(recovery_id_key,idv) || idv<1 || idv>9007199254740991.0 || idv!=MathFloor(idv)) return 2;
   if(!ReadGV(recovery_reason_key,rv) || rv<RECOVERY_REASON_CORRUPT_STATE || rv>RECOVERY_REASON_MAGIC_NAMESPACE || rv!=MathFloor(rv)) return 2;
   if(!ReadGV(recovery_time_key,tv) || tv<=0) return 2;
   if(GlobalVariableCheck(recovery_signal_key)) { if(!ReadGV(recovery_signal_key,sv) || sv<0) return 2; }
   lock_id=(long)idv; reason=(int)rv; stamp=(datetime)tv; signal_time=(datetime)sv;
   return 1;
}

string RecoveryReasonName(int reason) {
   if(reason==RECOVERY_REASON_CORRUPT_STATE) return "CORRUPT_STATE";
   if(reason==RECOVERY_REASON_UNRESOLVED_EXECUTION) return "UNRESOLVED_EXECUTION";
   if(reason==RECOVERY_REASON_MAGIC_NAMESPACE) return "MAGIC_NAMESPACE";
   return "UNKNOWN";
}

bool SetRecoveryLock(int reason,datetime signal_time) {
   long id=((long)TimeLocal()*131 + (long)GetTickCount()*17 + (long)(MathRand()%1000003)) % 9007199254740991;
   if(id<1) id=1;
   double now=(double)(TimeLocal()>0?TimeLocal():TimeCurrent());
   bool ok=WriteGV(recovery_id_key,(double)id);
   ok=WriteGV(recovery_reason_key,(double)reason) && ok;
   ok=WriteGV(recovery_time_key,now) && ok;
   ok=WriteGV(recovery_signal_key,(double)signal_time) && ok;
   GlobalVariablesFlush();
   if(!ok) { recovery_locked=true; persistence_ready=false; Print("PA-Sweep: CRITICAL: recovery lock could not be persisted; trading and retries are disabled for this session."); return false; }
   recovery_locked=true;
   Print("PA-Sweep: RECOVERY LOCK SET. id=",id,", reason=",RecoveryReasonName(reason),", signal=",(signal_time>0?TimeToString(signal_time):"none"),". Trading and automatic retries are disabled. Manual recovery: set InpManualRecoveryId=",id," and reload the EA, then reset it to 0.");
   return true;
}

void ClearRecoveryLock() {
   GlobalVariableDel(recovery_id_key);
   GlobalVariableDel(recovery_reason_key);
   GlobalVariableDel(recovery_time_key);
   GlobalVariableDel(recovery_signal_key);
   GlobalVariablesFlush();
   recovery_locked=false;
   Print("PA-Sweep: recovery lock cleared after explicit manual recovery.");
}

int H1Bias() {
   double h1,h2,l1,l2;
   if(GetPivots(PERIOD_H1,true,h1,h2)<2 || GetPivots(PERIOD_H1,false,l1,l2)<2) return 0;
   if(h1>h2 && l1>l2) return 1;
   if(h1<h2 && l1<l2) return -1;
   return 0;
}

int H1BiasAt(datetime asof_time,bool &history_ok) {
   history_ok=false;
   int start_shift=iBarShift(_Symbol,PERIOD_H1,asof_time,false);
   if(start_shift<0) return 0;
   double h1,h2,l1,l2;
   int nh=GetPivots(PERIOD_H1,true,h1,h2,1,start_shift);
   int nl=GetPivots(PERIOD_H1,false,l1,l2,1,start_shift);
   if(nh<2 || nl<2) return 0;
   history_ok=true;
   if(h1>h2 && l1>l2) return 1;
   if(h1<h2 && l1<l2) return -1;
   return 0;
}

bool HasPosition() {
   for(int i=PositionsTotal()-1;i>=0;i--) {
      ulong ticket=PositionGetTicket(i);
      if(ticket<=0 || PositionGetString(POSITION_SYMBOL)!=_Symbol) continue;
      long magic=PositionGetInteger(POSITION_MAGIC);
      if(magic==InpMagic || InpBlockForeignPositions) return true;
   }
   for(int i=OrdersTotal()-1;i>=0;i--) {
      ulong ticket=OrderGetTicket(i);
      if(ticket<=0 || OrderGetString(ORDER_SYMBOL)!=_Symbol) continue;
      long magic=OrderGetInteger(ORDER_MAGIC);
      if(magic==InpMagic || InpBlockForeignPositions) return true;
   }
   return false;
}

int ServerDateKey() {
   datetime now=TimeTradeServer(); if(now<=0) now=TimeCurrent();
   if(now<=0) return 0;
   MqlDateTime d; TimeToStruct(now,d);
   return d.year*10000+d.mon*100+d.day;
}

bool IsValidServerDateKey(double value) {
   if(!MathIsValidNumber(value) || value<20000101 || value>99991231 || value!=MathFloor(value)) return false;
   int key=(int)value, year=key/10000, month=(key/100)%100, day=key%100;
   if(month<1 || month>12 || day<1 || day>31) return false;
   MqlDateTime date_parts; date_parts.year=year; date_parts.mon=month; date_parts.day=day; date_parts.hour=0; date_parts.min=0; date_parts.sec=0;
   datetime normalized=StructToTime(date_parts); MqlDateTime check; TimeToStruct(normalized,check);
   return check.year==year && check.mon==month && check.day==day;
}

bool SetDailyRecoveryLock(int today,string reason) {
   daily_first_run_allowed=false;
   bool lock_saved=(today<=0 || WriteGV(daily_recovery_lock_key,(double)today));
   GlobalVariablesFlush();
   Print("PA-Sweep: daily baseline failure: ",reason,"; blocking new entries until a later server date.");
   if(!lock_saved) Print("PA-Sweep: recovery lock could not be persisted; this session remains fail-closed.");
   return false;
}

bool EnsureDailyBaseline(double &baseline) {
   int today=ServerDateKey();
   if(today<20000101) return SetDailyRecoveryLock(today,"broker server time is unavailable");
   double lock_date=0;
   bool safe_rollover=false;
   if(GlobalVariableCheck(daily_recovery_lock_key)) {
      if(!ReadGV(daily_recovery_lock_key,lock_date)) return SetDailyRecoveryLock(today,"recovery lock is corrupt");
      if(lock_date<0 || (lock_date>0 && !IsValidServerDateKey(lock_date))) return SetDailyRecoveryLock(today,"recovery lock date is out of range");
      if(lock_date>0) {
         if(lock_date>=(double)today) return SetDailyRecoveryLock(today,"recovery lock is active");
         if(!WriteGV(daily_recovery_lock_key,0.0)) return SetDailyRecoveryLock(today,"could not clear recovery lock at server-day rollover");
         safe_rollover=true;
      }
   }
   if(safe_rollover) {
      double equity=AccountInfoDouble(ACCOUNT_EQUITY);
      if(!MathIsValidNumber(equity) || equity<=0) return SetDailyRecoveryLock(today,"equity unavailable after safe server-day rollover");
      if(!WriteGV(daily_marker_key,0.0) || !WriteGV(daily_base_key,equity) || !WriteGV(daily_date_key,(double)today) || !WriteGV(daily_marker_key,1.0)) return SetDailyRecoveryLock(today,"could not recover daily baseline after server-day rollover");
      GlobalVariablesFlush(); baseline=equity; daily_first_run_allowed=false;
      Print("PA-Sweep: daily baseline recovered after server-day rollover; reference equity=",DoubleToString(baseline,2)); return true;
   }
   bool has_date=GlobalVariableCheck(daily_date_key), has_base=GlobalVariableCheck(daily_base_key), has_marker=GlobalVariableCheck(daily_marker_key);
   double saved_date=0,saved_base=0,saved_marker=0;
   bool base_valid=has_base && ReadGV(daily_base_key,saved_base) && saved_base>0;
   if(has_marker && !ReadGV(daily_marker_key,saved_marker)) return SetDailyRecoveryLock(today,"initialization marker is corrupt");
   if(has_date && !ReadGV(daily_date_key,saved_date)) return SetDailyRecoveryLock(today,"saved server date is corrupt");
   if(has_date && !IsValidServerDateKey(saved_date)) return SetDailyRecoveryLock(today,"saved server date is invalid");

   bool initialize=false;
   if(has_marker && saved_marker==0.0) {
      if(!has_date) { Print("PA-Sweep: daily baseline initialization is in progress; entries blocked until its next check."); return false; }
      if(saved_date<(double)today) initialize=true;
      else if(saved_date==(double)today && base_valid) {
         if(!WriteGV(daily_marker_key,1.0)) return SetDailyRecoveryLock(today,"could not commit completed baseline initialization");
         GlobalVariablesFlush(); baseline=saved_base; daily_first_run_allowed=false; return true;
      } else if(saved_date==(double)today) {
         Print("PA-Sweep: daily baseline initialization is incomplete; entries blocked until its next check."); return false;
      } else return SetDailyRecoveryLock(today,"baseline initialization marker has a future date");
   } else if(has_marker && saved_marker==1.0) {
      if(!has_date || saved_date<20000101 || saved_date>99991231) return SetDailyRecoveryLock(today,"initialized baseline is missing its valid date");
      if(saved_date<(double)today) initialize=true;
      else if(saved_date==(double)today && base_valid) { baseline=saved_base; return true; }
      else return SetDailyRecoveryLock(today,"same-day baseline is missing, invalid, or dated in the future");
   } else if(!has_marker && has_date && has_base && saved_date==(double)today && base_valid) {
      // Migrate the prior version's account/server-scoped date+equity keys without resetting today's reference.
      if(!WriteGV(daily_marker_key,1.0)) return SetDailyRecoveryLock(today,"could not migrate valid same-day baseline marker");
      GlobalVariablesFlush(); baseline=saved_base; daily_first_run_allowed=false;
      Print("PA-Sweep: preserved and marked the prior version's same-day equity baseline."); return true;
   } else if(!has_marker && !has_date && !has_base && daily_first_run_allowed) {
      initialize=true;
   } else if(has_date && saved_date>=20000101 && saved_date<(double)today) {
      initialize=true; // A verified earlier server date permits rollover recovery.
   } else {
      return SetDailyRecoveryLock(today,"persisted daily state is incomplete and cannot be identified as first use or a server-day rollover");
   }
   if(!initialize) return SetDailyRecoveryLock(today,"baseline initialization state is inconsistent");
   double equity=AccountInfoDouble(ACCOUNT_EQUITY);
   if(!MathIsValidNumber(equity) || equity<=0) return SetDailyRecoveryLock(today,"current equity is unavailable");
   if(!WriteGV(daily_marker_key,0.0) || !WriteGV(daily_base_key,equity) || !WriteGV(daily_date_key,(double)today) || !WriteGV(daily_marker_key,1.0)) {
      return SetDailyRecoveryLock(today,"could not atomically persist the new daily reference");
   }
   GlobalVariablesFlush(); baseline=equity; daily_first_run_allowed=false;
   Print("PA-Sweep: daily reference equity initialized for server date ",today,": ",DoubleToString(baseline,2));
   return true;
}

bool UpdatePeakEquity() {
   double eq=AccountInfoDouble(ACCOUNT_EQUITY), stored=0;
   if(!MathIsValidNumber(eq) || eq<=0 || !ReadGV(StateKey("H"),stored) || stored<=0) {
      peak_state_valid=false; persistence_ready=false; Print("PA-Sweep: peak-equity state is missing or invalid; new entries blocked."); return false;
   }
   peak_equity=MathMax(stored,peak_equity);
   if(eq>peak_equity) peak_equity=eq;
   if(peak_equity!=stored) {
      if(!WriteGV(StateKey("H"),peak_equity)) { peak_state_valid=false; persistence_ready=false; Print("PA-Sweep: could not persist equity high-water mark; blocking new entries."); return false; }
      GlobalVariablesFlush();
   }
   return true;
}

bool RiskAllowed() {
   double eq=AccountInfoDouble(ACCOUNT_EQUITY);
   if(!MathIsValidNumber(eq) || eq<=0 || !UpdatePeakEquity()) return false;
   if(InpMaxDrawdownPercent>0 && eq<=peak_equity*(1.0-InpMaxDrawdownPercent/100.0)) return false;
   if(InpMaxDailyLossPercent>0) {
      double baseline=0;
      if(!EnsureDailyBaseline(baseline)) return false;
      // Account equity captures realized and floating P&L, commissions and swap.
      if(eq<=baseline*(1.0-InpMaxDailyLossPercent/100.0)) {
         Print("PA-Sweep: daily loss limit reached; new entries blocked. Existing positions remain open. Equity=",DoubleToString(eq,2),", reference=",DoubleToString(baseline,2));
         return false;
      }
   }
   return true;
}

bool TradingConditions(string &reason) {
   reason="";
   if(recovery_locked) { reason="recovery lock is active; manual recovery is required"; return false; }
   if(!InpEnableTrading) { reason="InpEnableTrading is false"; return false; }
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED)) { reason="terminal or EA trade permission is disabled"; return false; }
   if(!RiskAllowed()) { reason="daily loss/drawdown protection or persisted risk state blocks entries"; return false; }
   if(HasPosition()) { reason="a blocking position exists on this symbol"; return false; }
   MqlTick tick; if(!SymbolInfoTick(_Symbol,tick)) { reason="current tick is unavailable"; return false; }
   if((tick.ask-tick.bid)/_Point>EffectiveSpreadLimit()) { reason="spread exceeds configured maximum"; return false; }
   if(InpUseTradingHours) {
      MqlDateTime dt; TimeToStruct(TimeTradeServer()>0?TimeTradeServer():TimeCurrent(),dt);
      if(InpStartHour<=InpEndHour) { if(dt.hour<InpStartHour || dt.hour>=InpEndHour) { reason="outside configured trading hours"; return false; } }
      else if(dt.hour<InpStartHour && dt.hour>=InpEndHour) { reason="outside configured overnight trading hours"; return false; }
   }
   return true;
}

double NormalizeToTick(double price,bool round_up,double tick_size,int digits) {
   if(tick_size<=0) return 0;
   double units=price/tick_size;
   double normalized=(round_up?MathCeil(units-1e-10):MathFloor(units+1e-10))*tick_size;
   return NormalizeDouble(normalized,digits);
}

double NormalizeVolumeDown(double requested) {
   double minv=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   double maxv=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX);
   double step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   if(step<=0 || requested<minv) return 0;
   double v=MathMin(requested,maxv);
   v=MathFloor(v/step+1e-10)*step;
   int digits=0; while(digits<8 && MathAbs(step-NormalizeDouble(step,digits))>1e-10) digits++;
   v=NormalizeDouble(v,digits);
   if(v<minv) return 0;
   return v;
}

bool PrepareAndSendOrder(string &reason,uint &retcode,ulong &order_ticket) {
   reason=""; retcode=0; order_ticket=0;
   if(!setup.active || !setup.mss_confirmed) { reason="no confirmed pending signal"; return false; }
   MqlTick tick; if(!SymbolInfoTick(_Symbol,tick)) { reason="tick unavailable"; return false; }
   double atr[1]; if(CopyBuffer(atr_handle,0,1,1,atr)!=1 || atr[0]<=0) { reason="closed-bar ATR is unavailable"; return false; }
   double point=SymbolInfoDouble(_Symbol,SYMBOL_POINT);
   double tick_size=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE);
   int digits=(int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS);
   if(point<=0 || tick_size<=0) { reason="invalid point/tick-size"; return false; }
   double entry=(setup.direction==PA_BUY?NormalizeToTick(tick.ask,true,tick_size,digits):NormalizeToTick(tick.bid,false,tick_size,digits));
   double buffer=EffectiveATRBuffer();
   double sl=(setup.direction==PA_BUY?setup.sweep_extreme-buffer*atr[0]:setup.sweep_extreme+buffer*atr[0]);
   sl=NormalizeToTick(sl,setup.direction==PA_SELL,tick_size,digits);
   double risk_dist=MathAbs(entry-sl); if(risk_dist<=0) { reason="invalid stop distance"; return false; }
   double tp=(setup.direction==PA_BUY?entry+InpRewardRisk*risk_dist:entry-InpRewardRisk*risk_dist);
   tp=NormalizeToTick(tp,setup.direction==PA_BUY,tick_size,digits);
   int stops=(int)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL);
   int freeze=(int)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_FREEZE_LEVEL);
   double min_distance=MathMax(stops,freeze)*point;
   bool levels_ok;
   if(setup.direction==PA_BUY)
      levels_ok=(sl<tick.bid && tick.bid-sl+point*1e-8>=min_distance && tp>tick.bid && tp-tick.bid+point*1e-8>=min_distance);
   else
      levels_ok=(sl>tick.ask && sl-tick.ask+point*1e-8>=min_distance && tp<tick.ask && tick.ask-tp+point*1e-8>=min_distance);
   if(!levels_ok) { reason="normalized SL/TP violates broker stop/freeze distance"; return false; }

   ENUM_ORDER_TYPE order_type=(setup.direction==PA_BUY?ORDER_TYPE_BUY:ORDER_TYPE_SELL);
   double one_lot_profit=0;
   if(!OrderCalcProfit(order_type,_Symbol,1.0,entry,sl,one_lot_profit) || !MathIsValidNumber(one_lot_profit) || one_lot_profit>=0) {
      reason="OrderCalcProfit could not estimate directional stop loss"; return false;
   }
   double loss_per_lot=MathAbs(one_lot_profit)+InpEstimatedCommissionPerLot;
   double equity=AccountInfoDouble(ACCOUNT_EQUITY);
   double risk_budget=equity*EffectiveRiskPercent()/100.0;
   if(loss_per_lot<=0 || risk_budget<=0) { reason="invalid risk budget or per-lot cost"; return false; }
   double raw_volume=risk_budget/loss_per_lot;
   double min_volume=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   if(raw_volume<min_volume || loss_per_lot*min_volume>risk_budget+1e-8) {
      reason="minimum volume risk exceeds budget (budget="+DoubleToString(risk_budget,2)+", minimum-risk="+DoubleToString(loss_per_lot*min_volume,2)+")"; return false;
   }
   double volume=NormalizeVolumeDown(raw_volume);
   if(volume<=0) { reason="normalized volume is below broker minimum"; return false; }
   double estimated_risk=loss_per_lot*volume;
   double volume_step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP); int volume_digits=0;
   while(volume_digits<8 && MathAbs(volume_step-NormalizeDouble(volume_step,volume_digits))>1e-10) volume_digits++;
   Print("PA-Sweep: ",setup.direction==PA_BUY?"BUY":"SELL",", entry=",DoubleToString(entry,digits),", SL=",DoubleToString(sl,digits),", TP=",DoubleToString(tp,digits),", estimated risk=",DoubleToString(estimated_risk,2),", volume=",DoubleToString(volume,volume_digits));
   setup.execution_state=EXEC_SUBMITTING;
   setup.request_time=TimeTradeServer()>0?TimeTradeServer():TimeCurrent();
   setup.next_attempt_time=setup.request_time+InpRetryIntervalSeconds;
   setup.order_ticket=0;
   setup.expected_volume=volume;
   setup.expected_sl=sl;
   setup.expected_tp=tp;
   if(!SaveSetupState()) { reason="could not persist in-flight state before send"; return false; }
   trade.SetExpertMagicNumber(InpMagic); trade.SetDeviationInPoints(EffectiveDeviation());
   trade.SetTypeFillingBySymbol(_Symbol);
   string comment="PS"+IntegerToString((long)setup.signal_time);
   bool sent=setup.direction==PA_BUY?trade.Buy(volume,_Symbol,0,sl,tp,comment):trade.Sell(volume,_Symbol,0,sl,tp,comment);
   retcode=trade.ResultRetcode(); order_ticket=trade.ResultOrder(); setup.order_ticket=order_ticket;
   Print("PA-Sweep: order response sent=",sent,", retcode=",retcode," ",trade.ResultRetcodeDescription(),", estimated risk=",DoubleToString(estimated_risk,2),", volume=",DoubleToString(volume,volume_digits),", signal comment=",comment);
   return true;
}

datetime ServerNow() {
   datetime now=TimeTradeServer(); if(now<=0) now=TimeCurrent(); return now;
}

void FinalizePendingSignal(string reason) {
   Print("PA-Sweep: signal finalized/consumed, time=",TimeToString(setup.signal_time),", reason=",reason,"; no further order attempts will be made.");
   if(setup.signal_time>last_consumed_signal) last_consumed_signal=setup.signal_time;
   setup.active=false; setup.mss_confirmed=false; setup.execution_state=EXEC_NONE;
   setup.signal_time=0; setup.attempt_count=0; setup.next_attempt_time=0; setup.execution_deadline=0; setup.request_time=0; setup.order_ticket=0; setup.expected_volume=0; setup.expected_sl=0; setup.expected_tp=0;
   if(!SaveSetupState()) persistence_ready=false;
}

enum ENUM_RECONCILE_RESULT { RECONCILE_ERROR=-1, RECONCILE_NOT_FOUND=0, RECONCILE_PENDING=1, RECONCILE_CONFIRMED=2, RECONCILE_REJECTED=3 };

// Matches only strong identifiers for THIS signal: the exact signal comment, or the saved
// order ticket used as order/position/deal identity. Magic and symbol must always match.
// Time is used only to select the history window, never as a trade identifier.
bool PriceMatches(double a,double b) {
   double tick=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE);
   if(tick<=0) tick=SymbolInfoDouble(_Symbol,SYMBOL_POINT);
   if(tick<=0) tick=1e-8;
   return MathAbs(a-b)<=MathMax(tick*0.5,1e-8);
}
bool VolumeMatches(double a,double b) {
   double step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   if(step<=0) step=0.01;
   return MathAbs(a-b)<=MathMax(step*0.5,1e-8);
}
bool OrderTypeMatchesDirection(ENUM_ORDER_TYPE t,ENUM_PA_DIRECTION d) {
   return (d==PA_BUY?t==ORDER_TYPE_BUY:t==ORDER_TYPE_SELL);
}
bool PositionTypeMatchesDirection(long t,ENUM_PA_DIRECTION d) {
   return (d==PA_BUY?t==POSITION_TYPE_BUY:t==POSITION_TYPE_SELL);
}
bool DealTypeMatchesDirection(ENUM_DEAL_TYPE t,ENUM_PA_DIRECTION d) {
   return (d==PA_BUY?t==DEAL_TYPE_BUY:t==DEAL_TYPE_SELL);
}
bool VerifySlTp(double sl,double tp,double reference,ENUM_PA_DIRECTION dir,string &why) {
   why="";
   if(!MathIsValidNumber(sl) || !MathIsValidNumber(tp) || sl<=0 || tp<=0) { why="SL or TP is missing"; return false; }
   if(dir==PA_BUY) { if(!(sl<tp)) { why="SL is not below TP for BUY"; return false; } }
   else { if(!(sl>tp)) { why="SL is not above TP for SELL"; return false; } }
   if(MathIsValidNumber(reference) && reference>0) {
      if(dir==PA_BUY && !(sl<reference && tp>reference)) { why="SL/TP side does not match BUY order price"; return false; }
      if(dir==PA_SELL && !(sl>reference && tp<reference)) { why="SL/TP side does not match SELL order price"; return false; }
   }
   if(setup.expected_sl>0 && !PriceMatches(sl,setup.expected_sl)) { why="SL differs from the requested SL"; return false; }
   if(setup.expected_tp>0 && !PriceMatches(tp,setup.expected_tp)) { why="TP differs from the requested TP"; return false; }
   return true;
}

ENUM_RECONCILE_RESULT ReconcilePendingOrder(string &detail) {
   detail="";
   if(setup.signal_time<=0) { detail="signal identity is missing"; return RECONCILE_ERROR; }
   if(!MathIsValidNumber(setup.expected_volume) || setup.expected_volume<0 || !MathIsValidNumber(setup.expected_sl) || setup.expected_sl<0 || !MathIsValidNumber(setup.expected_tp) || setup.expected_tp<0) { detail="expected execution values are invalid"; return RECONCILE_ERROR; }
   bool expected_known=(setup.expected_volume>0);
   string comment="PS"+IntegerToString((long)setup.signal_time);
   ulong saved_ticket=(ulong)setup.order_ticket;
   double volume_step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   if(volume_step<=0) volume_step=0.01;
   double vol_tol=MathMax(volume_step*0.5,1e-8);

   // Position verification: symbol, magic, identity, direction, volume, SL/TP.
   int pos_matches=0;
   double pos_volume=0,pos_sl=0,pos_tp=0,pos_price=0;
   long pos_type=-1;
   for(int i=PositionsTotal()-1;i>=0;i--) {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0) continue;
      if(PositionGetString(POSITION_SYMBOL)!=_Symbol || PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      string pcomment=PositionGetString(POSITION_COMMENT);
      long pid=PositionGetInteger(POSITION_IDENTIFIER);
      if(!(pcomment==comment || (saved_ticket>0 && (ulong)pid==saved_ticket))) continue;
      pos_matches++;
      if(pos_matches>1) { detail="multiple positions match the signal identity"; return RECONCILE_ERROR; }
      pos_volume=PositionGetDouble(POSITION_VOLUME);
      pos_sl=PositionGetDouble(POSITION_SL);
      pos_tp=PositionGetDouble(POSITION_TP);
      pos_price=PositionGetDouble(POSITION_PRICE_OPEN);
      pos_type=(long)PositionGetInteger(POSITION_TYPE);
   }
   bool found_position=(pos_matches==1);
   if(found_position) {
      if(!PositionTypeMatchesDirection(pos_type,setup.direction)) { detail="position type does not match the signal direction"; return RECONCILE_ERROR; }
      if(!(pos_volume>0)) { detail="position volume is not positive"; return RECONCILE_ERROR; }
      string why;
      if(!VerifySlTp(pos_sl,pos_tp,pos_price,setup.direction,why)) { detail="position verification failed: "+why; return RECONCILE_ERROR; }
   }

   // Active order verification: symbol, magic, identity, type, volumes, SL/TP.
   int active_matches=0;
   double active_initial=0,active_remaining=0,active_price=0,active_sl=0,active_tp=0;
   for(int i=OrdersTotal()-1;i>=0;i--) {
      ulong ticket=OrderGetTicket(i);
      if(ticket==0) continue;
      if(OrderGetString(ORDER_SYMBOL)!=_Symbol || OrderGetInteger(ORDER_MAGIC)!=InpMagic) continue;
      string ocomment=OrderGetString(ORDER_COMMENT);
      if(!(ocomment==comment || (saved_ticket>0 && ticket==saved_ticket))) continue;
      active_matches++;
      if(active_matches>1) { detail="multiple active orders match the signal identity"; return RECONCILE_ERROR; }
      ENUM_ORDER_TYPE ot=(ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
      if(!OrderTypeMatchesDirection(ot,setup.direction)) { detail="active order type does not match the signal direction"; return RECONCILE_ERROR; }
      active_initial=OrderGetDouble(ORDER_VOLUME_INITIAL);
      active_remaining=OrderGetDouble(ORDER_VOLUME_CURRENT);
      active_price=OrderGetDouble(ORDER_PRICE_OPEN);
      active_sl=OrderGetDouble(ORDER_SL);
      active_tp=OrderGetDouble(ORDER_TP);
      if(!(active_initial>0) || active_remaining<0 || active_remaining>active_initial+vol_tol) { detail="active order volume is invalid"; return RECONCILE_ERROR; }
      string awhy;
      if(!VerifySlTp(active_sl,active_tp,active_price,setup.direction,awhy)) { detail="active order verification failed: "+awhy; return RECONCILE_ERROR; }
   }
   bool found_active_order=(active_matches==1);
   bool remaining_active=(found_active_order && active_remaining>1e-8);

   // History verification: deals and historical orders with strong identifiers only.
   datetime now=ServerNow();
   datetime base_time=(setup.request_time>0?setup.request_time:setup.signal_time);
   datetime from_time=base_time-600;
   bool history_ok=(now>0 && from_time>0 && HistorySelect(from_time,now));

   bool found_deal=false; double deal_in_volume=0;
   bool hist_order_found=false; int hist_matches=0;
   bool hist_filled=false, hist_partial=false, hist_pending_state=false, hist_rejected=false;
   double hist_initial=0,hist_remaining=0,hist_price=0,hist_sl=0,hist_tp=0;

   if(history_ok) {
      for(int i=0;i<HistoryDealsTotal();i++) {
         ulong deal=HistoryDealGetTicket(i);
         if(deal==0) continue;
         if(HistoryDealGetString(deal,DEAL_SYMBOL)!=_Symbol || HistoryDealGetInteger(deal,DEAL_MAGIC)!=InpMagic) continue;
         string dcomment=HistoryDealGetString(deal,DEAL_COMMENT);
         ulong dorder=(ulong)HistoryDealGetInteger(deal,DEAL_ORDER);
         long dpos=HistoryDealGetInteger(deal,DEAL_POSITION_ID);
         if(!(dcomment==comment || (saved_ticket>0 && (dorder==saved_ticket || (ulong)dpos==saved_ticket)))) continue;
         found_deal=true;
         ENUM_DEAL_ENTRY entry=(ENUM_DEAL_ENTRY)HistoryDealGetInteger(deal,DEAL_ENTRY);
         double dvol=HistoryDealGetDouble(deal,DEAL_VOLUME);
         if(!(dvol>0)) { detail="matching deal has invalid volume"; return RECONCILE_ERROR; }
         if(entry==DEAL_ENTRY_IN) {
            ENUM_DEAL_TYPE dtype=(ENUM_DEAL_TYPE)HistoryDealGetInteger(deal,DEAL_TYPE);
            if(!DealTypeMatchesDirection(dtype,setup.direction)) { detail="matching deal type does not match the signal direction"; return RECONCILE_ERROR; }
            deal_in_volume+=dvol;
         }
      }
      for(int i=0;i<HistoryOrdersTotal();i++) {
         ulong ticket=HistoryOrderGetTicket(i);
         if(ticket==0) continue;
         if(HistoryOrderGetString(ticket,ORDER_SYMBOL)!=_Symbol || HistoryOrderGetInteger(ticket,ORDER_MAGIC)!=InpMagic) continue;
         string hcomment=HistoryOrderGetString(ticket,ORDER_COMMENT);
         if(!(hcomment==comment || (saved_ticket>0 && ticket==saved_ticket))) continue;
         hist_matches++;
         if(hist_matches>1) { detail="multiple history orders match the signal identity"; return RECONCILE_ERROR; }
         hist_order_found=true;
         ENUM_ORDER_TYPE hot=(ENUM_ORDER_TYPE)HistoryOrderGetInteger(ticket,ORDER_TYPE);
         if(!OrderTypeMatchesDirection(hot,setup.direction)) { detail="history order type does not match the signal direction"; return RECONCILE_ERROR; }
         hist_initial=HistoryOrderGetDouble(ticket,ORDER_VOLUME_INITIAL);
         hist_remaining=HistoryOrderGetDouble(ticket,ORDER_VOLUME_CURRENT);
         hist_price=HistoryOrderGetDouble(ticket,ORDER_PRICE_OPEN);
         hist_sl=HistoryOrderGetDouble(ticket,ORDER_SL);
         hist_tp=HistoryOrderGetDouble(ticket,ORDER_TP);
         if(!(hist_initial>0) || hist_remaining<0 || hist_remaining>hist_initial+vol_tol) { detail="history order volume is invalid"; return RECONCILE_ERROR; }
         ENUM_ORDER_STATE ostate=(ENUM_ORDER_STATE)HistoryOrderGetInteger(ticket,ORDER_STATE);
         if(ostate==ORDER_STATE_FILLED) hist_filled=true;
         else if(ostate==ORDER_STATE_PARTIAL) hist_partial=true;
         else if(ostate==ORDER_STATE_REJECTED || ostate==ORDER_STATE_CANCELED || ostate==ORDER_STATE_EXPIRED) hist_rejected=true;
         else hist_pending_state=true;
      }
      bool hist_reported_fill=(hist_filled || hist_partial || (hist_initial-hist_remaining>1e-8));
      if(hist_order_found && (hist_filled || hist_partial || hist_pending_state || hist_reported_fill)) {
         string hwhy; double href=hist_price;
         if(!(href>0)) { MqlTick htk; if(SymbolInfoTick(_Symbol,htk)) href=(setup.direction==PA_BUY?htk.bid:htk.ask); }
         if(!VerifySlTp(hist_sl,hist_tp,href,setup.direction,hwhy)) { detail="history order verification failed: "+hwhy; return RECONCILE_ERROR; }
      }
   }

   // Actual filled volume from position, entry deals, active order, or history order.
   double filled_volume=0;
   bool have_filled=false;
   if(found_position) { filled_volume=pos_volume; have_filled=true; }
   if(found_deal && deal_in_volume>0) {
      if(found_position && !VolumeMatches(pos_volume,deal_in_volume)) { detail="position volume and entry deal volume disagree"; return RECONCILE_ERROR; }
      if(!have_filled) { filled_volume=deal_in_volume; have_filled=true; }
   }
   if(found_active_order && !have_filled) {
      double af=active_initial-active_remaining;
      if(af>1e-8) { filled_volume=af; have_filled=true; }
   }
   if(hist_order_found && !have_filled) {
      if(hist_filled) { filled_volume=hist_initial; have_filled=(hist_initial>0); }
      else { double hf=hist_initial-hist_remaining; if(hf>1e-8) { filled_volume=hf; have_filled=true; } }
   }
   if(have_filled && expected_known && filled_volume>setup.expected_volume+vol_tol) { detail="filled volume exceeds the requested volume"; return RECONCILE_ERROR; }
   bool has_fill=(have_filled && filled_volume>1e-8);
   double remaining_volume=0.0;
   string remaining_source="none";
   if(found_active_order) { remaining_volume=active_remaining; remaining_source="active order"; }
   else if(hist_order_found) { remaining_volume=hist_remaining; remaining_source="history order"; }
   if(expected_known) {
      if(found_active_order && !VolumeMatches(active_initial,setup.expected_volume)) { detail="active order initial volume differs from the requested volume"; return RECONCILE_ERROR; }
      if(remaining_volume>setup.expected_volume+vol_tol) { detail="remaining "+remaining_source+" volume exceeds the requested volume"; return RECONCILE_ERROR; }
      if(found_active_order && have_filled && !VolumeMatches(filled_volume+active_remaining,active_initial)) { detail="active order filled plus remaining volume disagrees with its initial volume"; return RECONCILE_ERROR; }
      if(!found_active_order && hist_order_found && have_filled && !VolumeMatches(filled_volume+hist_remaining,hist_initial)) { detail="history order filled plus remaining volume disagrees with its initial volume"; return RECONCILE_ERROR; }
   }
   bool unresolved_history_state=(hist_order_found && (hist_pending_state || hist_partial));

   if(!history_ok) {
      if(remaining_active) { detail="active order remains with remaining volume "+DoubleToString(remaining_volume,8)+" ("+remaining_source+"); order/deal history is unavailable"; return RECONCILE_PENDING; }
      if(found_position && expected_known && VolumeMatches(filled_volume,setup.expected_volume)) {
         detail="position filled volume matches the requested volume and SL/TP; no active order remains (order/deal history is unavailable)";
         return RECONCILE_CONFIRMED;
      }
      if(found_position) { detail="position exists but filled volume cannot be verified against the request without order/deal history"; return RECONCILE_ERROR; }
      detail="order/deal history is unavailable"; return RECONCILE_ERROR;
   }

   if(remaining_active || unresolved_history_state) {
      if(has_fill) detail="partial fill verified: filled="+DoubleToString(filled_volume,8)+" requested="+(expected_known?DoubleToString(setup.expected_volume,8):"unknown")+" remaining="+DoubleToString(remaining_volume,8)+" ("+remaining_source+"); no automatic retry will be sent";
      else detail="placed/active order is awaiting fill: remaining="+DoubleToString(remaining_volume,8)+" ("+remaining_source+"); no automatic retry will be sent";
      return RECONCILE_PENDING;
   }

   if(!has_fill) {
      if(hist_order_found && hist_rejected) {
         detail="matching order was rejected/canceled/expired with no fill and no position; verified zero filled volume";
         return RECONCILE_REJECTED;
      }
      if(hist_order_found && (hist_partial || hist_filled)) { detail="matching history order reports a fill state but no filled volume was found"; return RECONCILE_ERROR; }
      detail="no matching fill, position, or active order for this signal identity; execution remains UNCERTAIN";
      return RECONCILE_NOT_FOUND;
   }

   // A positive fill exists and no active or unknown order remains.
   bool level_verified=(found_position || (hist_order_found && (hist_filled || hist_partial || hist_pending_state || hist_initial-hist_remaining>1e-8)) || found_active_order);
   if(!level_verified) { detail="filled execution has no record with verifiable SL/TP"; return RECONCILE_ERROR; }
   if(found_active_order && !remaining_active) {
      if(!found_position && !(hist_order_found && (hist_filled || hist_partial))) { detail="active order has no remaining volume but no confirmed position or fill history"; return RECONCILE_ERROR; }
   }
   if(expected_known && !VolumeMatches(filled_volume,setup.expected_volume)) {
      if(hist_order_found && hist_rejected) {
         detail="terminal partial fill verified: filled="+DoubleToString(filled_volume,8)+" requested="+DoubleToString(setup.expected_volume,8)+" remaining order is not active; SL/TP verified";
         return RECONCILE_CONFIRMED;
      }
      detail="filled volume "+DoubleToString(filled_volume,8)+" is below requested "+DoubleToString(setup.expected_volume,8)+" and the remaining order state is not confirmed; execution stays UNCERTAIN";
      return RECONCILE_PENDING;
   }
   if(!expected_known) {
      if(found_position && !remaining_active) {
         detail="execution verified from position: filled="+DoubleToString(filled_volume,8)+"; symbol/magic/SL/TP verified; no active order remains";
         return RECONCILE_CONFIRMED;
      }
      if(hist_order_found && hist_filled && !remaining_active) {
         detail="execution verified from history order: filled="+DoubleToString(filled_volume,8)+"; SL/TP verified; no active order remains";
         return RECONCILE_CONFIRMED;
      }
      if(hist_order_found && hist_rejected) {
         detail="terminal partial fill verified: filled="+DoubleToString(filled_volume,8)+"; SL/TP verified; no active order remains";
         return RECONCILE_CONFIRMED;
      }
      detail="filled execution could not be fully verified without a requested volume"; return RECONCILE_PENDING;
   }
   detail="execution verified: filled="+DoubleToString(filled_volume,8)+" requested="+DoubleToString(setup.expected_volume,8)+"; symbol/magic/SL/TP verified; no remaining order";
   return RECONCILE_CONFIRMED;
}

void ProcessUncertainExecution() {
   if(recovery_locked || !persistence_ready || !setup.active || !setup.mss_confirmed) return;
   datetime now=ServerNow(); if(now<=0) { Print("PA-Sweep: cannot read broker time; pending execution verification paused."); return; }
   string detail; ENUM_RECONCILE_RESULT result=ReconcilePendingOrder(detail);
   if(result==RECONCILE_CONFIRMED) { FinalizePendingSignal("reconciliation confirmed and verified execution: "+detail); return; }
   if(result==RECONCILE_REJECTED) { FinalizePendingSignal("reconciliation confirmed a rejected/canceled order with no fill: "+detail); return; }
   // Unresolved execution: never retry. Wait until the deadline, then require manual recovery.
   if(now>=setup.execution_deadline) {
      datetime sig=setup.signal_time;
      Print("PA-Sweep: execution for signal ",TimeToString(sig)," is unresolved at the deadline: ",detail);
      if(SetRecoveryLock(RECOVERY_REASON_UNRESOLVED_EXECUTION,sig)) {
         FinalizePendingSignal("execution unresolved at deadline; no automatic retry was sent");
      }
      return;
   }
   if(TimeLocal()>=last_reconcile_log_time+InpRetryIntervalSeconds) {
      last_reconcile_log_time=TimeLocal();
      Print("PA-Sweep: execution remains UNCERTAIN; no automatic retry will be sent: ",detail);
   }
}

void ManagePendingExecution() {
   if(recovery_locked) return;
   if(!persistence_ready || !setup.active || !setup.mss_confirmed) return;
   datetime now=ServerNow(); if(now<=0) { Print("PA-Sweep: cannot read broker time; pending signal execution paused."); return; }
   if(setup.execution_state==EXEC_SUBMITTING || setup.execution_state==EXEC_UNCERTAIN) {
      if(setup.execution_state==EXEC_SUBMITTING) {
         setup.execution_state=EXEC_UNCERTAIN;
         if(!SaveSetupState()) { persistence_ready=false; Print("PA-Sweep: could not persist SUBMITTING->UNCERTAIN transition; execution paused."); return; }
         Print("PA-Sweep: execution state changed to UNCERTAIN; no automatic retry will be sent.");
      }
      ProcessUncertainExecution();
      return;
   }
   if(now>=setup.execution_deadline) { FinalizePendingSignal("bounded execution window expired before send"); return; }
   if(setup.attempt_count>=InpMaxExecutionAttempts) { FinalizePendingSignal("maximum execution attempts reached"); return; }
   if(now<setup.next_attempt_time) return;
   setup.attempt_count++;
   setup.execution_state=EXEC_READY;
   setup.next_attempt_time=now+InpRetryIntervalSeconds;
   if(!SaveSetupState()) { persistence_ready=false; return; }
   Print("PA-Sweep: execution ",(setup.attempt_count==1?"attempt ":"retry "),setup.attempt_count,"/",InpMaxExecutionAttempts," for signal ",TimeToString(setup.signal_time));
   string condition_reason;
   if(!TradingConditions(condition_reason)) {
      Print("PA-Sweep: execution attempt postponed: ",condition_reason);
      if(setup.attempt_count>=InpMaxExecutionAttempts) FinalizePendingSignal("maximum attempts reached; last precondition failure: "+condition_reason);
      return;
   }
   // PrepareAndSendOrder persists EXEC_SUBMITTING before calling the trade function.
   string send_reason; uint retcode=0; ulong order_ticket=0;
   bool request_made=PrepareAndSendOrder(send_reason,retcode,order_ticket);
   if(!request_made) {
      Print("PA-Sweep: execution attempt rejected before any broker request: ",send_reason);
      if(!persistence_ready) return;
      setup.execution_state=EXEC_READY; setup.next_attempt_time=now+InpRetryIntervalSeconds;
      if(!SaveSetupState()) { persistence_ready=false; return; }
      if(setup.attempt_count>=InpMaxExecutionAttempts) FinalizePendingSignal("maximum attempts reached; last preparation failure: "+send_reason);
      return;
   }
   setup.order_ticket=order_ticket;
   if(retcode==TRADE_RETCODE_DONE || retcode==TRADE_RETCODE_DONE_PARTIAL || retcode==TRADE_RETCODE_PLACED) {
      setup.execution_state=EXEC_UNCERTAIN;
      setup.next_attempt_time=now+InpRetryIntervalSeconds;
      if(!SaveSetupState()) { persistence_ready=false; Print("PA-Sweep: broker accepted the order but the verification state could not be persisted; trading paused for this session."); return; }
      Print("PA-Sweep: broker response retcode=",retcode," ticket=",IntegerToString((long)order_ticket),". Finalization requires verification of filled volume, remaining order, position, symbol, magic, SL and TP; no automatic retry will be sent.");
      ProcessUncertainExecution();
      return;
   }
   setup.execution_state=EXEC_UNCERTAIN; setup.next_attempt_time=now+InpRetryIntervalSeconds;
   if(!SaveSetupState()) { persistence_ready=false; Print("PA-Sweep: unconfirmed order response and uncertainty could not be persisted; trading paused for this session."); return; }
   Print("PA-Sweep: unconfirmed broker response retcode=",retcode,". Order is UNCERTAIN. No automatic retry will be sent; reconciliation continues and manual recovery is required if it stays unresolved.");
}

bool ProcessClosedM15At(datetime candle_time,datetime forming_time) {
   int m15_start=iBarShift(_Symbol,PERIOD_M15,forming_time,true);
   if(m15_start<0) { Print("PA-Sweep: recovery history inconsistent: forming M15 candle not found at ",TimeToString(forming_time)); return false; }
   MqlRates r[]; ArraySetAsSeries(r,true);
   int n=CopyRates(_Symbol,PERIOD_M15,m15_start,300,r);
   if(n<30 || r[0].time!=forming_time || r[1].time!=candle_time) { Print("PA-Sweep: recovery history inconsistent around candle ",TimeToString(candle_time),"; setup cannot be evaluated safely."); return false; }
   bool h1_ok=false; int bias=H1BiasAt(forming_time,h1_ok);
   if(!h1_ok) { Print("PA-Sweep: required confirmed H1 history unavailable at ",TimeToString(forming_time)); return false; }

   bool expired_this_candle=false;
   if(setup.active && !setup.mss_confirmed) {
      setup.age++;
      if(setup.age>InpSetupExpiryBars) {
         Print("PA-Sweep: setup expired by candle count; sweep=",TimeToString(setup.sweep_time),", age=",setup.age);
         setup.active=false; expired_this_candle=true;
      } else {
         bool after_sweep=(candle_time>setup.sweep_time && candle_time>setup.break_time);
         bool buy_break=(setup.direction==PA_BUY && InpAllowBuy && bias==1 && after_sweep && r[2].close<=setup.break_level && r[1].close>setup.break_level && r[1].close>r[1].open);
         bool sell_break=(setup.direction==PA_SELL && InpAllowSell && bias==-1 && after_sweep && r[2].close>=setup.break_level && r[1].close<setup.break_level && r[1].close<r[1].open);
         if((buy_break || sell_break) && candle_time>last_consumed_signal) {
            datetime now=forming_time;
            setup.mss_confirmed=true; setup.signal_time=candle_time; setup.execution_state=EXEC_READY;
            setup.attempt_count=0; setup.next_attempt_time=now; setup.execution_deadline=now+InpExecutionWindowMinutes*60;
            setup.request_time=0; setup.order_ticket=0; setup.expected_volume=0; setup.expected_sl=0; setup.expected_tp=0;
            Print("PA-Sweep: MSS confirmed and queued, direction=",setup.direction==PA_BUY?"BUY":"SELL",", sweep=",TimeToString(setup.sweep_time),", signal=",TimeToString(setup.signal_time),", execution deadline=",TimeToString(setup.execution_deadline));
         }
      }
   }
   if(!setup.active && !expired_this_candle && bias!=0 && last_consumed_signal<candle_time) {
      double swing=0,level=0; datetime swing_time=0,level_time=0;
      if(bias==1 && InpAllowBuy && GetLatestPivot(PERIOD_M15,false,2,swing,swing_time,m15_start) && swing_time<candle_time && r[1].low<swing && r[1].close>swing) {
         if(GetLatestPivot(PERIOD_M15,true,2,level,level_time,m15_start) && level_time<candle_time) {
            setup.active=true; setup.direction=PA_BUY; setup.sweep_extreme=r[1].low; setup.break_level=level; setup.sweep_time=candle_time; setup.break_time=level_time; setup.age=0;
            setup.mss_confirmed=false; setup.signal_time=0; setup.execution_state=EXEC_NONE; setup.attempt_count=0; setup.next_attempt_time=0; setup.execution_deadline=0; setup.request_time=0; setup.order_ticket=0; setup.expected_volume=0; setup.expected_sl=0; setup.expected_tp=0;
            Print("PA-Sweep: BUY sweep detected, candle=",TimeToString(setup.sweep_time),", low=",DoubleToString(setup.sweep_extreme,_Digits),", prior internal high=",DoubleToString(setup.break_level,_Digits),", level time=",TimeToString(setup.break_time));
         }
      } else if(bias==-1 && InpAllowSell && GetLatestPivot(PERIOD_M15,true,2,swing,swing_time,m15_start) && swing_time<candle_time && r[1].high>swing && r[1].close<swing) {
         if(GetLatestPivot(PERIOD_M15,false,2,level,level_time,m15_start) && level_time<candle_time) {
            setup.active=true; setup.direction=PA_SELL; setup.sweep_extreme=r[1].high; setup.break_level=level; setup.sweep_time=candle_time; setup.break_time=level_time; setup.age=0;
            setup.mss_confirmed=false; setup.signal_time=0; setup.execution_state=EXEC_NONE; setup.attempt_count=0; setup.next_attempt_time=0; setup.execution_deadline=0; setup.request_time=0; setup.order_ticket=0; setup.expected_volume=0; setup.expected_sl=0; setup.expected_tp=0;
            Print("PA-Sweep: SELL sweep detected, candle=",TimeToString(setup.sweep_time),", high=",DoubleToString(setup.sweep_extreme,_Digits),", prior internal low=",DoubleToString(setup.break_level,_Digits),", level time=",TimeToString(setup.break_time));
         }
      }
   }
   last_processed_m15=candle_time;
   return SaveSetupState();
}

void DiscardUnconfirmedSetup(string reason) {
   if(setup.active && !setup.mss_confirmed) {
      Print("PA-Sweep: pending setup discarded safely: ",reason);
      setup.active=false; setup.age=0; setup.sweep_time=0; setup.break_time=0; setup.sweep_extreme=0; setup.break_level=0; setup.expected_volume=0; setup.expected_sl=0; setup.expected_tp=0;
   }
}

bool RecoverUnprocessedM15() {
   if(!persistence_ready) return false;
   int requested=InpMaxRecoveryBars+302;
   MqlRates all[]; ArraySetAsSeries(all,true);
   int n=CopyRates(_Symbol,PERIOD_M15,0,requested,all);
   if(n<30) { Print("PA-Sweep: M15 recovery paused; insufficient closed-bar history."); return false; }
   datetime latest_closed=all[1].time;
   int cursor_shift=iBarShift(_Symbol,PERIOD_M15,last_processed_m15,true);
   if(cursor_shift<0 || cursor_shift>=n) {
      if(last_processed_m15>0) {
         Print("PA-Sweep: last processed M15 candle is absent from available history; cursor reset to ",TimeToString(latest_closed));
         DiscardUnconfirmedSetup("last processed candle missing from local M15 history");
         last_processed_m15=latest_closed; SaveSetupState(); return persistence_ready;
      }
      last_processed_m15=latest_closed; SaveSetupState(); return persistence_ready;
   }
   if(cursor_shift<=1) return true;
   int missed=cursor_shift-1;
   if(missed>InpMaxRecoveryBars) {
      Print("PA-Sweep: missed-bar recovery exceeds limit (",missed," > ",InpMaxRecoveryBars,"); no old entries will be replayed.");
      DiscardUnconfirmedSetup("recovery window exceeded configured maximum");
      last_processed_m15=latest_closed; SaveSetupState(); return persistence_ready;
   }
   if(missed>0) Print("PA-Sweep: recovering ",missed," unprocessed closed M15 candles chronologically from ",TimeToString(all[cursor_shift-1].time)," through ",TimeToString(latest_closed));
   for(int i=cursor_shift-1;i>=1;i--) {
      datetime candle_time=all[i].time, forming_time=all[i-1].time;
      if(candle_time<=last_processed_m15) continue;
      if(setup.mss_confirmed) {
         last_processed_m15=candle_time;
         if(!SaveSetupState()) return false;
         continue;
      }
      if(setup.active && !setup.mss_confirmed) {
         if(iBarShift(_Symbol,PERIOD_M15,setup.sweep_time,true)<0 || iBarShift(_Symbol,PERIOD_M15,setup.break_time,true)<0) {
            DiscardUnconfirmedSetup("sweep or internal reference candle missing from history");
         }
      }
      if(!ProcessClosedM15At(candle_time,forming_time)) {
         DiscardUnconfirmedSetup("closed-candle processing lacked consistent M15/H1 history");
         last_processed_m15=latest_closed; SaveSetupState(); return persistence_ready;
      }
   }
   return true;
}

long HashString(string value) {
   long hash=0;
   for(int i=0;i<StringLen(value);i++) hash=(hash*31+(long)StringGetCharacter(value,i))%2147483647;
   return hash;
}

// ---- Single-instance lock (H1) -------------------------------------------------
// A lock file is held open without sharing flags in the terminal common folder (live)
// or the local tester folder (Strategy Tester). A lease timestamp is also stored so a
// live holder is rejected even if the platform allowed a shared open. The handle is
// released by the OS on crash; the lease makes stale records detectable.

string BuildLockRecord(long owner,datetime lease,int status) {
   string st=(status==1?"ACTIVE":"RELEASED");
   string rec="PAS2LOCK|1|"+IntegerToString(owner)+"|"+IntegerToString((long)lease)+"|"+IntegerToString(lock_login)+"|"+IntegerToString(lock_server_hash)+"|"+IntegerToString(lock_symbol_hash)+"|"+IntegerToString(lock_magic)+"|"+IntegerToString(lock_terminal_hash)+"|"+st;
   while(StringLen(rec)<159) rec+=" ";
   return rec+"\n";
}

bool ParseLockRecord(string rec,long &owner,datetime &lease,bool &active) {
   int nl=StringFind(rec,"\n");
   if(nl>=0) rec=StringSubstr(rec,0,nl);
   StringTrimRight(rec);
   StringTrimLeft(rec);
   string p[]; int n=StringSplit(rec,'|',p);
   if(n<10 || p[0]!="PAS2LOCK" || p[1]!="1") return false;
   owner=(long)StringToInteger(p[2]);
   lease=(datetime)StringToInteger(p[3]);
   StringTrimRight(p[9]);
   StringTrimLeft(p[9]);
   active=(p[9]=="ACTIVE");
   return true;
}

bool WriteLockRecord(int handle,int status) {
   string rec=BuildLockRecord(instance_lock_owner,instance_lease_until,status);
   FileSeek(handle,0,SEEK_SET);
   uint written=FileWriteString(handle,rec,StringLen(rec));
   FileFlush(handle);
   return written>0;
}

string ReadLockRecordFromHandle(int handle) {
   if(handle==INVALID_HANDLE) return "";
   FileSeek(handle,0,SEEK_SET);
   int size=(int)FileSize(handle);
   if(size<=0) return "";
   return FileReadString(handle,MathMin(size,400));
}

bool AcquireInstanceLock() {
   if(MQLInfoInteger(MQL_TESTER) || MQLInfoInteger(MQL_OPTIMIZATION)) {
      Print("PA-Sweep: single-instance file lock skipped in Strategy Tester/optimization (isolated test environment).");
      instance_lock_held=true;
      instance_lock_handle=INVALID_HANDLE;
      return true;
   }
   instance_lock_owner=HashString(TerminalInfoString(TERMINAL_DATA_PATH)+"|"+IntegerToString(ChartID())+"|"+TimeToString(TimeLocal(),TIME_DATE|TIME_SECONDS)+"|"+IntegerToString((long)GetTickCount()));
   if(instance_lock_owner<1) instance_lock_owner=1;
   lock_terminal_hash=HashString(TerminalInfoString(TERMINAL_DATA_PATH));
   string fname="PAS2_"+IntegerToString(lock_login)+"_"+IntegerToString(lock_server_hash)+"_"+IntegerToString(lock_symbol_hash)+"_"+IntegerToString(lock_magic)+".lock";
   int flags=FILE_READ|FILE_WRITE|FILE_BIN|FILE_COMMON;
   int h=FileOpen(fname,flags);
   if(h==INVALID_HANDLE) {
      string holder="unknown (lock record could not be read)";
      int rh=FileOpen(fname,FILE_READ|FILE_BIN|FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_COMMON);
      if(rh!=INVALID_HANDLE) {
         string rec=ReadLockRecordFromHandle(rh);
         FileClose(rh);
         long owner=0; datetime lease=0; bool active=false;
         if(ParseLockRecord(rec,owner,lease,active)) holder="owner="+IntegerToString(owner)+", lease until="+TimeToString(lease)+", active="+(active?"yes":"no");
      }
      Print("PA-Sweep: single-instance lock REJECTED. Another instance holds the lock for this account/server/symbol/magic (file=",fname,", ",holder,"). This instance will not start.");
      return false;
   }
   string existing=ReadLockRecordFromHandle(h);
   long prev_owner=0; datetime prev_lease=0; bool prev_active=false;
   bool had_record=ParseLockRecord(existing,prev_owner,prev_lease,prev_active);
   datetime now=TimeLocal();
   if(had_record && prev_active && prev_owner>0 && prev_owner!=instance_lock_owner && prev_lease>=now) {
      FileClose(h);
      Print("PA-Sweep: single-instance lock REJECTED. Existing record is still within its lease: owner=",prev_owner,", lease until=",TimeToString(prev_lease),". No lock changes were made.");
      return false;
   }
   if(had_record) Print("PA-Sweep: taking over stale/released single-instance lock record. previous owner=",prev_owner,", previous lease=",TimeToString(prev_lease),", previous active=",(prev_active?"yes":"no"));
   instance_lock_handle=h;
   instance_lock_held=true;
   instance_lock_path=fname;
   instance_lease_until=now+INSTANCE_LEASE_SECONDS;
   if(!WriteLockRecord(h,1)) {
      Print("PA-Sweep: single-instance lock could not be written; closing and aborting.");
      FileClose(h); instance_lock_handle=INVALID_HANDLE; instance_lock_held=false;
      return false;
   }
   Print("PA-Sweep: single-instance lock ACQUIRED. file=",fname,", owner=",instance_lock_owner,", lease until=",TimeToString(instance_lease_until));
   return true;
}

void HeartbeatInstanceLock() {
   if(!instance_lock_held || instance_lock_handle==INVALID_HANDLE) return;
   instance_lease_until=TimeLocal()+INSTANCE_LEASE_SECONDS;
   string rec=ReadLockRecordFromHandle(instance_lock_handle);
   long owner=0; datetime lease=0; bool active=false;
   bool parsed=ParseLockRecord(rec,owner,lease,active);
   if(!parsed || owner!=instance_lock_owner || !active) {
      Print("PA-Sweep: CRITICAL: single-instance lock ownership could not be confirmed during heartbeat (parsed=",(parsed?"yes":"no"),", record owner=",owner,", active=",(active?"yes":"no"),"). Closing lock handle and stopping trading (fail-closed).");
      FileClose(instance_lock_handle);
      instance_lock_handle=INVALID_HANDLE;
      instance_lock_held=false;
      persistence_ready=false;
      return;
   }
   if(!WriteLockRecord(instance_lock_handle,1)) {
      Print("PA-Sweep: CRITICAL: could not refresh single-instance lock lease. Closing lock handle and stopping trading (fail-closed).");
      FileClose(instance_lock_handle);
      instance_lock_handle=INVALID_HANDLE;
      instance_lock_held=false;
      persistence_ready=false;
      return;
   }
}

void ReleaseInstanceLock() {
   if(!instance_lock_held) return;
   if(instance_lock_handle==INVALID_HANDLE) { instance_lock_held=false; return; }
   string rec=ReadLockRecordFromHandle(instance_lock_handle);
   long owner=0; datetime lease=0; bool active=false;
   bool parsed=ParseLockRecord(rec,owner,lease,active);
   if(parsed && owner==instance_lock_owner) {
      WriteLockRecord(instance_lock_handle,0);
      Print("PA-Sweep: single-instance lock RELEASED. file=",instance_lock_path,", owner=",instance_lock_owner);
   } else {
      Print("PA-Sweep: single-instance lock NOT released: record owner does not match this instance (record owner=",owner,", this=",instance_lock_owner,").");
   }
   FileClose(instance_lock_handle);
   instance_lock_handle=INVALID_HANDLE;
   instance_lock_held=false;
}

// ---- R6/R7: cross-magic detection and state archiving --------------------------

string StateBasePrefix() {
   return "PS2."+IntegerToString(lock_login)+"."+IntegerToString(lock_server_hash)+"."+IntegerToString(lock_symbol_hash)+".";
}

string ArchiveFileName(string tag,long lock_id) {
   string stem="PAS2_ARCH_"+tag+"_"+IntegerToString(lock_login)+"_"+IntegerToString(lock_server_hash)+"_"+IntegerToString(lock_symbol_hash)+"_"+IntegerToString(lock_magic)+"_"+IntegerToString(lock_id)+"_"+IntegerToString((long)TimeLocal())+"_"+IntegerToString((long)GetTickCount());
   string fname=stem+".txt";
   int suffix=1;
   while(FileIsExist(fname,FILE_COMMON)) { fname=stem+"_"+IntegerToString(suffix)+".txt"; suffix++; }
   return fname;
}

bool WriteVerifiedArchive(string fname,string content,string &why) {
   why="";
   char bytes[];
   int length=StringToCharArray(content,bytes,0,-1,CP_UTF8);
   if(length>0 && bytes[length-1]==0) length--;
   if(length<=0) { why="archive encoding returned no bytes"; return false; }
   int h=FileOpen(fname,FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(h==INVALID_HANDLE) { why="could not open archive file for writing"; return false; }
   uint written=FileWriteArray(h,bytes,0,length);
   FileFlush(h);
   FileClose(h);
   if(written!=(uint)length) { why="archive write returned "+IntegerToString((long)written)+" of "+IntegerToString((long)length)+" bytes"; return false; }
   int r=FileOpen(fname,FILE_READ|FILE_BIN|FILE_COMMON);
   if(r==INVALID_HANDLE) { why="could not reopen archive file for verification"; return false; }
   ulong file_size=FileSize(r);
   char back[];
   ArrayResize(back,length);
   uint got=FileReadArray(r,back,0,length);
   FileClose(r);
   if(file_size!=(ulong)length) { why="archive file size mismatch after reopen"; return false; }
   if(got!=(uint)length) { why="archive read-back returned "+IntegerToString((long)got)+" of "+IntegerToString((long)length)+" bytes"; return false; }
   string verified=CharArrayToString(back,0,length,CP_UTF8);
   if(verified!=content) { why="archive read-back content does not match snapshot"; return false; }
   return true;
}

bool ArchiveCurrentState(long lock_id) {
   string fname=ArchiveFileName("STATE",lock_id);
   string content="PA-Sweep state archive; manual recovery; lock_id="+IntegerToString(lock_id)+"; login="+IntegerToString(lock_login)+"; server_hash="+IntegerToString(lock_server_hash)+"; symbol="+_Symbol+" ("+IntegerToString(lock_symbol_hash)+"); magic="+IntegerToString(InpMagic)+"; time="+TimeToString(TimeLocal(),TIME_DATE|TIME_SECONDS)+"\n";
   string fields[]={"V","G","A","D","P","L","T","B","N","M","S","E","Q","Y","Z","U","O","C","R","X","K","J"};
   for(int s=0;s<2;s++) {
      content+="--- slot "+IntegerToString(s)+" ---\n";
      for(int i=0;i<ArraySize(fields);i++) {
         string key=SlotKey(s,fields[i]);
         bool present=GlobalVariableCheck(key);
         string val=present?DoubleToString(GlobalVariableGet(key),17):"<absent>";
         content+=key+"="+val+"\n";
      }
   }
   content+="--- peak equity ---\n";
   bool hpresent=GlobalVariableCheck(StateKey("H"));
   content+=StateKey("H")+"="+(hpresent?DoubleToString(GlobalVariableGet(StateKey("H")),17):"<absent>")+"\n";
   content+="--- recovery lock ---\n";
   string rkeys[4]; rkeys[0]=recovery_id_key; rkeys[1]=recovery_reason_key; rkeys[2]=recovery_time_key; rkeys[3]=recovery_signal_key;
   for(int i=0;i<4;i++) {
      bool present=GlobalVariableCheck(rkeys[i]);
      string val=present?DoubleToString(GlobalVariableGet(rkeys[i]),17):"<absent>";
      content+=rkeys[i]+"="+val+"\n";
   }
   string why;
   if(!WriteVerifiedArchive(fname,content,why)) {
      Print("PA-Sweep: CRITICAL: state archive write/verification failed for ",fname,": ",why,"; manual recovery aborted.");
      return false;
   }
   Print("PA-Sweep: state evidence archived and verified to terminal common Files folder: ",fname);
   return true;
}

bool CollectForeignMagicEvidence(string &magics,int &key_count) {
   magics=""; key_count=0;
   string base=StateBasePrefix();
   int total=GlobalVariablesTotal();
   for(int i=0;i<total;i++) {
      string name=GlobalVariableName(i);
      if(StringFind(name,base)!=0) continue;
      string rest=StringSubstr(name,StringLen(base));
      int dot=StringFind(rest,".");
      if(dot<=0) continue;
      string magic_str=StringSubstr(rest,0,dot);
      long m=(long)StringToInteger(magic_str);
      if(IntegerToString(m)!=magic_str) continue;
      if(m==InpMagic) continue;
      key_count++;
      if(StringFind(","+magics+",",","+magic_str+",")<0) { if(magics!="") magics+=","; magics+=magic_str; }
   }
   return key_count>0;
}

bool SnapshotForeignMagicState(string magics,string &names[],double &values[],string &why) {
   why=""; ArrayResize(names,0); ArrayResize(values,0);
   string base=StateBasePrefix();
   int total=GlobalVariablesTotal();
   for(int i=0;i<total;i++) {
      string name=GlobalVariableName(i);
      if(StringFind(name,base)!=0) continue;
      string rest=StringSubstr(name,StringLen(base));
      int dot=StringFind(rest,".");
      if(dot<=0) continue;
      string magic_str=StringSubstr(rest,0,dot);
      long m=(long)StringToInteger(magic_str);
      if(IntegerToString(m)!=magic_str) continue;
      if(m==InpMagic) continue;
      if(StringFind(","+magics+",",","+magic_str+",")<0) continue;
      if(!GlobalVariableCheck(name)) { why="foreign key disappeared during snapshot: "+name; return false; }
      double value=GlobalVariableGet(name);
      if(!MathIsValidNumber(value)) { why="foreign key has invalid numeric value: "+name; return false; }
      int k=ArraySize(names); ArrayResize(names,k+1); ArrayResize(values,k+1);
      names[k]=name; values[k]=value;
   }
   if(ArraySize(names)==0) { why="foreign evidence was reported but snapshot contains no keys"; return false; }
   return true;
}

bool ArchiveForeignMagicState(string &names[],double &values[],string magics,long lock_id) {
   string fname=ArchiveFileName("FOREIGN",lock_id);
   string content="PA-Sweep foreign-magic state archive; lock_id="+IntegerToString(lock_id)+"; foreign_magics="+magics+"; symbol="+_Symbol+"; time="+TimeToString(TimeLocal(),TIME_DATE|TIME_SECONDS)+"; keys="+IntegerToString(ArraySize(names))+"\n";
   for(int i=0;i<ArraySize(names);i++) content+=names[i]+"="+DoubleToString(values[i],17)+"\n";
   string why;
   if(!WriteVerifiedArchive(fname,content,why)) {
      Print("PA-Sweep: CRITICAL: foreign-magic archive write/verification failed for ",fname,": ",why,"; manual recovery aborted. No foreign state was removed.");
      return false;
   }
   Print("PA-Sweep: foreign-magic state archived and verified (",ArraySize(names)," keys) to terminal common Files folder: ",fname);
   return true;
}

bool DeleteArchivedForeignMagicState(string &names[],double &values[],string &why) {
   why="";
   for(int i=0;i<ArraySize(names);i++) {
      if(!GlobalVariableCheck(names[i])) { why="archived key is missing before deletion: "+names[i]; return false; }
      double current=GlobalVariableGet(names[i]);
      if(!MathIsValidNumber(current) || current!=values[i]) { why="archived key changed after snapshot: "+names[i]; return false; }
   }
   bool ok=true;
   for(int i=0;i<ArraySize(names);i++) if(!GlobalVariableDel(names[i])) ok=false;
   GlobalVariablesFlush();
   if(!ok) { Print("PA-Sweep: CRITICAL: could not remove all archived foreign-magic state keys; recovery lock kept."); return false; }
   string remaining=""; int remaining_count=0;
   if(CollectForeignMagicEvidence(remaining,remaining_count)) {
      why="foreign-magic keys remain after deletion (magic(s)="+remaining+", keys="+IntegerToString(remaining_count)+")";
      Print("PA-Sweep: CRITICAL: ",why,"; recovery lock kept.");
      return false;
   }
   Print("PA-Sweep: removed ",ArraySize(names)," archived foreign-magic state keys after archive verification.");
   return true;
}

bool InvalidateAllStateSlots() {
   bool ok=WriteGV(SlotKey(0,"V"),0.0);
   ok=WriteGV(SlotKey(1,"V"),0.0) && ok;
   GlobalVariablesFlush();
   return ok;
}

int OnInit() {
   if(InpSwingStrength<1 || InpSetupExpiryBars<1 || InpRiskPercent<=0 || InpXAU_RiskPercent<=0 || InpBTC_RiskPercent<=0 || InpRewardRisk<=0 || InpATRPeriod<1 || InpEstimatedCommissionPerLot<0 || InpMaxDailyLossPercent<0 || InpMaxDrawdownPercent<0 || InpMaxExecutionAttempts<1 || InpRetryIntervalSeconds<1 || InpExecutionWindowMinutes<1 || InpMaxRecoveryBars<1) return INIT_PARAMETERS_INCORRECT;
   if(InpATRBuffer<0 || InpXAU_ATRBuffer<0 || InpBTC_ATRBuffer<0) return INIT_PARAMETERS_INCORRECT;
   string server=AccountInfoString(ACCOUNT_SERVER);
   long login=AccountInfoInteger(ACCOUNT_LOGIN), server_hash=HashString(server), symbol_hash=HashString(_Symbol);
   identity_valid=(server!="" && login>0);
   state_prefix="PS2."+IntegerToString(login)+"."+IntegerToString(server_hash)+"."+IntegerToString(symbol_hash)+"."+IntegerToString(InpMagic)+".";
   if(StringLen(state_prefix)+4>63) { Print("PA-Sweep: state key exceeds the terminal Global Variable name limit."); return INIT_PARAMETERS_INCORRECT; }
   string account_key=IntegerToString(login)+"."+IntegerToString(server_hash);
   daily_base_key="PAS.D.E."+account_key; daily_date_key="PAS.D.D."+account_key;
   daily_marker_key="PAS.D.M."+account_key; daily_recovery_lock_key="PAS.D.L."+account_key;
   recovery_id_key=StateKey("RID"); recovery_reason_key=StateKey("RRS"); recovery_time_key=StateKey("RTM"); recovery_signal_key=StateKey("RSG");
   Print("PA-Sweep: persistence identity login=",login,", server=",server," (hash ",server_hash,"), symbol=",_Symbol," (hash ",symbol_hash,"), magic=",InpMagic);

   lock_login=login; lock_server_hash=server_hash; lock_symbol_hash=symbol_hash; lock_magic=InpMagic;
   if(!AcquireInstanceLock()) return INIT_FAILED;

   string legacy_key="PS."+_Symbol+"."+IntegerToString(InpMagic)+".A";
   bool had_state=GlobalVariableCheck(SlotKey(0,"V")) || GlobalVariableCheck(SlotKey(1,"V")) || GlobalVariableCheck(StateKey("H")) || GlobalVariableCheck(legacy_key);
   bool had_daily=GlobalVariableCheck(daily_base_key) || GlobalVariableCheck(daily_date_key) || GlobalVariableCheck(daily_marker_key) || GlobalVariableCheck(daily_recovery_lock_key);
   daily_first_run_allowed=(!had_state && !had_daily);
   if(!identity_valid) { persistence_ready=false; daily_first_run_allowed=false; Print("PA-Sweep: account/server identity unavailable; new entries blocked."); }

   // ---- Recovery lock gate (H2 unresolved execution / H3 corrupt state)
   recovery_locked=false;
   long lock_id=0; int lock_reason=0; datetime lock_stamp=0, lock_signal=0;
   int lock_status=ReadRecoveryLock(lock_id,lock_reason,lock_stamp,lock_signal);
   bool manual_recovery=false;
   if(lock_status!=0) {
      if(lock_status==1 && InpManualRecoveryId>0 && InpManualRecoveryId==lock_id) {
         manual_recovery=true;
         Print("PA-Sweep: manual recovery id matches recovery lock id=",lock_id,", reason=",RecoveryReasonName(lock_reason),". Proceeding with manual recovery.");
      } else {
         if(lock_status==2) Print("PA-Sweep: ERROR: recovery lock exists but its record is corrupt. Trading is blocked; the lock cannot be cleared automatically. Inspect the recovery Global Variables manually.");
         else if(InpManualRecoveryId>0) Print("PA-Sweep: ERROR: recovery lock is active (id=",lock_id,", reason=",RecoveryReasonName(lock_reason),"). InpManualRecoveryId=",InpManualRecoveryId," does not match. Trading stays blocked.");
         else Print("PA-Sweep: ERROR: RECOVERY LOCK ACTIVE (id=",lock_id,", reason=",RecoveryReasonName(lock_reason),", set ",TimeToString(lock_stamp),"). Trading and automatic retries are blocked. Manual recovery: set InpManualRecoveryId=",(lock_status==1?IntegerToString(lock_id):"<unavailable>")," and reload the EA.");
         Print("PA-Sweep: initialization aborted. Persisted state was not modified.");
         ReleaseInstanceLock();
         return INIT_FAILED;
      }
   }

   // R7: archive existing evidence before any manual recovery write can happen.
   if(manual_recovery) {
      if(!ArchiveCurrentState(lock_id)) {
         Print("PA-Sweep: ERROR: manual recovery stopped because state archiving failed. Recovery lock kept and state was not modified.");
         ReleaseInstanceLock();
         return INIT_FAILED;
      }
   }

   // R6: detect prior state, pending execution, or recovery locks under another magic.
   string foreign_magics=""; int foreign_keys=0;
   if(CollectForeignMagicEvidence(foreign_magics,foreign_keys)) {
      if(manual_recovery && lock_reason==RECOVERY_REASON_MAGIC_NAMESPACE) {
         Print("PA-Sweep: manual recovery for MAGIC_NAMESPACE: found prior state under other magic(s)=",foreign_magics," (",foreign_keys," keys). Archiving and clearing that state.");
         string foreign_names[]; double foreign_values[]; string foreign_why="";
         if(!SnapshotForeignMagicState(foreign_magics,foreign_names,foreign_values,foreign_why)) {
            Print("PA-Sweep: ERROR: foreign-magic snapshot failed: ",foreign_why,"; manual recovery stopped. Recovery lock kept and no foreign state was removed.");
            ReleaseInstanceLock();
            return INIT_FAILED;
         }
         if(!ArchiveForeignMagicState(foreign_names,foreign_values,foreign_magics,lock_id)) {
            Print("PA-Sweep: ERROR: foreign-magic state archiving or verification failed; manual recovery stopped. Recovery lock kept and no foreign state was removed.");
            ReleaseInstanceLock();
            return INIT_FAILED;
         }
         if(!DeleteArchivedForeignMagicState(foreign_names,foreign_values,foreign_why)) {
            Print("PA-Sweep: ERROR: archived foreign-magic state could not be cleared: ",foreign_why,"; manual recovery stopped. Recovery lock kept.");
            ReleaseInstanceLock();
            return INIT_FAILED;
         }
      } else if(manual_recovery) {
         Print("PA-Sweep: ERROR: prior state also exists under other magic(s)=",foreign_magics," (",foreign_keys," keys). Resolve that namespace first. Manual recovery for reason ",RecoveryReasonName(lock_reason)," cannot continue.");
         ReleaseInstanceLock();
         return INIT_FAILED;
      } else {
         Print("PA-Sweep: ERROR: prior state, pending execution, or recovery lock exists under another magic for this account/server/symbol (magic(s)=",foreign_magics,", keys=",foreign_keys,"). A clean namespace will not be started. Trading is blocked and a MAGIC_NAMESPACE recovery lock was set. Restore the original magic or use manual recovery with the lock id.");
         SetRecoveryLock(RECOVERY_REASON_MAGIC_NAMESPACE,0);
         ReleaseInstanceLock();
         return INIT_FAILED;
      }
   }

   string load_detail="";
   bool corrupt_to_reset=false;
   long recovery_max_generation=0;
   bool pre_valid0=false,pre_valid1=false;
   long pre_g0=0,pre_g1=0;
   ENUM_STATE_LOAD_RESULT load_result=STATE_LOAD_NONE;
   bool ignore_recovery_lock_evidence=(manual_recovery && lock_reason==RECOVERY_REASON_MAGIC_NAMESPACE);
   if(manual_recovery && lock_reason==RECOVERY_REASON_CORRUPT_STATE) {
      corrupt_to_reset=true;
      pre_valid0=ReadStateSlot(0,pre_g0,false);
      pre_valid1=ReadStateSlot(1,pre_g1,false);
      if(pre_valid0) recovery_max_generation=pre_g0;
      if(pre_valid1 && pre_g1>recovery_max_generation) recovery_max_generation=pre_g1;
      Print("PA-Sweep: manual recovery confirmed for CORRUPT_STATE. Corrupt slots were archived; pre-recovery valid generations: slot0=",(pre_valid0?IntegerToString(pre_g0):"invalid"),", slot1=",(pre_valid1?IntegerToString(pre_g1):"invalid"),". The clean snapshot will use a generation above ",IntegerToString(recovery_max_generation),"; no old candle will be replayed.");
   } else {
      load_result=LoadSetupState(load_detail,ignore_recovery_lock_evidence);
      if(load_result==STATE_LOAD_CORRUPT) {
         if(manual_recovery) Print("PA-Sweep: manual recovery for UNRESOLVED_EXECUTION found corrupt state; a new CORRUPT_STATE recovery lock is required.");
         SetRecoveryLock(RECOVERY_REASON_CORRUPT_STATE,0);
         Print("PA-Sweep: ERROR: persisted setup state is corrupt (",load_detail,"). Trading and automatic retries are disabled. State slots were left untouched as evidence. Set InpManualRecoveryId to the lock id, then reload the EA.");
         ReleaseInstanceLock();
         return INIT_FAILED;
      }
   }

   double current_equity=AccountInfoDouble(ACCOUNT_EQUITY), stored_peak=0;
   if(corrupt_to_reset) {
      peak_state_valid=true;
      peak_equity=current_equity;
      if(!MathIsValidNumber(peak_equity) || peak_equity<=0) { peak_state_valid=false; persistence_ready=false; Print("PA-Sweep: cannot reset peak equity during manual recovery: equity unavailable."); ReleaseInstanceLock(); return INIT_FAILED; }
      if(!WriteGV(StateKey("H"),peak_equity)) { peak_state_valid=false; persistence_ready=false; Print("PA-Sweep: could not persist reset peak equity during manual recovery."); ReleaseInstanceLock(); return INIT_FAILED; }
      GlobalVariablesFlush();
      Print("PA-Sweep: manual recovery reset peak equity to current equity ",DoubleToString(peak_equity,2));
   } else {
      if(GlobalVariableCheck(StateKey("H"))) {
         if(!ReadGV(StateKey("H"),stored_peak) || stored_peak<=0) { peak_state_valid=false; persistence_ready=false; Print("PA-Sweep: peak-equity Global Variable is invalid; new entries blocked."); }
         else peak_equity=MathMax(stored_peak,current_equity);
      } else if(had_state) {
         peak_state_valid=false; persistence_ready=false; Print("PA-Sweep: peak-equity value is missing while prior EA state exists; new entries blocked.");
      } else peak_equity=current_equity;
      if(peak_state_valid) {
         if(current_equity>peak_equity) peak_equity=current_equity;
         if(!WriteGV(StateKey("H"),peak_equity)) { peak_state_valid=false; persistence_ready=false; Print("PA-Sweep: could not persist peak equity; new entries blocked."); }
         GlobalVariablesFlush();
      }
   }
   if(InpMaxDailyLossPercent>0 && identity_valid) { double daily_reference=0; EnsureDailyBaseline(daily_reference); }

   datetime closed[1]; datetime latest_closed=(CopyTime(_Symbol,PERIOD_M15,1,1,closed)==1?closed[0]:0);
   bool state_ready=false;
   if(corrupt_to_reset || load_result==STATE_LOAD_NONE) {
      if(latest_closed<=0) {
         Print("PA-Sweep: M15 history is unavailable at initialization; cannot initialize the state cursor safely.");
         ReleaseInstanceLock();
         return INIT_FAILED;
      }
      if(legacy_key!="" && GlobalVariableCheck(legacy_key)) Print("PA-Sweep: legacy non-account-isolated setup state ignored; historical candles will not be replayed.");
      if(corrupt_to_reset) {
         if(!InvalidateAllStateSlots()) {
            Print("PA-Sweep: ERROR: could not invalidate corrupt state slots before manual recovery. Recovery lock kept; no clean state was written.");
            ReleaseInstanceLock();
            return INIT_FAILED;
         }
      }
      ZeroMemory(setup);
      last_consumed_signal=latest_closed;
      active_state_slot=-1;
      state_generation=(corrupt_to_reset?recovery_max_generation:0);
      persistence_ready=(identity_valid && peak_state_valid);
      last_processed_m15=latest_closed;
      if(!SaveSetupState()) {
         persistence_ready=false;
         Print("PA-Sweep: could not persist the initial state snapshot.");
         if(manual_recovery) { ReleaseInstanceLock(); return INIT_FAILED; }
      }
      if(corrupt_to_reset) {
         long new_gen=state_generation;
         bool generation_ok=(new_gen>recovery_max_generation);
         if(pre_valid0 && new_gen<=pre_g0) generation_ok=false;
         if(pre_valid1 && new_gen<=pre_g1) generation_ok=false;
         long chk_g0=0,chk_g1=0;
         bool chk_v0=ReadStateSlot(0,chk_g0,false);
         bool chk_v1=ReadStateSlot(1,chk_g1,false);
         int selected_after=(chk_v1 && (!chk_v0 || chk_g1>chk_g0)?1:0);
         bool selected_ok=(selected_after==active_state_slot);
         if(active_state_slot==0) selected_ok=(selected_ok && chk_v0 && chk_g0==new_gen);
         else if(active_state_slot==1) selected_ok=(selected_ok && chk_v1 && chk_g1==new_gen);
         else selected_ok=false;
         if(!generation_ok || !selected_ok) {
            Print("PA-Sweep: ERROR: recovered generation verification failed. new=",IntegerToString(new_gen),", pre_valid0=",(pre_valid0?IntegerToString(pre_g0):"invalid"),", pre_valid1=",(pre_valid1?IntegerToString(pre_g1):"invalid"),", selected=",IntegerToString(selected_after),", active_slot=",IntegerToString(active_state_slot),". Recovery lock kept.");
            ReleaseInstanceLock();
            return INIT_FAILED;
         }
         Print("PA-Sweep: manual recovery created and verified a clean state snapshot at generation ",IntegerToString(new_gen)," (strictly above pre-recovery valid generations; slot ",IntegerToString(active_state_slot)," selected by the restart selection rule). Cursor=",TimeToString(last_processed_m15),", consumed floor=",TimeToString(last_consumed_signal));
      }
      state_ready=persistence_ready;
   } else {
      if(last_processed_m15<=0) {
         if(manual_recovery) Print("PA-Sweep: manual recovery found a restored snapshot without a valid M15 cursor; a new CORRUPT_STATE recovery lock is required.");
         SetRecoveryLock(RECOVERY_REASON_CORRUPT_STATE,0);
         Print("PA-Sweep: ERROR: restored state has no valid M15 cursor. Trading is blocked; persisted state was not modified. Set InpManualRecoveryId to the lock id and reload the EA.");
         ReleaseInstanceLock();
         return INIT_FAILED;
      }
      if(setup.active && !setup.mss_confirmed && (iBarShift(_Symbol,PERIOD_M15,setup.sweep_time,true)<0 || iBarShift(_Symbol,PERIOD_M15,setup.break_time,true)<0)) {
         DiscardUnconfirmedSetup("required sweep/reference candle absent on restart"); SaveSetupState();
      }
      if(setup.mss_confirmed && setup.signal_time<=last_consumed_signal) {
         FinalizePendingSignal("restored signal identity was already consumed");
      }
      if(manual_recovery && lock_reason==RECOVERY_REASON_UNRESOLVED_EXECUTION) {
         if(setup.active || setup.mss_confirmed || setup.execution_state!=EXEC_NONE) FinalizePendingSignal("manual recovery of unresolved execution; no retry");
         else Print("PA-Sweep: manual recovery confirmed for UNRESOLVED_EXECUTION; restored signal was already finalized.");
      }
      state_ready=persistence_ready;
   }

   if(manual_recovery) {
      if(state_ready) {
         ClearRecoveryLock();
         Print("PA-Sweep: manual recovery completed. Set InpManualRecoveryId back to 0 before the next EA start.");
      } else {
         Print("PA-Sweep: manual recovery could not complete because persistence is not ready; the recovery lock is kept. Check the log and retry.");
         ReleaseInstanceLock();
         return INIT_FAILED;
      }
   }

   datetime current_bar[1]; if(CopyTime(_Symbol,PERIOD_M15,0,1,current_bar)==1) last_m15_bar=current_bar[0];
   recovery_pending=true;
   atr_handle=iATR(_Symbol,PERIOD_M15,InpATRPeriod); if(atr_handle==INVALID_HANDLE) { ReleaseInstanceLock(); return INIT_FAILED; }
   trade.SetExpertMagicNumber(InpMagic);
   if(!EventSetTimer(INSTANCE_HEARTBEAT_SECONDS)) {
      Print("PA-Sweep: ERROR: could not start the heartbeat timer; initialization fails safely. Trading is blocked and the single-instance lock is released.");
      if(atr_handle!=INVALID_HANDLE) { IndicatorRelease(atr_handle); atr_handle=INVALID_HANDLE; }
      ReleaseInstanceLock();
      return INIT_FAILED;
   }
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason) {
   EventKillTimer();
   ReleaseInstanceLock();
   if(atr_handle!=INVALID_HANDLE) IndicatorRelease(atr_handle);
}

void OnTimer() {
   if(instance_lock_held) HeartbeatInstanceLock();
   if(instance_lock_held && !recovery_locked) ManagePendingExecution();
}

void OnTick() {
   if(!instance_lock_held || recovery_locked) return;
   bool new_bar=NewBar(PERIOD_M15,last_m15_bar);
   if(recovery_pending || new_bar) {
      if(InpMaxDailyLossPercent>0) { double daily_reference=0; EnsureDailyBaseline(daily_reference); }
      if(identity_valid && peak_state_valid) UpdatePeakEquity();
      recovery_pending=!RecoverUnprocessedM15();
   }
   ManagePendingExecution();
}
