// Kripto Tarayıcı - Android (Flutter)
// Strateji: kapanış > EMA200, 20 günlük Donchian kırılımı, ADX > 20.
// Çıkış: Chandelier stop (22 gün zirve - 3*ATR) veya 10 günlük dip kırılımı.
// Her coin için komisyon+kayma dahil backtest yapılır, filtreyi geçenler sinyal olur.
// Veri: Binance herkese açık API (API anahtarı gerekmez).

import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

const host = 'https://api.binance.com';
const topN = 60;
const candlesLimit = 1000;
const emaLen = 200;
const adxMin = 20.0;
const cost = 0.0015; // giriş/çıkış başına komisyon + kayma
const minTrades = 8;
const minPf = 1.3;
const maxDdLimit = -0.45;
const exclude = {'USDC', 'FDUSD', 'TUSD', 'USDP', 'DAI', 'EUR', 'TRY', 'BUSD', 'USDE', 'PAXG'};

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
  final bool buyNow;
  final double price, stop;
  final Stats s;
  Result(this.sym, this.buyNow, this.price, this.stop, this.s);
  bool get good => s.n >= minTrades && s.pf >= minPf && s.mdd >= maxDdLimit;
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

Result analyze(String sym, List<Candle> cs) {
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
    final p = 100 * pdi[i] / atr[i];
    final m = 100 * mdi[i] / atr[i];
    dx[i] = (p + m) == 0 ? 0 : 100 * (p - m).abs() / (p + m);
  }
  final adx = rma(dx, 14);
  final e200 = ema(c, emaLen);

  final buy = List<bool>.filled(n, false);
  final exit = List<bool>.filled(n, false);
  final chand = List<double>.filled(n, double.nan);
  final donLow = List<double>.filled(n, double.nan);

  for (var i = 22; i < n; i++) {
    var hh = -double.infinity;
    for (var j = i - 21; j <= i; j++) {
      hh = math.max(hh, h[j]);
    }
    chand[i] = hh - 3 * atr[i];
  }
  for (var i = 20; i < n; i++) {
    var dh = -double.infinity;
    for (var j = i - 20; j < i; j++) {
      dh = math.max(dh, h[j]);
    }
    var dl = double.infinity;
    for (var j = i - 10; j < i; j++) {
      dl = math.min(dl, l[j]);
    }
    donLow[i] = dl;
    buy[i] = c[i] > e200[i] && c[i] > dh && adx[i] > adxMin;
  }
  for (var i = 0; i < n; i++) {
    exit[i] = c[i] < chand[i] || c[i] < donLow[i];
  }

  // Backtest: sinyal kapanışta, işlem ertesi gün açılışta
  final trades = <double>[];
  var inPos = false;
  var entry = 0.0;
  for (var i = emaLen; i < n - 1; i++) {
    if (!inPos && buy[i]) {
      inPos = true;
      entry = o[i + 1];
    } else if (inPos && exit[i]) {
      trades.add(o[i + 1] / entry - 1 - 2 * cost);
      inPos = false;
    }
  }
  if (inPos) trades.add(c[n - 1] / entry - 1 - 2 * cost);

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

  final last = n - 1;
  final stop = math.max(chand[last], donLow[last]);
  return Result(sym, buy[last], c[last], stop, stats);
}

// ---------- Veri ----------
Future<List<String>> fetchSymbols() async {
  final r = await http.get(Uri.parse('$host/api/v3/ticker/24hr'));
  final List data = jsonDecode(r.body);
  final rows = <MapEntry<String, double>>[];
  for (final t in data) {
    final s = t['symbol'] as String;
    if (!s.endsWith('USDT')) continue;
    final base = s.substring(0, s.length - 4);
    if (exclude.contains(base)) continue;
    rows.add(MapEntry(s, double.parse(t['quoteVolume'])));
  }
  rows.sort((a, b) => b.value.compareTo(a.value));
  return rows.take(topN).map((e) => e.key).toList();
}

Future<List<Candle>> fetchCandles(String sym) async {
  final r = await http.get(Uri.parse('$host/api/v3/klines?symbol=$sym&interval=1d&limit=$candlesLimit'));
  final List d = jsonDecode(r.body);
  final list = d
      .map<Candle>((k) => Candle(double.parse(k[1]), double.parse(k[2]), double.parse(k[3]), double.parse(k[4])))
      .toList();
  list.removeLast(); // oluşmakta olan günlük mumu at
  return list;
}

// ---------- Arayüz ----------
void main() => runApp(const MyApp());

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
  bool running = false;
  String status = 'Taramak için butona bas.';
  List<Result> results = [];

  Future<void> scan() async {
    setState(() {
      running = true;
      results = [];
      status = 'Pariteler alınıyor...';
    });
    try {
      final syms = await fetchSymbols();
      final out = <Result>[];
      for (var i = 0; i < syms.length; i++) {
        setState(() => status = 'Taranıyor ${i + 1}/${syms.length}: ${syms[i]}');
        try {
          final cs = await fetchCandles(syms[i]);
          if (cs.length >= emaLen + 50) out.add(analyze(syms[i], cs));
        } catch (_) {}
        await Future.delayed(const Duration(milliseconds: 80));
      }
      out.sort((a, b) => b.s.pf.compareTo(a.s.pf));
      setState(() {
        results = out;
        final k = out.where((r) => r.buyNow && r.good).length;
        status = 'Bitti. $k AL sinyali var.';
      });
    } catch (e) {
      setState(() => status = 'Hata: $e');
    } finally {
      setState(() => running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final signals = results.where((r) => r.buyNow && r.good).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Kripto Tarayıcı (1D)')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          FilledButton.icon(
            onPressed: running ? null : scan,
            icon: const Icon(Icons.search),
            label: Text(running ? 'Taranıyor...' : 'Şimdi Tara'),
          ),
          Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(status)),
          if (results.isNotEmpty) ...[
            Text('AL sinyalleri (${signals.length})', style: Theme.of(context).textTheme.titleMedium),
            if (signals.isEmpty) const Text('Bugün kriterleri sağlayan sinyal yok.'),
            for (final r in signals)
              Card(
                child: ListTile(
                  title: Text(r.sym),
                  subtitle: Text('Fiyat: ${r.price.toStringAsPrecision(6)}  Stop: ${r.stop.toStringAsPrecision(6)} '
                      '(risk %${((r.price - r.stop) / r.price * 100).toStringAsFixed(1)})\n'
                      'Geçmiş: ${r.s.n} işlem, kazanç %${(r.s.win * 100).toStringAsFixed(0)}, '
                      'PF ${r.s.pf.toStringAsFixed(2)}, MaxDD %${(r.s.mdd * 100).toStringAsFixed(0)}'),
                  isThreeLine: true,
                ),
              ),
            const SizedBox(height: 16),
            Text('Backtest raporu (PF sırasıyla)', style: Theme.of(context).textTheme.titleMedium),
            for (final r in results.where((r) => r.s.n > 0))
              ListTile(
                dense: true,
                title: Text(r.sym),
                trailing: Text('${r.s.n} işlem | kazanç %${(r.s.win * 100).toStringAsFixed(0)} | '
                    'PF ${r.s.pf.toStringAsFixed(2)} | DD %${(r.s.mdd * 100).toStringAsFixed(0)}'),
              ),
            const SizedBox(height: 12),
            const Text('Yatırım tavsiyesi değildir. Geçmiş performans geleceği garanti etmez.',
                style: TextStyle(fontSize: 12)),
          ],
        ],
      ),
    );
  }
}
