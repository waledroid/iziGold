// Stage5PyramidAdds.mqh — Stage 5 of 5: Winner-Only Pyramid Additions & Internal SL Ladder.
//   stage5_pyramid_adds
//     ├── stage5_pyramid_adds.ema55_gate
//     ├── stage5_pyramid_adds.sr_pyramid_guard
//     ├── stage5_pyramid_adds.add1
//     ├── stage5_pyramid_adds.add2
//     └── stage5_pyramid_adds.internal_sl_ladder
#ifndef XAU_STAGE5_PYRAMID_ADDS_MQH
#define XAU_STAGE5_PYRAMID_ADDS_MQH

#include <XauAssistant/EntryPipeline/EntryNode.mqh>

class CPyramidEma55GateNode       : public CEntryNode { public: CPyramidEma55GateNode()       : CEntryNode("stage5_pyramid_adds.ema55_gate",         true) {} };
class CPyramidSrGuardNode         : public CEntryNode { public: CPyramidSrGuardNode()         : CEntryNode("stage5_pyramid_adds.sr_pyramid_guard",   true) {} };
class CPyramidAdd1Node            : public CEntryNode { public: CPyramidAdd1Node()            : CEntryNode("stage5_pyramid_adds.add1",               true) {} };
class CPyramidAdd2Node            : public CEntryNode { public: CPyramidAdd2Node()            : CEntryNode("stage5_pyramid_adds.add2",               true) {} };
class CPyramidInternalSlNode      : public CEntryNode { public: CPyramidInternalSlNode()      : CEntryNode("stage5_pyramid_adds.internal_sl_ladder", true) {} };

class CStage5PyramidAdds : public CEntryNode
  {
public:
   CPyramidEma55GateNode  m_ema55Gate;
   CPyramidSrGuardNode    m_srPyramidGuard;
   CPyramidAdd1Node       m_add1;
   CPyramidAdd2Node       m_add2;
   CPyramidInternalSlNode m_internalSlLadder;

   CStage5PyramidAdds() : CEntryNode("stage5_pyramid_adds", true, false) {}

   bool AllowAdd1() const         { return m_enabled && m_add1.IsEnabled(); }
   bool AllowAdd2() const         { return m_enabled && m_add2.IsEnabled(); }
   bool RequireEma55() const      { return m_ema55Gate.IsEnabled(); }
   bool UseSrGuard() const        { return m_srPyramidGuard.IsEnabled(); }
   bool UseInternalSl() const     { return m_enabled && m_internalSlLadder.IsEnabled(); }
  };

#endif
