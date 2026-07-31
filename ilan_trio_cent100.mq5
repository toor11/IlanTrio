//+------------------------------------------------------------------+
//|                                            ilan_trio_cent100.mq5 |
//|      Capital-protected variant of ilan_trio_v147.mq5 for a small |
//|                                      (~$100) CENT trading account |
//|                      Copyright © 2011, MetaQuotes Software Corp. |
//|                                        http://www.metaquotes.net |
//+------------------------------------------------------------------+
//
// WHAT THIS IS
// ---------------------------------------------------------------------------
// ilan_trio_v147.mq5 is a faithful MQL5 port of a 2011 martingale grid EA. It
// has NO working risk controls: no stop loss on any position, every protection
// switch hardcoded off and not even exposed as an input, and what risk logic
// does exist sits below a once-per-bar gate so it can only react at bar open.
// Meanwhile take-profit is written onto the position and executed broker-side,
// tick-accurate. In other words: the profit side is precise and always on, the
// risk side is coarse and switched off.
//
// This file keeps the original trading logic byte-for-byte identical and bolts
// a risk layer on top of it. It is intended for a ~$100 CENT account.
//
// See README.md for setup instructions and the numbers behind the defaults.
//
// THE RISK LAYER (all additions are marked  //=== RISK ===)
// ---------------------------------------------------------------------------
//  * RiskGuard()  - runs at the top of OnTick, ABOVE the once-per-bar gate, so
//                   it evaluates on every tick. Tracks an account equity peak,
//                   and on breach of MaxAccountDrawdownPct it latches a halt,
//                   closes every basket, and returns out of OnTick.
//  * Halt latch   - persisted in a GlobalVariable, so restarting the terminal
//                   cannot silently resume trading after a trip.
//  * Daily limit  - MaxDailyLossPct against a restart-proof balance snapshot.
//  * Pre-trade vetoes in OpenMarketOrder (the single funnel every entry uses):
//                   halt, per-trade lot cap, total-lots cap, margin level,
//                   free margin, and spread.
//  * OnInit gate  - reconstructs the CLAMPED lot ladder from the actual symbol
//                   contract specs and refuses to start (INIT_FAILED) unless a
//                   configurable pip buffer remains between the cost of a full
//                   grid and the drawdown budget.
//
// WHAT IT DOES NOT DO
// ---------------------------------------------------------------------------
// A martingale's edge IS the absence of a stop. A hard basket stop converts
// "wins most of the time, occasionally catastrophic" into "wins less often,
// loses a bounded amount regularly". This is a different strategy from the
// original and will not reproduce the original's backtest.
//
// These controls bound the EXPECTED failure modes. They cannot bound a weekend
// gap straight through the grid, a broker stop-out at a worse level than ours,
// or slippage in a flash move. Treat the deposit as money you can lose.
//
// ORIGINAL PORT NOTES FOLLOW.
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

//=== RISK ===  capital-protection layer (not present in ilan_trio_v147.mq5)
input string tR                   = "=== RISK / CAPITAL PROTECTION ===";
input double MaxAccountDrawdownPct= 20.0;  // Basket stop: close ALL and halt at this % drawdown from equity peak
input double MaxDailyLossPct      = 10.0;  // Halt until the next server day after losing this % of the day's opening balance
input double MaxLotPerTrade       = 0.20;  // Hard cap on each martingale rung (0 = uncapped)
input double MaxTotalLots         = 2.00;  // Refuse to open beyond this total volume on THIS symbol (0 = uncapped)
input double MinMarginLevelPct    = 300.0; // Refuse to open below this margin level (0 = no check)
input int    MaxSpreadPoints      = 30;    // Refuse to open when spread exceeds this, in points (0 = no check)
input double MinPipBufferAfterGrid= 100.0; // OnInit refuses to start unless this many pips of room remain past a full grid
input bool   HaltOnTrip           = true;  // Keep the halt latched until manually reset (recommended)

//=== RISK ===  promoted from hardcoded globals so they are settable in the terminal
input bool   UseEquityStop     = true;    // Per-grid equity stop (bar-gated; the basket stop above is the real backstop)
input double TotalEquityRisk   = 20.0;    // Per-grid equity risk %
input double MaxLots           = 10;      // Max allowed lot as start
input double slip              = 5.0;     // Slippage, points
input bool   UseTimeOut_Hilo   = true;    // Close the HiLo basket after MaxTradeOpenHours_Hilo
input double MaxTradeOpenHours_Hilo = 48.0;
input bool   UseTimeOut_15     = false;
input double MaxTradeOpenHours_15   = 48.0;
input bool   UseTimeOut_16     = false;
input double MaxTradeOpenHours_16   = 48.0;

