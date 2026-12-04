#ifndef XAU_ALERTS_MQH
#define XAU_ALERTS_MQH
#include <XauAssistant/Strategy.mqh>

class CAlerts
  {
private:
   bool m_enablePopup;
public:
   CAlerts(bool enablePopup = false) : m_enablePopup(enablePopup) {}
   void SetPopupEnabled(bool enable) { m_enablePopup = enable; }
   bool IsPopupEnabled() const { return m_enablePopup; }

   // Draws a subtle, non-colliding signal marker. Executed trades already get a crisp
   // directional arrow from TradeBoxes; refused signals get a small muted 'x' marker.
   void Draw(ENUM_SIGNAL sig, string grade, bool refused = false)
     {
      if(sig == SIGNAL_NONE) return;
      datetime bt = iTime(_Symbol, PERIOD_CURRENT, 0);
      if(bt <= 0) bt = TimeCurrent();
      string name = "xau_sig_" + (string)(long)bt;
      double barRange = iHigh(_Symbol, PERIOD_CURRENT, 0) - iLow(_Symbol, PERIOD_CURRENT, 0);
      if(barRange <= 0.0) barRange = 20 * _Point;
      double price = (sig == SIGNAL_BUY) ? (iLow(_Symbol, PERIOD_CURRENT, 0) - 0.8 * barRange)
                                         : (iHigh(_Symbol, PERIOD_CURRENT, 0) + 0.8 * barRange);
      int    code  = refused ? 251 : ((sig == SIGNAL_BUY) ? 233 : 234);
      color  clr   = refused ? C'148,163,184' : ((sig == SIGNAL_BUY) ? C'38,166,154' : C'239,83,80');
      ObjectDelete(0, name);
      if(ObjectCreate(0, name, OBJ_ARROW, 0, bt, price))
        {
         ObjectSetInteger(0, name, OBJPROP_ARROWCODE, code);
         ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
         ObjectSetString(0, name, OBJPROP_TOOLTIP, grade);
        }
     }
   void Notify(string text)
     {
      if(m_enablePopup) Alert(text);
      Print(text);
     }
  };
#endif
