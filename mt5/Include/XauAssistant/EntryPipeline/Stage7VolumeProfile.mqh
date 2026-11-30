// Stage7VolumeProfile.mqh — Stage 7 of 7: Plug-and-Play Volume Profile Filter Module.
//   stage7_volume_profile (master switch — turns entire VP filter ON/OFF)
//     ├── stage7_volume_profile.outside_va         (BUY > VAH / SELL < VAL imbalance filter; 9/9 Q+ on Gold)
//     ├── stage7_volume_profile.skip_hvn           (skip entries inside heavy HVN chop where bin density > 1.5x avg)
//     ├── stage7_volume_profile.no_poc_adds        (block Stage-5 adds heading into nearby POC wall < 0.50 ATR)
//     ├── stage7_volume_profile.apply_to_reentries (also enforce outside_va & skip_hvn on Stage-4 re-entries)
//     └── stage7_volume_profile.draw_chart         (toggle visual VPVR histogram on MT5 chart; default false = headless)
//
// Strictly zero-lookahead: computed over the prior 100 closed bars (shift = 1..100) and cached per closed bar.
// Fail-open if bars/volume are unavailable so broker data hiccups never wedge trading.
#ifndef XAU_STAGE7_VOLUME_PROFILE_MQH
#define XAU_STAGE7_VOLUME_PROFILE_MQH

#include <XauAssistant/EntryPipeline/EntryNode.mqh>
#include <XauAssistant/VolumeProfile.mqh>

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

   // Evaluates Stage 7 entry gates (outside_va + skip_hvn). Fail-open if snapshot unavailable.
   bool CheckEntry(ENUM_SIGNAL sig, double price, bool isReentry, string &why)
     {
      why = "";
      if(!m_enabled) return true;
      if(sig != SIGNAL_BUY && sig != SIGNAL_SELL) return true;
      if(isReentry && !m_applyToReentries.IsEnabled()) return true;
      if(!m_outsideVa.IsEnabled() && !m_skipHvn.IsEnabled()) return true;

      RefreshSnapshot();
      if(!m_snap.valid || price <= 0.0) return true; // fail-open

      // 1. Value Area Imbalance Filter (BUY > VAH, SELL < VAL)
      if(m_outsideVa.IsEnabled())
        {
         bool outside = (sig == SIGNAL_BUY) ? (price > m_snap.vah) : (price < m_snap.val);
         if(!outside)
           {
            why = StringFormat("VP inside Value Area (px=%.2f within VAL=%.2f..VAH=%.2f)",
                               price, m_snap.val, m_snap.vah);
            return false;
           }
        }

      // 2. Skip Heavy High-Volume Node Chop (bin density > 1.5x avg)
      if(m_skipHvn.IsEnabled())
        {
         double dens = m_snap.BinDensityAt(price);
         if(dens > m_hvnDensityCap)
           {
            why = StringFormat("VP heavy HVN chop (density=%.2fx > %.2fx at px=%.2f, POC=%.2f)",
                               dens, m_hvnDensityCap, price, m_snap.poc);
            return false;
           }
        }

      return true;
     }
  };

#endif
