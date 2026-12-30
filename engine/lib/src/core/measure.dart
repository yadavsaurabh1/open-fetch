//    OpenFetch
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.
//
//    The test servers, the way latency is taken and the wording of what can go wrong come from
//    OpenAir's speed test (engine/lib/src/speed.dart there, same author, same license). Changed for
//    OpenFetch on 29 Dec 2026: it runs through the networks OpenFetch downloads over, each on its
//    own and then all at once, and it measures by time instead of by growing transfers, so that a
//    slow network does not hold up a fast one when both are tested together.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../net/http.dart';
import '../net/network.dart';

/// One line of the result: a network on its own, or all of them together.
class Measured {
  final String name;
  final List<String> ids;
  final bool together;

  /// waiting, latency, download, upload or done
  String stage = 'waiting';

  /// Milliseconds, and bytes per second.
  double? latency, down, up;
  String? error;

  /// When all are tested together: what each one gave, by its id.
  final downOf = <String, double>{}, upOf = <String, double>{};
  Measured(this.name, this.ids, {this.together = false});

  Map<String, Object?> toJson() => {
    'name': name,
    'ids': ids,
    'together': together,
    'stage': stage,
    'latency': latency,
    'down': down,
    'up': up,
    'error': error,
    'downOf': downOf,
    'upOf': upOf,
  };
}

/// Measures how fast each network is and how fast they are together, against Cloudflare's test
/// servers (speed.cloudflare.com), over the same kind of connections downloads use.
class Measure {
  static final cloudflare = Uri.parse('https://speed.cloudflare.com/');

  final Uri server;
  final List<Network> networks;

  /// Connections for each network, and how long each direction runs.
  final int lines;
  final Duration time;
  final bool upload;
  final void Function() onChange;

  final rows = <Measured>[];
  DateTime at = DateTime.now();
  bool running = false;
  int used = 0;
  bool _stopped = false;
  final _open = <HttpLine>{};

  Measure(
    this.networks, {
    Uri? server,
    this.lines = 3,
    this.time = const Duration(seconds: 5),
    this.upload = true,
    required this.onChange,
  }) : server = server ?? cloudflare {
    rows.addAll([
      for (final n in networks) Measured(n.name, [n.id]),
    ]);
    if (networks.length > 1) rows.add(Measured('All together', [for (final n in networks) n.id], together: true));
  }

  Map<String, Object?> toJson() => {
    'at': at.millisecondsSinceEpoch,
    'running': running,
    'used': used,
    'server': server.host,
    'rows': [for (final r in rows) r.toJson()],
  };

  Future<void> run() async {
    running = true;
    at = DateTime.now();
    onChange();
    for (final r in rows) {
      if (_stopped) break;
      final nets = [
        for (final n in networks)
          if (r.ids.contains(n.id)) n,
      ];
      try {
        if (!r.together) {
          r.stage = 'latency';
          onChange();
          r.latency = await _latency(nets.single);
        }
        r.stage = 'download';
        onChange();
        await _direction(r, nets, up: false);
        if (upload && !_stopped) {
          r.stage = 'upload';
          onChange();
          await _direction(r, nets, up: true);
        }
      } catch (e) {
        if (!_stopped) r.error = problem(e);
      }
      _hangUp();
      r.stage = 'done';
      onChange();
      // let the line go quiet, so one test does not slow the next
      if (!_stopped && r != rows.last) await Future<void>.delayed(const Duration(milliseconds: 700));
    }
    running = false;
    onChange();
  }

  void stop() {
    _stopped = true;
    _hangUp();
  }

  void _hangUp() {
    for (final l in _open.toList()) {
      l.close();
    }
    _open.clear();
  }

  Future<HttpLine> _line(Network n) async {
    final l = await HttpLine.open(n, server, timeout: const Duration(seconds: 8));
    if (_stopped) {
      l.close();
      throw const HttpProblem('Stopped');
    }
    _open.add(l);
    return l;
  }

  static const _headers = {'User-Agent': 'OpenFetch', 'Accept': '*/*'};

  Uri _down(int bytes) => server.replace(path: '/__down', queryParameters: {'bytes': '$bytes'});
  Uri get _up => server.replace(path: '/__up');

