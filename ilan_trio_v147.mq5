//+------------------------------------------------------------------+
//|                                               ilan_trio_v147.mq5 |
//|                                 MQL5 port of ilan_trio_v147.mq4  |
//|                      Copyright © 2011, MetaQuotes Software Corp. |
//|                                        http://www.metaquotes.net |
//+------------------------------------------------------------------+
//
// Original: Ilan-Trio V1.47.mq4 (Night, http://alfonius@yandex.ru)
//   Version: 2016-06-16 21:16 (mod4)
//   Dec 15 - 2011 -- Add Timer for Loop and print to screen
//   Sep 12 - 2016 -- exposed time frame for ilan1.5
//   Sep 16 - 2016 -- Bug fix: If OrderModify returns false, routine goes into
//                    infinite loop, causing EA to hang indefinitely
//
// PORTING NOTES (MQL4 -> MQL5)
// ---------------------------------------------------------------------------
// * REQUIRES A HEDGING ACCOUNT. This is a martingale grid: it holds several
//   simultaneous same-symbol positions. On a NETTING account MT5 merges them
//   into one net position and the whole averaging model breaks. OnInit()
//   hard-fails on netting rather than misbehave silently.
// * MQL4 "orders" became MQL5 "positions": OrdersTotal()/OrderSelect() are NOT
//   equivalent in MQL5 (there OrdersTotal() counts *pending* orders only), so
//   every trade loop uses PositionsTotal()/PositionGetTicket().
// * OpenNewTF_15 (60) and OpenNewTF_16 (1) are MINUTES in MQL4. MQL5 timeframe
//   constants are not minutes (PERIOD_H1 == 16385), so iTime(NULL,60,0) would
//   be invalid. MinutesToTimeframe() converts them.
// * iRSI() returns a handle in MQL5; the handle is created once in OnInit and
//   read with CopyBuffer().
// * There is no Bid/Ask/RefreshRates(); a MqlTick is refreshed via Tick().
// * OBJPROP_CORNER values differ between MQL4 and MQL5 (MQL4 1=upper-right,
//   MQL5 CORNER_RIGHT_UPPER==3). Named ENUM_BASE_CORNER constants are used so
//   the labels land where the original put them.
// * Volume is clamped to the symbol's min/max/step before sending. This is a
//   DELIBERATE ADDITION (MQL4 was more forgiving; MQL5 OrderSend hard-fails on
//   an off-step volume). It logs whenever it clamps.
//
// BEHAVIOUR PRESERVED FROM THE ORIGINAL, INCLUDING ITS QUIRKS - see the notes
// marked [QUIRK] through the file. None of these were "fixed" during the port.
//+------------------------------------------------------------------+
#property copyright "Copyright © 2011, MetaQuotes Software Corp."
#property link      "http://www.metaquotes.net"
#property version   "1.47"

#include <Trade\Trade.mqh>

CTrade   trade;

//--- General Settings ---------------------------------------------------------
input string t1                 = "General Settings";
input bool   DisplayOnScreenText= true;
input double Lots               = 0.10;   // Initial lot
input double LotExponent        = 1.85;   // Exponent at which next trade will multiply
input int    lotdecimal         = 2;      // 2 - microlot 0.01, 1 - mini lot 0.1, 0 - standard lot 1.0
input double PipStep            = 50.0;   // At what distance should next trade be taken
input bool   Turbo              = false;  // First 3 trades will be closer together
input bool   MarioTurbo         = true;   // Mario's adaptive turbo, fast in begining slower in the end
input int    MarioTurboFactor   = 5;      //
input bool   NewCycle           = true;   // Start new cycles (running will continue to run)
input bool   NewCycle15         = true;   // Start new cycles (running will continue to run)
input bool   NewCycle16         = true;   // Start new cycles (running will continue to run)
input bool   NewCycleHiLo       = true;   // Start new cycles (running will continue to run)
input int    PeriodRSI          = 5;      // 1=M1,2=M5,3=M15,4=M30,5=H1,6=H4,7=D1,8=W1,9=MN1,0=Current chart
input bool   MM                 = false;  // MM - money management
input double TakeProfit         = 100.0;  // points to take profit (average price plus/minus this value)

ENUM_TIMEFRAMES PerRSI;                   // RSI timeframe (resolved from PeriodRSI)
double MaxLots           = 10;            // Max allowed lot as start
bool   UseEquityStop     = false;         // Use equity stop
double TotalEquityRisk   = 20.0;          // Max allowed equity risk (trades will close at this level)
bool   UseTrailingStop   = false;         // Use trailing stop
double TrailStart        = 100.0;         // Trailing start
double TrailStop         = 10.0;          // Trailing stop
double slip              = 5.0;           // Slippage

double RuntimeLots;                       // == MQL4's mutable `Lots` (input vars are read-only in MQL5)

//--- Ilan_Hilo_RSI ------------------------------------------------------------
input string t3                  = "Settings EA Ilan_Hilo";
input int    MaxTrades_Hilo      = 10;    // max simultaneously open orders
input double Stoploss_Hilo       = 500.0; // These parameters DO work!!
input int    MagicNumber_Hilo    = 11111;

double Lots_Hilo;
int    OnScreenDelay = 0;
int    ord_Hilo;
bool   UseTimeOut_Hilo         = false;
double MaxTradeOpenHours_Hilo  = 48.0;
double PipStep_Hilo;
double PriceTarget_Hilo, StartEquity_Hilo, BuyTarget_Hilo, SellTarget_Hilo, Balans, Sredstva;
double AveragePrice_Hilo, SellLimit_Hilo, BuyLimit_Hilo;
double LastBuyPrice_Hilo, LastSellPrice_Hilo, Spread_Hilo;
bool   flag_Hilo;
string EAName_Hilo = "Ilan_HiLo_RSI";
datetime timeprev_Hilo = 0, expiration_Hilo = 0;
int    NumOfTrades_Hilo = 0;
double iLots_Hilo;
int    cnt_Hilo = 0, total_Hilo;
double Stopper_Hilo = 0.0;
bool   TradeNow_Hilo = false, LongTrade_Hilo = false, ShortTrade_Hilo = false;
long   ticket_Hilo;
bool   NewOrdersPlaced_Hilo = false;
double AccountEquityHighAmt_Hilo, PrevEquity_Hilo;

//--- ILAN 1.5 -----------------------------------------------------------------
input string t4                 = "Settings EA Ilan 1.5";
input int    MaxTrades_15       = 10;
input int    OpenNewTF_15       = 60;     // MINUTES. When 1.5 activates, unless trades already running
input int    TimeFrameCloseValue= 0;      // 1=M1,2=M5,3=M15,4=M30,5=H1,6=H4,7=D1,8=W1,9=MN1,0=Current chart
input double Stoploss_15        = 500.0;  // These parameters do NOT work!!
input int    g_magic_176_15     = 12324;

double Lots_15;
int    ord_15;
bool   UseTimeOut_15        = false;
double MaxTradeOpenHours_15 = 48.0;
double PipStep_15;
double g_price_180_15, gd_188_15, gd_unused_196_15, gd_unused_204_15, g_price_212_15;
double g_bid_220_15, g_ask_228_15, gd_236_15, gd_244_15, Spread_15;
bool   gi_268_15;
string gs_ilan_272_15 = "Ilan 1.5";
datetime gi_280_15 = 0;
datetime gi_284_15 = 0;
int    gi_288_15 = 0;
double gd_292_15;
int    g_pos_300_15 = 0;
int    gi_304_15;
double gd_308_15 = 0.0;
bool   gi_316_15 = false, gi_320_15 = false, gi_324_15 = false;
long   gi_328_15;
bool   gi_332_15 = false;
datetime time_15 = 1;

