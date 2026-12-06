// CommandDispatcher.mqh — Remote heartbeat command router extracted from
// XauAssistant.mq5 (execute, close_all, close_half, close_ticket, move_sl*,
// reset_brake). Keeps OnTimer() compact and focused on scheduling.
#ifndef XAU_COMMAND_DISPATCHER_MQH
#define XAU_COMMAND_DISPATCHER_MQH

#include <XauAssistant/RiskManager.mqh>
#include <XauAssistant/Strategy.mqh>
#include <XauAssistant/StrategyRegistry.mqh>
#include <XauAssistant/TradeManager.mqh>
#include <XauAssistant/UiApi.mqh>

class CCommandDispatcher
  {
private:
   static bool HandleExecute(long cmdId, string cmdDir,
                             bool allowLiveTrading, double fixedLots,
                             int entryMode, double atrVal,
                             CRiskManager &risk, CStrategyRegistry &registry,
                             CTradeManager &trades, CUiApi &ui)
     {
      if(!allowLiveTrading && AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL)
        {
         ui.PostProposalResult(cmdId, false, "live trading not allowed");
         return false;
        }
      string why = "";
      // newsOverride=true: an approved execute during a blackout is the owner's explicit decision
      if(!risk.CanEnter(why, true))
        {
         ui.PostProposalResult(cmdId, false, why);
         return false;
        }
      ENUM_SIGNAL dir = (cmdDir == "BUY") ? SIGNAL_BUY : SIGNAL_SELL;
      CStrategy *act = registry.Active();
      bool opened = false;
      if(atrVal > 0 && act != NULL)
         opened = trades.OnSignal(dir, atrVal, act.StopPrice(dir),
                                  (entryMode == 1), fixedLots,
                                  true, entryMode,
                                  act.RiskRatioMultiplier());
      bool ok = opened || trades.BasketDirection() == dir;
      ui.PostProposalResult(cmdId, ok, ok ? "opened" : "blocked by risk checks");
      return ok;
     }

   static void HandleResetBrake(long cmdId, CRiskManager &risk, CUiApi &ui)
     {
      double brakePct = risk.DailyLossUsedPct();
      if(brakePct < 70.0)
         ui.PostProposalResult(cmdId, false,
            StringFormat("brake at %.0f%% — nothing to reset", brakePct));
      else
        {
         risk.ResetDailyBrake();
         ui.PostProposalResult(cmdId, true,
            StringFormat("Brake reset for today — re-arms after another %.1f%%",
                         risk.MaxDailyLossPct()));
        }
     }

   static void HandleCloseTicket(long cmdId, string cmdDir, CTradeManager &trades, CUiApi &ui)
     {
      ulong tk = (ulong)StringToInteger(cmdDir);
      bool ok = false;
      if(tk > 0)
        {
         ok = trades.CloseTicket(tk);
         if(!ok)
           {
            for(int pi = PositionsTotal() - 1; pi >= 0; pi--)
              {
               if(PositionGetTicket(pi) == tk)
                 {
                  ok = trades.CloseTicket(tk);
                  break;
                 }
              }
           }
        }
      if(!ok && trades.OpenCount() == 1)
        {
         trades.CloseAll("remote exit fallback");
         ok = (trades.OpenCount() == 0);
        }
      ui.PostProposalResult(cmdId, ok, ok ? "position closed" : "position close failed");
     }

   static void HandleCloseAll(long cmdId, CTradeManager &trades, CUiApi &ui)
     {
      int before = trades.OpenCount();
      trades.CloseAll("remote exit");
      int left = trades.OpenCount();
      if(left == 0)
         ui.PostProposalResult(cmdId, true, "basket closed");
      else
         ui.PostProposalResult(cmdId, false,
            StringFormat("partial close - %d of %d legs still open (market closed?), retry shortly",
                         left, before));
     }

public:
   // Returns true if command was "execute" (caller may run CheckContinuousEntry if still flat)
   static bool Dispatch(string cmd, long cmdId, string cmdDir,
                        bool allowLiveTrading, double fixedLots,
                        int entryMode, double atrVal,
                        CRiskManager &risk, CStrategyRegistry &registry,
                        CTradeManager &trades, CUiApi &ui)
     {
      if(cmd == "execute" && (cmdDir == "BUY" || cmdDir == "SELL"))
        {
         HandleExecute(cmdId, cmdDir, allowLiveTrading, fixedLots, entryMode, atrVal,
                       risk, registry, trades, ui);
         return true;
        }
      if(cmd == "reset_brake")
        {
         HandleResetBrake(cmdId, risk, ui);
         return false;
        }
      if(cmd == "move_sl")
        {
         string detail = "";
         bool ok = trades.MoveStopsTight(detail);
         ui.PostProposalResult(cmdId, ok, detail);
         return false;
        }
      if(cmd == "move_sl_be")
        {
         string detail = "";
         bool ok = trades.MoveStopsBreakeven(detail);
         ui.PostProposalResult(cmdId, ok, detail);
         return false;
        }
      if(cmd == "move_sl_px")
        {
         string detail = "";
         bool ok = trades.MoveStopsToPrice(StringToDouble(cmdDir), detail);
         ui.PostProposalResult(cmdId, ok, detail);
         return false;
        }
      if(cmd == "close_half")
        {
         string detail = "";
         bool ok = trades.CloseHalf(detail);
         ui.PostProposalResult(cmdId, ok, detail);
         return false;
        }
      if(cmd == "close_ticket")
        {
         HandleCloseTicket(cmdId, cmdDir, trades, ui);
         return false;
        }
      if(cmd == "close_all")
        {
         HandleCloseAll(cmdId, trades, ui);
         return false;
        }
      return false;
     }
  };

#endif
