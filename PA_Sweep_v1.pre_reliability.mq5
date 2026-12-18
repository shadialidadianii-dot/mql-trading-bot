#property strict
#property version   "1.00"
#property description "Experimental PA-Sweep v1. Closed-candle sweep and MSS EA."

#include <Trade/Trade.mqh>
CTrade trade;

enum ENUM_PA_DIRECTION { PA_BUY=0, PA_SELL=1 };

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
input bool   InpUseTradingHours=false;
input int    InpStartHour=0;
input int    InpEndHour=24;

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
};
SetupState setup;
datetime last_m15_bar=0;
datetime last_consumed_signal=0;
double peak_equity=0;
int atr_handle=INVALID_HANDLE;
string state_prefix;
string daily_base_key;
string daily_date_key;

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
int GetPivots(ENUM_TIMEFRAMES tf,bool highs,double &newest,double &previous,int min_shift=1) {
   MqlRates r[]; ArraySetAsSeries(r,true);
   int need=300; int n=CopyRates(_Symbol,tf,0,need,r);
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

bool GetLatestPivot(ENUM_TIMEFRAMES tf,bool highs,int min_shift,double &price,datetime &pivot_time) {
   MqlRates r[]; ArraySetAsSeries(r,true);
   int n=CopyRates(_Symbol,tf,0,300,r);
   if(n<2*InpSwingStrength+10) return false;
   for(int i=InpSwingStrength+min_shift;i<n-InpSwingStrength;i++) {
      bool yes=highs?IsSwingHigh(r,i,InpSwingStrength):IsSwingLow(r,i,InpSwingStrength);
      if(yes) { price=highs?r[i].high:r[i].low; pivot_time=r[i].time; return true; }
   }
   return false;
}

string StateKey(string suffix) { return state_prefix+suffix; }

bool SaveSetupState() {
   bool ok=GlobalVariableSet(StateKey("A"),0.0)>0; // Keep partially written records inactive.
   ok=GlobalVariableSet(StateKey("D"),(double)setup.direction)>0 && ok;
   ok=GlobalVariableSet(StateKey("P"),setup.sweep_extreme)>0 && ok;
   ok=GlobalVariableSet(StateKey("L"),setup.break_level)>0 && ok;
   ok=GlobalVariableSet(StateKey("T"),(double)setup.sweep_time)>0 && ok;
   ok=GlobalVariableSet(StateKey("B"),(double)setup.break_time)>0 && ok;
   ok=GlobalVariableSet(StateKey("N"),(double)setup.age)>0 && ok;
   if(ok) ok=GlobalVariableSet(StateKey("A"),setup.active?1.0:0.0)>0;
   else GlobalVariableSet(StateKey("A"),0.0);
   if(!ok) Print("PA-Sweep: failed to persist setup state; setup disabled safely.");
   return ok;
}

bool LoadSetupState() {
   if(!GlobalVariableCheck(StateKey("C"))) last_consumed_signal=0;
   else last_consumed_signal=(datetime)GlobalVariableGet(StateKey("C"));
   if(!GlobalVariableCheck(StateKey("A")) || GlobalVariableGet(StateKey("A"))<0.5) return false;
   if(!GlobalVariableCheck(StateKey("D")) || !GlobalVariableCheck(StateKey("P")) || !GlobalVariableCheck(StateKey("L")) || !GlobalVariableCheck(StateKey("T")) || !GlobalVariableCheck(StateKey("B")) || !GlobalVariableCheck(StateKey("N"))) {
      setup.active=false; GlobalVariableSet(StateKey("A"),0.0); Print("PA-Sweep: incomplete persisted setup discarded safely."); return false;
   }
   setup.active=true;
   setup.direction=(ENUM_PA_DIRECTION)(int)GlobalVariableGet(StateKey("D"));
   setup.sweep_extreme=GlobalVariableGet(StateKey("P"));
   setup.break_level=GlobalVariableGet(StateKey("L"));
   setup.sweep_time=(datetime)GlobalVariableGet(StateKey("T"));
   setup.break_time=(datetime)GlobalVariableGet(StateKey("B"));
   setup.age=(int)GlobalVariableGet(StateKey("N"));
   if((setup.direction!=PA_BUY && setup.direction!=PA_SELL) || !MathIsValidNumber(setup.sweep_extreme) || !MathIsValidNumber(setup.break_level) || setup.sweep_extreme<=0 || setup.break_level<=0 || setup.sweep_time<=0 || setup.break_time<=0 || setup.break_time>=setup.sweep_time || setup.age<0 || setup.age>InpSetupExpiryBars || setup.sweep_time<last_consumed_signal) {
      setup.active=false; SaveSetupState(); Print("PA-Sweep: invalid persisted setup discarded safely."); return false;
   }
   int shift=iBarShift(_Symbol,PERIOD_M15,setup.sweep_time,true);
   if(shift<0) { setup.active=false; SaveSetupState(); Print("PA-Sweep: persisted sweep candle is missing from history; setup discarded."); return false; }
   int elapsed=MathMax(0,shift-1);
   if(elapsed>setup.age) setup.age=elapsed;
   if(setup.age>InpSetupExpiryBars) { setup.active=false; SaveSetupState(); Print("PA-Sweep: persisted setup expired during restart; sweep time=",TimeToString(setup.sweep_time)); return false; }
   Print("PA-Sweep: restored pending setup, sweep time=",TimeToString(setup.sweep_time),", age=",setup.age);
   SaveSetupState(); return true;
}

int H1Bias() {
   double h1,h2,l1,l2;
   if(GetPivots(PERIOD_H1,true,h1,h2)<2 || GetPivots(PERIOD_H1,false,l1,l2)<2) return 0;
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
   return false;
}

int ServerDateKey() {
   datetime now=TimeTradeServer(); if(now<=0) now=TimeCurrent();
   MqlDateTime d; TimeToStruct(now,d);
   return d.year*10000+d.mon*100+d.day;
}

bool EnsureDailyBaseline(double &baseline) {
   int today=ServerDateKey();
   bool has_date=GlobalVariableCheck(daily_date_key), has_base=GlobalVariableCheck(daily_base_key);
   bool initialize=(!has_date && !has_base);
   if(has_date) {
      double saved_date=GlobalVariableGet(daily_date_key);
      if(!MathIsValidNumber(saved_date) || saved_date<20000101 || saved_date>99991231) {
         Print("PA-Sweep: invalid persisted server date; blocking new entries until a valid date rollover."); return false;
      }
      if(saved_date<(double)today) initialize=true; // A new server date is the only reset condition.
      else if(saved_date==(double)today && has_base) {
         double saved_base=GlobalVariableGet(daily_base_key);
         if(MathIsValidNumber(saved_base) && saved_base>0) { baseline=saved_base; return true; }
      }
   }
   if(!initialize) { Print("PA-Sweep: daily reference data is incomplete/invalid for this server date; blocking new entries."); return false; }
   double equity=AccountInfoDouble(ACCOUNT_EQUITY);
   if(!MathIsValidNumber(equity) || equity<=0) { Print("PA-Sweep: daily reference equity unavailable; blocking new entries."); return false; }
   if(GlobalVariableSet(daily_base_key,equity)<=0 || GlobalVariableSet(daily_date_key,(double)today)<=0) {
      Print("PA-Sweep: could not persist daily reference equity; blocking new entries."); return false;
   }
   baseline=equity;
   Print("PA-Sweep: daily reference equity initialized for server date ",today,": ",DoubleToString(baseline,2));
   return true;
}

bool RiskAllowed() {
   double eq=AccountInfoDouble(ACCOUNT_EQUITY);
   if(!MathIsValidNumber(eq) || eq<=0) return false;
   if(eq>peak_equity) { peak_equity=eq; if(GlobalVariableSet(StateKey("H"),peak_equity)<=0) { Print("PA-Sweep: could not persist equity high-water mark; blocking new entries."); return false; } }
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

bool TradingConditions() {
   if(!InpEnableTrading || !TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED)) return false;
   if(!RiskAllowed() || HasPosition()) return false;
   MqlTick tick; if(!SymbolInfoTick(_Symbol,tick)) return false;
   if((tick.ask-tick.bid)/_Point>EffectiveSpreadLimit()) return false;
   if(InpUseTradingHours) { MqlDateTime dt; TimeToStruct(TimeCurrent(),dt); if(InpStartHour<=InpEndHour) { if(dt.hour<InpStartHour || dt.hour>=InpEndHour) return false; } else if(dt.hour<InpStartHour && dt.hour>=InpEndHour) return false; }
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

bool PlaceTrade() {
   if(!setup.active || !TradingConditions()) return false;
   MqlTick tick; if(!SymbolInfoTick(_Symbol,tick)) return false;
   double atr[1]; if(CopyBuffer(atr_handle,0,1,1,atr)!=1 || atr[0]<=0) return false;
   double point=SymbolInfoDouble(_Symbol,SYMBOL_POINT);
   double tick_size=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE);
   int digits=(int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS);
   if(point<=0 || tick_size<=0) { Print("PA-Sweep: invalid point/tick-size; trade skipped."); return false; }
   double entry=(setup.direction==PA_BUY?NormalizeToTick(tick.ask,true,tick_size,digits):NormalizeToTick(tick.bid,false,tick_size,digits));
   double buffer=EffectiveATRBuffer();
   double sl=(setup.direction==PA_BUY?setup.sweep_extreme-buffer*atr[0]:setup.sweep_extreme+buffer*atr[0]);
   sl=NormalizeToTick(sl,setup.direction==PA_SELL,tick_size,digits);
   double risk_dist=MathAbs(entry-sl); if(risk_dist<=0) { Print("PA-Sweep: invalid stop distance; trade skipped."); return false; }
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
   if(!levels_ok) { Print("PA-Sweep: normalized SL/TP violates broker stop/freeze distance; trade skipped without widening risk."); return false; }

   ENUM_ORDER_TYPE order_type=(setup.direction==PA_BUY?ORDER_TYPE_BUY:ORDER_TYPE_SELL);
   double one_lot_profit=0;
   if(!OrderCalcProfit(order_type,_Symbol,1.0,entry,sl,one_lot_profit) || !MathIsValidNumber(one_lot_profit) || one_lot_profit>=0) {
      Print("PA-Sweep: OrderCalcProfit could not estimate stop loss; trade skipped."); return false;
   }
   double loss_per_lot=MathAbs(one_lot_profit)+InpEstimatedCommissionPerLot;
   double equity=AccountInfoDouble(ACCOUNT_EQUITY);
   double risk_budget=equity*EffectiveRiskPercent()/100.0;
   if(loss_per_lot<=0 || risk_budget<=0) { Print("PA-Sweep: invalid risk budget/cost estimate; trade skipped."); return false; }
   double raw_volume=risk_budget/loss_per_lot;
   double min_volume=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   if(raw_volume<min_volume || loss_per_lot*min_volume>risk_budget+1e-8) {
      Print("PA-Sweep: minimum volume exceeds risk budget; trade skipped. Budget=",DoubleToString(risk_budget,2),", min-volume risk=",DoubleToString(loss_per_lot*min_volume,2)); return false;
   }
   double volume=NormalizeVolumeDown(raw_volume);
   if(volume<=0) { Print("PA-Sweep: normalized volume is below broker minimum; trade skipped."); return false; }
   double estimated_risk=loss_per_lot*volume;
   double volume_step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP); int volume_digits=0;
   while(volume_digits<8 && MathAbs(volume_step-NormalizeDouble(volume_step,volume_digits))>1e-10) volume_digits++;
   Print("PA-Sweep: ",setup.direction==PA_BUY?"BUY":"SELL",", entry=",DoubleToString(entry,digits),", SL=",DoubleToString(sl,digits),", TP=",DoubleToString(tp,digits),", estimated risk=",DoubleToString(estimated_risk,2),", volume=",DoubleToString(volume,volume_digits));
   trade.SetExpertMagicNumber(InpMagic); trade.SetDeviationInPoints(EffectiveDeviation());
   trade.SetTypeFillingBySymbol(_Symbol);
   bool ok=setup.direction==PA_BUY?trade.Buy(volume,_Symbol,0,sl,tp,"PA-Sweep v1 BUY"):trade.Sell(volume,_Symbol,0,sl,tp,"PA-Sweep v1 SELL");
   Print("PA-Sweep: order result accepted=",ok,", retcode=",trade.ResultRetcode()," ",trade.ResultRetcodeDescription());
   return ok;
}