//--- ILAN 1.6 -----------------------------------------------------------------
input string t5              = "Settings EA Ilan 1.6";
input int    MaxTrades_16    = 10;
input double Stoploss_16     = 500.0;     // These parameters do NOT work!!
input int    g_magic_176_16  = 16794;

int    OpenNewTF_16 = 1;                  // MINUTES
double Lots_16;
int    ord_16;
bool   UseTimeOut_16        = false;
double MaxTradeOpenHours_16 = 48.0;
double PipStep_16;
double g_price_180_16, gd_188_16, gd_unused_196_16, gd_unused_204_16, g_price_212_16;
double g_bid_220_16, g_ask_228_16, gd_236_16, gd_244_16, Spread_16;
bool   gi_268_16;
string gs_ilan_272_16 = "Ilan 1.6";
datetime gi_280_16 = 0;
datetime gi_284_16 = 0;
int    gi_288_16 = 0;
double gd_292_16;
int    g_pos_300_16 = 0;
int    gi_304_16;
double gd_308_16 = 0.0;
bool   gi_316_16 = false, gi_320_16 = false, gi_324_16 = false;
long   gi_328_16;
bool   gi_332_16 = false;
datetime time_16 = 1;

//--- misc ---------------------------------------------------------------------
string txt, txt1;
string txt2 = "";
string txt3 = "";
color  col = clrForestGreen;
datetime lastcheck;
uint   begin, endt, maxloop, current;

int    rsiHandle = INVALID_HANDLE;
MqlTick tk;

//+------------------------------------------------------------------+
//| Shared low-level primitives (language layer only)                 |
//+------------------------------------------------------------------+

//--- refresh the cached tick; replaces MQL4 RefreshRates()/Bid/Ask
bool Tick()
  {
   return SymbolInfoTick(_Symbol, tk);
  }
double Bid_() { return tk.bid; }
double Ask_() { return tk.ask; }

//--- MQL4 timeframe integers are MINUTES; MQL5 uses ENUM_TIMEFRAMES.
ENUM_TIMEFRAMES MinutesToTimeframe(const int minutes)
  {
   switch(minutes)
     {
      case 0:      return((ENUM_TIMEFRAMES)Period());
      case 1:      return(PERIOD_M1);
      case 2:      return(PERIOD_M2);
      case 3:      return(PERIOD_M3);
      case 4:      return(PERIOD_M4);
      case 5:      return(PERIOD_M5);
      case 6:      return(PERIOD_M6);
      case 10:     return(PERIOD_M10);
      case 12:     return(PERIOD_M12);
      case 15:     return(PERIOD_M15);
      case 20:     return(PERIOD_M20);
      case 30:     return(PERIOD_M30);
      case 60:     return(PERIOD_H1);
      case 120:    return(PERIOD_H2);
      case 180:    return(PERIOD_H3);
      case 240:    return(PERIOD_H4);
      case 360:    return(PERIOD_H6);
      case 480:    return(PERIOD_H8);
      case 720:    return(PERIOD_H12);
      case 1440:   return(PERIOD_D1);
      case 10080:  return(PERIOD_W1);
      case 43200:  return(PERIOD_MN1);
     }
   Print("MinutesToTimeframe: unsupported minutes=", minutes, ", falling back to current chart period");
   return((ENUM_TIMEFRAMES)Period());
  }

ENUM_TIMEFRAMES SelectorToTimeframe(const int sel)
  {
   switch(sel)
     {
      case 1: return(PERIOD_M1);
      case 2: return(PERIOD_M5);
      case 3: return(PERIOD_M15);
      case 4: return(PERIOD_M30);
      case 5: return(PERIOD_H1);
      case 6: return(PERIOD_H4);
      case 7: return(PERIOD_D1);
      case 8: return(PERIOD_W1);
      case 9: return(PERIOD_MN1);
     }
   return((ENUM_TIMEFRAMES)Period());  // 0 == current chart
  }

//--- select position #i and confirm it belongs to this symbol+magic
bool SelectPos(const int i, const long magic, ulong &ticket)
  {
   ticket = PositionGetTicket(i);
   if(ticket == 0)
      return(false);
   if(PositionGetString(POSITION_SYMBOL) != _Symbol)
      return(false);
   if(PositionGetInteger(POSITION_MAGIC) != magic)
      return(false);
   return(true);
  }

int CountTradesByMagic(const long magic)
  {
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tkt;
      if(!SelectPos(i, magic, tkt))
         continue;
      long tp = PositionGetInteger(POSITION_TYPE);
      if(tp == POSITION_TYPE_BUY || tp == POSITION_TYPE_SELL)
         count++;
     }
   return(count);
  }

void CloseAllByMagic(const long magic)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tkt;
      if(!SelectPos(i, magic, tkt))
         continue;
      long tp = PositionGetInteger(POSITION_TYPE);
      if(tp == POSITION_TYPE_BUY || tp == POSITION_TYPE_SELL)
        {
         trade.SetExpertMagicNumber(magic);
         if(!trade.PositionClose(tkt))
            Print("PositionClose failed, ticket=", tkt, " retcode=", trade.ResultRetcode(),
                  " ", trade.ResultRetcodeDescription());
        }
     }
   Sleep(1000);   // [QUIRK] original slept 1s inside the close loop
  }

double CalculateProfitByMagic(const long magic)
  {
   double profit = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tkt;
      if(!SelectPos(i, magic, tkt))
         continue;
      long tp = PositionGetInteger(POSITION_TYPE);
      if(tp == POSITION_TYPE_BUY || tp == POSITION_TYPE_SELL)
         profit += PositionGetDouble(POSITION_PROFIT);   // gross, as MQL4 OrderProfit()
     }
   return(profit);
  }

//--- [QUIRK] the original returns an UNINITIALISED local when nothing matches
//--- (MQL4 zero-inits, so it yielded 0.0). Explicitly 0.0 here to match.
double FindLastPrice(const long magic, const ENUM_POSITION_TYPE wanted)
  {
   double oldorderopenprice = 0.0;
   ulong  ticketnumber = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tkt;
      if(!SelectPos(i, magic, tkt))
         continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) != wanted)
         continue;
      if(tkt > ticketnumber)
        {
         oldorderopenprice = PositionGetDouble(POSITION_PRICE_OPEN);
         ticketnumber = tkt;
        }
     }
   return(oldorderopenprice);
  }

//--- Volume hygiene: DELIBERATE ADDITION, see header note.
//--- IMPORTANT DESIGN CHOICE: this rounds to the broker's volume STEP (MQL5
//--- hard-fails on an off-step volume where MQL4 was forgiving), but it
//--- deliberately REFUSES - returns -1 - when the requested size is outside
//--- [VOLUME_MIN, VOLUME_MAX]. It does NOT clamp into range.
//--- Rationale: on the `else` paths of the 1.5/1.6 new-cycle blocks the
//--- original reuses a stale `gd_292_*` (see [QUIRK] there), which can be a
//--- late-martingale lot such as 0.10*1.85^7. The MQL4 original sent that,
//--- got an invalid-volume error, saw ticket<0 and placed NO trade. Clamping
//--- to VOLUME_MAX would instead execute a position the strategy never chose,
//--- on a martingale grid. Refusing reproduces the original outcome.
double NormalizeVolume(double vol)
  {
   double vmin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double vmax  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double vstep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double orig  = vol;

   if(vstep > 0.0)
      vol = MathRound(vol / vstep) * vstep;
   int vdigits = (vstep > 0.0) ? (int)MathMax(0, MathCeil(-MathLog10(vstep))) : 2;
   vol = NormalizeDouble(vol, vdigits);

   if(vol < vmin || vol > vmax)
     {
      Print("NormalizeVolume: REFUSING out-of-range volume ", DoubleToString(orig, 8),
            " (rounded ", DoubleToString(vol, 8), "); allowed [", vmin, ", ", vmax,
            "] step=", vstep, ". No order sent - this matches the MQL4 original, ",
            "which received an invalid-volume error and placed no trade.");
      return(-1.0);
     }
   if(MathAbs(vol - orig) > 1e-12)
      Print("NormalizeVolume: rounded to step ", DoubleToString(orig, 8), " -> ",
            DoubleToString(vol, 8), " (step=", vstep, ")");
   return(vol);
  }

