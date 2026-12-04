// Stage7VolumeProfile.mqh — Stage 7 of 7: Real-Time Volume Profile Energy & Sizing Engine.
//   stage7_volume_profile (master switch — turns entire VP energy module ON/OFF)
//     ├── stage7_volume_profile.outside_va         (breakout outside VA = HIGH energy; inside VA fighting POC = LOW probe)
//     ├── stage7_volume_profile.skip_hvn           (HVN > 1.5x = LOW probe + lock pyramids; extreme >= 2.2x + ADX < 10 = hard block)
//     ├── stage7_volume_profile.no_poc_adds        (block Stage-5 adds heading into nearby POC wall < 0.50 ATR)
//     ├── stage7_volume_profile.apply_to_reentries (also apply VP energy modulation to Stage-4 re-entries)
//     └── stage7_volume_profile.draw_chart         (toggle visual VPVR histogram on MT5 chart; default false = headless)
//
// Strictly zero-lookahead: computed over the prior 100 closed bars (shift = 1..100) and cached per closed bar.
// Fail-open if bars/volume are unavailable so broker data hiccups never wedge trading.
#ifndef XAU_STAGE7_VOLUME_PROFILE_MQH
#define XAU_STAGE7_VOLUME_PROFILE_MQH

#include <XauAssistant/EntryPipeline/EntryNode.mqh>
#include <XauAssistant/VolumeProfile.mqh>

enum ENUM_VP_ENERGY
  {
   VP_ENERGY_LOW    = 0,  // Probe size (~0.65x -> 0.02 on 0.03), pyramids locked until breakout
   VP_ENERGY_MEDIUM = 1,  // Full base size (1.0x), pyramids allowed (respecting POC wall)
   VP_ENERGY_HIGH   = 2   // Breakout imbalance / LVN vacuum: full base (1.0x) + all pyramids unlocked
  };

class CVpOutsideVaNode      : public CEntryNode { public: CVpOutsideVaNode()      : CEntryNode("stage7_volume_profile.outside_va",         true)  {} };
class CVpSkipHvnNode        : public CEntryNode { public: CVpSkipHvnNode()        : CEntryNode("stage7_volume_profile.skip_hvn",           true)  {} };
class CVpNoPocAddsNode      : public CEntryNode { public: CVpNoPocAddsNode()      : CEntryNode("stage7_volume_profile.no_poc_adds",        true)  {} };
class CVpApplyReentriesNode : public CEntryNode { public: CVpApplyReentriesNode() : CEntryNode("stage7_volume_profile.apply_to_reentries", true)  {} };
class CVpDrawChartNode      : public CEntryNode { public: CVpDrawChartNode()      : CEntryNode("stage7_volume_profile.draw_chart",         false) {} };

