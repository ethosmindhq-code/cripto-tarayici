// Kripto Tarayıcı - Android (Flutter)
// Üstte zaman dilimi (1 Günlük / 4 Saatlik) ve Binance / MEXC / Portföy düğmeleri.
//   Binance: Ana Coinler, Memecoinler
//   MEXC:    Ana Coinler, Memecoinler, Binance'te Yok
// Tarama sonuçları telefona kaydedilir, yeni tarama yapana kadar ekranda kalır.
// Otomatik alım YOK: sadece sinyal ve sanal (gerçek parasız) deneme.

import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

late SharedPreferences prefs;
final ValueNotifier<String> timeframe = ValueNotifier<String>('1d');

class Ex {
  final String name;
  final List<String> hosts; // ilk adres çalışmazsa sıradakiler denenir
  final int pageSize, maxPages;
  const Ex(this.name, this.hosts, this.pageSize, this.maxPages);
}

const binance = Ex(
  'Binance',
  [
    'https://api.binance.com',
    'https://api1.binance.com',
    'https://api2.binance.com',
    'https://api3.binance.com',
    'https://api4.binance.com',
    'https://data-api.binance.vision',
  ],
  1000,
  5,
);
const mexc = Ex('MEXC', ['https://api.mexc.com'], 500, 8);

const topN = 60;
const mexcOnlyN = 50;
const mexcOnlyMinVolume = 300000.0; // 24 saatlik en az hacim (USDT), düşük likidite elemesi
const maxPages4h = 4; // 4 saatlik veride en fazla ~4000 mum (yaklaşık 1,8 yıl)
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

// 4 saatlik grafikte aynı gösterge ayarları kullanılır; işlem sayısı çok arttığı için
// sinyal filtresindeki en az işlem şartı 3 katına çıkarılır.
Params tfParams(Params p, String tf) => tf == '4h'
    ? Params(
        emaLen: p.emaLen, donIn: p.donIn, donOut: p.donOut, chandLen: p.chandLen, chandMult: p.chandMult,
        adxMin: p.adxMin, cost: p.cost, minTrades: p.minTrades * 3, minPf: p.minPf, maxDd: p.maxDd)
    : p;

String tfLabel(String tf) => tf == '4h' ? '4S' : '1G';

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
  final int days; // mum sayısı
  final Stats s;
  Result(this.sym, this.buyNow, this.good, this.price, this.stop, this.days, this.s);

  // Sonsuz/NaN değerler JSON'a yazılamadığı için sayılar yazı olarak saklanır.
  Map<String, dynamic> toJson() => {
        'sym': sym,
        'buyNow': buyNow,
        'good': good,
        'price': price.toString(),
        'stop': stop.toString(),
        'days': days,
        'n': s.n,
        'win': s.win.toString(),
        'pf': s.pf.toString(),
        'avg': s.avg.toString(),
        'mdd': s.mdd.toString(),
        'total': s.total.toString(),
      };

  factory Result.fromJson(Map<String, dynamic> j) => Result(
        j['sym'],
        j['buyNow'],
        j['good'],
        _d(j['price']),
        _d(j['stop']),
        j['days'] as int,
        Stats(j['n'] as int, _d(j['win']), _d(j['pf']), _d(j['avg']), _d(j['mdd']), _d(j['total'])),
      );
}

class ScanData {
  final List<Result> results;
  final int ts;
  ScanData(this.results, this.ts);
  String encode() => jsonEncode({'ts': ts, 'results': results.map((r) => r.toJson()).toList()});
  factory ScanData.parse(String s) {
    final m = jsonDecode(s) as Map<String, dynamic>;
    final list = (m['results'] as List).map((e) => Result.fromJson(Map<String, dynamic>.from(e))).toList();
    return ScanData(list, m['ts'] as int);
  }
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

