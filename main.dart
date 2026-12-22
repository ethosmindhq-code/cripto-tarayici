// Kripto Tarayıcı - Android (Flutter)
// Üstte Binance / MEXC düğmesi. Her borsanın kendi sekmeleri ve tarama sonuçları var.
//   Binance: Ana Coinler, Memecoinler
//   MEXC:    Ana Coinler, Memecoinler, Binance'te Yok
// Veri: borsaların herkese açık API'leri (anahtar gerekmez). Otomatik alım YOK, sadece sinyal.

import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class Ex {
  final String name, host;
  final int pageSize, maxPages;
  const Ex(this.name, this.host, this.pageSize, this.maxPages);
}

const binance = Ex('Binance', 'https://api.binance.com', 1000, 5);
const mexc = Ex('MEXC', 'https://api.mexc.com', 500, 8);

const topN = 60;
const mexcOnlyN = 50;
const mexcOnlyMinVolume = 300000.0; // 24 saatlik en az hacim (USDT), düşük likidite elemesi
const exclude = {'USDC', 'FDUSD', 'TUSD', 'USDP', 'DAI', 'EUR', 'TRY', 'BUSD', 'USDE', 'PAXG', 'USD1'};

const memeList = [
  'DOGEUSDT', 'SHIBUSDT', 'PEPEUSDT', 'FLOKIUSDT', 'BONKUSDT', 'WIFUSDT',
  'PENGUUSDT', 'TRUMPUSDT', 'MEMEUSDT', 'TURBOUSDT', 'NEIROUSDT', 'PNUTUSDT',
  'ACTUSDT', 'BOMEUSDT', 'POPCATUSDT', 'DOGSUSDT', 'HMSTRUSDT', 'PUMPUSDT',
  'MOGUSDT', 'BRETTUSDT',
];
// MEXC'de ayrıca bakılacak ek memecoinler (listede olmayanlar otomatik atlanır)
const memeListMexc = [
  ...memeList,
  'MOODENGUSDT', 'GOATUSDT', 'CHILLGUYUSDT', 'FARTCOINUSDT', 'GIGAUSDT', 'MEWUSDT',
  'MYROUSDT', 'PONKEUSDT', 'SLERFUSDT', 'WENUSDT', 'TOSHIUSDT', 'BABYDOGEUSDT',
  'SPXUSDT', 'SUNDOGUSDT', 'LADYSUSDT', 'AIDOGEUSDT', 'ELONUSDT', 'CATUSDT',
];

class Params {
  final int emaLen, donIn, donOut, chandLen, minTrades;
  final double adxMin, chandMult, cost, minPf, maxDd;
  const Params({
    required this.emaLen,
    required this.donIn,
    required this.donOut,
    required this.chandLen,
    required this.chandMult,
    required this.adxMin,
    required this.cost,
    required this.minTrades,
    required this.minPf,
    required this.maxDd,
  });
}

// Ana coinler: yavaş ve sıkı trend takibi
const standard = Params(
    emaLen: 200, donIn: 20, donOut: 10, chandLen: 22, chandMult: 3.0,
    adxMin: 20, cost: 0.0015, minTrades: 8, minPf: 1.3, maxDd: -0.45);

// Memecoinler: kısa EMA, kısa kırılım, düşük ADX eşiği, geniş stop, yüksek kayma payı
const meme = Params(
    emaLen: 50, donIn: 10, donOut: 5, chandLen: 14, chandMult: 4.0,
    adxMin: 15, cost: 0.003, minTrades: 5, minPf: 1.2, maxDd: -0.6);

// MEXC'ye özel (Binance'te olmayan) coinler: memecoin kuralları + daha yüksek maliyet payı
const risky = Params(
    emaLen: 50, donIn: 10, donOut: 5, chandLen: 14, chandMult: 4.0,
    adxMin: 15, cost: 0.004, minTrades: 5, minPf: 1.2, maxDd: -0.6);

class Candle {
  final double o, h, l, c;
  Candle(this.o, this.h, this.l, this.c);
}

class Stats {
  final int n;
  final double win, pf, avg, mdd, total;
  Stats(this.n, this.win, this.pf, this.avg, this.mdd, this.total);
}

