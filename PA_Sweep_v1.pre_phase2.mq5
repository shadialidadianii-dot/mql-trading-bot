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
input double InpMaxDailyLossPercent=2.0;   // 0 disables
input double InpMaxDrawdownPercent=10.0;   // From EA start equity; 0 disables
input int    InpMaxSpreadPoints=0;         // 0 uses per-asset default
input int    InpDeviationPoints=20;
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
   datetime signal_time;
   int age;
};
SetupState setup;
datetime last_m15_bar=0;
double start_equity=0;
double peak_equity=0;
int atr_handle=INVALID_HANDLE;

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
      if(ticket>0 && PositionGetString(POSITION_SYMBOL)==_Symbol) return true;
   }
   return false;
}

double TodayNet() {
   MqlDateTime d; TimeToStruct(TimeCurrent(),d); d.hour=0; d.min=0; d.sec=0;
   datetime from=StructToTime(d); if(!HistorySelect(from,TimeCurrent())) return 0;
   double net=0;
   for(int i=0;i<HistoryDealsTotal();i++) {
      ulong deal=HistoryDealGetTicket(i);
      if(HistoryDealGetString(deal,DEAL_SYMBOL)==_Symbol && HistoryDealGetInteger(deal,DEAL_MAGIC)==InpMagic)
         net+=HistoryDealGetDouble(deal,DEAL_PROFIT)+HistoryDealGetDouble(deal,DEAL_SWAP)+HistoryDealGetDouble(deal,DEAL_COMMISSION);
   }
   return net;
}

bool RiskAllowed() {
   double eq=AccountInfoDouble(ACCOUNT_EQUITY);
   if(eq>peak_equity) { peak_equity=eq; GlobalVariableSet("PASweepPeak_"+_Symbol+"_"+IntegerToString((int)InpMagic),peak_equity); }
   if(InpMaxDrawdownPercent>0 && eq<=peak_equity*(1.0-InpMaxDrawdownPercent/100.0)) return false;
   if(InpMaxDailyLossPercent>0 && TodayNet()<=-start_equity*InpMaxDailyLossPercent/100.0) return false;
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

double NormalizeVolume(double v) {
   double minv=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN), maxv=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX), step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   if(step<=0 || v<minv) return 0;
   v=MathMin(v,maxv); v=MathFloor(v/step+1e-9)*step;
   int digits=2; if(step<0.01) digits=3; if(step<0.001) digits=4;
   return NormalizeDouble(v,digits);
}

bool PlaceTrade() {
   if(!setup.active || !TradingConditions()) return false;
   MqlTick tick; if(!SymbolInfoTick(_Symbol,tick)) return false;
   double atr[1]; if(CopyBuffer(atr_handle,0,1,1,atr)!=1 || atr[0]<=0) return false;
   double point=SymbolInfoDouble(_Symbol,SYMBOL_POINT);
   int stops=(int)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL);
   double min_dist=stops*point;
   double entry=(setup.direction==PA_BUY?tick.ask:tick.bid);
   double buffer=EffectiveATRBuffer();
   double sl=(setup.direction==PA_BUY?setup.sweep_extreme-buffer*atr[0]:setup.sweep_extreme+buffer*atr[0]);
   if(setup.direction==PA_BUY && entry-sl<min_dist) sl=entry-min_dist;
   if(setup.direction==PA_SELL && sl-entry<min_dist) sl=entry+min_dist;
   double risk_dist=MathAbs(entry-sl); if(risk_dist<=0) return false;
   double tp=(setup.direction==PA_BUY?entry+InpRewardRisk*risk_dist:entry-InpRewardRisk*risk_dist);
   double tick_size=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE), tick_value=SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_VALUE);
   if(tick_size<=0 || tick_value<=0) return false;
   double cash_risk=AccountInfoDouble(ACCOUNT_EQUITY)*EffectiveRiskPercent()/100.0;
   double loss_per_lot=(risk_dist/tick_size)*tick_value;
   double volume=NormalizeVolume(cash_risk/loss_per_lot); if(volume<=0) return false;
   trade.SetExpertMagicNumber(InpMagic); trade.SetDeviationInPoints(EffectiveDeviation());
   trade.SetTypeFillingBySymbol(_Symbol);
   bool ok=setup.direction==PA_BUY?trade.Buy(volume,_Symbol,0,sl,tp,"PA-Sweep v1 BUY"):trade.Sell(volume,_Symbol,0,sl,tp,"PA-Sweep v1 SELL");
   if(ok) setup.active=false;
   return ok;
}

void OnClosedM15() {
   MqlRates r[]; ArraySetAsSeries(r,true); if(CopyRates(_Symbol,PERIOD_M15,0,300,r)<30) return;
   int bias=H1Bias();
   if(setup.active) {
      setup.age++;
      if(setup.age>InpSetupExpiryBars) setup.active=false;
      else {
         // MSS is a closed candle body close through the latest confirmed internal pivot.
         if(setup.direction==PA_BUY && InpAllowBuy && bias==1 && r[1].close>setup.break_level && r[1].close>r[1].open) {
            setup.signal_time=r[1].time; PlaceTrade(); setup.active=false; return;
         }
         if(setup.direction==PA_SELL && InpAllowSell && bias==-1 && r[1].close<setup.break_level && r[1].close<r[1].open) {
            setup.signal_time=r[1].time; PlaceTrade(); setup.active=false; return;
         }
      }
   }
   if(setup.active || bias==0) return;
   // A sweep is evaluated only on closed bar 1; eligible prior pivots are at shift >= strength+2.
   double swing,older;
   if(bias==1 && InpAllowBuy && GetPivots(PERIOD_M15,false,swing,older,2)>=1 && r[1].low<swing && r[1].close>swing) {
      double hi,prev;
      if(GetPivots(PERIOD_M15,true,hi,prev,2)>=1) { setup.active=true; setup.direction=PA_BUY; setup.sweep_extreme=r[1].low; setup.break_level=hi; setup.age=0; setup.signal_time=r[1].time; }
   } else if(bias==-1 && InpAllowSell && GetPivots(PERIOD_M15,true,swing,older,2)>=1 && r[1].high>swing && r[1].close<swing) {
      double lo,prev;
      if(GetPivots(PERIOD_M15,false,lo,prev,2)>=1) { setup.active=true; setup.direction=PA_SELL; setup.sweep_extreme=r[1].high; setup.break_level=lo; setup.age=0; setup.signal_time=r[1].time; }
   }
}

int OnInit() {
   if(InpSwingStrength<1 || InpSetupExpiryBars<1 || InpRiskPercent<=0 || InpXAU_RiskPercent<=0 || InpBTC_RiskPercent<=0 || InpRewardRisk<=0) return INIT_PARAMETERS_INCORRECT;
   start_equity=AccountInfoDouble(ACCOUNT_EQUITY);
   string peak_key="PASweepPeak_"+_Symbol+"_"+IntegerToString((int)InpMagic);
   peak_equity=GlobalVariableCheck(peak_key)?GlobalVariableGet(peak_key):start_equity;
   if(peak_equity<start_equity) peak_equity=start_equity;
   atr_handle=iATR(_Symbol,PERIOD_M15,InpATRPeriod); if(atr_handle==INVALID_HANDLE) return INIT_FAILED;
   trade.SetExpertMagicNumber(InpMagic); return INIT_SUCCEEDED;
}
void OnDeinit(const int reason) { if(atr_handle!=INVALID_HANDLE) IndicatorRelease(atr_handle); }
void OnTick() { if(NewBar(PERIOD_M15,last_m15_bar)) OnClosedM15(); }