//--- MQL4 stop/take helpers (all call sites pass 0, so these return 0)
double StopLong (double price, int stop) { return(stop == 0 ? 0.0 : price - stop * _Point); }
double StopShort(double price, int stop) { return(stop == 0 ? 0.0 : price + stop * _Point); }
double TakeLong (double price, int stop) { return(stop == 0 ? 0.0 : price + stop * _Point); }
double TakeShort(double price, int stop) { return(stop == 0 ? 0.0 : price - stop * _Point); }

//--- replaces OpenPendingOrder_Hilo/_15/_16 (all three were identical
//--- modulo variable names). pType: 0 = BUY, 1 = SELL.
long OpenMarketOrder(const int pType, double pLots, const int pSlippage,
                     const int sl_points, const int tp_points,
                     const string pComment, const long pMagic)
  {
   //--- [QUIRK] the original used 100 retries with Sleep(5000) between them,
   //--- i.e. a single OpenPendingOrder call could block for ~8 minutes inside
   //--- the tick handler. Preserved verbatim; lower it if that is not wanted.
   int  NumberOfTries = 100;
   long ticket = -1;

   pLots = NormalizeVolume(pLots);
   if(pLots < 0.0)
      return(-1);          // out-of-range volume: refuse, as MQL4 effectively did
   trade.SetExpertMagicNumber(pMagic);
   trade.SetDeviationInPoints((ulong)pSlippage);

   for(int c = 0; c < NumberOfTries; c++)
     {
      if(!Tick())
        {
         Sleep(200);
         continue;
        }
      bool ok = false;
      if(pType == 0)
        {
         double price = NormalizeDouble(Ask_(), _Digits);
         ok = trade.Buy(pLots, _Symbol, price,
                        NormalizeDouble(StopLong(Bid_(), sl_points), _Digits),
                        NormalizeDouble(TakeLong(Ask_(), tp_points), _Digits),
                        pComment);
        }
      else
        {
         double price = NormalizeDouble(Bid_(), _Digits);
         ok = trade.Sell(pLots, _Symbol, price,
                         NormalizeDouble(StopShort(Ask_(), sl_points), _Digits),
                         NormalizeDouble(TakeShort(Bid_(), tp_points), _Digits),
                         pComment);
        }

      uint rc = trade.ResultRetcode();
      if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED ||
                rc == TRADE_RETCODE_DONE_PARTIAL))
        {
         ticket = (long)trade.ResultOrder();
         if(ticket == 0)
            ticket = (long)trade.ResultDeal();
         break;
        }

      // retry only on the transient conditions the MQL4 version retried on
      if(!(rc == TRADE_RETCODE_REQUOTE   || rc == TRADE_RETCODE_PRICE_OFF ||
           rc == TRADE_RETCODE_PRICE_CHANGED || rc == TRADE_RETCODE_TIMEOUT ||
           rc == TRADE_RETCODE_CONNECTION))
        {
         Print("OrderSend failed (no retry): retcode=", rc, " ", trade.ResultRetcodeDescription());
         break;
        }
      Print("OrderSend busy/requote (retry ", c + 1, "/", NumberOfTries, "): retcode=", rc);
      Sleep(5000);
     }
   return(ticket);
  }

//--- set the common TP (and leave SL untouched) on every position of a magic.
//--- Keeps the 10-try retry loop added by the 2016-09-16 fix.
//--- NOTE: MQL4's OrderModify took a price argument (AveragePrice); MQL5's
//--- PositionModify does not - for an open position that argument was a no-op
//--- in MQL4 too, so nothing is lost.
void ApplyTakeProfit(const long magic, const double priceTarget, const string tag)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tkt;
      if(!SelectPos(i, magic, tkt))
         continue;
      double curSL = PositionGetDouble(POSITION_SL);
      int NumberOfTries = 10;
      for(int k = 0; k < NumberOfTries; k++)
        {
         trade.SetExpertMagicNumber(magic);
         bool res = trade.PositionModify(tkt, curSL, NormalizeDouble(priceTarget, _Digits));
         if(res)
            break;
         Print("Error in PositionModify ", tag, ". retcode=", trade.ResultRetcode(),
               " ", trade.ResultRetcodeDescription());
         Sleep(500);
         Tick();
        }
     }
  }

//--- TrailingAlls_Hilo/_15/_16 were identical modulo names.
//--- [QUIRK] `profit` is an int in the original => the point distance is
//--- truncated toward zero. Preserved.
//--- [QUIRK] the original's inner guard was `(OrderSymbol()==Symbol() ||
//--- OrderMagicNumber()==magic)` - an OR where AND was meant. It is dead code
//--- because the preceding `continue` already filters both. Not reproduced,
//--- because SelectPos() applies the correct AND filter; behaviour is identical.
void TrailingAlls(const long magic, const int pType, const int stop, const double AvgPrice)
  {
   if(stop == 0)
      return;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tkt;
      if(!SelectPos(i, magic, tkt))
         continue;
      if(!Tick())
         continue;
      long   ptype = PositionGetInteger(POSITION_TYPE);
      double stoptrade = PositionGetDouble(POSITION_SL);
      double curTP     = PositionGetDouble(POSITION_TP);
      double stopcal;
      int    profit;

      if(ptype == POSITION_TYPE_BUY)
        {
         profit = (int)NormalizeDouble((Bid_() - AvgPrice) / _Point, 0);
         if(profit < pType)
            continue;
         stopcal = Bid_() - stop * _Point;
         if(stoptrade == 0.0 || (stoptrade != 0.0 && stopcal > stoptrade))
           {
            trade.SetExpertMagicNumber(magic);
            trade.PositionModify(tkt, NormalizeDouble(stopcal, _Digits), curTP);
           }
        }
      if(ptype == POSITION_TYPE_SELL)
        {
         profit = (int)NormalizeDouble((AvgPrice - Ask_()) / _Point, 0);
         if(profit < pType)
            continue;
         stopcal = Ask_() + stop * _Point;
         if(stoptrade == 0.0 || (stoptrade != 0.0 && stopcal < stoptrade))
           {
            trade.SetExpertMagicNumber(magic);
            trade.PositionModify(tkt, NormalizeDouble(stopcal, _Digits), curTP);
           }
        }
      Sleep(1000);   // [QUIRK] preserved from the original
     }
  }

//--- [QUIRK] AccountEquityHigh_* logic is odd in the original (the else branch
//--- overwrites the running high with current equity). Preserved verbatim.
double AccountEquityHighGeneric(const long magic, double &highAmt, double &prevEquity)
  {
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(CountTradesByMagic(magic) == 0)
      highAmt = eq;
   if(highAmt < prevEquity)
      highAmt = prevEquity;
   else
      highAmt = eq;
   prevEquity = eq;
   return(highAmt);
  }

double AccountEquityHigh_Hilo() { return(AccountEquityHighGeneric(MagicNumber_Hilo, AccountEquityHighAmt_Hilo, PrevEquity_Hilo)); }

double AccountEquityHighAmt_15, PrevEquity_15;
double AccountEquityHigh_15()   { return(AccountEquityHighGeneric(g_magic_176_15, AccountEquityHighAmt_15, PrevEquity_15)); }