ENUM_TIMEFRAMES PerRSI;                   // RSI timeframe (resolved from PeriodRSI)
//=== RISK === UseTrailingStop is DELIBERATELY left hardcoded false and NOT an input.
//=== RISK === Enabling it opens an untested path through TrailingAlls() that writes SL
//=== RISK === on live positions, with Sleep(1000) per position and an int-truncated
//=== RISK === distance. The basket stop supersedes it.
bool   UseTrailingStop   = false;         // Use trailing stop  (do not enable)
double TrailStart        = 100.0;         // Trailing start
double TrailStop         = 10.0;          // Trailing stop

double RuntimeLots;                       // == MQL4's mutable `Lots` (input vars are read-only in MQL5)

//--- Ilan_Hilo_RSI ------------------------------------------------------------
input string t3                  = "Settings EA Ilan_Hilo";
input int    MaxTrades_Hilo      = 10;    // max simultaneously open orders
input double Stoploss_Hilo       = 500.0; // These parameters DO work!!
input int    MagicNumber_Hilo    = 11111;

double Lots_Hilo;
int    OnScreenDelay = 0;
int    ord_Hilo;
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

//=== RISK =====================================================================
//===          Capital-protection layer (not in ilan_trio_v147.mq5)          ===
//=== RISK =====================================================================

#define HALT_NONE      0
#define HALT_DRAWDOWN  1
#define HALT_DAILY     2

//--- GlobalVariables survive a terminal restart, so a trip cannot be cleared by
//--- simply restarting MT5. Keyed per symbol so two charts do not fight.
string HaltVar()     { return("ILANCENT_HALT_"     + _Symbol); }
string DayStampVar() { return("ILANCENT_DAYSTAMP_" + _Symbol); }
string DayOpenVar()  { return("ILANCENT_DAYOPEN_"  + _Symbol); }
string PeakVar()     { return("ILANCENT_PEAK_"     + _Symbol); }

string g_haltText = "";

int HaltKind()
  {
   if(!GlobalVariableCheck(HaltVar()))
      return(HALT_NONE);
   return((int)GlobalVariableGet(HaltVar()));
  }
bool IsHalted() { return(HaltKind() != HALT_NONE); }

void SetHalt(const int kind, const string reason)
  {
   g_haltText = reason;
   if(HaltOnTrip)
      GlobalVariableSet(HaltVar(), (double)kind);
   Print("=== RISK HALT === ", reason,
         HaltOnTrip ? ". Latched - no new positions until manually reset."
                    : ". Not latched (HaltOnTrip=false).");
  }

void ClearHalt()
  {
   if(GlobalVariableCheck(HaltVar()))
      GlobalVariableDel(HaltVar());
   g_haltText = "";
  }

//--- Total open volume on THIS symbol, all magics.
//--- Deliberately NOT CountTotalLots(): that one filters by neither symbol nor magic
//--- (a preserved quirk of the original), so an unrelated EA or a manual trade on the
//--- account would silently eat this EA's budget while the log blamed the lot cap.
double SymbolOpenLots()
  {
   double v = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tkt = PositionGetTicket(i);
      if(tkt == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;
      long tp = PositionGetInteger(POSITION_TYPE);
      if(tp == POSITION_TYPE_BUY || tp == POSITION_TYPE_SELL)
         v += PositionGetDouble(POSITION_VOLUME);
     }
   return(v);
  }

//--- Account-currency value of one pip for one lot, from the symbol's real contract
//--- specs. This is what makes the EA cent-account aware without being told.
double PipValuePerLot()
  {
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize <= 0.0)
      return(0.0);
   double pip = (_Digits == 3 || _Digits == 5) ? 10 * _Point : _Point;
   return(tickValue * (pip / tickSize));
  }

void CloseEverything()
  {
   CloseAllByMagic(MagicNumber_Hilo);
   CloseAllByMagic(g_magic_176_15);
   CloseAllByMagic(g_magic_176_16);
  }