void OnClosedM15() {
   MqlRates r[]; ArraySetAsSeries(r,true); if(CopyRates(_Symbol,PERIOD_M15,0,300,r)<30) return;
   int bias=H1Bias();
   if(setup.active) {
      setup.age++;
      if(setup.age>InpSetupExpiryBars) {
         Print("PA-Sweep: setup expired, sweep time=",TimeToString(setup.sweep_time),", age=",setup.age);
         setup.active=false; SaveSetupState(); return;
      }
      bool after_sweep=(r[1].time>setup.sweep_time && r[1].time>setup.break_time);
      bool buy_break=(setup.direction==PA_BUY && InpAllowBuy && bias==1 && after_sweep && r[2].close<=setup.break_level && r[1].close>setup.break_level && r[1].close>r[1].open);
      bool sell_break=(setup.direction==PA_SELL && InpAllowSell && bias==-1 && after_sweep && r[2].close>=setup.break_level && r[1].close<setup.break_level && r[1].close<r[1].open);
      if((buy_break || sell_break) && r[1].time>last_consumed_signal) {
         datetime signal_time=r[1].time;
         // Persist consumption before sending; a restart cannot replay this MSS candle.
         if(GlobalVariableSet(StateKey("C"),(double)signal_time)<=0) {
            Print("PA-Sweep: could not persist MSS signal identity; order skipped safely.");
            setup.active=false; SaveSetupState(); return;
         }
         last_consumed_signal=signal_time;
         Print("PA-Sweep: MSS confirmed, direction=",setup.direction==PA_BUY?"BUY":"SELL",", sweep time=",TimeToString(setup.sweep_time),", sweep price=",DoubleToString(setup.sweep_extreme,_Digits),", reference level=",DoubleToString(setup.break_level,_Digits),", reference time=",TimeToString(setup.break_time),", MSS candle=",TimeToString(signal_time));
         PlaceTrade();
         setup.active=false; SaveSetupState(); return;
      }
      SaveSetupState();
   }
   if(setup.active || bias==0) return;
   // A sweep is evaluated only on closed bar 1; eligible prior pivots are at shift >= strength+2.
   double swing=0,level=0; datetime swing_time=0,level_time=0;
   if(bias==1 && InpAllowBuy && GetLatestPivot(PERIOD_M15,false,2,swing,swing_time) && swing_time<r[1].time && r[1].low<swing && r[1].close>swing) {
      if(GetLatestPivot(PERIOD_M15,true,2,level,level_time) && level_time<r[1].time) {
         setup.active=true; setup.direction=PA_BUY; setup.sweep_extreme=r[1].low; setup.break_level=level; setup.sweep_time=r[1].time; setup.break_time=level_time; setup.age=0;
         if(!SaveSetupState()) setup.active=false;
         else Print("PA-Sweep: BUY sweep detected, sweep time=",TimeToString(setup.sweep_time),", sweep low=",DoubleToString(setup.sweep_extreme,_Digits),", prior confirmed internal high=",DoubleToString(setup.break_level,_Digits),", high time=",TimeToString(setup.break_time));
      }
   } else if(bias==-1 && InpAllowSell && GetLatestPivot(PERIOD_M15,true,2,swing,swing_time) && swing_time<r[1].time && r[1].high>swing && r[1].close<swing) {
      if(GetLatestPivot(PERIOD_M15,false,2,level,level_time) && level_time<r[1].time) {
         setup.active=true; setup.direction=PA_SELL; setup.sweep_extreme=r[1].high; setup.break_level=level; setup.sweep_time=r[1].time; setup.break_time=level_time; setup.age=0;
         if(!SaveSetupState()) setup.active=false;
         else Print("PA-Sweep: SELL sweep detected, sweep time=",TimeToString(setup.sweep_time),", sweep high=",DoubleToString(setup.sweep_extreme,_Digits),", prior confirmed internal low=",DoubleToString(setup.break_level,_Digits),", low time=",TimeToString(setup.break_time));
      }
   }
}