class Result {
  final String sym;
  final bool buyNow, good;
  final double price, stop;
  final int days;
  final Stats s;
  Result(this.sym, this.buyNow, this.good, this.price, this.stop, this.days, this.s);
}

// ---------- Göstergeler ----------
List<double> ema(List<double> x, int n) {
  final a = 2 / (n + 1);
  final r = List<double>.filled(x.length, 0);
  r[0] = x[0];
  for (var i = 1; i < x.length; i++) {
    r[i] = a * x[i] + (1 - a) * r[i - 1];
  }
  return r;
}

List<double> rma(List<double> x, int n) {
  final a = 1 / n;
  final r = List<double>.filled(x.length, 0);
  r[0] = x[0];
  for (var i = 1; i < x.length; i++) {
    r[i] = a * x[i] + (1 - a) * r[i - 1];
  }
  return r;
}

Result analyze(String sym, List<Candle> cs, Params p) {
  final n = cs.length;
  final o = cs.map((e) => e.o).toList();
  final h = cs.map((e) => e.h).toList();
  final l = cs.map((e) => e.l).toList();
  final c = cs.map((e) => e.c).toList();

  final tr = List<double>.filled(n, 0);
  final plus = List<double>.filled(n, 0);
  final minus = List<double>.filled(n, 0);
  tr[0] = h[0] - l[0];
  for (var i = 1; i < n; i++) {
    tr[i] = math.max(h[i] - l[i], math.max((h[i] - c[i - 1]).abs(), (l[i] - c[i - 1]).abs()));
    final up = h[i] - h[i - 1];
    final down = l[i - 1] - l[i];
    plus[i] = (up > down && up > 0) ? up : 0;
    minus[i] = (down > up && down > 0) ? down : 0;
  }
  final atr = rma(tr, 14);
  final pdi = rma(plus, 14);
  final mdi = rma(minus, 14);
  final dx = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final pp = 100 * pdi[i] / atr[i];
    final mm = 100 * mdi[i] / atr[i];
    dx[i] = (pp + mm) == 0 ? 0 : 100 * (pp - mm).abs() / (pp + mm);
  }
  final adx = rma(dx, 14);
  final e = ema(c, p.emaLen);

  final buy = List<bool>.filled(n, false);
  final exit = List<bool>.filled(n, false);
  final chand = List<double>.filled(n, double.nan);
  final donLow = List<double>.filled(n, double.nan);

  for (var i = p.chandLen - 1; i < n; i++) {
    var hh = -double.infinity;
    for (var j = i - p.chandLen + 1; j <= i; j++) {
      hh = math.max(hh, h[j]);
    }
    chand[i] = hh - p.chandMult * atr[i];
  }
  final start = math.max(p.donIn, p.donOut);
  for (var i = start; i < n; i++) {
    var dh = -double.infinity;
    for (var j = i - p.donIn; j < i; j++) {
      dh = math.max(dh, h[j]);
    }
    var dl = double.infinity;
    for (var j = i - p.donOut; j < i; j++) {
      dl = math.min(dl, l[j]);
    }
    donLow[i] = dl;
    buy[i] = c[i] > e[i] && c[i] > dh && adx[i] > p.adxMin;
  }
  for (var i = 0; i < n; i++) {
    exit[i] = c[i] < chand[i] || c[i] < donLow[i];
  }

  // Backtest: sinyal kapanışta, işlem ertesi gün açılışta
  final trades = <double>[];
  var inPos = false;
  var entry = 0.0;
  for (var i = p.emaLen; i < n - 1; i++) {
    if (!inPos && buy[i]) {
      inPos = true;
      entry = o[i + 1];
    } else if (inPos && exit[i]) {
      trades.add(o[i + 1] / entry - 1 - 2 * p.cost);
      inPos = false;
    }
  }
  if (inPos) trades.add(c[n - 1] / entry - 1 - 2 * p.cost);

  Stats stats;
  if (trades.isEmpty) {
    stats = Stats(0, 0, 0, 0, 0, 0);
  } else {
    var wins = 0.0, losses = 0.0, winCount = 0, eq = 1.0, peak = 1.0, mdd = 0.0, sum = 0.0;
    for (final t in trades) {
      if (t > 0) {
        wins += t;
        winCount++;
      } else {
        losses -= t;
      }
      sum += t;
      eq *= 1 + t;
      peak = math.max(peak, eq);
      mdd = math.min(mdd, (eq - peak) / peak);
    }
    stats = Stats(trades.length, winCount / trades.length, losses > 0 ? wins / losses : double.infinity,
        sum / trades.length, mdd, eq - 1);
  }

  final good = stats.n >= p.minTrades && stats.pf >= p.minPf && stats.mdd >= p.maxDd;
  final last = n - 1;
  final stop = math.max(chand[last], donLow[last]);
  return Result(sym, buy[last], good, c[last], stop, n, stats);
}