//--- grid spacing in POINTS between rung n-1 and rung n, mirroring the live logic
double RungStepPoints(const int n)
  {
   if(MarioTurbo)
      return(MathRound(PipStep * n / MarioTurboFactor));
   if(Turbo)
     {
      if(n == 1) return(PipStep / 3.0);
      if(n == 2) return(PipStep / 3.0 * 2.0);
      return(PipStep);
     }
   return(PipStep);
  }

//--- rung lot after the per-trade cap and the broker's volume step
double RungLot(const int n)
  {
   double v = RuntimeLots * MathPow(LotExponent, n);
   if(MaxLotPerTrade > 0.0)
      v = MathMin(v, MaxLotPerTrade);
   double vstep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double vmin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   if(vstep > 0.0)
      v = MathRound(v / vstep) * vstep;
   return(MathMax(v, vmin));
  }

//--- Worst-case cost of one full grid, and the exposure left holding afterwards.
void ProjectGrid(const int maxTrades, double &fullGridLoss, double &cumLots)
  {
   double pipVal = PipValuePerLot();
   double lvl[];  ArrayResize(lvl, maxTrades);
   double lot[];  ArrayResize(lot, maxTrades);
   double span = 0.0;
   for(int n = 0; n < maxTrades; n++)
     {
      if(n > 0)
         span += RungStepPoints(n) * _Point;
      lvl[n] = span;
      lot[n] = RungLot(n);
     }
   double pip = (_Digits == 3 || _Digits == 5) ? 10 * _Point : _Point;
   fullGridLoss = 0.0;
   cumLots      = 0.0;
   int last = maxTrades - 1;
   for(int i = 0; i <= last; i++)
     {
      fullGridLoss += lot[i] * ((lvl[last] - lvl[i]) / pip) * pipVal;
      cumLots      += lot[i];
     }
  }

//=== RISK === Runs at the TOP of OnTick, ABOVE the once-per-bar gate, so it evaluates
//=== RISK === on every tick. Returns true when trading is halted for this tick, in which
//=== RISK === case OnTick MUST return immediately.
double g_equityPeak = 0.0;

//--- reset the drawdown reference to the present. Used whenever a halt is released,
//--- otherwise the stale peak would re-trip the stop on the very next tick and the EA
//--- could never resume.
void RebaseEquityPeak(const double eq)
  {
   g_equityPeak = eq;
   GlobalVariableSet(PeakVar(), g_equityPeak);
   PrintFormat("=== RISK === drawdown reference rebased to %.2f", eq);
  }

bool g_wasHalted = false;

bool RiskGuard()
  {
   double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);

   //--- restart-proof daily baseline: a mid-day restart must not hand the EA a fresh budget
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   double stamp = dt.year * 10000.0 + dt.mon * 100.0 + dt.day;
   if(!GlobalVariableCheck(DayStampVar()) || GlobalVariableGet(DayStampVar()) != stamp)
     {
      GlobalVariableSet(DayStampVar(), stamp);
      GlobalVariableSet(DayOpenVar(), bal);
      if(HaltKind() == HALT_DAILY)      // a new day releases ONLY the daily halt
        {
         ClearHalt();
         Print("=== RISK === new server day: daily-loss halt released.");
        }
     }
   double dayOpen = GlobalVariableGet(DayOpenVar());

   //--- equity peak, persisted so a restart does not reset the drawdown reference
   if(GlobalVariableCheck(PeakVar()))
      g_equityPeak = GlobalVariableGet(PeakVar());
   if(g_equityPeak <= 0.0 || eq > g_equityPeak)
     {
      g_equityPeak = eq;
      GlobalVariableSet(PeakVar(), g_equityPeak);
     }

   //--- halt released (new server day, or the user deleted the latch): rebase the peak,
   //--- otherwise the old high would immediately re-trip the stop and the EA would be
   //--- stuck halted forever with no way back.
   bool halted = IsHalted();
   if(g_wasHalted && !halted)
      RebaseEquityPeak(eq);
   g_wasHalted = halted;

   if(halted)
      return(true);

   //--- basket stop: the real backstop
   if(MaxAccountDrawdownPct > 0.0 && g_equityPeak > 0.0)
     {
      double ddPct = (g_equityPeak - eq) / g_equityPeak * 100.0;
      if(ddPct >= MaxAccountDrawdownPct)
        {
         //--- Latch BEFORE closing. CloseAllByMagic() contains a preserved Sleep(1000),
         //--- and if the close partially fails the OpenMarketOrder veto must already be
         //--- active so the same tick cannot reopen what was just flattened.
         SetHalt(HALT_DRAWDOWN,
                 StringFormat("drawdown %.2f%% >= %.2f%% (peak %.2f, equity %.2f)",
                              ddPct, MaxAccountDrawdownPct, g_equityPeak, eq));
         CloseEverything();
         //--- when not latching, rebase so the EA can resume instead of being wedged
         //--- against a peak it can never climb back to
         if(!HaltOnTrip)
            RebaseEquityPeak(AccountInfoDouble(ACCOUNT_EQUITY));
         else
            g_wasHalted = true;
         return(true);
        }
     }

   //--- daily loss limit
   if(MaxDailyLossPct > 0.0 && dayOpen > 0.0)
     {
      double dayLoss = (dayOpen - eq) / dayOpen * 100.0;
      if(dayLoss >= MaxDailyLossPct)
        {
         SetHalt(HALT_DAILY,
                 StringFormat("daily loss %.2f%% >= %.2f%% (day open %.2f, equity %.2f)",
                              dayLoss, MaxDailyLossPct, dayOpen, eq));
         CloseEverything();
         if(!HaltOnTrip)
            RebaseEquityPeak(AccountInfoDouble(ACCOUNT_EQUITY));
         else
            g_wasHalted = true;
         return(true);
        }
     }
   return(false);
  }

