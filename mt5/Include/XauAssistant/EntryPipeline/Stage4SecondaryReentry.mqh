// Stage4SecondaryReentry.mqh — Stage 4 of 5: Secondary Re-Entry Paths (when flat mid-wave).
//   stage4_secondary_reentry
//     ├── stage4_secondary_reentry.sr_clearance
//     │     ├── wave_guard
//     │     ├── stop_intact
//     │     └── sr_clear
//     ├── stage4_secondary_reentry.same_wave
//     │     ├── cap_limit
//     │     ├── cooldown
//     │     ├── ema55_hold
//     │     ├── dir_ema21
//     │     ├── triggers (OR Group): ema21_pullback | sr_bounce
//     │     └── h4_wall
//     ├── stage4_secondary_reentry.sr_breakout
//     │     ├── armed
//     │     ├── condition_valid
//     │     └── price_break
//     └── stage4_secondary_reentry.catchup
//           ├── not_stopped
//           ├── max_age
//           └── stop_intact
#ifndef XAU_STAGE4_SECONDARY_REENTRY_MQH
#define XAU_STAGE4_SECONDARY_REENTRY_MQH

#include <XauAssistant/EntryPipeline/EntryNode.mqh>

// --- 4.1 S/R Block Clearance Sub-Module -----------------------------------
class CSrClearanceWaveGuard   : public CEntryNode { public: CSrClearanceWaveGuard()   : CEntryNode("stage4_secondary_reentry.sr_clearance.wave_guard",  true) {} };
class CSrClearanceStopIntact  : public CEntryNode { public: CSrClearanceStopIntact()  : CEntryNode("stage4_secondary_reentry.sr_clearance.stop_intact", true) {} };
class CSrClearanceSrClear     : public CEntryNode { public: CSrClearanceSrClear()     : CEntryNode("stage4_secondary_reentry.sr_clearance.sr_clear",    true) {} };

class CSrClearancePath : public CEntryPath
  {
public:
   CSrClearanceWaveGuard  m_waveGuard;
   CSrClearanceStopIntact m_stopIntact;
   CSrClearanceSrClear    m_srClear;

   CSrClearancePath() : CEntryPath("stage4_secondary_reentry.sr_clearance", true) {}

protected:
   virtual ENUM_SIGNAL EvaluatePath(SEntryContext &ctx) override
     {
      if(ctx.strategy == NULL || ctx.atrVal <= 0.0 || ctx.currentBid <= 0.0)
         return SIGNAL_NONE;
      double sl = 0.0;
      ENUM_SIGNAL sig = ctx.strategy.CheckBlockClearance(ctx.currentBid, ctx.atrVal, sl);
      if(sig == SIGNAL_BUY || sig == SIGNAL_SELL)
        {
         ctx.signal       = sig;
         ctx.stopPrice    = sl;
         ctx.useFixedLots = true;
         ctx.entryReason  = "S/R block clearance";
         return sig;
        }
      return SIGNAL_NONE;
     }
  };

// --- 4.2 Same-Wave Continuous Re-Entry Sub-Module -------------------------
class CSameWaveCapCheck       : public CEntryNode { public: CSameWaveCapCheck()       : CEntryNode("stage4_secondary_reentry.same_wave.cap_limit",  true) {} };
class CSameWaveCooldownCheck  : public CEntryNode { public: CSameWaveCooldownCheck()  : CEntryNode("stage4_secondary_reentry.same_wave.cooldown",   true) {} };
class CSameWaveEma55HoldCheck : public CEntryNode { public: CSameWaveEma55HoldCheck() : CEntryNode("stage4_secondary_reentry.same_wave.ema55_hold", true) {} };
class CSameWaveDirEma21Check  : public CEntryNode { public: CSameWaveDirEma21Check()  : CEntryNode("stage4_secondary_reentry.same_wave.dir_ema21",  true) {} };
class CSameWaveH4WallCheck    : public CEntryNode { public: CSameWaveH4WallCheck()    : CEntryNode("stage4_secondary_reentry.same_wave.h4_wall",    true) {} };

class CEma21PullbackTrigger : public CEntryTrigger
  {
public:
   CEma21PullbackTrigger() : CEntryTrigger("stage4_secondary_reentry.same_wave.triggers.ema21_pullback", true) {}
protected:
   virtual bool Test(SEntryContext &ctx, string &via) override
     {
      via = "EMA21 pullback";
      return true;
     }
  };

class CSrBounceTrigger : public CEntryTrigger
  {
public:
   CSrBounceTrigger() : CEntryTrigger("stage4_secondary_reentry.same_wave.triggers.sr_bounce", true) {}
protected:
   virtual bool Test(SEntryContext &ctx, string &via) override
     {
      via = "S/R bounce";
      return true;
     }
  };

class CSameWaveTriggersGroup : public CEntryTriggerGroup
  {
public:
   CEma21PullbackTrigger m_ema21Pullback;
   CSrBounceTrigger      m_srBounce;

   CSameWaveTriggersGroup() : CEntryTriggerGroup("stage4_secondary_reentry.same_wave.triggers", true) {}

   void Init()
     {
      ClearTriggers();
      AddTrigger(GetPointer(m_ema21Pullback));
      AddTrigger(GetPointer(m_srBounce));
     }
  };

