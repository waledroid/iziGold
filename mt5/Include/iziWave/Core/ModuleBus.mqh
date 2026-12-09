// ModuleBus.mqh — Lightweight Pub/Sub Event Bus & Plug-and-Play Module Registry.
// Connects the Central Wave Info Module (CWaveInfoModule) to all subscribed
// modules (DecisionManager, ExitManager, PyramidManager, VisualsModule, etc.)
// and routes inter-module events with re-entrancy protection and zero heap churn.
#ifndef IZIWAVE_CORE_MODULE_BUS_MQH
#define IZIWAVE_CORE_MODULE_BUS_MQH

#include <iziWave/Core/ModuleTypes.mqh>

#define IZI_MAX_MODULES 16
#define IZI_MAX_DISPATCH_DEPTH 4

class CModuleBus
  {
private:
   IIziModule            *m_modules[IZI_MAX_MODULES];
   int                    m_count;
   const CWaveInfoModule *m_waveInfo;
   int                    m_dispatchDepth;

public:
   CModuleBus() : m_count(0), m_waveInfo(NULL), m_dispatchDepth(0)
     {
      for(int i = 0; i < IZI_MAX_MODULES; i++) m_modules[i] = NULL;
     }

   void Init(const CWaveInfoModule *waveInfo)
     {
      m_count         = 0;
      m_waveInfo      = waveInfo;
      m_dispatchDepth = 0;
      for(int i = 0; i < IZI_MAX_MODULES; i++) m_modules[i] = NULL;
     }

   bool Register(IIziModule *mod)
     {
      if(mod == NULL || m_count >= IZI_MAX_MODULES) return false;
      // Avoid duplicate registration by ID
      for(int i = 0; i < m_count; i++)
        {
         if(m_modules[i] != NULL && m_modules[i].Id() == mod.Id())
           {
            m_modules[i] = mod;
            mod.OnAttach(GetPointer(this), m_waveInfo);
            return true;
           }
        }
      m_modules[m_count++] = mod;
      mod.OnAttach(GetPointer(this), m_waveInfo);
      return true;
     }

   IIziModule *Find(string id) const
     {
      for(int i = 0; i < m_count; i++)
         if(m_modules[i] != NULL && m_modules[i].Id() == id)
            return m_modules[i];
      return NULL;
     }

   bool SetEnabled(string id, bool on)
     {
      IIziModule *mod = Find(id);
      if(mod == NULL) return false;
      bool prev = mod.IsEnabled();
      mod.SetEnabled(on);
      if(prev != on)
         PrintFormat("ModuleBus: [%s] -> %s", id, (on ? "ENABLED" : "DISABLED"));
      return true;
     }

   bool IsEnabled(string id) const
     {
      IIziModule *mod = Find(id);
      return (mod != NULL && mod.IsEnabled());
     }

   int Count() const { return m_count; }

   string RegisteredList() const
     {
      string s = "";
      for(int i = 0; i < m_count; i++)
        {
         if(m_modules[i] == NULL) continue;
         if(s != "") s += ", ";
         s += m_modules[i].Id() + (m_modules[i].IsEnabled() ? "" : "(off)");
        }
      return s;
     }

   // Pushes fresh wave facts to every enabled subscriber module
   void BroadcastWaveUpdate(const SWaveState &wave, bool isNewBar)
     {
      if(m_dispatchDepth >= IZI_MAX_DISPATCH_DEPTH) return;
      m_dispatchDepth++;
      for(int i = 0; i < m_count; i++)
        {
         IIziModule *mod = m_modules[i];
         if(mod != NULL && mod.IsEnabled())
            mod.OnWaveUpdate(wave, isNewBar);
        }
      m_dispatchDepth--;
     }

   // Routes a typed event to all other enabled modules (skips self-echo)
   void Emit(const SModuleEvent &evt)
     {
      if(evt.type == EVT_NONE) return;
      if(m_dispatchDepth >= IZI_MAX_DISPATCH_DEPTH) return;
      m_dispatchDepth++;
      for(int i = 0; i < m_count; i++)
        {
         IIziModule *mod = m_modules[i];
         if(mod != NULL && mod.IsEnabled() && mod.Id() != evt.sourceId)
            mod.OnEvent(evt);
        }
      m_dispatchDepth--;
     }

   void EmitSimple(ENUM_MODULE_EVENT type, string sourceId,
                   ENUM_SIGNAL dir = SIGNAL_NONE, long waveId = 0,
                   double price = 0.0, double value = 0.0,
                   string tag = "", string reason = "")
     {
      SModuleEvent evt;
      evt.type     = type;
      evt.sourceId = sourceId;
      evt.dir      = dir;
      evt.waveId   = waveId;
      evt.price    = price;
      evt.value    = value;
      evt.tag      = tag;
      evt.reason   = reason;
      Emit(evt);
     }
  };

#endif
