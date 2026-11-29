// Stage2RiskGates.mqh — Stage 2 of 5: Risk & Market Environment Gates.
//   stage2_risk_gates
//     ├── stage2_risk_gates.kill_switch        (safety-locked)
//     ├── stage2_risk_gates.weekend
//     ├── stage2_risk_gates.trading_window
//     ├── stage2_risk_gates.exposure_budget
//     ├── stage2_risk_gates.daily_loss_brake
//     ├── stage2_risk_gates.news_blackout
//     ├── stage2_risk_gates.spread
//     └── stage2_risk_gates.adx
#ifndef XAU_STAGE2_RISK_GATES_MQH
#define XAU_STAGE2_RISK_GATES_MQH

#include <XauAssistant/EntryPipeline/EntryNode.mqh>

class CKillSwitchGate : public CEntryGate
  {
public:
   CKillSwitchGate() : CEntryGate("stage2_risk_gates.kill_switch", true, true) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(ctx.risk != NULL && ctx.risk.KillSwitchTripped())
        { why = "kill switch tripped"; return false; }
      return true;
     }
  };

class CWeekendGate : public CEntryGate
  {
public:
   CWeekendGate() : CEntryGate("stage2_risk_gates.weekend", true, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(ctx.risk != NULL && ctx.risk.IsWeekendClosed())
        { why = "weekend market closed"; return false; }
      return true;
     }
  };

class CTradingWindowGate : public CEntryGate
  {
public:
   CTradingWindowGate() : CEntryGate("stage2_risk_gates.trading_window", true, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(ctx.risk != NULL && !ctx.risk.InTradingWindow())
        {
         why = StringFormat("outside trading window (%02d:00-%02d:00 server)",
                            ctx.risk.WinStartHour(), ctx.risk.WinEndHour());
         return false;
        }
      return true;
     }
  };

class CExposureBudgetGate : public CEntryGate
  {
public:
   CExposureBudgetGate() : CEntryGate("stage2_risk_gates.exposure_budget", true, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(ctx.risk != NULL && ctx.risk.ExposureSpent())
        { why = "daily exposure spent"; return false; }
      return true;
     }
  };

class CDailyLossBrakeGate : public CEntryGate
  {
public:
   CDailyLossBrakeGate() : CEntryGate("stage2_risk_gates.daily_loss_brake", true, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(ctx.risk != NULL && ctx.risk.DailyLossBreached())
        {
         why = StringFormat("daily loss limit (-$%.0f / -$%.0f limit)",
                            ctx.risk.DailyLossUsedUsd(), ctx.risk.DailyLossThresholdUsd());
         return false;
        }
      return true;
     }
  };

class CNewsBlackoutGate : public CEntryGate
  {
public:
   CNewsBlackoutGate() : CEntryGate("stage2_risk_gates.news_blackout", true, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(!ctx.newsOverride && ctx.risk != NULL && ctx.risk.NewsBlackout())
        { why = "news blackout"; return false; }
      return true;
     }
  };

class CSpreadGate : public CEntryGate
  {
public:
   CSpreadGate() : CEntryGate("stage2_risk_gates.spread", true, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(ctx.risk == NULL) return true;
      long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
      long maxSpr = ctx.risk.EffectiveMaxSpread();
      if(spread > maxSpr)
        {
         why = StringFormat("spread too wide (%d > %d pts max)", spread, maxSpr);
         return false;
        }
      return true;
     }
  };

class CAdxTrendGate : public CEntryGate
  {
public:
   CAdxTrendGate() : CEntryGate("stage2_risk_gates.adx", true, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(ctx.risk != NULL && !ctx.risk.TrendOK())
        {
         why = StringFormat("ADX below threshold (%.1f < %.1f)",
                            ctx.risk.GetCurrentAdx(), ctx.risk.AdxThreshold());
         return false;
        }
      return true;
     }
  };

class CStage2RiskGates : public CEntryGateGroup
  {
public:
   CKillSwitchGate     m_killSwitch;
   CWeekendGate        m_weekend;
   CTradingWindowGate  m_tradingWindow;
   CExposureBudgetGate m_exposureBudget;
   CDailyLossBrakeGate m_dailyLossBrake;
   CNewsBlackoutGate   m_newsBlackout;
   CSpreadGate         m_spread;
   CAdxTrendGate       m_adx;

   CStage2RiskGates() : CEntryGateGroup("stage2_risk_gates", true, false) {}

   void Init()
     {
      ClearChildren();
      AddGate(GetPointer(m_killSwitch));
      AddGate(GetPointer(m_weekend));
      AddGate(GetPointer(m_tradingWindow));
      AddGate(GetPointer(m_exposureBudget));
      AddGate(GetPointer(m_dailyLossBrake));
      AddGate(GetPointer(m_newsBlackout));
      AddGate(GetPointer(m_spread));
      AddGate(GetPointer(m_adx));
     }
  };

#endif
