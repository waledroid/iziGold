// Stage6ExitRide.mqh — Stage 6 of 6: Exit & Wave-Ride Controls.
//   stage6_exit_ride
//     ├── stage6_exit_ride.sr_wall_watcher
//     │     ├── stage6_exit_ride.sr_wall_watcher.adds_only       (close only 0.05 adds, spare 0.03 runner)
//     │     ├── stage6_exit_ride.sr_wall_watcher.h4_only         (react only to major H4 walls on standard watcher)
//     │     └── stage6_exit_ride.sr_wall_watcher.m15_extended    (full-basket M15 wall retrace exit when trade >= 1.50 ATR before wall)
//     ├── stage6_exit_ride.banker_harvest                        (+1.75/+1.50 ATR Wide Banker adds TP harvest)
//     ├── stage6_exit_ride.half_atr_breakeven                    (+0.50 ATR lock base 0.03 leg to breakeven)
//     ├── stage6_exit_ride.trend_trail
//     │     ├── stage6_exit_ride.trend_trail.bar_close_only      (ratchet on closed bar[1], ignore wicks)
//     │     └── stage6_exit_ride.trend_trail.wide_1_5_atr        (1.5 ATR wide trail vs 1.0 ATR tight trail)
//     ├── stage6_exit_ride.wave_retracement
//     │     ├── stage6_exit_ride.wave_retracement.ema21_reversal (bar[1] EMA21 break >= 3.0 ATR peak & >= 1.0 retrace)
//     │     └── stage6_exit_ride.wave_retracement.atr_reversal_cap (bar[1] cap >= 5.0 ATR peak & >= 2.5 retrace)
//     └── stage6_exit_ride.ht_flip_exit                          (close opposing basket on HalfTrend flip)
//
// Note: Hard broker Stop Loss (1.75 ATR Gold / 2.00 ATR BTC) and account kill switch
// always remain active regardless of Stage 6 toggles.
#ifndef XAU_STAGE6_EXIT_RIDE_MQH
#define XAU_STAGE6_EXIT_RIDE_MQH

#include <XauAssistant/EntryPipeline/EntryNode.mqh>

class CSrWallAddsOnlyNode : public CEntryNode { public: CSrWallAddsOnlyNode() : CEntryNode("stage6_exit_ride.sr_wall_watcher.adds_only",    true) {} };
class CSrWallH4OnlyNode   : public CEntryNode { public: CSrWallH4OnlyNode()   : CEntryNode("stage6_exit_ride.sr_wall_watcher.h4_only",      true) {} };
class CSrWallM15ExtNode   : public CEntryNode { public: CSrWallM15ExtNode()   : CEntryNode("stage6_exit_ride.sr_wall_watcher.m15_extended", true) {} };

class CSrWallWatcherGroup : public CEntryNode
  {
public:
   CSrWallAddsOnlyNode m_addsOnly;
   CSrWallH4OnlyNode   m_h4Only;
   CSrWallM15ExtNode   m_m15Extended;

   CSrWallWatcherGroup() : CEntryNode("stage6_exit_ride.sr_wall_watcher", true) {}
  };

class CTrailBarCloseNode : public CEntryNode { public: CTrailBarCloseNode() : CEntryNode("stage6_exit_ride.trend_trail.bar_close_only", true) {} };
class CTrailWide15Node   : public CEntryNode { public: CTrailWide15Node()   : CEntryNode("stage6_exit_ride.trend_trail.wide_1_5_atr",   true) {} };

class CTrendTrailGroup : public CEntryNode
  {
public:
   CTrailBarCloseNode m_barCloseOnly;
   CTrailWide15Node   m_wide15Atr;

   CTrendTrailGroup() : CEntryNode("stage6_exit_ride.trend_trail", false) {}
  };

class CWaveEma21RevNode : public CEntryNode { public: CWaveEma21RevNode() : CEntryNode("stage6_exit_ride.wave_retracement.ema21_reversal",   true) {} };
class CWaveAtrCapNode   : public CEntryNode { public: CWaveAtrCapNode()   : CEntryNode("stage6_exit_ride.wave_retracement.atr_reversal_cap", true) {} };

class CWaveRetracementGroup : public CEntryNode
  {
public:
   CWaveEma21RevNode m_ema21Reversal;
   CWaveAtrCapNode   m_atrReversalCap;

   CWaveRetracementGroup() : CEntryNode("stage6_exit_ride.wave_retracement", true) {}
  };

class CBankerHarvestNode    : public CEntryNode { public: CBankerHarvestNode()    : CEntryNode("stage6_exit_ride.banker_harvest",     true) {} };
class CHalfAtrBreakevenNode : public CEntryNode { public: CHalfAtrBreakevenNode() : CEntryNode("stage6_exit_ride.half_atr_breakeven", false) {} };
class CHtFlipExitNode       : public CEntryNode { public: CHtFlipExitNode()       : CEntryNode("stage6_exit_ride.ht_flip_exit",       true) {} };

class CStage6ExitRide : public CEntryNode
  {
public:
   CSrWallWatcherGroup   m_srWallWatcher;
   CBankerHarvestNode    m_bankerHarvest;
   CHalfAtrBreakevenNode m_halfAtrBreakeven;
   CTrendTrailGroup      m_trendTrail;
   CWaveRetracementGroup m_waveRetracement;
   CHtFlipExitNode       m_htFlipExit;

   CStage6ExitRide() : CEntryNode("stage6_exit_ride", true, false) {}

   bool UseSrWallWatcher() const       { return m_enabled && m_srWallWatcher.IsEnabled(); }
   bool SrWallAddsOnly() const         { return m_srWallWatcher.m_addsOnly.IsEnabled(); }
   bool SrWallH4Only() const           { return m_srWallWatcher.m_h4Only.IsEnabled(); }
   bool SrWallM15Extended() const      { return m_srWallWatcher.m_m15Extended.IsEnabled(); }
   bool UseBankerHarvest() const       { return m_enabled && m_bankerHarvest.IsEnabled(); }
   bool UseHalfAtrBreakeven() const    { return m_enabled && m_halfAtrBreakeven.IsEnabled(); }
   bool UseTrendTrail() const          { return m_enabled && m_trendTrail.IsEnabled(); }
   bool TrendTrailBarCloseOnly() const { return m_trendTrail.m_barCloseOnly.IsEnabled(); }
   bool TrendTrailWide15Atr() const    { return m_trendTrail.m_wide15Atr.IsEnabled(); }
   bool UseWaveEma21Reversal() const   { return m_enabled && m_waveRetracement.IsEnabled() && m_waveRetracement.m_ema21Reversal.IsEnabled(); }
   bool UseWaveAtrCap() const          { return m_enabled && m_waveRetracement.IsEnabled() && m_waveRetracement.m_atrReversalCap.IsEnabled(); }
   bool UseHtFlipExit() const          { return m_enabled && m_htFlipExit.IsEnabled(); }
  };

#endif