int OnInit() {
   if(InpSwingStrength<1 || InpSetupExpiryBars<1 || InpRiskPercent<=0 || InpXAU_RiskPercent<=0 || InpBTC_RiskPercent<=0 || InpRewardRisk<=0 || InpATRPeriod<1 || InpEstimatedCommissionPerLot<0 || InpMaxDailyLossPercent<0 || InpMaxDrawdownPercent<0) return INIT_PARAMETERS_INCORRECT;
   state_prefix="PS."+_Symbol+"."+IntegerToString(InpMagic)+".";
   string server=AccountInfoString(ACCOUNT_SERVER); long server_hash=0;
   for(int i=0;i<StringLen(server);i++) server_hash=(server_hash*31+(long)StringGetCharacter(server,i))%2147483647;
   string account_key=IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN))+"."+IntegerToString(server_hash);
   daily_base_key="PAS.D.E."+account_key; daily_date_key="PAS.D.D."+account_key;
   double current_equity=AccountInfoDouble(ACCOUNT_EQUITY);
   peak_equity=GlobalVariableCheck(StateKey("H"))?GlobalVariableGet(StateKey("H")):current_equity;
   if(!MathIsValidNumber(peak_equity) || peak_equity<current_equity) peak_equity=current_equity;
   if(GlobalVariableSet(StateKey("H"),peak_equity)<=0) { Print("PA-Sweep: could not persist drawdown high-water mark; initialization failed safely."); return INIT_FAILED; }
   if(InpMaxDailyLossPercent>0) { double daily_reference=0; EnsureDailyBaseline(daily_reference); }
   LoadSetupState();
   datetime current_bar[1]; if(CopyTime(_Symbol,PERIOD_M15,0,1,current_bar)==1) last_m15_bar=current_bar[0];
   atr_handle=iATR(_Symbol,PERIOD_M15,InpATRPeriod); if(atr_handle==INVALID_HANDLE) return INIT_FAILED;
   trade.SetExpertMagicNumber(InpMagic); return INIT_SUCCEEDED;
}
void OnDeinit(const int reason) { if(atr_handle!=INVALID_HANDLE) IndicatorRelease(atr_handle); }
void OnTick() {
   if(!NewBar(PERIOD_M15,last_m15_bar)) return;
   if(InpMaxDailyLossPercent>0) { double daily_reference=0; EnsureDailyBaseline(daily_reference); }
   OnClosedM15();
}
