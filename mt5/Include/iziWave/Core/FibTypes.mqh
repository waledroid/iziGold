// FibTypes.mqh — Data structures for CFibEngineModule (Real-Time Per-Wave Fibonacci Engine).
// Shared across MT5 modules (DecisionManager, ExitManager, PyramidManager, VisualsModule, UiSink)
// and serialized over /heartbeat so MT5, Webapp (:9000), and Telegram Mini-App (:9101)
// render the exact same live per-wave Fibonacci grid.
#ifndef IZIWAVE_CORE_FIB_TYPES_MQH
#define IZIWAVE_CORE_FIB_TYPES_MQH

#include <iziWave/Strategy.mqh>

enum ENUM_FIB_ZONE
  {
   FIB_ZONE_NONE     = 0,  // No active wave or insufficient range
   FIB_ZONE_IMPULSE  = 1,  // Expanding near peak (0% - 23.6% retrace)
   FIB_ZONE_SHALLOW  = 2,  // Shallow pullback (23.6% - 38.2%)
   FIB_ZONE_GOLDEN   = 3,  // Golden Pocket (38.2% - 61.8%) — high-conviction pullback zone
   FIB_ZONE_DEEP     = 4,  // Deep pullback (61.8% - 78.6%) — last structural defense
   FIB_ZONE_BROKEN   = 5,  // Structural breakdown (> 78.6% closed break)
   FIB_ZONE_EXT_100  = 6,  // Reached 100% structural swing equality
   FIB_ZONE_EXT_127  = 7,  // Reached 127.2% first extension
   FIB_ZONE_EXT_161  = 8,  // Reached 161.8% primary golden extension
   FIB_ZONE_EXT_200  = 9,  // Reached 200.0% extended impulse
   FIB_ZONE_EXT_261  = 10  // Reached 261.8% climax extension
  };

struct SFibState
  {
   // 1. Wave identity
   long          waveId;
   ENUM_SIGNAL   dir;
   bool          valid;
   double        atrLive;
   double        livePx;

   // 2. Active Wave Retracement Leg (A -> B, stretches live as wave makes new peak)
   datetime      retAnchorATime;
   double        retAnchorA;        // True wave swing start
   double        retAnchorB;        // Live wave peak
   double        retSpan;           // |B - A|
   double        ret236;
   double        ret382;
   double        ret500;
   double        ret618;
   double        ret786;
   double        curRetracePct;     // 0.0 at peak, 0.618 at 61.8% retrace, -1 if N/A

   // 3. Structural Extension Leg (ABC from nearest qualifying >= 1.5 ATR swing)
   double        extBaseRange;      // Qualifying structural swing range (>= 1.5 ATR)
   double        extAnchorC;        // Current wave anchor (swingStartPrice)
   double        ext1000;
   double        ext1272;
   double        ext1618;
   double        ext2000;
   double        ext2618;
   double        curExtPct;         // Live extension multiple vs extBaseRange
   double        priorFlipRetracePct; // Entry location vs qualifying prior swing (0..1+)
   int           activeExtTier;     // 0=none, 1=127.2, 2=161.8, 3=200.0, 4=261.8

   // 4. Real-Time Interaction & State Machine
   ENUM_FIB_ZONE zone;
   string        activeLevelLabel;  // e.g. "61.8%", "161.8%", ""
   double        activeLevelPrice;
   bool          goldenTouched;     // Bar wick or price touched 38.2%-61.8% on this wave
   bool          goldenRejected;    // Wicked into Golden Pocket & snapped back in wave dir
   bool          structureBroken;   // Closed bar broke beyond 78.6%
   int           extCleanBreaks;    // Number of extension tiers cleanly broken by closed candles

   // 5. Real-Time Confluence Cluster Scoring (1=Fib only, 2=Fib+S/R or Fib+VP, 3=Fib+S/R+VP)
   int           ret382Cluster;
   int           ret500Cluster;
   int           ret618Cluster;
   int           ext1272Cluster;
   int           ext1618Cluster;
   int           ext2000Cluster;
   int           ext2618Cluster;
   int           activeClusterScore;
   string        activeClusterTag;  // e.g. "H1.R2+POC"

   void Reset()
     {
      waveId              = 0;
      dir                 = SIGNAL_NONE;
      valid               = false;
      atrLive             = 0.0;
      livePx              = 0.0;
      retAnchorATime      = 0;
      retAnchorA          = 0.0;
      retAnchorB          = 0.0;
      retSpan             = 0.0;
      ret236              = 0.0;
      ret382              = 0.0;
      ret500              = 0.0;
      ret618              = 0.0;
      ret786              = 0.0;
      curRetracePct       = -1.0;
      extBaseRange        = 0.0;
      extAnchorC          = 0.0;
      ext1000             = 0.0;
      ext1272             = 0.0;
      ext1618             = 0.0;
      ext2000             = 0.0;
      ext2618             = 0.0;
      curExtPct           = -1.0;
      priorFlipRetracePct = -1.0;
      activeExtTier       = 0;
      zone                = FIB_ZONE_NONE;
      activeLevelLabel    = "";
      activeLevelPrice    = 0.0;
      goldenTouched       = false;
      goldenRejected      = false;
      structureBroken     = false;
      extCleanBreaks      = 0;
      ret382Cluster       = 1;
      ret500Cluster       = 1;
      ret618Cluster       = 1;
      ext1272Cluster      = 1;
      ext1618Cluster      = 1;
      ext2000Cluster      = 1;
      ext2618Cluster      = 1;
      activeClusterScore  = 0;
      activeClusterTag    = "";
     }

   static string ZoneToString(ENUM_FIB_ZONE z)
     {
      switch(z)
        {
         case FIB_ZONE_IMPULSE: return "IMPULSE";
         case FIB_ZONE_SHALLOW: return "SHALLOW";
         case FIB_ZONE_GOLDEN:  return "GOLDEN";
         case FIB_ZONE_DEEP:    return "DEEP";
         case FIB_ZONE_BROKEN:  return "BROKEN";
         case FIB_ZONE_EXT_100: return "EXT100";
         case FIB_ZONE_EXT_127: return "EXT127";
         case FIB_ZONE_EXT_161: return "EXT161";
         case FIB_ZONE_EXT_200: return "EXT200";
         case FIB_ZONE_EXT_261: return "EXT261";
         default:               return "";
        }
     }

   string ZoneTag() const { return ZoneToString(zone); }

   double ActiveExtensionTargetPrice() const
     {
      if(extCleanBreaks >= 2 && ext2618 > 0.0) return ext2618;
      if(extCleanBreaks >= 1 && ext2000 > 0.0) return ext2000;
      return ext1618;
     }

   string ActiveExtensionTargetLabel() const
     {
      if(extCleanBreaks >= 2 && ext2618 > 0.0) return "261.8%";
      if(extCleanBreaks >= 1 && ext2000 > 0.0) return "200.0%";
      return "161.8%";
     }

   int ActiveExtensionTargetCluster() const
     {
      if(extCleanBreaks >= 2 && ext2618 > 0.0) return ext2618Cluster;
      if(extCleanBreaks >= 1 && ext2000 > 0.0) return ext2000Cluster;
      return ext1618Cluster;
     }
  };

#endif