  // Backtest: sinyal mum kapanışında, işlem ertesi mumun açılışında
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

final Map<String, int> _hostIdx = {};

// Bir adres bağlantıyı koparırsa (ör. operatör engeli) sıradaki yedek adres denenir.
Future<dynamic> apiGet(Ex ex, String path) async {
  Object? lastErr;
  final start = _hostIdx[ex.name] ?? 0;
  for (var k = 0; k < ex.hosts.length; k++) {
    final i = (start + k) % ex.hosts.length;
    try {
      final r = await http.get(Uri.parse('${ex.hosts[i]}$path')).timeout(const Duration(seconds: 15));
      final raw = jsonDecode(r.body);
      _hostIdx[ex.name] = i;
      return raw;
    } catch (e) {
      lastErr = e;
    }
  }
  throw Exception('${ex.name} bağlantısı kurulamadı: $lastErr');
}

// Hacme göre en çok işlem gören USDT pariteleri
Future<List<String>> topSymbols(Ex ex) async {
  final data = await apiGet(ex, '/api/v3/ticker/24hr');
  if (data is! List) throw Exception('${ex.name} beklenmeyen yanıt verdi');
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
  final bl = await apiGet(binance, '/api/v3/ticker/price');
  if (bl is! List) throw Exception('Binance beklenmeyen yanıt verdi');
  final binanceSet = bl.map((e) => e['symbol'] as String).toSet();
  final ml = await apiGet(mexc, '/api/v3/ticker/24hr');
  if (ml is! List) throw Exception('MEXC beklenmeyen yanıt verdi');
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

// Geçmişi sayfa sayfa (geriye doğru) çeker. tf: '1d' veya '4h'
Future<List<Candle>> fetchCandles(Ex ex, String sym, String tf) async {
  var all = <Candle>[];
  int? endTime;
  final pages = tf == '4h' ? maxPages4h : ex.maxPages;
  for (var page = 0; page < pages; page++) {
    final path = '/api/v3/klines?symbol=$sym&interval=$tf&limit=${ex.pageSize}' +
        (endTime != null ? '&endTime=$endTime' : '');
    final raw = await apiGet(ex, path);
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
  all.removeLast(); // oluşmakta olan son mumu at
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
  final m = await apiGet(ex, '/api/v3/ticker/price?symbol=$sym');
  if (m is! Map || m['price'] == null) throw Exception('Fiyat alınamadı: $sym');
  return _d(m['price']);
}

class Pos {
  final String ex, sym, pk, tf;
  final double entry, stop, usdt, cost;
  final int ts;
  Pos(this.ex, this.sym, this.pk, this.tf, this.entry, this.stop, this.usdt, this.cost, this.ts);
  Map<String, dynamic> toJson() => {
        'ex': ex, 'sym': sym, 'pk': pk, 'tf': tf, 'entry': entry, 'stop': stop, 'usdt': usdt, 'cost': cost, 'ts': ts
      };
  factory Pos.fromJson(Map<String, dynamic> j) => Pos(
      j['ex'], j['sym'], j['pk'], (j['tf'] ?? '1d') as String, (j['entry'] as num).toDouble(),
      (j['stop'] as num).toDouble(), (j['usdt'] as num).toDouble(), (j['cost'] as num).toDouble(), j['ts'] as int);
}

class Closed {
  final String ex, sym, tf;
  final double entry, exit, usdt, cost;
  final int tsIn, tsOut;
  Closed(this.ex, this.sym, this.tf, this.entry, this.exit, this.usdt, this.cost, this.tsIn, this.tsOut);
  double get pct => pnlPct(entry, exit, cost);
  double get gain => usdt * pct / 100;
  Map<String, dynamic> toJson() => {
        'ex': ex, 'sym': sym, 'tf': tf, 'entry': entry, 'exit': exit, 'usdt': usdt, 'cost': cost,
        'tsIn': tsIn, 'tsOut': tsOut
      };
  factory Closed.fromJson(Map<String, dynamic> j) => Closed(
      j['ex'], j['sym'], (j['tf'] ?? '1d') as String, (j['entry'] as num).toDouble(), (j['exit'] as num).toDouble(),
      (j['usdt'] as num).toDouble(), (j['cost'] as num).toDouble(), j['tsIn'] as int, j['tsOut'] as int);
}

class Portfolio extends ChangeNotifier {
  List<Pos> open = [];
  List<Closed> closed = [];

  Future<void> load() async {
    try {
      open = (jsonDecode(prefs.getString('open') ?? '[]') as List)
          .map((e) => Pos.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      closed = (jsonDecode(prefs.getString('closed') ?? '[]') as List)
          .map((e) => Closed.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _save() async {
    await prefs.setString('open', jsonEncode(open.map((e) => e.toJson()).toList()));
    await prefs.setString('closed', jsonEncode(closed.map((e) => e.toJson()).toList()));
  }

  bool has(String ex, String sym, String tf) => open.any((p) => p.ex == ex && p.sym == sym && p.tf == tf);

  Future<void> buy(Ex ex, Result r, String pk, String tf) async {
    final price = await livePrice(ex, r.sym);
    open.add(Pos(ex.name, r.sym, pk, tf, price, r.stop.isFinite ? r.stop : 0.0, virtualUsdt, paramsOf(pk).cost,
        DateTime.now().millisecondsSinceEpoch));
    await _save();
    notifyListeners();
  }

  Future<void> sell(Pos p) async {
    final price = await livePrice(exOf(p.ex), p.sym);
    open.remove(p);
    closed.insert(
        0, Closed(p.ex, p.sym, p.tf, p.entry, price, p.usdt, p.cost, p.ts, DateTime.now().millisecondsSinceEpoch));
    await _save();
    notifyListeners();
  }
}

final portfolio = Portfolio();

// ---------- Arayüz ----------
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  prefs = await SharedPreferences.getInstance();
  timeframe.value = prefs.getString('tf') ?? '1d';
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
          tabKey: 'bn_main',
          ex: binance,
          p: standard,
          getSymbols: () => topSymbols(binance),
          note: 'Binance, hacme göre ilk 60 coin. Kurallar: EMA200 üstü, 20 mum zirve kırılımı, ADX>20.',
        ),
        ScanTab(
          tabKey: 'bn_meme',
          ex: binance,
          p: meme,
          getSymbols: () => memeSymbols(binance),
          note: 'Binance memecoinleri, esnek kurallar: EMA50 üstü, 10 mum zirve kırılımı, ADX>15, geniş stop. '
              'Çok oynaktır, ani %50+ düşüşler olabilir.',
        ),
      ],
    );
    final mexcView = ExchangeView(
      names: const ['Ana Coinler', 'Memecoinler', "Binance'te Yok"],
      tabs: [
        ScanTab(
          tabKey: 'mx_main',
          ex: mexc,
          p: standard,
          getSymbols: () => topSymbols(mexc),
          note: 'MEXC, hacme göre ilk 60 coin. Kurallar: EMA200 üstü, 20 mum zirve kırılımı, ADX>20.',
        ),
        ScanTab(
          tabKey: 'mx_meme',
          ex: mexc,
          p: meme,
          getSymbols: () => memeSymbols(mexc),
          note: 'MEXC memecoinleri, esnek kurallar. Listede olmayan coinler otomatik atlanır. '
              'Çok oynaktır, ani %50+ düşüşler olabilir.',
        ),
        ScanTab(
          tabKey: 'mx_only',
          ex: mexc,
          p: risky,
          getSymbols: mexcOnlySymbols,
          note: "MEXC'de olup Binance'te USDT paritesi olmayan, 24 saatlik hacmi en az 300 bin USDT olan "
              'en hacimli 50 coin. Çok riskli: düşük likidite, ani çöküş ve manipülasyon olabilir.',
        ),
      ],
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Kripto Tarayıcı')),
      body: Column(
        children: [
          if (sel != 2)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: ValueListenableBuilder<String>(
                valueListenable: timeframe,
                builder: (context, t, _) => SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: '1d', label: Text('1 Günlük')),
                    ButtonSegment(value: '4h', label: Text('4 Saatlik')),
                  ],
                  selected: {t},
                  onSelectionChanged: (s) {
                    timeframe.value = s.first;
                    prefs.setString('tf', s.first);
                  },
                ),
              ),
            ),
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
  final String tabKey;
  final Ex ex;
  final Params p;
  final Future<List<String>> Function() getSymbols;
  final String note;
  const ScanTab(
      {super.key,
      required this.tabKey,
      required this.ex,
      required this.p,
      required this.getSymbols,
      required this.note});
  @override
  State<ScanTab> createState() => _ScanTabState();
}

class _ScanTabState extends State<ScanTab> with AutomaticKeepAliveClientMixin<ScanTab> {
  @override
  bool get wantKeepAlive => true;

  bool running = false;
  String? msg;
  final Map<String, ScanData> store = {}; // zaman dilimine göre son tarama sonuçları

  @override
  void initState() {
    super.initState();
    for (final t in ['1d', '4h']) {
      try {
        final s = prefs.getString('scan:${widget.tabKey}:$t');
        if (s != null) store[t] = ScanData.parse(s);
      } catch (_) {}
    }
  }

  String get pk => identical(widget.p, standard) ? 'standard' : (identical(widget.p, meme) ? 'meme' : 'risky');

  Future<void> buySim(Result r, String t) async {
    try {
      await portfolio.buy(widget.ex, r, pk, t);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sanal alım yapıldı: ${r.sym}')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Hata: $e')));
    }
  }

  Future<void> scan(String t) async {
    final p = tfParams(widget.p, t);
    setState(() {
      running = true;
      msg = 'Pariteler alınıyor...';
    });
    try {
      final syms = await widget.getSymbols();
      final out = <Result>[];
      var failed = 0;
      Object? lastErr;
      for (var i = 0; i < syms.length; i++) {
        if (!mounted) return;
        setState(() => msg = 'Taranıyor ${i + 1}/${syms.length}: ${syms[i]}');
        try {
          final cs = await fetchCandles(widget.ex, syms[i], t);
          if (cs.length >= p.emaLen + 50) out.add(analyze(syms[i], cs, p));
        } catch (e) {
          failed++;
          lastErr = e;
        }
        await Future.delayed(const Duration(milliseconds: 80));
      }
      if (!mounted) return;
      if (out.isEmpty) {
        setState(() => msg = 'Hiçbir coin taranamadı. '
            '${lastErr != null ? 'Son hata: $lastErr\n' : ''}'
            'İnternet bağlantını (mümkünse Wi-Fi) kontrol edip tekrar dene. Önceki sonuçlar korundu.');
      } else {
        out.sort((a, b) => b.s.pf.compareTo(a.s.pf));
        final d = ScanData(out, DateTime.now().millisecondsSinceEpoch);
        store[t] = d;
        await prefs.setString('scan:${widget.tabKey}:$t', d.encode());
        setState(() => msg = failed > 0 ? '$failed coin alınamadı.' : null);
      }
    } catch (e) {
      if (mounted) setState(() => msg = 'Hata: $e\nÖnceki sonuçlar korundu.');
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ValueListenableBuilder<String>(
      valueListenable: timeframe,
      builder: (context, t, _) {
        final d = store[t];
        final results = d?.results ?? <Result>[];
        final signals = results.where((r) => r.buyNow && r.good).toList();
        final tfName = t == '4h' ? '4 saatlik (son ~4000 mum, yaklaşık 1,8 yıl)' : 'günlük (tüm geçmiş)';
        final unit = t == '4h' ? 'mum' : 'gün';
        return ListView(
          padding: const EdgeInsets.all(12),
          children: [
            Text('${widget.note}\nZaman dilimi: $tfName', style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: running ? null : () => scan(t),
              icon: const Icon(Icons.search),
              label: Text(running ? 'Taranıyor...' : '${widget.ex.name} ${t == '4h' ? '4 Saatlik' : 'Günlük'} Tara'),
            ),
            if (msg != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(msg!)),
            if (d != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'Son tarama: ${fmtTime(d.ts)} (${results.length} coin, ${signals.length} AL sinyali)',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            if (d == null && msg == null)
              const Padding(padding: EdgeInsets.only(top: 8), child: Text('Bu zaman dilimi için henüz tarama yok.')),
            if (d != null) ...[
              Text('AL sinyalleri (${signals.length})', style: Theme.of(context).textTheme.titleMedium),
              if (signals.isEmpty) const Text('Bu taramada kriterleri sağlayan sinyal yok.'),
              for (final r in signals)
                Card(
                  child: Column(children: [
                    ListTile(
                      title: Text(r.sym),
                      subtitle: Text('Fiyat: ${r.price.toStringAsPrecision(6)}  Stop: ${r.stop.toStringAsPrecision(6)} '
                          '(risk %${((r.price - r.stop) / r.price * 100).toStringAsFixed(1)})\n'
                          'Geçmiş: ${r.s.n} işlem, kazanç %${(r.s.win * 100).toStringAsFixed(0)}, '
                          'PF ${r.s.pf.toStringAsFixed(2)}, MaxDD %${(r.s.mdd * 100).toStringAsFixed(0)}, '
                          '${r.days} $unit veri'),
                      isThreeLine: true,
                    ),
                    ListenableBuilder(
                      listenable: portfolio,
                      builder: (context, _) {
                        final has = portfolio.has(widget.ex.name, r.sym, t);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8, right: 8),
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: FilledButton.tonal(
                              onPressed: has ? null : () => buySim(r, t),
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
                      'PF ${r.s.pf.toStringAsFixed(2)} | DD %${(r.s.mdd * 100).toStringAsFixed(0)} | ${r.days} $unit'),
                ),
              const SizedBox(height: 12),
              const Text('Yatırım tavsiyesi değildir. Geçmiş performans geleceği garanti etmez.',
                  style: TextStyle(fontSize: 12)),
            ],
          ],
        );
      },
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

  String key(Pos p) => '${p.ex}:${p.sym}:${p.tf}';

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
        final cs = await fetchCandles(ex, p.sym, p.tf);
        final r = analyze(p.sym, cs, tfParams(paramsOf(p.pk), p.tf));
        live[key(p)] = _Live(price, r.stop, r.price < r.stop);
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      refreshing = false;
      status = 'Güncellendi: ${fmtTime(DateTime.now().millisecondsSinceEpoch)}';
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
        title: Text('${p.sym} (${p.ex}, ${tfLabel(p.tf)})'),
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
                title: Text(
                    '${c.sym} (${c.ex}, ${tfLabel(c.tf)})   %${c.pct.toStringAsFixed(1)}  (${c.gain.toStringAsFixed(2)} USDT)'),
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
