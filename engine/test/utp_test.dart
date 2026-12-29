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

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:openfetch_engine/src/net/link.dart';
import 'package:openfetch_engine/src/net/packets.dart';
import 'package:openfetch_engine/src/net/utp.dart';
import 'package:test/test.dart';

import 'partner.dart' show until, equal;

final here = InternetAddress.loopbackIPv4;

/// A line between two ports that loses, repeats and mixes up packets.
class BadLine {
  final RawDatagramSocket _s;
  final int to;
  final Random _r;
  double loss, twice, late;
  int? _from;
  int carried = 0, dropped = 0;
  bool cut = false;
  BadLine._(this._s, this.to, this.loss, this.twice, this.late, int seed) : _r = Random(seed) {
    _s.listen((_) {
      for (Datagram? d; (d = _s.receive()) != null;) {
        if (d!.port != to) _from = d.port;
        final target = d.port == to ? _from : to;
        if (target == null || cut) continue;
        if (_r.nextDouble() < loss) {
          dropped++;
          continue;
        }
        carried++;
        final data = d.data;
        void go() => _s.send(data, here, target);
        _r.nextDouble() < late ? Timer(Duration(milliseconds: 5 + _r.nextInt(40)), go) : go();
        if (_r.nextDouble() < twice) go();
      }
    });
  }
  static Future<BadLine> open(int to, {double loss = 0, double twice = 0, double late = 0, int seed = 1}) async =>
      BadLine._(await RawDatagramSocket.bind(here, 0), to, loss, twice, late, seed);
  int get port => _s.port;
  void close() => _s.close();
}

Uint8List noise(int n, int seed) {
  final r = Random(seed), b = Uint8List(n), w = Uint32List.sublistView(b, 0, n & ~3);
  for (var i = 0; i < w.length; i++) {
    w[i] = r.nextInt(1 << 32);
  }
  return b;
}

Future<void> pour(Link l, Uint8List data) async {
  for (var i = 0; i < data.length; i += 16384) {
    await l.ready;
    l.add(Uint8List.sublistView(data, i, min(data.length, i + 16384)));
  }
}

Future<Uint8List> collect(Link l, int n) {
  final got = BytesBuilder(copy: false), done = Completer<Uint8List>();
  l.input.listen(
    (b) {
      got.add(b);
      if (got.length >= n && !done.isCompleted) done.complete(got.takeBytes());
    },
    onError: (Object e) => done.isCompleted ? null : done.completeError(e),
    onDone: () {
      l.close();
      if (!done.isCompleted) done.completeError(StateError('ended after ${got.length} of $n bytes'));
    },
  );
  return done.future;
}