double AccountEquityHighAmt_16, PrevEquity_16;
double AccountEquityHigh_16()   { return(AccountEquityHighGeneric(g_magic_176_16, AccountEquityHighAmt_16, PrevEquity_16)); }

//--- thin named wrappers so the strategy blocks below read 1:1 with the original
int    CountTrades_Hilo()        { return(CountTradesByMagic(MagicNumber_Hilo)); }
int    CountTrades_15()          { return(CountTradesByMagic(g_magic_176_15)); }
int    CountTrades_16()          { return(CountTradesByMagic(g_magic_176_16)); }
void   CloseThisSymbolAll_Hilo() { CloseAllByMagic(MagicNumber_Hilo); }
void   CloseThisSymbolAll_15()   { CloseAllByMagic(g_magic_176_15); }
void   CloseThisSymbolAll_16()   { CloseAllByMagic(g_magic_176_16); }
double CalculateProfit_Hilo()    { return(CalculateProfitByMagic(MagicNumber_Hilo)); }
double CalculateProfit_15()      { return(CalculateProfitByMagic(g_magic_176_15)); }
double CalculateProfit_16()      { return(CalculateProfitByMagic(g_magic_176_16)); }
double FindLastBuyPrice_Hilo()   { return(FindLastPrice(MagicNumber_Hilo, POSITION_TYPE_BUY)); }
double FindLastSellPrice_Hilo()  { return(FindLastPrice(MagicNumber_Hilo, POSITION_TYPE_SELL)); }
double FindLastBuyPrice_15()     { return(FindLastPrice(g_magic_176_15, POSITION_TYPE_BUY)); }
double FindLastSellPrice_15()    { return(FindLastPrice(g_magic_176_15, POSITION_TYPE_SELL)); }
double FindLastBuyPrice_16()     { return(FindLastPrice(g_magic_176_16, POSITION_TYPE_BUY)); }
double FindLastSellPrice_16()    { return(FindLastPrice(g_magic_176_16, POSITION_TYPE_SELL)); }

//--- [QUIRK] CountTotalLots() in the original filters by NEITHER symbol NOR
//--- magic - it sums every position on the account. Preserved.
double CountTotalLots()
  {
   double d_countlot = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tkt = PositionGetTicket(i);
      if(tkt == 0)
         continue;
      long tp = PositionGetInteger(POSITION_TYPE);
      if(tp == POSITION_TYPE_BUY || tp == POSITION_TYPE_SELL)
         d_countlot += PositionGetDouble(POSITION_VOLUME);
     }
   return(d_countlot);
  }

//--- average open price + total volume for a magic
void AveragePriceOf(const long magic, double &avgPrice, double &lotSum)
  {
   avgPrice = 0;
   lotSum   = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tkt;
      if(!SelectPos(i, magic, tkt))
         continue;
      long tp = PositionGetInteger(POSITION_TYPE);
      if(tp == POSITION_TYPE_BUY || tp == POSITION_TYPE_SELL)
        {
         avgPrice += PositionGetDouble(POSITION_PRICE_OPEN) * PositionGetDouble(POSITION_VOLUME);
         lotSum   += PositionGetDouble(POSITION_VOLUME);
        }
     }
  }

//--- does a magic currently hold a BUY / SELL? (replaces the break-out loops)
void DirectionOf(const long magic, bool &isLong, bool &isShort)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tkt;
      if(!SelectPos(i, magic, tkt))
         continue;
      long tp = PositionGetInteger(POSITION_TYPE);
      if(tp == POSITION_TYPE_BUY)  { isLong = true;  isShort = false; return; }
      if(tp == POSITION_TYPE_SELL) { isLong = false; isShort = true;  return; }
     }
  }

double RSI1()
  {
   double buf[];
   if(rsiHandle == INVALID_HANDLE)
      return(EMPTY_VALUE);
   if(CopyBuffer(rsiHandle, 0, 1, 1, buf) != 1)
      return(EMPTY_VALUE);
   return(buf[0]);
  }

//+------------------------------------------------------------------+
//| OnInit                                                            |
//+------------------------------------------------------------------+
int OnInit()
  {
   //--- hedging is mandatory for a martingale grid
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
     {
      Print("FATAL: this EA requires a HEDGING account. It opens multiple ",
            "simultaneous same-symbol positions; a netting account would merge ",
            "them and break the averaging logic.");
      return(INIT_FAILED);
     }

   //--- original init(): refuse Turbo and MarioTurbo together
   if(Turbo == true && MarioTurbo == true)
     {
      Print("FATAL: Turbo and MarioTurbo cannot both be enabled.");
      return(INIT_FAILED);
     }

   long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   Spread_Hilo = spread * _Point;
   Spread_15   = spread * _Point;
   Spread_16   = spread * _Point;

   PerRSI = SelectorToTimeframe(PeriodRSI);

   rsiHandle = iRSI(_Symbol, PerRSI, 14, PRICE_CLOSE);
   if(rsiHandle == INVALID_HANDLE)
     {
      Print("FATAL: iRSI handle creation failed, error=", GetLastError());
      return(INIT_FAILED);
     }

   RuntimeLots = Lots;
   if(RuntimeLots > MaxLots)
      RuntimeLots = MaxLots;

   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints((ulong)slip);
   trade.SetAsyncMode(false);

   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
//| OnDeinit                                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   ObjectDelete(0, "Lable");
   ObjectDelete(0, "Lable1");
   ObjectDelete(0, "Lable2");
   ObjectDelete(0, "Lable3");
   ObjectDelete(0, "pipHiLo");
   ObjectDelete(0, "pip15");
   ObjectDelete(0, "pip16");
   Comment("");
   if(rsiHandle != INVALID_HANDLE)
      IndicatorRelease(rsiHandle);
  }

//--- helper for the on-chart labels
void MakeLabel(const string name, const ENUM_BASE_CORNER corner,
               const int x, const int y, const string text,
               const int fontsize, const string font, const color clr)
  {
   ObjectDelete(0, name);
   ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_CORNER, corner);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetString (0, name, OBJPROP_TEXT, text);
   ObjectSetString (0, name, OBJPROP_FONT, font);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fontsize);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
  }