class CSameWaveReentryPath : public CEntryPath
  {
public:
   CSameWaveCapCheck       m_capLimit;
   CSameWaveCooldownCheck  m_cooldown;
   CSameWaveEma55HoldCheck m_ema55Hold;
   CSameWaveDirEma21Check  m_dirEma21;
   CSameWaveTriggersGroup  m_triggers;
   CSameWaveH4WallCheck    m_h4Wall;

   CSameWaveReentryPath() : CEntryPath("stage4_secondary_reentry.same_wave", false) {}

   void Init()
     {
      m_triggers.Init();
     }

   ENUM_SIGNAL TrySameWave(SEntryContext &ctx, datetime lastExitTime)
     {
      if(!m_enabled || ctx.strategy == NULL) return SIGNAL_NONE;
      // OR-group safety: if triggers group or both child triggers are stopped, never fire blindly
      if(!m_triggers.IsEnabled() ||
         (!m_triggers.m_ema21Pullback.IsEnabled() && !m_triggers.m_srBounce.IsEnabled()))
         return SIGNAL_NONE;

      // Sync granular sub-flags into the active strategy before evaluation
      ctx.strategy.SetReentryFlags(
         m_capLimit.IsEnabled(),
         m_cooldown.IsEnabled(),
         m_ema55Hold.IsEnabled(),
         m_dirEma21.IsEnabled(),
         m_triggers.m_ema21Pullback.IsEnabled(),
         m_triggers.m_srBounce.IsEnabled(),
         m_h4Wall.IsEnabled());

      double sl = 0.0;
      ENUM_SIGNAL sig = ctx.strategy.CheckTrendContinuousReentry(lastExitTime, sl);
      if(sig == SIGNAL_BUY || sig == SIGNAL_SELL)
        {
         string waveTime  = TimeToString((datetime)ctx.strategy.WaveId(), TIME_MINUTES);
         ctx.signal       = sig;
         ctx.stopPrice    = sl;
         ctx.useFixedLots = (ctx.entryMode == 1);
         ctx.entryReason  = StringFormat("same %s wave of %s re-entry", SignalToString(sig), waveTime);
         return sig;
        }
      return SIGNAL_NONE;
     }
  };

// --- 4.3 S/R Breakout Re-Entry Sub-Module ---------------------------------
class CSrBreakoutArmedCheck     : public CEntryNode { public: CSrBreakoutArmedCheck()     : CEntryNode("stage4_secondary_reentry.sr_breakout.armed",           true) {} };
class CSrBreakoutConditionCheck : public CEntryNode { public: CSrBreakoutConditionCheck() : CEntryNode("stage4_secondary_reentry.sr_breakout.condition_valid", true) {} };
class CSrBreakoutPriceCheck     : public CEntryNode { public: CSrBreakoutPriceCheck()     : CEntryNode("stage4_secondary_reentry.sr_breakout.price_break",     true) {} };

class CSrBreakoutPath : public CEntryPath
  {
public:
   CSrBreakoutArmedCheck     m_armed;
   CSrBreakoutConditionCheck m_conditionValid;
   CSrBreakoutPriceCheck     m_priceBreak;

   CSrBreakoutPath() : CEntryPath("stage4_secondary_reentry.sr_breakout", true) {}

   bool EnabledForExecution() const
     {
      return m_enabled && m_armed.IsEnabled() && m_priceBreak.IsEnabled();
     }
  };

// --- 4.4 Downtime Catch-Up Sub-Module -------------------------------------
class CCatchupNotStoppedCheck : public CEntryNode { public: CCatchupNotStoppedCheck() : CEntryNode("stage4_secondary_reentry.catchup.not_stopped", true) {} };
class CCatchupMaxAgeCheck     : public CEntryNode { public: CCatchupMaxAgeCheck()     : CEntryNode("stage4_secondary_reentry.catchup.max_age",     true) {} };
class CCatchupStopIntactCheck : public CEntryNode { public: CCatchupStopIntactCheck() : CEntryNode("stage4_secondary_reentry.catchup.stop_intact", true) {} };

class CDowntimeCatchupPath : public CEntryPath
  {
public:
   CCatchupNotStoppedCheck m_notStopped;
   CCatchupMaxAgeCheck     m_maxAge;
   CCatchupStopIntactCheck m_stopIntact;

   CDowntimeCatchupPath() : CEntryPath("stage4_secondary_reentry.catchup", true) {}
  };

// --- Stage 4 Container ----------------------------------------------------
class CStage4SecondaryReentry : public CEntryNode
  {
public:
   CSrClearancePath     m_srClearance;
   CSameWaveReentryPath m_sameWave;
   CSrBreakoutPath      m_srBreakout;
   CDowntimeCatchupPath m_catchup;

   CStage4SecondaryReentry() : CEntryNode("stage4_secondary_reentry", true, false) {}

   void Init()
     {
      m_sameWave.Init();
     }
  };

#endif