// ---------- Veri ----------
double _d(dynamic v) => double.parse(v.toString());

Future<List<dynamic>> _getList(String url) async {
  final r = await http.get(Uri.parse(url));
  final raw = jsonDecode(r.body);
  if (raw is! List) throw Exception('Beklenmeyen yanıt: $url');
  return raw;
}

// Hacme göre en çok işlem gören USDT pariteleri
Future<List<String>> topSymbols(Ex ex) async {
  final data = await _getList('${ex.host}/api/v3/ticker/24hr');
  final rows = <MapEntry<String, double>>[];
  for (final t in data) {
    final s = t['symbol'] as String;
    if (!s.endsWith('USDT')) continue;
    final base = s.substring(0, s.length - 4);
    if (exclude.contains(base)) continue;
    rows.add(MapEntry(s, double.tryParse(t['quoteVolume'].toString()) ?? 0));
  }
  rows.sort((a, b) => b.value.compareTo(a.value));
  return rows.take(topN).map((e) => e.key).toList();
}

Future<List<String>> memeSymbols(Ex ex) async => ex.name == 'MEXC' ? memeListMexc : memeList;

// MEXC'de olup Binance'te USDT paritesi olmayan, yeterli hacmi olan coinler
Future<List<String>> mexcOnlySymbols() async {
  final bl = await _getList('${binance.host}/api/v3/ticker/price');
  final binanceSet = bl.map((e) => e['symbol'] as String).toSet();
  final ml = await _getList('${mexc.host}/api/v3/ticker/24hr');
  final rows = <MapEntry<String, double>>[];
  for (final t in ml) {
    final s = t['symbol'] as String;
    if (!s.endsWith('USDT') || binanceSet.contains(s)) continue;
    final base = s.substring(0, s.length - 4);
    if (exclude.contains(base)) continue;
    final vol = double.tryParse(t['quoteVolume'].toString()) ?? 0;
    if (vol >= mexcOnlyMinVolume) rows.add(MapEntry(s, vol));
  }
  rows.sort((a, b) => b.value.compareTo(a.value));
  return rows.take(mexcOnlyN).map((e) => e.key).toList();
}

// Tüm günlük geçmişi sayfa sayfa (geriye doğru) çeker.
Future<List<Candle>> fetchCandles(Ex ex, String sym) async {
  var all = <Candle>[];
  int? endTime;
  for (var page = 0; page < ex.maxPages; page++) {
    final url = '${ex.host}/api/v3/klines?symbol=$sym&interval=1d&limit=${ex.pageSize}' +
        (endTime != null ? '&endTime=$endTime' : '');
    final r = await http.get(Uri.parse(url));
    final raw = jsonDecode(r.body);
    if (raw is! List) {
      if (page == 0) throw Exception('veri yok: $sym');
      break;
    }
    if (raw.isEmpty) break;
    final chunk = raw.map<Candle>((k) => Candle(_d(k[1]), _d(k[2]), _d(k[3]), _d(k[4]))).toList();
    all = [...chunk, ...all];
    if (raw.length < ex.pageSize) break;
    endTime = (raw.first[0] as num).toInt() - 1;
    await Future.delayed(const Duration(milliseconds: 60));
  }
  if (all.length < 2) throw Exception('yetersiz veri: $sym');
  all.removeLast(); // oluşmakta olan günlük mumu at
  return all;
}

