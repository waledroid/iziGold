// UiSink.mqh — bridges TradeManager (strategy-agnostic) to the UI service:
// reads the active strategy id at call time, posts the event, then
// screenshots the chart for open/close. Every step here is best-effort —
// see UiApi.mqh. Dispatches five concerns: chart-box update, the strategy's
// OnBasketClosed hook, the higher-timeframe verdict lookup for the trade
// log, the reconciliation-watermark advance, and the screenshot upload.
#ifndef XAU_UISINK_MQH
#define XAU_UISINK_MQH
#include <iziWave/StrategyRegistry.mqh>
#include <iziWave/UiApi.mqh>
#include <iziWave/TradeBoxes.mqh>
#include <iziWave/VolumeProfile.mqh>
#include <iziWave/Reconciler.mqh>
#include <iziWave/NewsGuard.mqh>
#include <iziWave/SrZones.mqh>
#include <iziWave/Core/WaveInfoModule.mqh>
#include <iziWave/EntryPipeline/EntryPipeline.mqh>

class CUiSink : public CTradeEventSink
  {
private:
   CStrategyRegistry *m_registry;
   CUiApi            *m_ui;
   CTradeBoxes       *m_boxes;
   CReconciler       *m_recon;
   CNewsGuard        *m_news;
   CVolumeProfile    *m_vp;
   CWaveInfoModule   *m_waveInfo;
   CEntryPipeline    *m_pipeline;
   CSrZoneSet        *m_srZones;

   string FibEntRetKey()  const { return "XAU_FIB_ENT_RET_"  + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string FibEntConfKey() const { return "XAU_FIB_ENT_CONF_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }

public:
   CUiSink()
      : m_registry(NULL), m_ui(NULL), m_boxes(NULL), m_recon(NULL),
        m_news(NULL), m_vp(NULL), m_waveInfo(NULL), m_pipeline(NULL), m_srZones(NULL) {}

   void Init(CStrategyRegistry *registry, CUiApi *ui, CTradeBoxes *boxes, CReconciler *recon,
             CNewsGuard *news = NULL, CVolumeProfile *vp = NULL)
     {
      m_registry = registry;
      m_ui       = ui;
      m_boxes    = boxes;
      m_recon    = recon;
      m_news     = news;
      m_vp       = vp;
     }

   void SetFibContext(CWaveInfoModule *waveInfo, CEntryPipeline *pipeline, CSrZoneSet *srZones = NULL)
     {
      m_waveInfo = waveInfo;
      m_pipeline = pipeline;
      m_srZones  = srZones;
     }

   void SetVolumeProfileDraw(bool on)
     {
      if(m_vp != NULL) m_vp.SetDrawEnabled(on);
     }

   // FIXED-mode target alert: one Telegram notice with a tap-to-exit
   // button when the ride first crosses the ADR target. Fire-and-forget
   // (PostNotify is best-effort; TradeManager already latched the
   // once-per-basket flag before calling us).
   virtual void OnTargetAlert(double basketProfit)
     {
      m_ui.PostNotify(StringFormat(
         "🎯 FIXED ride hit the ADR target: +$%.2f. Exit now, lock it in with Move SL, or ignore to let it ride until the trend turns.",
         basketProfit), "target");
     }

   virtual void OnTradeEvent(string event, string dir, double lots, double price,
                             double sl, string reason, long ticket = 0,
                             double profit = 0.0, double tp = 0.0,
                             bool isFinal = true, string entryMode = "",
                             double slippagePts = 0.0, int execMs = 0,
                             double reqPrice = 0.0)
     {
      CStrategy *active = m_registry.Active();
      string strategyId = (active != NULL) ? active.Id() : "unknown";
      // A "close" event fires once per closed position/deal, but a
      // pyramided basket can stop out ONE LEG AT A TIME — each own
      // position carries its own broker-side breakeven SL (see
      // OnTradeTransaction below) — so a "close" here does not always mean
      // the whole basket is gone. Gate the sync hook and the screenshot on
      // g_trades.OpenCount() == 0 (no own positions left) so a partial
      // stop-out doesn't prematurely reset the active strategy's virtual
      // position or screenshot a basket that is still open; the final leg's
      // close event still fires the hook/screenshot once the basket is
      // actually empty. Every close event is still posted to the UI below
      // regardless of this gate, so per-deal telemetry/P&L is never lost.
      // Direction-matched (not unconditional) so a reversal's synchronous
      // close of the OLD basket can't clobber a virtual position a
      // strategy already flipped to the NEW direction this same bar.
      // The caller (TradeManager.CloseAll, or OnTradeTransaction for a
      // broker-side per-leg SL/TP close) is the authority on whether this
      // close empties the basket, via the `isFinal` parameter -- defaults
      // true so callers that don't pass it (CloseAll always empties the
      // whole basket) keep today's behavior.
      bool basketGone = (event != "close") || isFinal;
      // Chart risk/reward boxes: "open" starts the current basket's box,
      // and only the basket-FINAL close (same basketGone gate as the
      // strategy bookkeeping below) freezes it — a partial leg close of a
      // pyramided basket must not prematurely close out the box.
      if(event == "open")
        {
         double targetR = (active != NULL) ? active.TargetRatioMultiplier() : 1.0;
         m_boxes.OnOpen(ticket, dir, price, sl, targetR);
         if(m_vp != NULL)
           {
            ENUM_SIGNAL wDir = (dir == "BUY") ? SIGNAL_BUY : ((dir == "SELL") ? SIGNAL_SELL : SIGNAL_NONE);
            m_vp.DrawOnEntry(TimeCurrent(), price, 0, wDir);
           }
        }
      else if(event == "add")
        {
         int openLegs = 0;
         for(int pi = 0; pi < PositionsTotal(); pi++)
            if(PositionGetTicket(pi) > 0 && PositionGetString(POSITION_SYMBOL) == _Symbol)
               openLegs++;
         m_boxes.OnPyramidAdd(price, dir, MathMax(1, openLegs - 1));
        }
      else if(event == "close" && basketGone)
         m_boxes.OnClose(price, profit);
      if(event == "close" && active != NULL && basketGone)
        {
         ENUM_SIGNAL closedDir = (dir == "BUY")  ? SIGNAL_BUY  :
                                 (dir == "SELL") ? SIGNAL_SELL : SIGNAL_NONE;
         active.OnBasketClosed(closedDir);
        }
      // The higher-timeframe (and EMA200) verdicts belong to the ENTRY
      // decision, so they are only meaningful on open/add rows; closes
      // carry -1 (unknown).
      int htfAgree = -1, ema200Agree = -1, newsBlackout = -1, rsiAgree = -1;
      // Same rule for the S/R zone verdict (owner 2026-09-05): it describes
      // the entry decision, so open/add rows only. Report-only end to end.
      int srAgree = -1; string srTier = "";
      if(event != "close" && active != NULL)
        {
         htfAgree = active.LastHtfAgree();
         ema200Agree = active.LastEma200Agree();
         rsiAgree = active.LastRsiAgree();
         srAgree = active.LastSrAgree();
         srTier  = active.LastSrTier();
        }
      // News blackout stamp (owner 2026-09-01): entry-decision context, so
      // open/add rows only — closes stay -1 like the agree verdicts.
      if(event != "close" && m_news != NULL)
         newsBlackout = m_news.InBlackout() ? 1 : 0;

      // Stage 8 Fibonacci telemetry (shadow-logged even when Stage 8 is OFF so
      // /api/fib-scorecard can A/B compare baseline vs Fib-enabled baskets).
      string fibMode = "";
      double fibRetracePct = -1.0, fibExtPct = -1.0;
      int    fibConfluent  = -1;
      if(m_pipeline != NULL && (m_pipeline.m_stage8.IsEnabled() || m_pipeline.m_stage8.UseShadowLog()) && m_waveInfo != NULL)
        {
         SWaveState ws = m_waveInfo.State();
         fibMode   = m_pipeline.m_stage8.ModeTag();
         fibExtPct = (ws.fibCurExtPct >= 0.0) ? ws.fibCurExtPct : -1.0;

         if(event != "close")
           {
            fibRetracePct = (ws.fibPriorFlipRetracePct >= 0.0) ? ws.fibPriorFlipRetracePct : ws.fibCurRetracePct;
            fibConfluent  = 0;
            if(m_srZones != NULL && ws.atrLive > 0.0)
              {
               for(int ti = 0; ti < m_srZones.TierCount() && fibConfluent == 0; ti++)
                 {
                  CSrZoneTier *tier = m_srZones.Tier(ti);
                  if(tier == NULL) continue;
                  for(int role = 0; role <= 1; role++)
                    {
                     SrZone cz;
                     if(tier.GetCanonical(role, cz) && !cz.projected)
                       {
                        string dummyLvl = "";
                        if(m_pipeline.m_stage8.IsSrWallConfluent(cz.lo, cz.hi, ws.atrLive, ws, dummyLvl))
                          {
                           fibConfluent = 1;
                           break;
                          }
                       }
                    }
                 }
              }
            if(event == "open")
              {
               GlobalVariableSet(FibEntRetKey(),  fibRetracePct);
               GlobalVariableSet(FibEntConfKey(), (double)fibConfluent);
              }
           }
         else
           {
            if(GlobalVariableCheck(FibEntRetKey()))
               fibRetracePct = GlobalVariableGet(FibEntRetKey());
            else
               fibRetracePct = (ws.fibPriorFlipRetracePct >= 0.0) ? ws.fibPriorFlipRetracePct : ws.fibCurRetracePct;
            if(GlobalVariableCheck(FibEntConfKey()))
               fibConfluent = (int)MathRound(GlobalVariableGet(FibEntConfKey()));
            if(basketGone)
              {
               GlobalVariableDel(FibEntRetKey());
               GlobalVariableDel(FibEntConfKey());
              }
           }
        }

      long id = m_ui.PostTradeEvent(event, strategyId, dir, lots, price, sl, reason, ticket,
                                    profit, tp, basketGone, entryMode, htfAgree, ema200Agree,
                                    newsBlackout, rsiAgree, srAgree, srTier,
                                    slippagePts, execMs, reqPrice,
                                    fibMode, fibRetracePct, fibExtPct, fibConfluent);
      if(id < 0) return;
      // Live close reported successfully -> the reconciler never needs to
      // re-report this deal on the next MT5/service restart. CloseAll's
      // aggregate close (reversal/EXIT/profit target/profit lock/flatten/
      // remote exit) carries no per-deal ticket (0) -- resolve it to
      // whatever just closed instead, so the watermark still advances and
      // the reconciler doesn't duplicate-report every leg of a normal
      // online exit next pass.
      if(event == "close")
        {
         if(ticket != 0)
            m_recon.AdvanceReconWatermark(ticket);
         else
           {
            long newest = m_recon.NewestOwnClosingDeal();
            if(newest >= 0)
               m_recon.AdvanceReconWatermark(newest);
           }
        }
      if(event == "open" || (event == "close" && basketGone))
         m_ui.UploadScreenshot(id);
     }
  };
#endif
