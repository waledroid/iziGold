// RegimeManager.mqh — Plug-and-Play Modular Trade Regime Subscriber Module.
// Subscribes to CWaveInfoModule (Central Wave Info) & CModuleBus:
//   - Receives live editable regime profiles & auto-switch rules from
//     config/regimes.json via /heartbeat (zero hardcoded preset lock-in)
//   - Manual mode (auto_regime=false): tracks active preset from entry_pipeline.json
//     and emits EVT_REGIME_CHANGED onto CModuleBus on preset transitions
//   - Auto mode (auto_regime=true): automatically switches Stage 5/6 regime flags
//     based on Wave Info (CHOP / IMPULSE / TREND / EXHAUSTED / priorChopProbe),
//     respecting switch_only_when_flat so open baskets finish cleanly
#ifndef IZIWAVE_MODULE_REGIME_MANAGER_MQH
#define IZIWAVE_MODULE_REGIME_MANAGER_MQH

#include <iziWave/Core/WaveInfoModule.mqh>
#include <iziWave/Modules/FibEngineModule.mqh>
#include <iziWave/TradeManager.mqh>
#include <iziWave/EntryPipeline/EntryPipeline.mqh>

#define IZI_MAX_REGIMES 16

struct SRegimeProfile
  {
   string name;
   string overridesCsv;

   void Reset()
     {
      name         = "";
      overridesCsv = "";
     }
  };

