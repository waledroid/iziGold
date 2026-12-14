// ModuleTypes.mqh — Plug-and-Play Module Interface (IIziModule) & Typed Inter-Module Events.
// Any module implementing IIziModule can subscribe to Central Wave Info (CWaveInfoModule)
// and communicate with sibling modules via CModuleBus.
#ifndef IZIWAVE_CORE_MODULE_TYPES_MQH
#define IZIWAVE_CORE_MODULE_TYPES_MQH

#include <iziWave/Core/WaveTypes.mqh>

enum ENUM_MODULE_EVENT
  {
   EVT_NONE = 0,
   // Published by CWaveInfoModule (Central Wave Info Hub)
   EVT_WAVE_BORN,
   EVT_WAVE_UPDATED,
   EVT_WAVE_CATEGORY_CHANGED,
   EVT_WAVE_INVALIDATED,
   EVT_WAVE_ARCHIVED,
   // Published by CDecisionManager
   EVT_DECISION_ENTER,
   EVT_DECISION_DEFER,
   EVT_DECISION_BLOCK,
   // Published by CExitManager
   EVT_EXIT_WALL_ARMED,
   EVT_EXIT_TRIGGERED,
   EVT_EXIT_BREAKOUT_REARMED,
   // Published by CPyramidManager
   EVT_PYRAMID_ADDED,
   EVT_PYRAMID_PEELED,
   // Published by CRegimeManager
   EVT_REGIME_CHANGED,
   // Published by CFibEngineModule (Real-Time Per-Wave Fibonacci Engine)
   EVT_FIB_ZONE_CHANGED,
   EVT_FIB_GOLDEN_TOUCH,
   EVT_FIB_EXT_REACHED,
   EVT_FIB_STRUCTURE_BROKEN,
   // Published by CTradeManager / OnTradeTransaction
   EVT_TRADE_OPENED,
   EVT_TRADE_ADDED,
   EVT_TRADE_CLOSED,
   EVT_TRADE_SL_HIT
  };

struct SModuleEvent
  {
   ENUM_MODULE_EVENT type;
   string            sourceId;
   ENUM_SIGNAL       dir;
   long              waveId;
   double            price;
   double            value;    // ATR travel, lot scale, P/L, or breakout level
   string            tag;      // wall tier ("M15"/"H1"/"H4"), category, wait reason
   string            reason;

   void Reset()
     {
      type     = EVT_NONE;
      sourceId = "";
      dir      = SIGNAL_NONE;
      waveId   = 0;
      price    = 0.0;
      value    = 0.0;
      tag      = "";
      reason   = "";
     }
  };

class CModuleBus;
class CWaveInfoModule;

class IIziModule
  {
protected:
   string                 m_id;
   bool                   m_enabled;
   CModuleBus            *m_bus;
   const CWaveInfoModule *m_waveInfo;

public:
   IIziModule(string id, bool enabled = true)
      : m_id(id), m_enabled(enabled), m_bus(NULL), m_waveInfo(NULL) {}

   string Id() const          { return m_id; }
   bool   IsEnabled() const   { return m_enabled; }
   void   SetEnabled(bool on) { m_enabled = on; }

   // Called by CModuleBus::Register() when the module is plugged into the hub
   virtual void OnAttach(CModuleBus *bus, const CWaveInfoModule *wave)
     {
      m_bus      = bus;
      m_waveInfo = wave;
     }

   // Fired automatically whenever CWaveInfoModule refreshes wave facts
   virtual void OnWaveUpdate(const SWaveState &wave, bool isNewBar) {}

   // Fired automatically whenever another module emits a typed event on CModuleBus
   virtual void OnEvent(const SModuleEvent &evt) {}
  };

#endif
