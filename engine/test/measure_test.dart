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
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:openfetch_engine/src/core/measure.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:openfetch_engine/src/net/socks.dart';
import 'package:test/test.dart';

import 'socks_server.dart';

/// Answers like the test servers do: as many bytes as were asked for, and a yes to whatever is sent.
class _Server {
  final HttpServer _s;
  int status = 200, upRate = 0, downs = 0, ups = 0;
  _Server._(this._s) {
    _s.listen((r) async {
      try {
        if (status != 200) {
          r.response.statusCode = status;
        } else if (r.uri.path == '/__down') {
          downs++;
          final block = Uint8List(16384);
          r.response.contentLength = int.parse(r.uri.queryParameters['bytes']!);
          for (var left = r.response.contentLength; left > 0; left -= block.length) {
            r.response.add(left < block.length ? Uint8List(left) : block);
            await r.response.flush();
          }
        } else {
          ups++;
          // held to its rate over the whole upload, so that a coarse clock does not make it slower
          final w = Stopwatch()..start();
          var got = 0;
          await for (final part in r) {
            got += part.length;
            final ahead = upRate > 0 ? got * 1000 ~/ upRate - w.elapsedMilliseconds : 0;
            if (ahead > 20) await Future<void>.delayed(Duration(milliseconds: ahead));
          }
        }
        await r.response.close();
      } catch (_) {
        // the test hung up, as it does when its time is over
      }
    });
  }
  static Future<_Server> start() async => _Server._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
  Uri get at => Uri.parse('http://127.0.0.1:${_s.port}/');
  Future<void> stop() => _s.close(force: true);
}

void main() {
  late _Server server;
  final proxies = <SocksServer>[];
  setUp(() async => server = await _Server.start());
  tearDown(() async {
    await server.stop();
    for (final p in proxies) {
      await p.stop();
    }
    proxies.clear();
  });

  Future<Network> net(String name, int rate) async {
    final p = await SocksServer.start()
      ..limit.rate = rate;
    proxies.add(p);
    return Network(name, name, NetKind.other, proxy: Socks(p.address));
  }

  Measure measure(List<Network> nets, {bool upload = true, void Function()? onChange}) =>
      Measure(nets, server: server.at, time: const Duration(seconds: 3), upload: upload, onChange: onChange ?? () {});

  test('each network alone, then together: the sum, and what each gave', () async {
    server.upRate = 200000;
    final slow = await net('Slow', 400000), quick = await net('Quick', 1200000);
    final stages = <String>{};
    late final Measure m;
    m = measure([slow, quick], onChange: () => stages.addAll([for (final r in m.rows) '${r.name} ${r.stage}']));
    await m.run();
    final [a, b, both] = m.rows;
    expect([a.error, b.error, both.error], [null, null, null]);
    expect(a.down, closeTo(400000, 120000));
    expect(b.down, closeTo(1200000, 300000));
    expect(both.down, closeTo(1600000, 400000));
    expect(both.down! > b.down! * 1.1, true, reason: 'together ${both.down}, the quick one alone ${b.down}');
    expect(both.downOf['Slow'], closeTo(400000, 120000));
    expect(both.downOf['Quick'], closeTo(1200000, 300000));
    // the server takes 200 kB/s on each connection, and each network has three
    expect(a.up, closeTo(600000, 240000));
    expect(both.up, closeTo(1200000, 480000));
    expect(both.upOf.keys, ['Slow', 'Quick']);
    expect(a.latency! > 0 && a.latency! < 200 && both.latency == null, true);
    expect(stages.containsAll(['Slow latency', 'Slow download', 'Slow upload', 'All together download']), true);
    expect([m.running, m.rows.every((r) => r.stage == 'done'), both.together, a.together], [false, true, true, false]);
    expect(m.used, greaterThan(3000000));
    expect(m.toJson()['rows'], hasLength(3));
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('one network: no line for all together, and no upload when it is not wanted', () async {
    final m = measure([await net('Only', 800000)], upload: false);
    await m.run();
    expect(m.rows.length, 1);
    expect(m.rows.single.down, closeTo(800000, 240000));
    expect([m.rows.single.up, server.ups], [null, 0]);
  });

  test('a network that is dead gets its reason, the others their numbers', () async {
    final dead = await net('Dead', 0), fine = await net('Fine', 600000);
    await proxies.first.stop();
    final m = measure([dead, fine], upload: false);
    await m.run();
    expect(m.rows[0].error, isNotNull);
    expect(m.rows[0].down, null);
    expect(m.rows[1].down, closeTo(600000, 200000));
    expect(m.rows[2].down, closeTo(600000, 200000), reason: 'together, the one that works still counts');
    expect(m.rows[2].error, null);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a server that has had enough says so', () async {
    server.status = 429;
    final m = measure([await net('Only', 0)]);
    await m.run();
    expect(m.rows.single.error, contains('tested a lot'));
    server.status = 503;
    final again = measure([await net('Other', 0)]);
    await again.run();
    expect(again.rows.single.error, 'The test server answered 503');
  });

  test('stopping ends it at once and leaves nothing running', () async {
    final m = measure([await net('One', 300000), await net('Two', 300000)]);
    final done = m.run();
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    final w = Stopwatch()..start();
    m.stop();
    await done;
    expect(w.elapsedMilliseconds, lessThan(1000));
    expect(m.running, false);
    expect(m.rows.every((r) => r.error == null), true, reason: 'stopping is not a fault');
    final seen = server.downs;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(server.downs, seen);
  });
}