//+------------------------------------------------------------------+
//| OnTick  (was start())                                             |
//+------------------------------------------------------------------+
void OnTick()
  {
   begin = GetTickCount();

   if(!Tick())
      return;

   if(RuntimeLots > MaxLots)
      RuntimeLots = MaxLots;   // lot ceiling

   //================= on-screen text ==============================
   if(DisplayOnScreenText)
     {
      if(OnScreenDelay >= 100)
        {
         Comment(""
                 + "\n"
                 + "Ilan-Trio V 1.47 mod 4"
                 + "\n"
                 + "________________________________"
                 + "\n"
                 + "Broker:         " + AccountInfoString(ACCOUNT_COMPANY)
                 + "\n"
                 + "LOOP Speed  " + (string)maxloop
                 + "\n"
                 + "________________________________"
                 + "\n"
                 + "Owner:             " + AccountInfoString(ACCOUNT_NAME)
                 + "\n"
                 + "Acc number        " + (string)AccountInfoInteger(ACCOUNT_LOGIN)
                 + "\n"
                 + "Acc currency  :   " + AccountInfoString(ACCOUNT_CURRENCY)
                 + "\n"
                 + "_______________________________"
                 + "\n"
                 + "Open trades Ilan_Hilo: " + (string)CountTrades_Hilo()
                 + "\n"
                 + "Open trades Ilan_1.5 : " + (string)CountTrades_15()
                 + "\n"
                 + "Open trades Ilan_1.6 : " + (string)CountTrades_16()
                 + "\n"
                 + "Total trades         : " + (string)PositionsTotal()
                 + "\n"
                 + "Total lots           : " + DoubleToString(CountTotalLots(), 2)
                 + "\n"
                 + "_______________________________"
                 + "\n"
                 + "Balance              : " + DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE), 2)
                 + "\n"
                 + "Equity               : " + DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY), 2)
                 + "\n"
                 + "Margin:            " + DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN), 2)
                 + "\n"
                 + "Profit:            " + DoubleToString(AccountInfoDouble(ACCOUNT_PROFIT), 2)
                 + "\n"
                 + "_______________________________");

         Balans   = NormalizeDouble(AccountInfoDouble(ACCOUNT_BALANCE), 2);
         Sredstva = NormalizeDouble(AccountInfoDouble(ACCOUNT_EQUITY), 2);
         if(Sredstva >= Balans / 6 * 5)                                col = clrDodgerBlue;
         if(Sredstva >= Balans / 6 * 4 && Sredstva < Balans / 6 * 5)   col = clrDeepSkyBlue;
         if(Sredstva >= Balans / 6 * 3 && Sredstva < Balans / 6 * 4)   col = clrGold;
         if(Sredstva >= Balans / 6 * 2 && Sredstva < Balans / 6 * 3)   col = clrOrangeRed;
         if(Sredstva >= Balans / 6     && Sredstva < Balans / 6 * 2)   col = clrCrimson;
         if(Sredstva <  Balans / 5)                                    col = clrRed;

         //--- MQL4 corner 3 (lower-right) -> MQL5 CORNER_RIGHT_LOWER
         txt2 = DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE), 2);
         MakeLabel("Lable2", CORNER_RIGHT_LOWER, 153, 31,
                   "Balance     " + txt2, 16, "Times New Roman", clrDodgerBlue);

         txt3 = DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY), 2);
         MakeLabel("Lable3", CORNER_RIGHT_LOWER, 153, 11,
                   "Equity     " + txt3, 16, "Times New Roman", col);

         //--- MQL4 corner 1 (upper-right) -> MQL5 CORNER_RIGHT_UPPER
         MakeLabel("pipHiLo", CORNER_RIGHT_UPPER, 20, 20,
                   "PipStepHilo " + (string)PipStep_Hilo, 12, "Times New Roman", clrGold);
         MakeLabel("pip15",   CORNER_RIGHT_UPPER, 20, 40,
                   "PipStep15    " + (string)PipStep_15, 12, "Times New Roman", clrGold);
         MakeLabel("pip16",   CORNER_RIGHT_UPPER, 20, 60,
                   "PipStep16   " + (string)PipStep_16, 12, "Times New Roman", clrGold);

         OnScreenDelay = 0;
        }
      else
        {
         OnScreenDelay += 1;
        }
     }

   //=======================================================================//
   //                 Ilan_Hilo_RSI                                         //
   //=======================================================================//
     {
      double PrevCl_Hilo;
      double CurrCl_Hilo;
      double l_iclose_8;
      double l_iclose_16;

      double LotExponent_Hilo    = LotExponent;
      int    lotdecimal_Hilo     = lotdecimal;
      double TakeProfit_Hilo     = TakeProfit;
      bool   UseEquityStop_Hilo  = UseEquityStop;
      double TotalEquityRisk_Hilo= TotalEquityRisk;
      bool   UseTrailingStop_Hilo= UseTrailingStop;
      double TrailStart_Hilo     = TrailStart;
      double TrailStop_Hilo      = TrailStop;
      double slip_Hilo           = slip;

      ord_Hilo = CountTrades_Hilo();
      if(Turbo)
        {
         if(ord_Hilo == 1) PipStep_Hilo = PipStep / 3;
         if(ord_Hilo == 2) PipStep_Hilo = PipStep / 3 * 2;
         if(ord_Hilo >= 3) PipStep_Hilo = PipStep;
        }
      else
         PipStep_Hilo = PipStep;

      if(MarioTurbo)
         PipStep_Hilo = NormalizeDouble(PipStep * ord_Hilo / MarioTurboFactor, 0);

      //--- money management
      if(MM == true)
        {
         if(MathCeil(AccountInfoDouble(ACCOUNT_BALANCE)) < 2000)
            Lots_Hilo = RuntimeLots;
         else
            Lots_Hilo = 0.00001 * MathCeil(AccountInfoDouble(ACCOUNT_BALANCE));
        }
      else
         Lots_Hilo = RuntimeLots;

      if(UseTrailingStop_Hilo)
         TrailingAlls(MagicNumber_Hilo, (int)TrailStart_Hilo, (int)TrailStop_Hilo, AveragePrice_Hilo);

      if(UseTimeOut_Hilo)
        {
         if(TimeCurrent() >= expiration_Hilo)
           {
            CloseThisSymbolAll_Hilo();
            Print("Closed All due_Hilo to TimeOut");
           }
        }

      datetime t0 = iTime(_Symbol, _Period, 0);
      if(timeprev_Hilo == t0)
         return;
      timeprev_Hilo = t0;

      double CurrentPairProfit_Hilo = CalculateProfit_Hilo();
      if(UseEquityStop_Hilo)
        {
         if(CurrentPairProfit_Hilo < 0.0 &&
            MathAbs(CurrentPairProfit_Hilo) > TotalEquityRisk_Hilo / 100.0 * AccountEquityHigh_Hilo())
           {
            CloseThisSymbolAll_Hilo();
            Print("Closed All due_Hilo to Stop Out");
            NewOrdersPlaced_Hilo = false;
           }
        }

      total_Hilo = CountTrades_Hilo();
      if(total_Hilo == 0)
         flag_Hilo = false;

      DirectionOf(MagicNumber_Hilo, LongTrade_Hilo, ShortTrade_Hilo);

      if(total_Hilo > 0 && total_Hilo < MaxTrades_Hilo)
        {
         Tick();
         LastBuyPrice_Hilo  = FindLastBuyPrice_Hilo();
         LastSellPrice_Hilo = FindLastSellPrice_Hilo();
         if(LongTrade_Hilo  && LastBuyPrice_Hilo - Ask_() >= PipStep_Hilo * _Point) TradeNow_Hilo = true;
         if(ShortTrade_Hilo && Bid_() - LastSellPrice_Hilo >= PipStep_Hilo * _Point) TradeNow_Hilo = true;
        }

      if(total_Hilo < 1)
        {
         ShortTrade_Hilo = false;
         LongTrade_Hilo  = false;
         TradeNow_Hilo   = true;
         StartEquity_Hilo = AccountInfoDouble(ACCOUNT_EQUITY);
        }

      if(TradeNow_Hilo)
        {
         LastBuyPrice_Hilo  = FindLastBuyPrice_Hilo();
         LastSellPrice_Hilo = FindLastSellPrice_Hilo();
         if(ShortTrade_Hilo)
           {
            NumOfTrades_Hilo = total_Hilo;
            iLots_Hilo = NormalizeDouble(Lots_Hilo * MathPow(LotExponent_Hilo, NumOfTrades_Hilo), lotdecimal_Hilo);
            Tick();
            ticket_Hilo = OpenMarketOrder(1, iLots_Hilo, (int)slip_Hilo, 0, 0,
                                          EAName_Hilo + "-" + (string)NumOfTrades_Hilo, MagicNumber_Hilo);
            if(ticket_Hilo < 0)
              {
               Print("Error: ", GetLastError());
               return;
              }
            LastSellPrice_Hilo = FindLastSellPrice_Hilo();
            TradeNow_Hilo = false;
            NewOrdersPlaced_Hilo = true;
           }
         else
           {
            if(LongTrade_Hilo)
              {
               NumOfTrades_Hilo = total_Hilo;
               iLots_Hilo = NormalizeDouble(Lots_Hilo * MathPow(LotExponent_Hilo, NumOfTrades_Hilo), lotdecimal_Hilo);
               ticket_Hilo = OpenMarketOrder(0, iLots_Hilo, (int)slip_Hilo, 0, 0,
                                             EAName_Hilo + "-" + (string)NumOfTrades_Hilo, MagicNumber_Hilo);
               if(ticket_Hilo < 0)
                 {
                  Print("Error: ", GetLastError());
                  return;
                 }
               LastBuyPrice_Hilo = FindLastBuyPrice_Hilo();
               TradeNow_Hilo = false;
               NewOrdersPlaced_Hilo = true;
              }
           }
        }

      if(TradeNow_Hilo && total_Hilo < 1)
        {
         PrevCl_Hilo = iHigh(_Symbol, (ENUM_TIMEFRAMES)Period(), 1);
         CurrCl_Hilo = iLow (_Symbol, (ENUM_TIMEFRAMES)Period(), 2);
         SellLimit_Hilo = NormalizeDouble(Bid_(), _Digits);
         BuyLimit_Hilo  = NormalizeDouble(Ask_(), _Digits);
         if(!ShortTrade_Hilo && !LongTrade_Hilo)
           {
            NumOfTrades_Hilo = total_Hilo;
            iLots_Hilo = NormalizeDouble(Lots_Hilo * MathPow(LotExponent_Hilo, NumOfTrades_Hilo), lotdecimal_Hilo);

            double rsi = RSI1();
            // no RSI yet (early ticks / history not ready) -> skip only this
            // entry, do not abandon the 1.5 and 1.6 blocks for the whole tick
            if(NewCycle && NewCycleHiLo && rsi != EMPTY_VALUE)
              {
               if(PrevCl_Hilo > CurrCl_Hilo)
                 {
                  if(rsi > 30.0)
                    {
                     ticket_Hilo = OpenMarketOrder(1, iLots_Hilo, (int)slip_Hilo, 0, 0,
                                                   EAName_Hilo + "-" + (string)NumOfTrades_Hilo, MagicNumber_Hilo);
                     if(ticket_Hilo < 0)
                       {
                        Print("Error: ", GetLastError());
                        return;
                       }
                     LastBuyPrice_Hilo = FindLastBuyPrice_Hilo();
                     NewOrdersPlaced_Hilo = true;
                    }
                 }
               else
                 {
                  if(rsi < 70.0)
                    {
                     ticket_Hilo = OpenMarketOrder(0, iLots_Hilo, (int)slip_Hilo, 0, 0,
                                                   EAName_Hilo + "-" + (string)NumOfTrades_Hilo, MagicNumber_Hilo);
                     if(ticket_Hilo < 0)
                       {
                        Print("Error: ", GetLastError());
                        return;
                       }
                     LastSellPrice_Hilo = FindLastSellPrice_Hilo();
                     NewOrdersPlaced_Hilo = true;
                    }
                 }
              }
            if(ticket_Hilo > 0)
               expiration_Hilo = TimeCurrent() + (int)(60.0 * (60.0 * MaxTradeOpenHours_Hilo));
            TradeNow_Hilo = false;
           }
        }

      total_Hilo = CountTrades_Hilo();
      double Count_Hilo = 0;
      AveragePriceOf(MagicNumber_Hilo, AveragePrice_Hilo, Count_Hilo);
      if(total_Hilo > 0 && Count_Hilo > 0)
         AveragePrice_Hilo = NormalizeDouble(AveragePrice_Hilo / Count_Hilo, _Digits);

      if(NewOrdersPlaced_Hilo)
        {
         for(int i = PositionsTotal() - 1; i >= 0; i--)
           {
            ulong tkt;
            if(!SelectPos(i, MagicNumber_Hilo, tkt))
               continue;
            long tp = PositionGetInteger(POSITION_TYPE);
            if(tp == POSITION_TYPE_BUY)
              {
               PriceTarget_Hilo = AveragePrice_Hilo + TakeProfit_Hilo * _Point;
               BuyTarget_Hilo   = PriceTarget_Hilo;
               Stopper_Hilo     = AveragePrice_Hilo - Stoploss_Hilo * _Point;
               flag_Hilo = true;
              }
            if(tp == POSITION_TYPE_SELL)
              {
               PriceTarget_Hilo = AveragePrice_Hilo - TakeProfit_Hilo * _Point;
               SellTarget_Hilo  = PriceTarget_Hilo;
               Stopper_Hilo     = AveragePrice_Hilo + Stoploss_Hilo * _Point;
               flag_Hilo = true;
              }
           }
        }

      if(NewOrdersPlaced_Hilo)
        {
         if(flag_Hilo == true)
           {
            ApplyTakeProfit(MagicNumber_Hilo, PriceTarget_Hilo, "HiLo");
            NewOrdersPlaced_Hilo = false;
           }
        }

      //========================================================================//
      //                       Ilan 1.5                                         //
      //========================================================================//
      double LotExponent_15     = LotExponent;
      int    lotdecimal_15      = lotdecimal;
      double TakeProfit_15      = TakeProfit;
      bool   UseEquityStop_15   = UseEquityStop;
      double TotalEquityRisk_15 = TotalEquityRisk;
      bool   UseTrailingStop_15 = UseTrailingStop;
      double TrailStart_15      = TrailStart;
      double TrailStop_15       = TrailStop;
      double slip_15            = slip;

      ENUM_TIMEFRAMES _TimeFrameCloseValue = SelectorToTimeframe(TimeFrameCloseValue);

      ord_15 = CountTrades_15();
      if(Turbo)
        {
         if(ord_15 == 1) PipStep_15 = PipStep / 3;
         if(ord_15 == 2) PipStep_15 = PipStep / 3 * 2;
         if(ord_15 >= 3) PipStep_15 = PipStep;
        }
      else
         PipStep_15 = PipStep;

      if(MarioTurbo)
         PipStep_15 = NormalizeDouble(PipStep * ord_15 / MarioTurboFactor, 0);

      if(MM == true)
        {
         if(MathCeil(AccountInfoDouble(ACCOUNT_BALANCE)) < 2000)
            Lots_15 = RuntimeLots;
         else
            Lots_15 = 0.00001 * MathCeil(AccountInfoDouble(ACCOUNT_BALANCE));
        }
      else
         Lots_15 = RuntimeLots;

      if(UseTrailingStop_15)
         TrailingAlls(g_magic_176_15, (int)TrailStart_15, (int)TrailStop_15, g_price_212_15);

      if(UseTimeOut_15)
        {
         if(TimeCurrent() >= gi_284_15)
           {
            CloseThisSymbolAll_15();
            Print("Closed All due to TimeOut");
           }
        }

      if(gi_280_15 != iTime(_Symbol, _Period, 0))
        {
         gi_280_15 = iTime(_Symbol, _Period, 0);
         double ld_0_15 = CalculateProfit_15();
         if(UseEquityStop_15)
           {
            if(ld_0_15 < 0.0 &&
               MathAbs(ld_0_15) > TotalEquityRisk_15 / 100.0 * AccountEquityHigh_15())
              {
               CloseThisSymbolAll_15();
               Print("Closed All due to Stop Out");
               gi_332_15 = false;
              }
           }

         gi_304_15 = CountTrades_15();
         if(gi_304_15 == 0)
            gi_268_15 = false;

         DirectionOf(g_magic_176_15, gi_320_15, gi_324_15);

         if(gi_304_15 > 0 && gi_304_15 < MaxTrades_15)
           {
            Tick();
            gd_236_15 = FindLastBuyPrice_15();
            gd_244_15 = FindLastSellPrice_15();
            if(gi_320_15 && gd_236_15 - Ask_() >= PipStep_15 * _Point) gi_316_15 = true;
            if(gi_324_15 && Bid_() - gd_244_15 >= PipStep_15 * _Point) gi_316_15 = true;
           }

         if(gi_304_15 < 1)
           {
            gi_324_15 = false;
            gi_320_15 = false;
            gi_316_15 = true;
            gd_188_15 = AccountInfoDouble(ACCOUNT_EQUITY);
           }

         if(gi_316_15)
           {
            gd_236_15 = FindLastBuyPrice_15();
            gd_244_15 = FindLastSellPrice_15();
            if(gi_324_15)
              {
               gi_288_15 = gi_304_15;
               gd_292_15 = NormalizeDouble(Lots_15 * MathPow(LotExponent_15, gi_288_15), lotdecimal_15);
               Tick();
               gi_328_15 = OpenMarketOrder(1, gd_292_15, (int)slip_15, 0, 0,
                                           gs_ilan_272_15 + "-" + (string)gi_288_15, g_magic_176_15);
               if(gi_328_15 < 0)
                 {
                  Print("Error: ", GetLastError());
                  return;
                 }
               gd_244_15 = FindLastSellPrice_15();
               gi_316_15 = false;
               gi_332_15 = true;
              }
            else
              {
               if(gi_320_15)
                 {
                  gi_288_15 = gi_304_15;
                  gd_292_15 = NormalizeDouble(Lots_15 * MathPow(LotExponent_15, gi_288_15), lotdecimal_15);
                  gi_328_15 = OpenMarketOrder(0, gd_292_15, (int)slip_15, 0, 0,
                                              gs_ilan_272_15 + "-" + (string)gi_288_15, g_magic_176_15);
                  if(gi_328_15 < 0)
                    {
                     Print("Error: ", GetLastError());
                     return;
                    }
                  gd_236_15 = FindLastBuyPrice_15();
                  gi_316_15 = false;
                  gi_332_15 = true;
                 }
              }
           }
        }

      //--- new-cycle entry for 1.5. NOTE the timeframe is MINUTES in the original.
      if(time_15 != iTime(_Symbol, MinutesToTimeframe(OpenNewTF_15), 0))
        {
         int totals_15 = PositionsTotal();
         int orders_15 = 0;
         for(int total_15 = totals_15; total_15 >= 1; total_15--)
           {
            ulong tkt;
            if(!SelectPos(total_15 - 1, g_magic_176_15, tkt))
               continue;
            orders_15++;
           }

         if(totals_15 == 0 || orders_15 < 1)
           {
            l_iclose_8  = iClose(_Symbol, _TimeFrameCloseValue, 2);
            l_iclose_16 = iClose(_Symbol, _TimeFrameCloseValue, 1);
            g_bid_220_15 = NormalizeDouble(Bid_(), _Digits);
            g_ask_228_15 = NormalizeDouble(Ask_(), _Digits);

            // STRUCTURE NOTE: in the original the `else` below binds to
            // `if (!gi_324_15 && !gi_320_15)` (verified by brace depth, NOT by
            // the misleading comment on that line). Preserved exactly.
            if(!gi_324_15 && !gi_320_15)
              {
               gi_288_15 = gi_304_15;
               gd_292_15 = NormalizeDouble(Lots_15 * MathPow(LotExponent, gi_288_15), lotdecimal_15);
               if(l_iclose_8 > l_iclose_16)
                 {
                  if(NewCycle && NewCycle15)
                    {
                     gi_328_15 = OpenMarketOrder(1, gd_292_15, (int)slip_15, 0, 0,
                                                 gs_ilan_272_15 + "-" + (string)gi_288_15, g_magic_176_15);
                     if(gi_328_15 < 0)
                       {
                        Print("Error: ", GetLastError());
                        return;
                       }
                     gd_236_15 = FindLastBuyPrice_15();
                     gi_332_15 = true;
                    }
                 }
              }
            else
              {
               // [QUIRK] gd_292_15 is NOT recomputed on this path in the
               // original - it carries the value from a previous pass.
               if(NewCycle && NewCycle15)
                 {
                  gi_328_15 = OpenMarketOrder(0, gd_292_15, (int)slip_15, 0, 0,
                                              gs_ilan_272_15 + "-" + (string)gi_288_15, g_magic_176_15);
                  if(gi_328_15 < 0)
                    {
                     Print("Error: ", GetLastError());
                     return;
                    }
                  gd_244_15 = FindLastSellPrice_15();
                  gi_332_15 = true;
                 }
              }
            if(gi_328_15 > 0)
               gi_284_15 = TimeCurrent() + (int)(60.0 * (60.0 * MaxTradeOpenHours_15));
            gi_316_15 = false;
           }
         time_15 = iTime(_Symbol, MinutesToTimeframe(OpenNewTF_15), 0);
        }

      gi_304_15 = CountTrades_15();
      double ld_24_15 = 0;
      AveragePriceOf(g_magic_176_15, g_price_212_15, ld_24_15);
      if(gi_304_15 > 0 && ld_24_15 > 0)
         g_price_212_15 = NormalizeDouble(g_price_212_15 / ld_24_15, _Digits);

      if(gi_332_15)
        {
         for(int i = PositionsTotal() - 1; i >= 0; i--)
           {
            ulong tkt;
            if(!SelectPos(i, g_magic_176_15, tkt))
               continue;
            long tp = PositionGetInteger(POSITION_TYPE);
            if(tp == POSITION_TYPE_BUY)
              {
               g_price_180_15   = g_price_212_15 + TakeProfit_15 * _Point;
               gd_unused_196_15 = g_price_180_15;
               gd_308_15        = g_price_212_15 - Stoploss_15 * _Point;
               gi_268_15 = true;
              }
            if(tp == POSITION_TYPE_SELL)
              {
               g_price_180_15   = g_price_212_15 - TakeProfit_15 * _Point;
               gd_unused_204_15 = g_price_180_15;
               gd_308_15        = g_price_212_15 + Stoploss_15 * _Point;
               gi_268_15 = true;
              }
           }
        }

      if(gi_332_15)
        {
         if(gi_268_15 == true)
           {
            ApplyTakeProfit(g_magic_176_15, g_price_180_15, "1.5");
            gi_332_15 = false;
           }
        }

      //========================================================================//
      //                       Ilan 1.6                                         //
      //========================================================================//
      double LotExponent_16     = LotExponent;
      int    lotdecimal_16      = lotdecimal;
      double TakeProfit_16      = TakeProfit;
      bool   UseEquityStop_16   = UseEquityStop;
      double TotalEquityRisk_16 = TotalEquityRisk;
      bool   UseTrailingStop_16 = UseTrailingStop;
      double TrailStart_16      = TrailStart;
      double TrailStop_16       = TrailStop;
      double slip_16            = slip;

      ord_16 = CountTrades_16();
      if(Turbo)
        {
         if(ord_16 == 1) PipStep_16 = PipStep / 3;
         if(ord_16 == 2) PipStep_16 = PipStep / 3 * 2;
         if(ord_16 >= 3) PipStep_16 = PipStep;
        }
      else
         PipStep_16 = PipStep;

      if(MarioTurbo)
         PipStep_16 = NormalizeDouble(PipStep * ord_16 / MarioTurboFactor, 0);

      if(MM == true)
        {
         if(MathCeil(AccountInfoDouble(ACCOUNT_BALANCE)) < 2000)
            Lots_16 = RuntimeLots;
         else
            Lots_16 = 0.00001 * MathCeil(AccountInfoDouble(ACCOUNT_BALANCE));
        }
      else
         Lots_16 = RuntimeLots;

      if(UseTrailingStop_16)
         TrailingAlls(g_magic_176_16, (int)TrailStart_16, (int)TrailStop_16, g_price_212_16);

      if(UseTimeOut_16)
        {
         if(TimeCurrent() >= gi_284_16)
           {
            CloseThisSymbolAll_16();
            Print("Closed All due to TimeOut");
           }
        }

      if(gi_280_16 != iTime(_Symbol, _Period, 0))
        {
         gi_280_16 = iTime(_Symbol, _Period, 0);
         double ld_0_16 = CalculateProfit_16();
         if(UseEquityStop_16)
           {
            if(ld_0_16 < 0.0 &&
               MathAbs(ld_0_16) > TotalEquityRisk_16 / 100.0 * AccountEquityHigh_16())
              {
               CloseThisSymbolAll_16();
               Print("Closed All due to Stop Out");
               gi_332_16 = false;
              }
           }

         gi_304_16 = CountTrades_16();
         if(gi_304_16 == 0)
            gi_268_16 = false;

         DirectionOf(g_magic_176_16, gi_320_16, gi_324_16);

         if(gi_304_16 > 0 && gi_304_16 < MaxTrades_16)
           {
            Tick();
            gd_236_16 = FindLastBuyPrice_16();
            gd_244_16 = FindLastSellPrice_16();
            if(gi_320_16 && gd_236_16 - Ask_() >= PipStep_16 * _Point) gi_316_16 = true;
            if(gi_324_16 && Bid_() - gd_244_16 >= PipStep_16 * _Point) gi_316_16 = true;
           }

         if(gi_304_16 < 1)
           {
            gi_324_16 = false;
            gi_320_16 = false;
            gi_316_16 = true;
            gd_188_16 = AccountInfoDouble(ACCOUNT_EQUITY);
           }

         if(gi_316_16)
           {
            gd_236_16 = FindLastBuyPrice_16();
            gd_244_16 = FindLastSellPrice_16();
            if(gi_324_16)
              {
               gi_288_16 = gi_304_16;
               gd_292_16 = NormalizeDouble(Lots_16 * MathPow(LotExponent_16, gi_288_16), lotdecimal_16);
               Tick();
               gi_328_16 = OpenMarketOrder(1, gd_292_16, (int)slip_16, 0, 0,
                                           gs_ilan_272_16 + "-" + (string)gi_288_16, g_magic_176_16);
               if(gi_328_16 < 0)
                 {
                  Print("Error: ", GetLastError());
                  return;
                 }
               gd_244_16 = FindLastSellPrice_16();
               gi_316_16 = false;
               gi_332_16 = true;
              }
            else
              {
               if(gi_320_16)
                 {
                  gi_288_16 = gi_304_16;
                  gd_292_16 = NormalizeDouble(Lots_16 * MathPow(LotExponent_16, gi_288_16), lotdecimal_16);
                  gi_328_16 = OpenMarketOrder(0, gd_292_16, (int)slip_16, 0, 0,
                                              gs_ilan_272_16 + "-" + (string)gi_288_16, g_magic_176_16);
                  if(gi_328_16 < 0)
                    {
                     Print("Error: ", GetLastError());
                     return;
                    }
                  gd_236_16 = FindLastBuyPrice_16();
                  gi_316_16 = false;
                  gi_332_16 = true;
                 }
              }
           }
        }

      //--- new-cycle entry for 1.6.
      //--- STRUCTURE NOTE: this block is NOT the same shape as 1.5 (verified by
      //--- brace depth). Here the `else` binds to the CLOSE COMPARISON, the
      //--- NewCycle guard wraps BOTH branches, both branches carry an RSI
      //--- filter, and the timeframe used for iClose is the CURRENT chart
      //--- period (hardcoded 0), not TimeFrameCloseValue. All preserved.
      if(time_16 != iTime(_Symbol, MinutesToTimeframe(OpenNewTF_16), 0))
        {
         int totals_16 = PositionsTotal();
         int orders_16 = 0;
         for(int total_16 = totals_16; total_16 >= 1; total_16--)
           {
            ulong tkt;
            if(!SelectPos(total_16 - 1, g_magic_176_16, tkt))
               continue;
            orders_16++;
           }

         if(totals_16 == 0 || orders_16 < 1)
           {
            l_iclose_8  = iClose(_Symbol, (ENUM_TIMEFRAMES)Period(), 2);
            l_iclose_16 = iClose(_Symbol, (ENUM_TIMEFRAMES)Period(), 1);
            g_bid_220_16 = NormalizeDouble(Bid_(), _Digits);
            g_ask_228_16 = NormalizeDouble(Ask_(), _Digits);

            if(!gi_324_16 && !gi_320_16)
              {
               gi_288_16 = gi_304_16;
               gd_292_16 = NormalizeDouble(Lots_16 * MathPow(LotExponent_16, gi_288_16), lotdecimal_16);
               double rsi16 = RSI1();
               // no RSI yet -> skip this entry only (see the 1.5/HiLo note)
               if(NewCycle && NewCycle16 && rsi16 != EMPTY_VALUE)
                 {
                  if(l_iclose_8 > l_iclose_16)
                    {
                     if(rsi16 > 30.0)
                       {
                        gi_328_16 = OpenMarketOrder(1, gd_292_16, (int)slip_16, 0, 0,
                                                    gs_ilan_272_16 + "-" + (string)gi_288_16, g_magic_176_16);
                        if(gi_328_16 < 0)
                          {
                           Print("Error: ", GetLastError());
                           return;
                          }
                        gd_236_16 = FindLastBuyPrice_16();
                        gi_332_16 = true;
                       }
                    }
                  else
                    {
                     if(rsi16 < 70.0)
                       {
                        gi_328_16 = OpenMarketOrder(0, gd_292_16, (int)slip_16, 0, 0,
                                                    gs_ilan_272_16 + "-" + (string)gi_288_16, g_magic_176_16);
                        if(gi_328_16 < 0)
                          {
                           Print("Error: ", GetLastError());
                           return;
                          }
                        gd_244_16 = FindLastSellPrice_16();
                        gi_332_16 = true;
                       }
                    }
                 }
               if(gi_328_16 > 0)
                  gi_284_16 = TimeCurrent() + (int)(60.0 * (60.0 * MaxTradeOpenHours_16));
               gi_316_16 = false;
              }
           }
         time_16 = iTime(_Symbol, MinutesToTimeframe(OpenNewTF_16), 0);
        }

      gi_304_16 = CountTrades_16();
      double ld_24_16 = 0;
      AveragePriceOf(g_magic_176_16, g_price_212_16, ld_24_16);
      if(gi_304_16 > 0 && ld_24_16 > 0)
         g_price_212_16 = NormalizeDouble(g_price_212_16 / ld_24_16, _Digits);

      if(gi_332_16)
        {
         for(int i = PositionsTotal() - 1; i >= 0; i--)
           {
            ulong tkt;
            if(!SelectPos(i, g_magic_176_16, tkt))
               continue;
            long tp = PositionGetInteger(POSITION_TYPE);
            if(tp == POSITION_TYPE_BUY)
              {
               g_price_180_16   = g_price_212_16 + TakeProfit_16 * _Point;
               gd_unused_196_16 = g_price_180_16;
               gd_308_16        = g_price_212_16 - Stoploss_16 * _Point;
               gi_268_16 = true;
              }
            if(tp == POSITION_TYPE_SELL)
              {
               g_price_180_16   = g_price_212_16 - TakeProfit_16 * _Point;
               gd_unused_204_16 = g_price_180_16;
               gd_308_16        = g_price_212_16 + Stoploss_16 * _Point;
               gi_268_16 = true;
              }
           }
        }

      if(gi_332_16)
        {
         if(gi_268_16 == true)
           {
            ApplyTakeProfit(g_magic_176_16, g_price_180_16, "1.6");
            gi_332_16 = false;
           }
        }
     }

   //=============================  END OF TICK FUNCTION
   endt = GetTickCount();
   if(endt - begin > 0)
     {
      current = (endt - begin);
      if(maxloop < current)
         maxloop = (endt - begin);
     }
  }
//+------------------------------------------------------------------+