// ---------- Sanal portföy (gerçek para yok, telefona kaydedilir) ----------
const virtualUsdt = 100.0;

Params paramsOf(String pk) => pk == 'standard' ? standard : (pk == 'meme' ? meme : risky);
Ex exOf(String name) => name == 'MEXC' ? mexc : binance;
double pnlPct(double entry, double price, double cost) => (price / entry - 1 - 2 * cost) * 100;

String fmtTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.day}.${d.month}.${d.year} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
}

Future<double> livePrice(Ex ex, String sym) async {
  final r = await http.get(Uri.parse('${ex.host}/api/v3/ticker/price?symbol=$sym'));
  final m = jsonDecode(r.body);
  if (m is! Map || m['price'] == null) throw Exception('Fiyat alınamadı: $sym');
  return _d(m['price']);
}

class Pos {
  final String ex, sym, pk;
  final double entry, stop, usdt, cost;
  final int ts;
  Pos(this.ex, this.sym, this.pk, this.entry, this.stop, this.usdt, this.cost, this.ts);
  Map<String, dynamic> toJson() =>
      {'ex': ex, 'sym': sym, 'pk': pk, 'entry': entry, 'stop': stop, 'usdt': usdt, 'cost': cost, 'ts': ts};
  factory Pos.fromJson(Map<String, dynamic> j) => Pos(j['ex'], j['sym'], j['pk'], (j['entry'] as num).toDouble(),
      (j['stop'] as num).toDouble(), (j['usdt'] as num).toDouble(), (j['cost'] as num).toDouble(), j['ts'] as int);
}

class Closed {
  final String ex, sym;
  final double entry, exit, usdt, cost;
  final int tsIn, tsOut;
  Closed(this.ex, this.sym, this.entry, this.exit, this.usdt, this.cost, this.tsIn, this.tsOut);
  double get pct => pnlPct(entry, exit, cost);
  double get gain => usdt * pct / 100;
  Map<String, dynamic> toJson() => {
        'ex': ex, 'sym': sym, 'entry': entry, 'exit': exit, 'usdt': usdt, 'cost': cost, 'tsIn': tsIn, 'tsOut': tsOut
      };
  factory Closed.fromJson(Map<String, dynamic> j) => Closed(j['ex'], j['sym'], (j['entry'] as num).toDouble(),
      (j['exit'] as num).toDouble(), (j['usdt'] as num).toDouble(), (j['cost'] as num).toDouble(), j['tsIn'] as int,
      j['tsOut'] as int);
}

class Portfolio extends ChangeNotifier {
  List<Pos> open = [];
  List<Closed> closed = [];
  SharedPreferences? prefs;

