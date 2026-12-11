// Stage3PrimaryFlip.mqh — Stage 3 of 5: Primary HalfTrend Flip Entry.
//   stage3_primary_flip
//     ├── stage3_primary_flip.flip_detector
//     ├── stage3_primary_flip.confluence (AND Group)
//     │     ├── stage3_primary_flip.confluence.htf_ema
//     │     ├── stage3_primary_flip.confluence.ema200
//     │     ├── stage3_primary_flip.confluence.rsi
//     │     └── stage3_primary_flip.confluence.sr_wall
//     ├── stage3_primary_flip.stretch_defer
//     └── stage3_primary_flip.order_builder
#ifndef XAU_STAGE3_PRIMARY_FLIP_MQH
#define XAU_STAGE3_PRIMARY_FLIP_MQH

#include <iziWave/EntryPipeline/EntryNode.mqh>

class CHalfTrendFlipDetector : public CEntryNode
  {
public:
   CHalfTrendFlipDetector() : CEntryNode("stage3_primary_flip.flip_detector", true, false) {}

   // Evaluates the active strategy's bar-close flip output when enabled.
   ENUM_SIGNAL Detect(ENUM_SIGNAL rawStrategySig)
     {
      if(!m_enabled) return SIGNAL_NONE;
      return rawStrategySig;
     }
  };

class CHtfEmaConfluenceGate : public CEntryGate
  {
public:
   CHtfEmaConfluenceGate() : CEntryGate("stage3_primary_flip.confluence.htf_ema", false, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(ctx.strategy == NULL) return true;
      if(ctx.strategy.LastHtfAgree() == 0)
        { why = "HTF EMA counter-trend"; return false; }
      return true;
     }
  };

class CEma200ConfluenceGate : public CEntryGate
  {
public:
   CEma200ConfluenceGate() : CEntryGate("stage3_primary_flip.confluence.ema200", false, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(ctx.strategy == NULL) return true;
      if(ctx.strategy.LastEma200Agree() == 0)
        { why = "EMA200 counter-trend"; return false; }
      return true;
     }
  };

class CRsiConfluenceGate : public CEntryGate
  {
public:
   CRsiConfluenceGate() : CEntryGate("stage3_primary_flip.confluence.rsi", false, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      if(ctx.strategy == NULL) return true;
      if(ctx.strategy.LastRsiAgree() == 0)
        { why = "RSI 70/30 extreme"; return false; }
      return true;
     }
  };

class CSrWallConfluenceGate : public CEntryGate
  {
public:
   CSrWallConfluenceGate() : CEntryGate("stage3_primary_flip.confluence.sr_wall", true, false) {}
protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      // Soft S/R Modulator (Option B): when enabled and an opposing H4/H1 wall is within
      // 0.30 ATR, XauAssistant scales base size to a 0.65x probe (0.02) instead of
      // hard-blocking the HalfTrend flip. Keep node ID intact for pipeline toggle control.
      return true;
     }
  };

class CConfluenceGateGroup : public CEntryGateGroup
  {
public:
   CHtfEmaConfluenceGate m_htfEma;
   CEma200ConfluenceGate m_ema200;
   CRsiConfluenceGate    m_rsi;
   CSrWallConfluenceGate m_srWall;

   CConfluenceGateGroup() : CEntryGateGroup("stage3_primary_flip.confluence", true, false) {}

   void Init()
     {
      ClearChildren();
      AddGate(GetPointer(m_htfEma));
      AddGate(GetPointer(m_ema200));
      AddGate(GetPointer(m_rsi));
      AddGate(GetPointer(m_srWall));
     }
  };

class CStretchDeferNode : public CEntryNode
  {
public:
   CStretchDeferNode() : CEntryNode("stage3_primary_flip.stretch_defer", true, false) {}
  };

class CFlipOrderBuilder : public CEntryNode
  {
public:
   CFlipOrderBuilder() : CEntryNode("stage3_primary_flip.order_builder", true, false) {}

   bool Build(SEntryContext &ctx, ENUM_SIGNAL sig)
     {
      if(!m_enabled || ctx.strategy == NULL) return false;
      ctx.signal       = sig;
      ctx.stopPrice    = ctx.strategy.StopPrice(sig);
      ctx.lotsOverride = ctx.strategy.ProbationLotSize();
      ctx.useFixedLots = (ctx.entryMode == 1);
      ctx.entryReason  = "signal " + SignalToString(sig);
      return true;
     }
  };

class CStage3PrimaryFlip : public CEntryPath
  {
public:
   CHalfTrendFlipDetector m_flipDetector;
   CConfluenceGateGroup   m_confluence;
   CStretchDeferNode      m_stretchDefer;
   CFlipOrderBuilder      m_orderBuilder;

   CStage3PrimaryFlip() : CEntryPath("stage3_primary_flip", true) {}

   void Init()
     {
      m_confluence.Init();
     }

   // Sync strategy-level override hooks with the pipeline's Stage 3 confluence nodes
   void SyncStrategyOverrides(CStrategy *st)
     {
      if(st == NULL) return;
      bool grp = m_enabled && m_confluence.IsEnabled();
      st.SetEma200Override((grp && m_confluence.m_ema200.IsEnabled()) ? "on" : "off");
      st.SetRsiOverride((grp && m_confluence.m_rsi.IsEnabled()) ? "on" : "off");
      st.SetSrOverride((grp && m_confluence.m_srWall.IsEnabled()) ? "on" : "off");
     }

   ENUM_SIGNAL EvaluateFlip(SEntryContext &ctx, ENUM_SIGNAL rawStrategySig)
     {
      if(!m_enabled) return SIGNAL_NONE;
      ENUM_SIGNAL sig = m_flipDetector.Detect(rawStrategySig);
      if(sig != SIGNAL_BUY && sig != SIGNAL_SELL) return SIGNAL_NONE;

      string why = "";
      if(!m_confluence.Check(ctx, why))
        {
         if(ctx.strategy != NULL) ctx.strategy.OnEntryRejected(sig);
         return SIGNAL_NONE;
        }
      if(!m_orderBuilder.Build(ctx, sig)) return SIGNAL_NONE;
      return sig;
     }
  };

#endif
