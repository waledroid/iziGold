// EntryNode.mqh — Core Plug-and-Play Composite Base Classes for the XauAssistant Entry Pipeline.
//
// Three predictable Start/Stop archetypes:
//   1. CEntryGate / CEntryGateGroup (AND):
//        When stopped (!m_enabled), bypasses safely (returns true) so downstream checks keep running.
//   2. CEntryTrigger / CEntryTriggerGroup (OR):
//        When stopped (!m_enabled), does not fire (returns false); sibling triggers still work.
//        If every child trigger in an OR-group is stopped, the group returns false (no blind firing).
//   3. CEntryPath:
//        When stopped (!m_enabled), returns SIGNAL_NONE; other enabled paths keep operating.
#ifndef XAU_ENTRY_NODE_MQH
#define XAU_ENTRY_NODE_MQH

#include <XauAssistant/Strategy.mqh>
#include <XauAssistant/RiskManager.mqh>
#include <XauAssistant/SrZones.mqh>

struct SEntryContext
  {
   string          symbol;
   ENUM_TIMEFRAMES tf;
   bool            isTradingChart;
   bool            isAutoMode;
   bool            agentPaused;
   bool            allowLiveTrading;
   bool            newsOverride;
   int             openCount;
   double          atrVal;
   double          currentBid;
   double          currentAsk;
   int             entryMode;
   double          fixedLots;
   CStrategy      *strategy;
   CRiskManager   *risk;
   CSrZoneSet     *srZones;
   string          srTiers;
   double          srRoomAtr;

   // Candidate / output fields populated across stages:
   ENUM_SIGNAL     signal;
   double          stopPrice;
   double          lotsOverride;
   bool            useFixedLots;
   string          entryReason;
   string          refusalReason;
   string          blockedByNode;

   void ResetOutputs()
     {
      signal        = SIGNAL_NONE;
      stopPrice     = 0.0;
      lotsOverride  = 0.0;
      useFixedLots  = false;
      entryReason   = "";
      refusalReason = "";
      blockedByNode = "";
     }
  };

class CEntryNode
  {
protected:
   string m_id;
   bool   m_enabled;
   bool   m_safetyLocked;

public:
   CEntryNode(string id = "", bool enabled = true, bool safetyLocked = false)
     : m_id(id), m_enabled(enabled), m_safetyLocked(safetyLocked) {}

   void   Configure(string id, bool enabled = true, bool safetyLocked = false)
     {
      m_id           = id;
      m_enabled      = enabled;
      m_safetyLocked = safetyLocked;
     }

   string Id() const             { return m_id; }
   bool   IsEnabled() const      { return m_enabled; }
   bool   IsSafetyLocked() const { return m_safetyLocked; }

   void   Start()                { m_enabled = true; }
   void   Stop()                 { if(!m_safetyLocked) m_enabled = false; }

   bool   SetEnabled(bool on)
     {
      if(!on && m_safetyLocked) return false;
      m_enabled = on;
      return true;
     }
  };

class CEntryGate : public CEntryNode
  {
public:
   CEntryGate(string id = "", bool enabled = true, bool safetyLocked = false)
     : CEntryNode(id, enabled, safetyLocked) {}

   bool Check(SEntryContext &ctx, string &why)
     {
      if(!m_enabled) return true; // safe bypass when stopped
      if(Evaluate(ctx, why)) return true;
      ctx.blockedByNode = m_id;
      ctx.refusalReason = why;
      return false;
     }

protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) { return true; }
  };

class CEntryGateGroup : public CEntryGate
  {
protected:
   CEntryGate *m_children[16];
   int         m_count;

public:
   CEntryGateGroup(string id = "", bool enabled = true, bool safetyLocked = false)
     : CEntryGate(id, enabled, safetyLocked), m_count(0)
     {
      for(int i = 0; i < 16; i++) m_children[i] = NULL;
     }

   void ClearChildren() { m_count = 0; }

   void AddGate(CEntryGate *gate)
     {
      if(gate == NULL || m_count >= 16) return;
      m_children[m_count++] = gate;
     }

protected:
   virtual bool Evaluate(SEntryContext &ctx, string &why) override
     {
      for(int i = 0; i < m_count; i++)
        {
         if(m_children[i] == NULL) continue;
         if(!m_children[i].Check(ctx, why))
            return false;
        }
      return true;
     }
  };

class CEntryTrigger : public CEntryNode
  {
public:
   CEntryTrigger(string id = "", bool enabled = true)
     : CEntryNode(id, enabled, false) {}

   bool Fired(SEntryContext &ctx, string &via)
     {
      if(!m_enabled) return false; // stopped trigger never fires
      return Test(ctx, via);
     }

protected:
   virtual bool Test(SEntryContext &ctx, string &via) { return false; }
  };

class CEntryTriggerGroup : public CEntryNode
  {
protected:
   CEntryTrigger *m_triggers[8];
   int            m_count;

public:
   CEntryTriggerGroup(string id = "", bool enabled = true)
     : CEntryNode(id, enabled, false), m_count(0)
     {
      for(int i = 0; i < 8; i++) m_triggers[i] = NULL;
     }

   void ClearTriggers() { m_count = 0; }

   void AddTrigger(CEntryTrigger *t)
     {
      if(t == NULL || m_count >= 8) return;
      m_triggers[m_count++] = t;
     }

   // OR-composite: returns true if ANY enabled child trigger fires.
   // If group itself or all child triggers are stopped, returns false safely.
   bool AnyFired(SEntryContext &ctx, string &viaOut)
     {
      viaOut = "";
      if(!m_enabled) return false;
      bool firedAny = false;
      for(int i = 0; i < m_count; i++)
        {
         if(m_triggers[i] == NULL) continue;
         string part = "";
         if(m_triggers[i].Fired(ctx, part))
           {
            if(firedAny && part != "") viaOut += "+" + part;
            else if(part != "")        viaOut  = part;
            firedAny = true;
           }
        }
      return firedAny;
     }
  };

class CEntryPath : public CEntryNode
  {
public:
   CEntryPath(string id = "", bool enabled = true)
     : CEntryNode(id, enabled, false) {}

   ENUM_SIGNAL TrySignal(SEntryContext &ctx)
     {
      if(!m_enabled) return SIGNAL_NONE; // stopped path skipped cleanly
      return EvaluatePath(ctx);
     }

protected:
   virtual ENUM_SIGNAL EvaluatePath(SEntryContext &ctx) { return SIGNAL_NONE; }
  };

#endif