  Future<void> load() async {
    try {
      prefs = await SharedPreferences.getInstance();
      open = (jsonDecode(prefs!.getString('open') ?? '[]') as List)
          .map((e) => Pos.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      closed = (jsonDecode(prefs!.getString('closed') ?? '[]') as List)
          .map((e) => Closed.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _save() async {
    final p = prefs;
    if (p == null) return;
    await p.setString('open', jsonEncode(open.map((e) => e.toJson()).toList()));
    await p.setString('closed', jsonEncode(closed.map((e) => e.toJson()).toList()));
  }

  bool has(String ex, String sym) => open.any((p) => p.ex == ex && p.sym == sym);

  Future<void> buy(Ex ex, Result r, String pk) async {
    final price = await livePrice(ex, r.sym);
    open.add(Pos(ex.name, r.sym, pk, price, r.stop.isFinite ? r.stop : 0.0, virtualUsdt, paramsOf(pk).cost,
        DateTime.now().millisecondsSinceEpoch));
    await _save();
    notifyListeners();
  }

  Future<void> sell(Pos p) async {
    final price = await livePrice(exOf(p.ex), p.sym);
    open.remove(p);
    closed.insert(0, Closed(p.ex, p.sym, p.entry, price, p.usdt, p.cost, p.ts, DateTime.now().millisecondsSinceEpoch));
    await _save();
    notifyListeners();
  }
}

final portfolio = Portfolio();

// ---------- Arayüz ----------
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await portfolio.load();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Kripto Tarayıcı',
        theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
        home: const HomePage(),
      );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int sel = 0;

  @override
  Widget build(BuildContext context) {
    final binanceView = ExchangeView(
      names: const ['Ana Coinler', 'Memecoinler'],
      tabs: [
        ScanTab(
          ex: binance,
          p: standard,
          getSymbols: () => topSymbols(binance),
          note: 'Binance, hacme göre ilk 60 coin. Kurallar: EMA200 üstü, 20 gün zirve kırılımı, ADX>20.',
        ),
        ScanTab(
          ex: binance,
          p: meme,
          getSymbols: () => memeSymbols(binance),
          note: 'Binance memecoinleri, esnek kurallar: EMA50 üstü, 10 gün zirve kırılımı, ADX>15, geniş stop. '
              'Çok oynaktır, ani %50+ düşüşler olabilir.',
        ),
      ],
    );
    final mexcView = ExchangeView(
      names: const ['Ana Coinler', 'Memecoinler', "Binance'te Yok"],
      tabs: [
        ScanTab(
          ex: mexc,
          p: standard,
          getSymbols: () => topSymbols(mexc),
          note: 'MEXC, hacme göre ilk 60 coin. Kurallar: EMA200 üstü, 20 gün zirve kırılımı, ADX>20.',
        ),
        ScanTab(
          ex: mexc,
          p: meme,
          getSymbols: () => memeSymbols(mexc),
          note: 'MEXC memecoinleri, esnek kurallar. Listede olmayan coinler otomatik atlanır. '
              'Çok oynaktır, ani %50+ düşüşler olabilir.',
        ),
        ScanTab(
          ex: mexc,
          p: risky,
          getSymbols: mexcOnlySymbols,
          note: "MEXC'de olup Binance'te USDT paritesi olmayan, 24 saatlik hacmi en az 300 bin USDT olan "
              'en hacimli 50 coin. Çok riskli: düşük likidite, ani çöküş ve manipülasyon olabilir.',
        ),
      ],
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Kripto Tarayıcı (1D)')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 0, label: Text('Binance')),
                ButtonSegment(value: 1, label: Text('MEXC')),
                ButtonSegment(value: 2, label: Text('Portföy')),
              ],
              selected: {sel},
              onSelectionChanged: (s) => setState(() => sel = s.first),
            ),
          ),
          Expanded(child: IndexedStack(index: sel, children: [binanceView, mexcView, const PortfolioView()])),
        ],
      ),
    );
  }
}

class ExchangeView extends StatelessWidget {
  final List<String> names;
  final List<Widget> tabs;
  const ExchangeView({super.key, required this.names, required this.tabs});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: tabs.length,
      child: Column(
        children: [
          TabBar(tabs: names.map((n) => Tab(text: n)).toList()),
          Expanded(child: TabBarView(children: tabs)),
        ],
      ),
    );
  }
}

class ScanTab extends StatefulWidget {
  final Ex ex;
  final Params p;
  final Future<List<String>> Function() getSymbols;
  final String note;
  const ScanTab({super.key, required this.ex, required this.p, required this.getSymbols, required this.note});
  @override
  State<ScanTab> createState() => _ScanTabState();
}

class _ScanTabState extends State<ScanTab> with AutomaticKeepAliveClientMixin<ScanTab> {
  @override
  bool get wantKeepAlive => true;

  bool running = false;
  String status = 'Taramak için butona bas.';
  List<Result> results = [];

  String get pk => identical(widget.p, standard) ? 'standard' : (identical(widget.p, meme) ? 'meme' : 'risky');

