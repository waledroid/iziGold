// Stage1PreFlight.mqh — Stage 1 of 5: Pre-Flight & Chart Guards.
//   stage1_preflight
//     ├── stage1_preflight.trading_chart       (safety-locked)
//     ├── stage1_preflight.exec_mode
//     ├── stage1_preflight.governor
//     └── stage1_preflight.allow_live_trading  (safety-locked)
#ifndef XAU_STAGE1_PREFLIGHT_MQH
#define XAU_STAGE1_PREFLIGHT_MQH

#include <XauAssistant/EntryPipeline/EntryNode.mqh>

class CChartLockGate : public CEntryGate
  {
public:
   CChartLockGate() : CEntryGate("stage1_preflight.trading_chart", true, true) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(!ctx.isTradingChart) { why = "monitor-only chart"; return false; }
      return true;
     }
  };

class CExecModeGate : public CEntryGate
  {
public:
   CExecModeGate() : CEntryGate("stage1_preflight.exec_mode", true, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(!ctx.isAutoMode) { why = "execution mode is MANUAL"; return false; }
      return true;
     }
  };

class CGovernorPauseGate : public CEntryGate
  {
public:
   CGovernorPauseGate() : CEntryGate("stage1_preflight.governor", true, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(ctx.agentPaused) { why = "auto-entries PAUSED by governor"; return false; }
      return true;
     }
  };

class CLiveAccountGate : public CEntryGate
  {
public:
   CLiveAccountGate() : CEntryGate("stage1_preflight.allow_live_trading", true, true) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(!ctx.allowLiveTrading && AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL)
        {
         why = "live trading disabled (AllowLiveTrading=false)";
         return false;
        }
      return true;
     }
  };

class CStage1PreFlight : public CEntryGateGroup
  {
public:
   CChartLockGate     m_tradingChart;
   CExecModeGate      m_execMode;
   CGovernorPauseGate m_governor;
   CLiveAccountGate   m_allowLiveTrading;

   CStage1PreFlight() : CEntryGateGroup("stage1_preflight", true, false) {}

   void Init()
     {
      ClearChildren();
      AddGate(GetPointer(m_tradingChart));
      AddGate(GetPointer(m_execMode));
      AddGate(GetPointer(m_governor));
      AddGate(GetPointer(m_allowLiveTrading));
     }
  };

#endif