//=== RISK === Pre-trade vetoes. Called from OpenMarketOrder - the single funnel that
//=== RISK === every one of the entry call sites already passes through, so no call site
//=== RISK === needed changing. Returns false to refuse the trade.
bool PreTradeChecksPass(double &pLots)
  {
   if(IsHalted())
     {
      Print("RISK veto: halted (", g_haltText, ")");
      return(false);
     }

   if(MaxLotPerTrade > 0.0 && pLots > MaxLotPerTrade)
     {
      Print("RISK: clamping lot ", DoubleToString(pLots, 2), " -> ",
            DoubleToString(MaxLotPerTrade, 2), " (MaxLotPerTrade)");
      pLots = MaxLotPerTrade;
     }

   if(MaxTotalLots > 0.0)
     {
      double open = SymbolOpenLots();
      if(open + pLots > MaxTotalLots)
        {
         Print("RISK veto: total lots ", DoubleToString(open, 2), " + ",
               DoubleToString(pLots, 2), " would exceed MaxTotalLots ",
               DoubleToString(MaxTotalLots, 2));
         return(false);
        }
     }

   if(MinMarginLevelPct > 0.0)
     {
      double lvl = AccountInfoDouble(ACCOUNT_MARGIN_LEVEL);
      //--- margin level is 0 when nothing is open; that is not a breach
      if(lvl > 0.0 && lvl < MinMarginLevelPct)
        {
         Print("RISK veto: margin level ", DoubleToString(lvl, 1), "% < ",
               DoubleToString(MinMarginLevelPct, 1), "%");
         return(false);
        }
     }

   if(MaxSpreadPoints > 0)
     {
      long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
      if(spread > MaxSpreadPoints)
        {
         Print("RISK veto: spread ", spread, " > MaxSpreadPoints ", MaxSpreadPoints);
         return(false);
        }
     }
   return(true);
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

   //=== RISK === all pre-trade vetoes live here, before anything is sent
   if(!PreTradeChecksPass(pLots))
      return(-1);

   pLots = NormalizeVolume(pLots);
   if(pLots < 0.0)
      return(-1);          // out-of-range volume: refuse, as MQL4 effectively did

   //=== RISK === free-margin check for THIS order specifically
   if(!Tick())
      return(-1);
   double needed = 0.0;
   ENUM_ORDER_TYPE otype = (pType == 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double refPrice = (pType == 0) ? Ask_() : Bid_();
   if(OrderCalcMargin(otype, _Symbol, pLots, refPrice, needed))
     {
      double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      if(needed > freeMargin)
        {
         Print("RISK veto: margin required ", DoubleToString(needed, 2),
               " > free margin ", DoubleToString(freeMargin, 2));
         return(-1);
        }
     }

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
//=== RISK === CHANGED: returns success instead of void.
//=== RISK === In ilan_trio_v147.mq5 this was void and the callers cleared their
//=== RISK === "orders placed" flag unconditionally. If all 10 retries failed, the TP was
//=== RISK === never re-attempted - and because every entry passes sl=0, that left a live
//=== RISK === position with NEITHER a stop loss NOR a take profit, on a martingale
//=== RISK === ladder, until a human noticed. Callers now clear the flag only on success,
//=== RISK === so a failed TP is retried on the next bar.
bool ApplyTakeProfit(const long magic, const double priceTarget, const string tag)
  {
   bool allOk = true;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tkt;
      if(!SelectPos(i, magic, tkt))
         continue;
      double curSL = PositionGetDouble(POSITION_SL);
      int NumberOfTries = 10;
      bool done = false;
      for(int k = 0; k < NumberOfTries; k++)
        {
         trade.SetExpertMagicNumber(magic);
         if(trade.PositionModify(tkt, curSL, NormalizeDouble(priceTarget, _Digits)))
           {
            done = true;
            break;
           }
         Print("Error in PositionModify ", tag, ". retcode=", trade.ResultRetcode(),
               " ", trade.ResultRetcodeDescription());
         Sleep(500);
         Tick();
        }
      if(!done)
        {
         allOk = false;
         Print("WARNING ", tag, ": ticket ", tkt, " still has NO take profit after ",
               NumberOfTries, " attempts. Will retry on the next bar.");
        }
     }
   return(allOk);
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

//=== RISK === FIXED (was [QUIRK] in ilan_trio_v147.mq5).
//=== RISK === The original's else branch overwrote the running high with CURRENT equity,
//=== RISK === so the "high-water mark" tracked equity down as it fell - i.e. the equity
//=== RISK === stop measured risk against a target that shrank as you lost, and could
//=== RISK === therefore never trigger. This is a true running maximum: the peak resets
//=== RISK === only when the grid is flat, and otherwise never decreases.
double AccountEquityHighGeneric(const long magic, double &highAmt, double &prevEquity)
  {
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(CountTradesByMagic(magic) == 0)
      highAmt = eq;                       // flat: start a fresh peak for the next cycle
   else
      highAmt = MathMax(highAmt, eq);     // in a cycle: peak never goes down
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

   //=== RISK === MM=true would silently invalidate the whole startup projection.
   //=== RISK === The projection sizes the ladder from `Lots`, but with MM the live base
   //=== RISK === lot becomes 0.00001*ceil(balance) - on a 10,000-unit cent account that
   //=== RISK === is 0.10, ten times the 0.01 preset. The gate would compute a healthy
   //=== RISK === buffer and accept while the EA traded a ladder 10x larger. Refusing is
   //=== RISK === two lines and cannot drift out of sync with the live sizing formula.
   if(MM == true)
     {
      Print("FATAL: MM (money management) is not supported by this build. It overrides the "
            "base lot at runtime, which would invalidate the startup risk projection. "
            "Set MM=false and size the account with `Lots` instead.");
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

   //=== RISK === Account-size sanity gate.
   //=== RISK === Gate on the PIP BUFFER remaining after a full grid, NOT on the cost of
   //=== RISK === the grid itself. Cost alone is useless as a test: on a $100 cent account
   //=== RISK === a full grid costs ~2.5% capped and ~5.0% uncapped, so a 20% budget passes
   //=== RISK === BOTH - including the uncapped ladder this check exists to reject. What
   //=== RISK === actually kills the account is the volume still held once the grid is full.
     {
      double pipVal = PipValuePerLot();
      if(pipVal <= 0.0)
        {
         Print("FATAL: cannot read contract specs for ", _Symbol,
               " (SYMBOL_TRADE_TICK_VALUE / TICK_SIZE). Refusing to start.");
         return(INIT_FAILED);
        }

      double eq     = AccountInfoDouble(ACCOUNT_EQUITY);
      double budget = MaxAccountDrawdownPct / 100.0 * eq;

      double totalLoss = 0.0, totalLots = 0.0;
      string grids = "";
      if(NewCycle && NewCycleHiLo)
        {
         double l, c; ProjectGrid(MaxTrades_Hilo, l, c);
         totalLoss += l; totalLots += c; grids += "HiLo ";
        }
      if(NewCycle && NewCycle15)
        {
         double l, c; ProjectGrid(MaxTrades_15, l, c);
         totalLoss += l; totalLots += c; grids += "1.5 ";
        }
      if(NewCycle && NewCycle16)
        {
         double l, c; ProjectGrid(MaxTrades_16, l, c);
         totalLoss += l; totalLots += c; grids += "1.6 ";
        }

      if(totalLots <= 0.0)
        {
         Print("FATAL: no grid is enabled (NewCycle / NewCycleHiLo / NewCycle15 / NewCycle16).");
         return(INIT_FAILED);
        }

      double bleedPerPip = totalLots * pipVal;              // exposure once the grid is full
      double buffer      = (budget - totalLoss) / bleedPerPip;

      PrintFormat("=== RISK projection === grids:[%s] equity %.2f  budget(%.1f%%) %.2f",
                  grids, eq, MaxAccountDrawdownPct, budget);
      PrintFormat("=== RISK projection === full grid: %.2f lots, cost %.2f (%.2f%% of equity)",
                  totalLots, totalLoss, totalLoss / eq * 100.0);
      PrintFormat("=== RISK projection === after a full grid you hold %.2f per pip; "
                  "buffer to the basket stop = %.0f pips (need >= %.0f)",
                  bleedPerPip, buffer, MinPipBufferAfterGrid);

      if(totalLoss >= budget)
        {
         PrintFormat("FATAL: a single full grid (%.2f) already exceeds the drawdown budget "
                     "(%.2f). Lower Lots/MaxTrades/LotExponent, cap MaxLotPerTrade, disable "
                     "grids, or use a cent account.", totalLoss, budget);
         return(INIT_FAILED);
        }
      if(buffer < MinPipBufferAfterGrid)
        {
         PrintFormat("FATAL: only %.0f pips of room past a full grid before the basket stop "
                     "(need >= %.0f). The usual cause is an uncapped lot ladder - set "
                     "MaxLotPerTrade.", buffer, MinPipBufferAfterGrid);
         return(INIT_FAILED);
        }
     }

   //=== RISK === report a latched halt at startup rather than silently doing nothing
   if(IsHalted())
      Print("=== RISK === EA starts HALTED (", HaltVar(),
            " is set). Delete that global variable to resume trading.");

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

   //=== RISK === evaluated on EVERY tick, deliberately ABOVE the once-per-bar gate
   //=== RISK === further down (`if(timeprev_Hilo == t0) return;`). In the original every
   //=== RISK === risk check sat below that gate, so it could only react at bar open -
   //=== RISK === once an hour on an H1 chart, while a martingale blowup takes minutes.
   //=== RISK === On a trip RiskGuard() has already latched the halt and flattened, so we
   //=== RISK === must return immediately rather than fall through into the strategy.
   if(RiskGuard())
     {
      if(DisplayOnScreenText)
         Comment("\n*** RISK HALT ***\n", g_haltText,
                 "\n\nNo new positions will be opened.\n",
                 HaltOnTrip ? "Remove the EA, delete the ILANCENT_HALT_" + _Symbol +
                              " global variable, and re-attach to resume."
                            : "");
      return;
     }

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

      //=== RISK === `expiration_Hilo > 0` guard is REQUIRED. It starts at 0 and is only
      //=== RISK === set after a successful entry, so without this an enabled timeout
      //=== RISK === fires on EVERY tick (TimeCurrent() >= 0 is always true) and calls a
      //=== RISK === close routine that Sleep(1000)s unconditionally. In the original this
      //=== RISK === switch was hardcoded false, so the latent bug was never reachable.
      if(UseTimeOut_Hilo && expiration_Hilo > 0)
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
            //=== RISK === clear only on success, so a failed TP is retried next bar
            if(ApplyTakeProfit(MagicNumber_Hilo, PriceTarget_Hilo, "HiLo"))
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

      //=== RISK === same zero-initialised guard as the HiLo timeout above
      if(UseTimeOut_15 && gi_284_15 > 0)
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
            //=== RISK === clear only on success, so a failed TP is retried next bar
            if(ApplyTakeProfit(g_magic_176_15, g_price_180_15, "1.5"))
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

      //=== RISK === same zero-initialised guard as the HiLo timeout above
      if(UseTimeOut_16 && gi_284_16 > 0)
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
            //=== RISK === clear only on success, so a failed TP is retried next bar
            if(ApplyTakeProfit(g_magic_176_16, g_price_180_16, "1.6"))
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