  Future<void> buySim(Result r) async {
    try {
      await portfolio.buy(widget.ex, r, pk);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sanal alım yapıldı: ${r.sym}')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Hata: $e')));
    }
  }

  Future<void> scan() async {
    setState(() {
      running = true;
      results = [];
      status = 'Pariteler alınıyor...';
    });
    try {
      final syms = await widget.getSymbols();
      final out = <Result>[];
      for (var i = 0; i < syms.length; i++) {
        if (!mounted) return;
        setState(() => status = 'Taranıyor ${i + 1}/${syms.length}: ${syms[i]}');
        try {
          final cs = await fetchCandles(widget.ex, syms[i]);
          if (cs.length >= widget.p.emaLen + 50) out.add(analyze(syms[i], cs, widget.p));
        } catch (_) {}
        await Future.delayed(const Duration(milliseconds: 80));
      }
      out.sort((a, b) => b.s.pf.compareTo(a.s.pf));
      if (!mounted) return;
      setState(() {
        results = out;
        final k = out.where((r) => r.buyNow && r.good).length;
        status = 'Bitti. ${out.length} coin tarandı, $k AL sinyali var.';
      });
    } catch (e) {
      if (mounted) setState(() => status = 'Hata: $e');
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final signals = results.where((r) => r.buyNow && r.good).toList();
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Text(widget.note, style: const TextStyle(fontSize: 12)),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: running ? null : scan,
          icon: const Icon(Icons.search),
          label: Text(running ? 'Taranıyor...' : '${widget.ex.name} Şimdi Tara'),
        ),
        Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(status)),
        if (results.isNotEmpty) ...[
          Text('AL sinyalleri (${signals.length})', style: Theme.of(context).textTheme.titleMedium),
          if (signals.isEmpty) const Text('Bugün kriterleri sağlayan sinyal yok.'),
          for (final r in signals)
            Card(
              child: Column(children: [
              ListTile(
                title: Text(r.sym),
                subtitle: Text('Fiyat: ${r.price.toStringAsPrecision(6)}  Stop: ${r.stop.toStringAsPrecision(6)} '
                    '(risk %${((r.price - r.stop) / r.price * 100).toStringAsFixed(1)})\n'
                    'Geçmiş: ${r.s.n} işlem, kazanç %${(r.s.win * 100).toStringAsFixed(0)}, '
                    'PF ${r.s.pf.toStringAsFixed(2)}, MaxDD %${(r.s.mdd * 100).toStringAsFixed(0)}, ${r.days} gün veri'),
                isThreeLine: true,
              ),
              ListenableBuilder(
                listenable: portfolio,
                builder: (context, _) {
                  final has = portfolio.has(widget.ex.name, r.sym);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8, right: 8),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.tonal(
                        onPressed: has ? null : () => buySim(r),
                        child: Text(has ? 'Sanal portföyde' : 'Sanal Al (${virtualUsdt.toStringAsFixed(0)} USDT)'),
                      ),
                    ),
                  );
                },
              ),
              ]),
            ),
          const SizedBox(height: 16),
          Text('Backtest raporu (PF sırasıyla)', style: Theme.of(context).textTheme.titleMedium),
          for (final r in results.where((r) => r.s.n > 0))
            ListTile(
              dense: true,
              title: Text('${r.sym}${r.good ? '' : '  (filtreyi geçmedi)'}'),
              subtitle: Text('${r.s.n} işlem | kazanç %${(r.s.win * 100).toStringAsFixed(0)} | '
                  'PF ${r.s.pf.toStringAsFixed(2)} | DD %${(r.s.mdd * 100).toStringAsFixed(0)} | ${r.days} gün'),
            ),
          const SizedBox(height: 12),
          const Text('Yatırım tavsiyesi değildir. Geçmiş performans geleceği garanti etmez.',
              style: TextStyle(fontSize: 12)),
        ],
      ],
    );
  }
}

// ---------- Sanal portföy ekranı ----------
class _Live {
  final double price, stop;
  final bool exit;
  _Live(this.price, this.stop, this.exit);
}

class PortfolioView extends StatefulWidget {
  const PortfolioView({super.key});
  @override
  State<PortfolioView> createState() => _PortfolioViewState();
}

class _PortfolioViewState extends State<PortfolioView> {
  final Map<String, _Live> live = {};
  bool refreshing = false;
  String status = 'Güncel durumu görmek için "Durumu Yenile" butonuna bas.';

  String key(Pos p) => '${p.ex}:${p.sym}';