void main() {
  late Packets pa, pb;
  late Utp a, b;
  final incoming = <Link>[];
  setUp(() async {
    incoming.clear();
    pa = await Packets.open(0, on: here);
    pb = await Packets.open(0, on: here);
    a = Utp(pa);
    b = Utp(pb)..onIncoming = incoming.add;
    pa.onPacket = a.handle;
    pb.onPacket = b.handle;
  });
  tearDown(() {
    a.close();
    b.close();
    pa.close();
    pb.close();
  });

  Future<(UtpLink, Link)> pair(int port) async {
    final one = await a.connect(here, port);
    // the other side only learns of it with our first packet after its answer
    one.add(Uint8List.fromList([7]));
    await until('the connection', () => incoming.isNotEmpty);
    final two = incoming.removeLast();
    return (one, two);
  }

  test('both directions at once over a clean line', () async {
    final (one, two) = await pair(pb.port);
    final x = noise(40 << 20, 1), y = noise(3 << 20, 2);
    final w = Stopwatch()..start();
    final got = (collect(one, y.length), collect(two, x.length + 1));
    unawaited(pour(one, x));
    unawaited(pour(two, y));
    final (fromTwo, fromOne) = await got.wait.timeout(const Duration(seconds: 60));
    print(
      '40 MB one way and 3 MB back in ${w.elapsedMilliseconds} ms, resent ${one.resent}, window ${one.window}, reopened ${pa.reopened}+${pb.reopened}',
    );
    expect(equal(fromTwo, y), true);
    expect(equal(Uint8List.sublistView(fromOne, 1), x), true);
    expect(a.count, 1);
    one.close();
    await until('both ends to forget it', () => a.count == 0 && b.count == 0, seconds: 15);
  }, timeout: const Timeout(Duration(seconds: 90)));

  for (final (name, loss, twice, late) in [
    ('loses 5 in 100', 0.05, 0.0, 0.0),
    ('repeats and mixes up', 0.0, 0.2, 0.3),
    ('does all of it', 0.03, 0.1, 0.2),
  ]) {
    test('a line that $name', () async {
      final line = await BadLine.open(pb.port, loss: loss, twice: twice, late: late);
      addTearDown(line.close);
      final (one, two) = await pair(line.port);
      final x = noise(2 << 20, 3), y = noise(1 << 20, 4);
      final w = Stopwatch()..start();
      final got = (collect(one, y.length), collect(two, x.length + 1));
      unawaited(pour(one, x));
      unawaited(pour(two, y));
      final (fromTwo, fromOne) = await got.wait.timeout(const Duration(seconds: 100));
      print(
        '$name: ${w.elapsedMilliseconds} ms, carried ${line.carried}, dropped ${line.dropped}, resent ${one.resent}, round trip ${one.rtt} ms',
      );
      expect(equal(fromTwo, y), true);
      expect(equal(Uint8List.sublistView(fromOne, 1), x), true);
    }, timeout: const Timeout(Duration(seconds: 120)));
  }

  test('nobody there, and a line that goes dead', () async {
    final nobody = await RawDatagramSocket.bind(here, 0);
    addTearDown(nobody.close);
    final w = Stopwatch()..start();
    await expectLater(a.connect(here, nobody.port), throwsA(isA<SocketException>()));
    expect(w.elapsedMilliseconds, inInclusiveRange(6000, 9000));
    expect(a.count, 0);

    final line = await BadLine.open(pb.port);
    addTearDown(line.close);
    final (one, two) = await pair(line.port);
    two.input.listen((_) {});
    final ended = Completer<Object?>();
    one.input.listen((_) {}, onError: ended.complete, onDone: () => ended.isCompleted ? null : ended.complete(null));
    line.cut = true;
    one.add(noise(100000, 5));
    expect(await ended.future.timeout(const Duration(seconds: 40)), isA<SocketException>());
    expect(a.count, 0);
  }, timeout: const Timeout(Duration(seconds: 70)));

  test('hanging up reaches the other side, also when it is done roughly', () async {
    var (one, two) = await pair(pb.port);
    var over = false;
    final first = two;
    two.input.listen(
      (_) {},
      onDone: () {
        over = true;
        first.close();
      },
    );
    one.close();
    await until('the other side to notice', () => over, seconds: 5);

    (one, two) = await pair(pb.port);
    Object? why;
    two.input.listen((_) {}, onError: (Object e) => why = e, onDone: () => why ??= 'done');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    a.close();
    await until('the reset', () => why != null, seconds: 5);
    expect(b.count, 0);
  });

  test('a reader that stops holds the sender back', () async {
    final (one, two) = await pair(pb.port);
    final sub = two.input.listen((_) {});
    sub.pause();
    var sent = 0, blocked = false;
    unawaited(() async {
      for (;;) {
        await one.ready.timeout(const Duration(milliseconds: 1500), onTimeout: () => blocked = true);
        if (blocked) return;
        one.add(Uint8List(16384));
        sent += 16384;
      }
    }());
    await until('the sender to wait', () => blocked, seconds: 30, why: () => 'sent $sent');
    expect(sent, lessThan(8 << 20));
    final before = sent;
    var got = 0;
    sub
      ..onData((b) => got += b.length)
      ..resume();
    await until('the rest to arrive', () => got >= before, seconds: 20, why: () => 'got $got of $before');
  }, timeout: const Timeout(Duration(seconds: 70)));

  test('nonsense from the network', () async {
    final r = Random(9);
    final (one, two) = await pair(pb.port);
    final echo = collect(one, 5);
    for (var i = 0; i < 20000; i++) {
      final junk = Uint8List.fromList([for (var k = r.nextInt(60); k >= 0; k--) r.nextInt(256)]);
      if (r.nextBool()) junk[0] = [0x01, 0x11, 0x21, 0x41][r.nextInt(4)];
      b.handle(junk, here, pa.port);
      a.handle(junk, here, pb.port);
    }
    expect(a.handle(Uint8List.fromList('d1:ad2:id20:'.codeUnits), here, 1), false);
    expect(b.count, lessThan(3001));
    two.add(Uint8List.fromList([1, 2, 3, 4, 5]));
    expect(await echo.timeout(const Duration(seconds: 10)), [1, 2, 3, 4, 5]);
  });
}