class CStage7VolumeProfile : public CEntryNode
  {
private:
   SVpSnapshot m_snap;
   double      m_hvnDensityCap;
   int         m_lookback;
   int         m_bins;
   double      m_vaPct;

public:
   CVpOutsideVaNode      m_outsideVa;
   CVpSkipHvnNode        m_skipHvn;
   CVpNoPocAddsNode      m_noPocAdds;
   CVpApplyReentriesNode m_applyToReentries;
   CVpDrawChartNode      m_drawChart;

   CStage7VolumeProfile()
      : CEntryNode("stage7_volume_profile", true, false),
        m_hvnDensityCap(1.50),
        m_lookback(100),
        m_bins(28),
        m_vaPct(0.70)
     {
      m_snap.Reset();
     }

   void Init(int lookback = 100, int bins = 28, double vaPct = 0.70, double hvnDensityCap = 1.50)
     {
      m_lookback      = (lookback >= 20) ? lookback : 100;
      m_bins          = (bins >= 10 && bins <= 60) ? bins : 28;
      m_vaPct         = (vaPct >= 0.50 && vaPct <= 0.95) ? vaPct : 0.70;
      m_hvnDensityCap = (hvnDensityCap > 0.5) ? hvnDensityCap : 1.50;
      m_snap.Reset();
     }

   void RefreshSnapshot()
     {
      if(!m_enabled) return;
      CVolumeProfile::ComputeSnapshot(m_snap, m_lookback, m_bins, m_vaPct);
     }

   bool   UseOutsideVa() const       { return m_enabled && m_outsideVa.IsEnabled(); }
   bool   UseSkipHvn() const         { return m_enabled && m_skipHvn.IsEnabled(); }
   bool   UseNoPocAdds() const       { return m_enabled && m_noPocAdds.IsEnabled(); }
   bool   ApplyToReentries() const   { return m_enabled && m_applyToReentries.IsEnabled(); }
   bool   ShouldDrawChart() const    { return m_enabled && m_drawChart.IsEnabled(); }
   double CurrentPoc() const         { return m_snap.valid ? m_snap.poc : 0.0; }
   double CurrentVah() const         { return m_snap.valid ? m_snap.vah : 0.0; }
   double CurrentVal() const         { return m_snap.valid ? m_snap.val : 0.0; }
   double BinDensityAt(double price) const { return m_snap.valid ? m_snap.BinDensityAt(price) : 1.0; }
   bool   GetSnapshot(SVpSnapshot &out) const { out = m_snap; return m_snap.valid; }

   static string EnergyToString(ENUM_VP_ENERGY e)
     {
      if(e == VP_ENERGY_HIGH)   return "HIGH";
      if(e == VP_ENERGY_MEDIUM) return "MED";
      return "LOW";
     }

   // Real-time VP Energy evaluator:
   //   - EXTREME hard block ONLY: heavy HVN chop (density >= 2.20x avg) AND dead ADX (< 10.0)
   //   - LOW energy: HVN > 1.50x OR inside VA fighting against POC -> probe base lot (~0.65x), pyramids locked
   //   - MEDIUM energy: inside VA on trend side of POC (non-HVN)   -> full base lot (1.0x), pyramids allowed
   //   - HIGH energy: outside VA in trend direction OR LVN <= 0.85x -> full base lot (1.0x), all pyramids unlocked
   // Fail-open (HIGH, 1.0x, pyramids allowed) if snapshot or price unavailable.
   ENUM_VP_ENERGY EvaluateEnergy(ENUM_SIGNAL sig, double price, double adxVal, bool isReentry,
                                 double &outBaseLotScale, bool &outAllowPyramids,
                                 bool &outHardBlock, string &why)
     {
      outBaseLotScale  = 1.0;
      outAllowPyramids = true;
      outHardBlock     = false;
      why              = "";

      if(!m_enabled) return VP_ENERGY_HIGH;
      if(sig != SIGNAL_BUY && sig != SIGNAL_SELL) return VP_ENERGY_HIGH;
      if(isReentry && !m_applyToReentries.IsEnabled()) return VP_ENERGY_HIGH;
      if(!m_outsideVa.IsEnabled() && !m_skipHvn.IsEnabled()) return VP_ENERGY_HIGH;

      RefreshSnapshot();
      if(!m_snap.valid || price <= 0.0) return VP_ENERGY_HIGH; // fail-open

      bool outside          = (sig == SIGNAL_BUY) ? (price > m_snap.vah) : (price < m_snap.val);
      bool onTrendSideOfPoc = (sig == SIGNAL_BUY) ? (price >= m_snap.poc) : (price <= m_snap.poc);
      double dens           = m_snap.BinDensityAt(price);

      // 1. Extreme Hard Block ONLY: severe HVN congestion + dead tape
      if(m_skipHvn.IsEnabled() && dens >= 2.20 && adxVal > 0.0 && adxVal < 10.0)
        {
         outBaseLotScale  = 0.0;
         outAllowPyramids = false;
         outHardBlock     = true;
         why = StringFormat("extreme HVN chop (density=%.2fx >= 2.20x, ADX=%.1f < 10.0, POC=%.2f)",
                            dens, adxVal, m_snap.poc);
         return VP_ENERGY_LOW;
        }

      // 2. LOW Energy (probe sizing ~0.65x + pyramids locked until price breaks out)
      if(m_skipHvn.IsEnabled() && dens > m_hvnDensityCap)
        {
         outBaseLotScale  = 0.65;
         outAllowPyramids = false;
         why = StringFormat("VP LOW (HVN %.2fx > %.2fx, probe 0.65x)", dens, m_hvnDensityCap);
         return VP_ENERGY_LOW;
        }
      if(m_outsideVa.IsEnabled() && !outside && !onTrendSideOfPoc)
        {
         outBaseLotScale  = 0.65;
         outAllowPyramids = false;
         why = StringFormat("VP LOW (inside VA fighting POC=%.2f, probe 0.65x)", m_snap.poc);
         return VP_ENERGY_LOW;
        }

      // 3. HIGH Energy (outside VA in trend direction or low-volume vacuum)
      if(!m_outsideVa.IsEnabled() || outside || dens <= 0.85)
        {
         outBaseLotScale  = 1.0;
         outAllowPyramids = true;
         why = outside ? "VP HIGH (outside VA breakout)"
                       : StringFormat("VP HIGH (LVN %.2fx)", dens);
         return VP_ENERGY_HIGH;
        }

      // 4. MEDIUM Energy (inside VA on trend side of POC, non-HVN)
      outBaseLotScale  = 1.0;
      outAllowPyramids = true;
      why = "VP MED (trend side of POC)";
      return VP_ENERGY_MEDIUM;
     }

   // Compatibility wrapper: returns false ONLY on extreme HVN + dead ADX hard block.
   bool CheckEntry(ENUM_SIGNAL sig, double price, bool isReentry, string &why, double adxVal = 15.0)
     {
      double sc = 1.0;
      bool allowPyr = true, hardBlock = false;
      EvaluateEnergy(sig, price, adxVal, isReentry, sc, allowPyr, hardBlock, why);
      return !hardBlock;
     }
  };

#endif
