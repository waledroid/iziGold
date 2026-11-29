// Stage6ExitRide.mqh — Stage 6 of 6: Exit & Wave-Ride Controls.
//   stage6_exit_ride
//     ├── stage6_exit_ride.sr_wall_watcher     (0.30-0.35 ATR S/R wall quick-reversal exit)
//     ├── stage6_exit_ride.half_atr_harvest    (+0.50 ATR pyramid adds TP harvest)
//     ├── stage6_exit_ride.half_atr_breakeven  (+0.50 ATR lock base 0.03 leg to breakeven)
//     ├── stage6_exit_ride.one_atr_trail       (1.0 ATR tick-level trailing stop behind peak)
//     └── stage6_exit_ride.ht_flip_exit        (close opposing basket on HalfTrend flip)
//
// Note: Hard broker Stop Loss (1.75 ATR Gold / 2.00 ATR BTC) and account kill switch
// always remain active regardless of Stage 6 toggles.
#ifndef XAU_STAGE6_EXIT_RIDE_MQH
#define XAU_STAGE6_EXIT_RIDE_MQH

#include <XauAssistant/EntryPipeline/EntryNode.mqh>

class CSrWallWatcherExitNode : public CEntryNode { public: CSrWallWatcherExitNode() : CEntryNode("stage6_exit_ride.sr_wall_watcher",    true) {} };
class CHalfAtrHarvestNode    : public CEntryNode { public: CHalfAtrHarvestNode()    : CEntryNode("stage6_exit_ride.half_atr_harvest",   true) {} };
class CHalfAtrBreakevenNode  : public CEntryNode { public: CHalfAtrBreakevenNode()  : CEntryNode("stage6_exit_ride.half_atr_breakeven", true) {} };
class COneAtrTrailNode       : public CEntryNode { public: COneAtrTrailNode()       : CEntryNode("stage6_exit_ride.one_atr_trail",      true) {} };
class CHtFlipExitNode        : public CEntryNode { public: CHtFlipExitNode()        : CEntryNode("stage6_exit_ride.ht_flip_exit",       true) {} };

class CStage6ExitRide : public CEntryNode
  {
public:
   CSrWallWatcherExitNode m_srWallWatcher;
   CHalfAtrHarvestNode    m_halfAtrHarvest;
   CHalfAtrBreakevenNode  m_halfAtrBreakeven;
   COneAtrTrailNode       m_oneAtrTrail;
   CHtFlipExitNode        m_htFlipExit;

   CStage6ExitRide() : CEntryNode("stage6_exit_ride", true, false) {}

   bool UseSrWallWatcher() const   { return m_enabled && m_srWallWatcher.IsEnabled(); }
   bool UseHalfAtrHarvest() const  { return m_enabled && m_halfAtrHarvest.IsEnabled(); }
   bool UseHalfAtrBreakeven() const{ return m_enabled && m_halfAtrBreakeven.IsEnabled(); }
   bool UseOneAtrTrail() const     { return m_enabled && m_oneAtrTrail.IsEnabled(); }
   bool UseHtFlipExit() const      { return m_enabled && m_htFlipExit.IsEnabled(); }
  };

#endif