class CRegimeManager : public IIziModule
  {
private:
   CTradeManager    *m_trades;
   CEntryPipeline   *m_pipeline;
   CFibEngineModule *m_fibEngine;

   SRegimeProfile  m_profiles[IZI_MAX_REGIMES];
   int             m_profileCount;

   bool            m_autoRegime;
   bool            m_switchOnlyWhenFlat;
   string          m_activeRegime;
   string          m_manualRegime;
   string          m_deferredRegime;
   bool            m_pipelineDirty;
   bool            m_pendingAutoEval;

   // Dynamic auto_rules (Wave Info -> regime id)
   string          m_ruleChop;
   string          m_ruleImpulse;
   string          m_ruleTrend;
   string          m_ruleExhausted;
   string          m_ruleUnknown;
   string          m_rulePriorChopProbe;

   string          m_lastRulesCsv;
   string          m_lastProfilesCsv;

   void SeedDefaultProfiles()
     {
      m_profileCount = 0;
      AddOrUpdateProfile(
         "wave_rider",
         "stage5_pyramid_adds=0,stage6_exit_ride=1,"
         "stage6_exit_ride.sr_wall_watcher=1,stage6_exit_ride.sr_wall_watcher.adds_only=0,"
         "stage6_exit_ride.sr_wall_watcher.h4_only=0,stage6_exit_ride.sr_wall_watcher.m15_extended=1,"
         "stage6_exit_ride.banker_harvest=0,stage6_exit_ride.half_atr_breakeven=0,"
         "stage6_exit_ride.trend_trail=0,stage6_exit_ride.trend_trail.bar_close_only=1,"
         "stage6_exit_ride.trend_trail.wide_1_5_atr=1,stage6_exit_ride.wave_retracement=1,"
         "stage6_exit_ride.wave_retracement.ema21_reversal=1,"
         "stage6_exit_ride.wave_retracement.atr_reversal_cap=1,stage6_exit_ride.ht_flip_exit=1");
      AddOrUpdateProfile(
         "hybrid_runner",
         "stage5_pyramid_adds=1,stage5_pyramid_adds.ema55_gate=1,"
         "stage5_pyramid_adds.sr_pyramid_guard=1,stage5_pyramid_adds.add1=1,"
         "stage5_pyramid_adds.add2=1,stage5_pyramid_adds.internal_sl_ladder=1,"
         "stage6_exit_ride=1,stage6_exit_ride.sr_wall_watcher=1,"
         "stage6_exit_ride.sr_wall_watcher.adds_only=0,stage6_exit_ride.sr_wall_watcher.h4_only=0,"
         "stage6_exit_ride.sr_wall_watcher.m15_extended=1,stage6_exit_ride.banker_harvest=1,"
         "stage6_exit_ride.half_atr_breakeven=0,stage6_exit_ride.trend_trail=0,"
         "stage6_exit_ride.trend_trail.bar_close_only=1,stage6_exit_ride.trend_trail.wide_1_5_atr=1,"
         "stage6_exit_ride.wave_retracement=1,stage6_exit_ride.wave_retracement.ema21_reversal=1,"
         "stage6_exit_ride.wave_retracement.atr_reversal_cap=1,stage6_exit_ride.ht_flip_exit=1");
      AddOrUpdateProfile(
         "chop_defense",
         "stage5_pyramid_adds=0,stage6_exit_ride=1,"
         "stage6_exit_ride.sr_wall_watcher=1,stage6_exit_ride.sr_wall_watcher.adds_only=0,"
         "stage6_exit_ride.sr_wall_watcher.h4_only=0,stage6_exit_ride.sr_wall_watcher.m15_extended=1,"
         "stage6_exit_ride.banker_harvest=0,stage6_exit_ride.half_atr_breakeven=1,"
         "stage6_exit_ride.trend_trail=1,stage6_exit_ride.trend_trail.bar_close_only=1,"
         "stage6_exit_ride.trend_trail.wide_1_5_atr=0,stage6_exit_ride.wave_retracement=0,"
         "stage6_exit_ride.wave_retracement.ema21_reversal=1,"
         "stage6_exit_ride.wave_retracement.atr_reversal_cap=1,stage6_exit_ride.ht_flip_exit=1");
     }

   void AddOrUpdateProfile(string name, string overridesCsv)
     {
      StringTrimLeft(name);
      StringTrimRight(name);
      StringToLower(name);
      if(name == "" || overridesCsv == "") return;
      for(int i = 0; i < m_profileCount; i++)
        {
         if(m_profiles[i].name == name)
           {
            m_profiles[i].overridesCsv = overridesCsv;
            return;
           }
        }
      if(m_profileCount >= IZI_MAX_REGIMES) return;
      m_profiles[m_profileCount].name         = name;
      m_profiles[m_profileCount].overridesCsv = overridesCsv;
      m_profileCount++;
     }

   int FindProfileIndex(string name) const
     {
      string key = name;
      StringTrimLeft(key);
      StringTrimRight(key);
      StringToLower(key);
      for(int i = 0; i < m_profileCount; i++)
         if(m_profiles[i].name == key)
            return i;
      return -1;
     }

   void ParseAutoRulesCsv(string csv)
     {
      if(csv == "" || csv == m_lastRulesCsv) return;
      m_lastRulesCsv = csv;
      string parts[];
      int n = StringSplit(csv, ',', parts);
      for(int i = 0; i < n; i++)
        {
         string kv = parts[i];
         StringTrimLeft(kv);
         StringTrimRight(kv);
         int eq = StringFind(kv, "=");
         if(eq <= 0) continue;
         string k = StringSubstr(kv, 0, eq);
         string v = StringSubstr(kv, eq + 1);
         StringTrimLeft(k);  StringTrimRight(k);
         StringTrimLeft(v);  StringTrimRight(v);
         StringToLower(v);
         if(v == "") continue;
         if(k == "CHOP")                  m_ruleChop           = v;
         else if(k == "IMPULSE")          m_ruleImpulse        = v;
         else if(k == "TREND")            m_ruleTrend          = v;
         else if(k == "EXHAUSTED")        m_ruleExhausted      = v;
         else if(k == "UNKNOWN")          m_ruleUnknown        = v;
         else if(k == "prior_chop_probe") m_rulePriorChopProbe = v;
        }
     }

   void ParseProfilesCsv(string csv)
     {
      if(csv == "" || csv == m_lastProfilesCsv) return;
      m_lastProfilesCsv = csv;
      string blocks[];
      int n = StringSplit(csv, ';', blocks);
      int parsed = 0;
      for(int i = 0; i < n; i++)
        {
         string blk = blocks[i];
         StringTrimLeft(blk);
         StringTrimRight(blk);
         int col = StringFind(blk, ":");
         if(col <= 0) continue;
         string nm = StringSubstr(blk, 0, col);
         string ov = StringSubstr(blk, col + 1);
         if(nm != "" && ov != "")
           {
            if(parsed == 0) m_profileCount = 0; // replace cleanly with live server list
            AddOrUpdateProfile(nm, ov);
            parsed++;
           }
        }
      if(parsed == 0 && m_profileCount == 0)
         SeedDefaultProfiles();
     }

   void EmitRegimeChanged(string prevRegime, string newRegime, string reason)
     {
      if(m_bus == NULL) return;
      SModuleEvent evt;
      evt.Reset();
      evt.type     = EVT_REGIME_CHANGED;
      evt.sourceId = m_id;
      evt.dir      = (m_waveInfo != NULL) ? m_waveInfo.State().dir : SIGNAL_NONE;
      evt.waveId   = (m_waveInfo != NULL) ? m_waveInfo.State().waveId : 0;
      evt.tag      = newRegime;
      evt.reason   = prevRegime + " -> " + newRegime + " (" + reason + ")";
      m_bus.Emit(evt);
     }

   string ResolveTargetRegime(const SWaveState &wave, string &whyOut) const
     {
      // A confirmed outside-VA breakout with strong ADX and full EMA55+EMA200 alignment
      // breaks out of the prior 3-wave chop box and should not stay choked in chop_defense.
      bool strongBreakout = (wave.vpEnergy == VP_ENERGY_HIGH && wave.vpOutsideVa &&
                             wave.adxVal >= 25.0 && wave.ema55Aligned && wave.ema200Agree == 1);
      bool fibRegimeOn = (m_pipeline != NULL && m_fibEngine != NULL &&
                          m_pipeline.m_stage8.IsEnabled() && m_fibEngine.State().valid &&
                          m_fibEngine.State().curExtPct >= 0.0);
      double fibExt = fibRegimeOn ? m_fibEngine.State().curExtPct : -1.0;
      bool fibBreakout = (fibRegimeOn && fibExt >= 1.00 && wave.ema55Aligned && wave.adxVal >= 22.0);
      if(wave.priorChopProbe && !strongBreakout && !fibBreakout && m_rulePriorChopProbe != "")
        {
         whyOut = "prior-3-wave chop probe";
         return m_rulePriorChopProbe;
        }
      // Upgrade #1: Fib-driven auto-regime when Stage 8 Fib Filter is ON (with anti-flap hysteresis):
      //   Promote UP:   >= 78.6% -> hybrid_runner, >= 161.8% -> wave_rider
      //   Demote DOWN:  < 145% drops wave_rider -> hybrid_runner; < 65% drops hybrid_runner -> chop_defense
      if(fibRegimeOn)
        {
         if(fibExt >= 1.618)
           {
            whyOut = StringFormat("Fib %.0f%% >= 161.8%% extension", fibExt * 100.0);
            return m_ruleExhausted;
           }
         if(m_activeRegime == m_ruleExhausted && fibExt >= 1.45)
           {
            whyOut = StringFormat("Fib %.0f%% hold wave_rider (>=145%% hysteresis)", fibExt * 100.0);
            return m_ruleExhausted;
           }
         if(fibExt >= 0.786)
           {
            whyOut = StringFormat("Fib %.0f%% active breakout", fibExt * 100.0);
            return (wave.barsAlive <= 5) ? m_ruleImpulse : m_ruleTrend;
           }
         if((m_activeRegime == m_ruleTrend || m_activeRegime == m_ruleImpulse) && fibExt >= 0.65)
           {
            whyOut = StringFormat("Fib %.0f%% hold hybrid_runner (>=65%% hysteresis)", fibExt * 100.0);
            return m_activeRegime;
           }
         whyOut = StringFormat("Fib %.0f%% < 78.6%% range", fibExt * 100.0);
         return m_ruleChop;
        }
      switch(wave.category)
        {
         case WAVE_CAT_CHOP:
            whyOut = "wave=CHOP";
            return m_ruleChop;
         case WAVE_CAT_IMPULSE:
            whyOut = "wave=IMPULSE";
            return m_ruleImpulse;
         case WAVE_CAT_TREND:
            whyOut = "wave=TREND";
            return m_ruleTrend;
         case WAVE_CAT_EXHAUSTED:
            whyOut = "wave=EXHAUSTED";
            return m_ruleExhausted;
         default:
            whyOut = "wave=UNKNOWN";
            return m_ruleUnknown;
        }
     }

   bool ApplyAutoRegime(string targetName, string reason)
     {
      int idx = FindProfileIndex(targetName);
      if(idx < 0 || m_pipeline == NULL) return false;

      string prev = m_activeRegime;
      m_pipeline.ApplyTransientOverridesCsv(m_profiles[idx].overridesCsv);
      m_activeRegime   = m_profiles[idx].name;
      m_deferredRegime = "";
      m_pipelineDirty  = true;

      if(prev != m_activeRegime)
        {
         PrintFormat("RegimeManager: [AUTO] %s -> %s (%s)", prev, m_activeRegime, reason);
         EmitRegimeChanged(prev, m_activeRegime, "auto: " + reason);
        }
      return true;
     }

   void EvaluateAutoRegime(const SWaveState &wave, string triggerTag)
     {
      if(!m_enabled || !m_autoRegime) return;
      string why = "";
      string target = ResolveTargetRegime(wave, why);
      if(target == "" || FindProfileIndex(target) < 0) return;

      if(target == m_activeRegime)
        {
         m_deferredRegime = "";
         return;
        }

      if(m_switchOnlyWhenFlat && m_trades != NULL && m_trades.OpenCount() > 0)
        {
         if(m_deferredRegime != target)
           {
            m_deferredRegime = target;
            PrintFormat("RegimeManager: [AUTO] deferring %s -> %s (%s; %s) until basket is flat",
                        m_activeRegime, target, why, triggerTag);
           }
         return;
        }

      ApplyAutoRegime(target, why + "; " + triggerTag);
     }

public:
   CRegimeManager()
      : IIziModule("regime_manager", true),
        m_trades(NULL),
        m_pipeline(NULL),
        m_fibEngine(NULL),
        m_profileCount(0),
        m_autoRegime(false),
        m_switchOnlyWhenFlat(true),
        m_activeRegime("hybrid_runner"),
        m_manualRegime("hybrid_runner"),
        m_deferredRegime(""),
        m_pipelineDirty(false),
        m_pendingAutoEval(false),
        m_ruleChop("chop_defense"),
        m_ruleImpulse("hybrid_runner"),
        m_ruleTrend("hybrid_runner"),
        m_ruleExhausted("wave_rider"),
        m_ruleUnknown("hybrid_runner"),
        m_rulePriorChopProbe("chop_defense"),
        m_lastRulesCsv(""),
        m_lastProfilesCsv("")
     {
      for(int i = 0; i < IZI_MAX_REGIMES; i++) m_profiles[i].Reset();
     }

   void Configure(CTradeManager *trades, CEntryPipeline *pipeline, CFibEngineModule *fibEngine = NULL)
     {
      m_trades    = trades;
      m_pipeline  = pipeline;
      m_fibEngine = fibEngine;
      SeedDefaultProfiles();
     }

   string ActiveRegime() const   { return m_activeRegime; }
   bool   IsAutoRegime() const   { return m_autoRegime; }
   int    ProfileCount() const   { return m_profileCount; }
   string DeferredRegime() const { return m_deferredRegime; }

   bool ConsumePipelineDirty()
     {
      bool d = m_pipelineDirty;
      m_pipelineDirty = false;
      return d;
     }

   // Called on every heartbeat to sync editable config/regimes.json live.
   // Sets restoredManualOut=true when auto_regime flips ON -> OFF so the EA
   // immediately restores the base config/entry_pipeline.json flags.
   void SyncConfig(string manualRegime, bool autoRegime, bool switchOnlyWhenFlat,
                   string autoRulesCsv, string profilesCsv, bool &restoredManualOut)
     {
      restoredManualOut = false;
      bool prevAuto = m_autoRegime;
      string prevProfiles = m_lastProfilesCsv;
      string prevRules    = m_lastRulesCsv;

      ParseAutoRulesCsv(autoRulesCsv);
      ParseProfilesCsv(profilesCsv);

      m_switchOnlyWhenFlat = switchOnlyWhenFlat;
      if(manualRegime != "") m_manualRegime = manualRegime;

      if(autoRegime != prevAuto)
        {
         m_autoRegime = autoRegime;
         PrintFormat("RegimeManager: mode -> %s (profiles=%d, flatOnly=%s)",
                     (m_autoRegime ? "AUTO (Wave-Driven)" : "MANUAL"),
                     m_profileCount,
                     (m_switchOnlyWhenFlat ? "true" : "false"));
         if(!m_autoRegime)
           {
            string prev = m_activeRegime;
            m_deferredRegime = "";
            m_activeRegime   = (m_manualRegime != "") ? m_manualRegime : "hybrid_runner";
            restoredManualOut = true;
            if(prev != m_activeRegime)
               EmitRegimeChanged(prev, m_activeRegime, "manual restore");
            return;
           }
         // Switched MANUAL -> AUTO: evaluate immediately on live Wave Info
         m_pendingAutoEval = true;
         if(m_waveInfo != NULL)
            EvaluateAutoRegime(m_waveInfo.State(), "auto-enabled");
         return;
        }

      if(!m_autoRegime)
        {
         // Track manual preset changes from config/entry_pipeline.json
         if(m_manualRegime != "" && m_manualRegime != m_activeRegime)
           {
            string prev = m_activeRegime;
            m_activeRegime = m_manualRegime;
            PrintFormat("RegimeManager: [MANUAL] %s -> %s", prev, m_activeRegime);
            EmitRegimeChanged(prev, m_activeRegime, "manual preset");
           }
        }
      else
        {
         // Live hot-reload of regimes.json while in AUTO mode
         if(prevProfiles != m_lastProfilesCsv || prevRules != m_lastRulesCsv)
           {
            if(m_waveInfo != NULL)
               EvaluateAutoRegime(m_waveInfo.State(), "regimes.json hot-reload");
            ReapplyActiveProfileIfAuto();
           }
        }
     }

   // Ensures Stage 5/6 flags stay aligned with the active auto regime after
   // entry_pipeline.json Stage 1..4 / Stage 7 overrides are applied on heartbeat.
   void ReapplyActiveProfileIfAuto()
     {
      if(!m_enabled || !m_autoRegime || m_pipeline == NULL) return;
      int idx = FindProfileIndex(m_activeRegime);
      if(idx >= 0)
         m_pipeline.ApplyTransientOverridesCsv(m_profiles[idx].overridesCsv);
     }

   // Subscribed to Central Wave Info Hub
   virtual void OnWaveUpdate(const SWaveState &wave, bool isNewBar) override
     {
      if(!m_enabled || !m_autoRegime) return;
      if(isNewBar || m_pendingAutoEval)
        {
         m_pendingAutoEval = false;
         EvaluateAutoRegime(wave, isNewBar ? "new-bar" : "init");
        }
     }

   // Subscribed to sibling module events on CModuleBus
   virtual void OnEvent(const SModuleEvent &evt) override
     {
      if(!m_enabled || !m_autoRegime || m_waveInfo == NULL) return;
      if(evt.type == EVT_WAVE_BORN)
         EvaluateAutoRegime(m_waveInfo.State(), "wave-born");
      else if(evt.type == EVT_WAVE_CATEGORY_CHANGED)
         EvaluateAutoRegime(m_waveInfo.State(), "category-changed");
      else if(evt.type == EVT_FIB_ZONE_CHANGED || evt.type == EVT_FIB_EXT_REACHED)
         EvaluateAutoRegime(m_waveInfo.State(), "fib-zone-changed");
      else if(evt.type == EVT_TRADE_CLOSED)
         EvaluateAutoRegime(m_waveInfo.State(), "basket-closed");
     }
  };

#endif
