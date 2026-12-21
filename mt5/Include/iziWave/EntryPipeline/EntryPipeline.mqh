// EntryPipeline.mqh — Master Plug-and-Play 6-Stage Entry & Exit Pipeline Orchestrator.
//
// Owns Stages 1-6 and registers every Stage, Path, Gate, Trigger, and Sub-Item
// under a flat lookup table keyed by its canonical dotted ID matching
// config/entry_pipeline.json.
//
// Runtime hot-toggling:
//   ApplyOverridesCsv("stage2_risk_gates.adx=0,stage6_exit_ride.trend_trail.wide_1_5_atr=1")
//   is idempotent and logs only when a node actually transitions ON <-> OFF.
#ifndef XAU_ENTRY_PIPELINE_MQH
#define XAU_ENTRY_PIPELINE_MQH

#include <iziWave/EntryPipeline/EntryNode.mqh>
#include <iziWave/EntryPipeline/Stage1PreFlight.mqh>
#include <iziWave/EntryPipeline/Stage2RiskGates.mqh>
#include <iziWave/EntryPipeline/Stage3PrimaryFlip.mqh>
#include <iziWave/EntryPipeline/Stage4SecondaryReentry.mqh>
#include <iziWave/EntryPipeline/Stage5PyramidAdds.mqh>
#include <iziWave/EntryPipeline/Stage6ExitRide.mqh>
#include <iziWave/EntryPipeline/Stage7VolumeProfile.mqh>
#include <iziWave/EntryPipeline/Stage8Fibonacci.mqh>