  void snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> refresh() async {
    setState(() {
      refreshing = true;
      status = 'Güncelleniyor...';
    });
    for (final p in List<Pos>.from(portfolio.open)) {
      try {
        final ex = exOf(p.ex);
        final price = await livePrice(ex, p.sym);
        final cs = await fetchCandles(ex, p.sym);
        final r = analyze(p.sym, cs, paramsOf(p.pk));
        live[key(p)] = _Live(price, r.stop, r.price < r.stop);
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      refreshing = false;
      status = 'Güncellendi.';
    });
  }

  Future<void> sell(Pos p) async {
    try {
      await portfolio.sell(p);
      live.remove(key(p));
      snack('Sanal satış yapıldı: ${p.sym}');
    } catch (e) {
      snack('Hata: $e');
    }
  }

  Widget posCard(Pos p) {
    final l = live[key(p)];
    String sub = 'Giriş: ${p.entry.toStringAsPrecision(6)} (${fmtTime(p.ts)})\n';
    if (l == null) {
      sub += 'Güncel durum için "Durumu Yenile" butonuna bas.';
    } else {
      final pct = pnlPct(p.entry, l.price, p.cost);
      sub += 'Şimdi: ${l.price.toStringAsPrecision(6)}  K/Z: %${pct.toStringAsFixed(1)}\n'
          'Güncel stop: ${l.stop.toStringAsPrecision(6)}\n';
      sub += l.exit ? '⚠ ÇIKIŞ SİNYALİ: kapanış stopun altında' : 'Çıkış sinyali yok, pozisyon tutulabilir';
    }
    return Card(
      child: ListTile(
        title: Text('${p.sym} (${p.ex})'),
        subtitle: Text(sub),
        trailing: TextButton(onPressed: () => sell(p), child: const Text('Sanal Sat')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: portfolio,
      builder: (context, _) {
        var unreal = 0.0;
        for (final p in portfolio.open) {
          final l = live[key(p)];
          if (l != null) unreal += p.usdt * pnlPct(p.entry, l.price, p.cost) / 100;
        }
        final realized = portfolio.closed.fold<double>(0, (a, c) => a + c.gain);
        final wins = portfolio.closed.where((c) => c.gain > 0).length;
        return ListView(
          padding: const EdgeInsets.all(12),
          children: [
            Text('Sanal deneme: gerçek para kullanılmaz. Her sanal alım ${virtualUsdt.toStringAsFixed(0)} USDT, '
                'komisyon ve kayma payı dahil hesaplanır. Kayıtlar telefonda saklanır.',
                style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: (refreshing || portfolio.open.isEmpty) ? null : refresh,
              icon: const Icon(Icons.refresh),
              label: Text(refreshing ? 'Güncelleniyor...' : 'Durumu Yenile'),
            ),
            Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(status)),
            Text('Açık pozisyonlar (${portfolio.open.length})', style: Theme.of(context).textTheme.titleMedium),
            if (portfolio.open.isEmpty) const Text('Açık pozisyon yok. Sinyal kartındaki "Sanal Al" butonunu kullan.'),
            for (final p in portfolio.open) posCard(p),
            if (live.isNotEmpty) Text('Açık pozisyonlar toplam K/Z: ${unreal.toStringAsFixed(2)} USDT'),
            const SizedBox(height: 16),
            Text('Kapanan işlemler (${portfolio.closed.length})', style: Theme.of(context).textTheme.titleMedium),
            if (portfolio.closed.isNotEmpty)
              Text('Toplam K/Z: ${realized.toStringAsFixed(2)} USDT, kazanan: $wins/${portfolio.closed.length}'),
            for (final c in portfolio.closed)
              ListTile(
                dense: true,
                title: Text('${c.sym} (${c.ex})   %${c.pct.toStringAsFixed(1)}  (${c.gain.toStringAsFixed(2)} USDT)'),
                subtitle: Text('Giriş ${c.entry.toStringAsPrecision(6)} → Çıkış ${c.exit.toStringAsPrecision(6)}\n'
                    '${fmtTime(c.tsIn)} → ${fmtTime(c.tsOut)}'),
              ),
            const SizedBox(height: 12),
            const Text('Yatırım tavsiyesi değildir. Sanal sonuçlar gerçek işlem sonuçlarını garanti etmez.',
                style: TextStyle(fontSize: 12)),
          ],
        );
      },
    );
  }
}