  Future<int> _read(Answer a, [void Function(int)? got]) async {
    if (a.code != 200) throw _refused(a.code);
    var n = 0;
    await for (final part in a.body) {
      n += part.length;
      got?.call(part.length);
    }
    return n;
  }

  /// The middle one of a few small questions. Opening the connection is not part of it.
  Future<double> _latency(Network n) async {
    final l = await _line(n);
    final took = <double>[];
    for (var i = 0; i < 6; i++) {
      final w = Stopwatch()..start();
      await _read(await l.send('GET', _down(0), _headers, timeout: const Duration(seconds: 8)));
      if (i > 0) took.add(w.elapsedMicroseconds / 1000);
    }
    l.close();
    _open.remove(l);
    took.sort();
    return took[took.length ~/ 2];
  }

  Future<void> _direction(Measured r, List<Network> nets, {required bool up}) async {
    final w = Stopwatch()..start();
    final total = time.inMilliseconds, warm = total ~/ 4;
    final moved = {for (final n in nets) n.id: 0}, before = {for (final n in nets) n.id: 0};
    var warmed = false, failed = 0;
    Object? why;

    void count(Network n, int bytes) {
      used += bytes;
      if (w.elapsedMilliseconds < warm) {
        before[n.id] = before[n.id]! + bytes;
      }
      moved[n.id] = moved[n.id]! + bytes;
    }

    void say() {
      final ms = w.elapsedMilliseconds - warm;
      if (ms < 200) return;
      warmed = true;
      final each = {for (final n in nets) n.id: (moved[n.id]! - before[n.id]!) * 1000 / ms};
      final all = each.values.fold(0.0, (a, b) => a + b);
      if (up) {
        r.up = all;
        if (r.together) r.upOf.addAll(each);
      } else {
        r.down = all;
        if (r.together) r.downOf.addAll(each);
      }
      onChange();
    }

    Future<void> one(Network n) async {
      try {
        final l = await _line(n);
        // uploads are counted when the server has them, so they go in pieces of about a third of a second
        var size = 1 << 17;
        while (!_stopped && w.elapsedMilliseconds < total) {
          final left = Duration(milliseconds: total - w.elapsedMilliseconds + 4000);
          if (!up) {
            await _read(await l.send('GET', _down(25000000), _headers, timeout: left), (b) => count(n, b));
            continue;
          }
          final t = w.elapsedMilliseconds;
          await _read(await l.send('POST', _up, _headers, data: Uint8List(size), timeout: left));
          count(n, size);
          final took = w.elapsedMilliseconds - t;
          if (took < 250 && size < 1 << 23) size *= 2;
          if (took > 700 && size > 1 << 15) size ~/= 2;
        }
      } catch (e) {
        // the clock running out hangs up on them all, and that is no fault
        if (_stopped || w.elapsedMilliseconds >= total) return;
        failed++;
        why ??= e;
      }
    }

    final tick = Timer.periodic(const Duration(milliseconds: 250), (_) => say());
    final end = Timer(time, _hangUp);
    try {
      await Future.wait([
        for (final n in nets)
          for (var i = 0; i < lines; i++) one(n),
      ]);
    } finally {
      tick.cancel();
      end.cancel();
      _hangUp();
    }
    if (_stopped) return;
    say();
    if (failed == nets.length * lines || !warmed) throw why ?? const HttpProblem('Nothing came through');
  }

  static HttpProblem _refused(int code) => HttpProblem(
    code == 429
        ? 'The test server says you have tested a lot. Try again in a few minutes'
        : 'The test server answered $code',
  );

  static String problem(Object e) {
    if (e is HttpProblem) return e.text;
    if (e is HandshakeException) return 'The test server\'s certificate is not right, so the test stopped';
    if (e is TimeoutException) return 'The test server stopped answering';
    if (e is SocketException) {
      final text = '${e.osError?.message ?? ''} ${e.message}'.toLowerCase();
      if (text.contains('refused')) return 'The test server refused the connection';
      if (text.contains('reset')) return 'The connection was cut before the test finished';
      if (text.contains('time')) return 'The test server stopped answering';
      return 'The test could not reach the server';
    }
    return '$e';
  }
}