class CEntryPipeline
  {
private:
   CEntryNode *m_nodes[128];
   int         m_nodeCount;
   string      m_lastCsv;

   void Register(CEntryNode *node)
     {
      if(node == NULL || m_nodeCount >= 128) return;
      m_nodes[m_nodeCount++] = node;
     }

public:
   CStage1PreFlight        m_stage1;
   CStage2RiskGates        m_stage2;
   CStage3PrimaryFlip      m_stage3;
   CStage4SecondaryReentry m_stage4;
   CStage5PyramidAdds      m_stage5;
   CStage6ExitRide         m_stage6;
   CStage7VolumeProfile    m_stage7;
   CStage8Fibonacci        m_stage8;

   CEntryPipeline() : m_nodeCount(0), m_lastCsv("")
     {
      for(int i = 0; i < 128; i++) m_nodes[i] = NULL;
     }

   void Init()
     {
      m_nodeCount = 0;
      m_lastCsv   = "";
      m_stage1.Init();
      m_stage2.Init();
      m_stage3.Init();
      m_stage4.Init();
      m_stage7.Init();
      m_stage8.Init();

      // Stage 1
      Register(GetPointer(m_stage1));
      Register(GetPointer(m_stage1.m_tradingChart));
      Register(GetPointer(m_stage1.m_execMode));
      Register(GetPointer(m_stage1.m_governor));
      Register(GetPointer(m_stage1.m_allowLiveTrading));

      // Stage 2
      Register(GetPointer(m_stage2));
      Register(GetPointer(m_stage2.m_killSwitch));
      Register(GetPointer(m_stage2.m_weekend));
      Register(GetPointer(m_stage2.m_tradingWindow));
      Register(GetPointer(m_stage2.m_exposureBudget));
      Register(GetPointer(m_stage2.m_dailyLossBrake));
      Register(GetPointer(m_stage2.m_newsBlackout));
      Register(GetPointer(m_stage2.m_spread));
      Register(GetPointer(m_stage2.m_adx));

      // Stage 3
      Register(GetPointer(m_stage3));
      Register(GetPointer(m_stage3.m_flipDetector));
      Register(GetPointer(m_stage3.m_confluence));
      Register(GetPointer(m_stage3.m_confluence.m_htfEma));
      Register(GetPointer(m_stage3.m_confluence.m_ema200));
      Register(GetPointer(m_stage3.m_confluence.m_rsi));
      Register(GetPointer(m_stage3.m_confluence.m_srWall));
      Register(GetPointer(m_stage3.m_stretchDefer));
      Register(GetPointer(m_stage3.m_orderBuilder));

      // Stage 4
      Register(GetPointer(m_stage4));
      Register(GetPointer(m_stage4.m_srClearance));
      Register(GetPointer(m_stage4.m_srClearance.m_waveGuard));
      Register(GetPointer(m_stage4.m_srClearance.m_stopIntact));
      Register(GetPointer(m_stage4.m_srClearance.m_srClear));

      Register(GetPointer(m_stage4.m_sameWave));
      Register(GetPointer(m_stage4.m_sameWave.m_capLimit));
      Register(GetPointer(m_stage4.m_sameWave.m_cooldown));
      Register(GetPointer(m_stage4.m_sameWave.m_ema55Hold));
      Register(GetPointer(m_stage4.m_sameWave.m_dirEma21));
      Register(GetPointer(m_stage4.m_sameWave.m_triggers));
      Register(GetPointer(m_stage4.m_sameWave.m_triggers.m_ema21Pullback));
      Register(GetPointer(m_stage4.m_sameWave.m_triggers.m_srBounce));
      Register(GetPointer(m_stage4.m_sameWave.m_h4Wall));

      Register(GetPointer(m_stage4.m_srBreakout));
      Register(GetPointer(m_stage4.m_srBreakout.m_armed));
      Register(GetPointer(m_stage4.m_srBreakout.m_conditionValid));
      Register(GetPointer(m_stage4.m_srBreakout.m_priceBreak));

      Register(GetPointer(m_stage4.m_catchup));
      Register(GetPointer(m_stage4.m_catchup.m_notStopped));
      Register(GetPointer(m_stage4.m_catchup.m_maxAge));
      Register(GetPointer(m_stage4.m_catchup.m_stopIntact));

      // Stage 5
      Register(GetPointer(m_stage5));
      Register(GetPointer(m_stage5.m_ema55Gate));
      Register(GetPointer(m_stage5.m_srPyramidGuard));
      Register(GetPointer(m_stage5.m_add1));
      Register(GetPointer(m_stage5.m_add2));
      Register(GetPointer(m_stage5.m_internalSlLadder));

      // Stage 6
      Register(GetPointer(m_stage6));
      Register(GetPointer(m_stage6.m_srWallWatcher));
      Register(GetPointer(m_stage6.m_srWallWatcher.m_addsOnly));
      Register(GetPointer(m_stage6.m_srWallWatcher.m_h4Only));
      Register(GetPointer(m_stage6.m_srWallWatcher.m_m15Extended));
      Register(GetPointer(m_stage6.m_bankerHarvest));
      Register(GetPointer(m_stage6.m_halfAtrBreakeven));
      Register(GetPointer(m_stage6.m_trendTrail));
      Register(GetPointer(m_stage6.m_trendTrail.m_barCloseOnly));
      Register(GetPointer(m_stage6.m_trendTrail.m_wide15Atr));
      Register(GetPointer(m_stage6.m_waveRetracement));
      Register(GetPointer(m_stage6.m_waveRetracement.m_ema21Reversal));
      Register(GetPointer(m_stage6.m_waveRetracement.m_atrReversalCap));
      Register(GetPointer(m_stage6.m_htFlipExit));

      // Stage 7: Volume Profile Filter Module
      Register(GetPointer(m_stage7));
      Register(GetPointer(m_stage7.m_outsideVa));
      Register(GetPointer(m_stage7.m_skipHvn));
      Register(GetPointer(m_stage7.m_noPocAdds));
      Register(GetPointer(m_stage7.m_applyToReentries));
      Register(GetPointer(m_stage7.m_drawChart));

      // Stage 8: Fibonacci Filter & Fib Trade Module (hot-toggleable independently via /pipeline)
      Register(GetPointer(m_stage8));
      Register(GetPointer(m_stage8.m_shadowLog));
      Register(GetPointer(m_stage8.m_pullbackGoldenZone));
      Register(GetPointer(m_stage8.m_srConfluence));
      Register(GetPointer(m_stage8.m_extExit161));
      Register(GetPointer(m_stage8.m_pyramidExtGuard));
      Register(GetPointer(m_stage8.m_flipRetraceSizing));
      Register(GetPointer(m_stage8.m_drawChart));
      Register(GetPointer(m_stage8.m_fibTrade));
      Register(GetPointer(m_stage8.m_fibSl));
      Register(GetPointer(m_stage8.m_fibPyramids));
      Register(GetPointer(m_stage8.m_fibTp));
     }

   CEntryNode *FindNode(string id)
     {
      for(int i = 0; i < m_nodeCount; i++)
         if(m_nodes[i] != NULL && m_nodes[i].Id() == id)
            return m_nodes[i];
      return NULL;
     }

   bool SetNodeEnabled(string id, bool on)
     {
      CEntryNode *node = FindNode(id);
      if(node == NULL) return false;
      bool prev = node.IsEnabled();
      if(!node.SetEnabled(on))
        {
         PrintFormat("EntryPipeline: [%s] is SAFETY-LOCKED (refused stop)", id);
         return false;
        }
      if(prev != node.IsEnabled())
         PrintFormat("EntryPipeline: [%s] -> %s", id, (on ? "STARTED" : "STOPPED"));
      return true;
     }

   // Parses server-side flattened CSV: "id1=1,id2=0,..."
   // Idempotent: returns false if CSV is unchanged from previous heartbeat.
   bool ApplyOverridesCsv(string csv)
     {
      if(csv == "" || csv == m_lastCsv) return false;
      m_lastCsv = csv;
      ApplyTransientOverridesCsv(csv);
      return true;
     }

   // Applies a CSV of node overrides WITHOUT changing m_lastCsv (used by
   // CRegimeManager when overlaying Stage 5/6 auto-regime profiles).
   void ApplyTransientOverridesCsv(string csv)
     {
      if(csv == "") return;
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
         bool on = (v == "1" || v == "true" || v == "on");
         SetNodeEnabled(k, on);
        }
     }

   // Re-applies the last server entry_pipeline.json CSV (used when toggling
   // Auto-Regime OFF so manual JSON flags restore immediately).
   void ForceReapplyLastCsv()
     {
      if(m_lastCsv != "")
         ApplyTransientOverridesCsv(m_lastCsv);
     }

   // Stage 1 + Stage 2 gate pass (shared by bar-close and intra-bar entry paths)
   bool CheckPreEntryGates(SEntryContext &ctx, string &why)
     {
      if(!m_stage1.Check(ctx, why)) return false;
      if(!m_stage2.Check(ctx, why)) return false;
      return true;
     }
  };

#endif
