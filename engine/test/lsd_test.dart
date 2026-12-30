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

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:openfetch_engine/src/torrent/address.dart';
import 'package:openfetch_engine/src/torrent/lsd.dart';
import 'package:openfetch_engine/src/torrent/metainfo.dart' show hex;
import 'package:test/test.dart';

void main() {
  final lo4 = InternetAddress.loopbackIPv4;
  late int gport;

  // Loopback only, so nothing a test sends reaches the real network.
  Future<List<NetworkInterface>> lo() async => [
    for (final i in await NetworkInterface.list(includeLoopback: true))
      if (i.addresses.any((a) => a.isLoopback)) i,
  ];

  final slow = Platform.environment.containsKey('CI') ? 4 : 1;
  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms * slow));
  Future<void> some(List<String> got) async {
    for (var i = 0; i < 100 && got.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Uint8List hash(int n) => Uint8List.fromList(List.filled(20, n));

  // A port nobody is on, without opening it first to see: a socket that was just closed holds its
  // port a moment longer, and a node that comes then is left deaf on IPv4. The system does not hand
  // these numbers out by itself, so the tests that run next to this one do not land here either.
  setUp(() => gport = 20000 + Random().nextInt(10000));

  Future<(Lsd, List<String>)> node(int port, {Duration every = const Duration(minutes: 1), int perSecond = 50}) async {
    final got = <String>[];
    final l = await Lsd.start(
      port: port,
      found: (h, p) => got.add('${hex(h)} $p'),
      groupPort: gport,
      every: every,
      perSecond: perSecond,
      interfaces: lo,
    );
    addTearDown(l.close);
    expect(l.problem, isNull);
    return (l, got);
  }

  Future<void> shout(List<int> data) async {
    final s = await RawDatagramSocket.bind(lo4, 0);
    s.setRawOption(RawSocketOption(RawSocketOption.levelIPv4, RawSocketOption.IPv4MulticastInterface, lo4.rawAddress));
    s.send(data, Lsd.group4, gport);
    await wait(20);
    s.close();
  }

  String packet(Object port, Iterable<String> hashes, {String cookie = 'stranger'}) =>
      'BT-SEARCH * HTTP/1.1\r\nHost: 239.192.152.143:6771\r\nPort: $port\r\n'
      '${[for (final h in hashes) 'Infohash: $h\r\n'].join()}cookie: $cookie\r\n\r\n\r\n';

  Iterable<String> v4(List<String> got) => got.where((g) => g.contains('127.0.0.1'));

  test('two clients find each other\'s torrent', () async {
    final (a, gotA) = await node(1111);
    final (b, gotB) = await node(2222);
    a.announce([hash(1)]);
    b.announce([hash(2)]);
    await wait(400);
    expect(v4(gotA), ['${hex(hash(2))} 127.0.0.1:2222']);
    expect(v4(gotB), ['${hex(hash(1))} 127.0.0.1:1111']);
  });

  test('its own packets are ignored, a stranger with the same torrent is not', () async {
    final (a, got) = await node(1111);
    a.announce([hash(1)]);
    await wait(300);
    expect(got, isEmpty);
    await shout(packet(3333, [hex(hash(1))]).codeUnits);
    await wait(300);
    expect(got, ['${hex(hash(1))} 127.0.0.1:3333']);
  });

  test('several hashes share a packet, and too many for one are split', () async {
    final ear = await RawDatagramSocket.bind(InternetAddress.anyIPv4, gport, reuseAddress: true, reusePort: true);
    addTearDown(ear.close);
    for (final i in await lo()) {
      ear.joinMulticast(Lsd.group4, i);
    }
    final packets = <String>[];
    ear.listen((e) {
      if (e != RawSocketEvent.read) return;
      for (var d = ear.receive(); d != null; d = ear.receive()) {
        packets.add(String.fromCharCodes(d.data));
      }
    });
    final (a, _) = await node(1111);
    final (_, gotB) = await node(2222);
    a.announce([for (var i = 0; i < 30; i++) hash(i)]);
    await wait(400);
    expect(packets, hasLength(2));
    expect(packets.every((p) => p.length <= 1400), isTrue);
    expect(
      packets.first,
      startsWith('BT-SEARCH * HTTP/1.1\r\nHost: 239.192.152.143:$gport\r\nPort: 1111\r\nInfohash: '),
    );
    expect(packets.first, endsWith('\r\n\r\n\r\n'));
    expect(packets.map((p) => 'Infohash: '.allMatches(p).length), [greaterThan(20), lessThan(10)]);
    expect(v4(gotB).toSet(), {for (var i = 0; i < 30; i++) '${hex(hash(i))} 127.0.0.1:1111'});
  });

  test('packets that make no sense are ignored', () async {
    final (_, got) = await node(1111);
    final good = hex(hash(7));
    for (final bad in <List<int>>[
      [],
      [0, 255, 13, 10, 13, 10, 200],
      'hello'.codeUnits,
      'BT-SEARCH'.codeUnits,
      'GET / HTTP/1.1\r\nPort: 4000\r\nInfohash: $good\r\n\r\n'.codeUnits,
      'BT-SEARCH * HTTP/1.1\r\nInfohash: $good\r\n\r\n'.codeUnits,
      packet(0, [good]).codeUnits,
      packet(65536, [good]).codeUnits,
      packet(-5, [good]).codeUnits,
      packet('http', [good]).codeUnits,
      packet(4000, [good.substring(2), '$good${'00'}', 'z' * 40, '']).codeUnits,
      'BT-SEARCH * HTTP/1.1\r\n\r\nPort: 4000\r\nInfohash: $good\r\n'.codeUnits,
      packet(4000, [good], cookie: 'x' * 5000).codeUnits,
    ]) {
      await shout(bad);
    }
    await wait(300);
    expect(got, isEmpty);
    await shout('bt-search'.codeUnits + packet(4000, [good]).codeUnits.sublist(9));
    await shout('BT-SEARCH * HTTP/1.1\nPORT:4000\ninfohash:  ${good.toUpperCase()}\n\n'.codeUnits);
    await wait(300);
    expect(got, ['$good 127.0.0.1:4000']);
  });

  test('a listener that throws does not stop the next answer', () async {
    final got = <String>[];
    final l = await Lsd.start(
      port: 1111,
      found: (h, p) {
        got.add(hex(h));
        throw StateError('no');
      },
      groupPort: gport,
      interfaces: lo,
    );
    addTearDown(l.close);
    await shout(packet(4000, [hex(hash(1)), hex(hash(2))]).codeUnits);
    await wait(300);
    expect(got, [hex(hash(1)), hex(hash(2))]);
  });

  test('a torrent is announced once per interval however often it is asked', () async {
    final (a, _) = await node(1111, every: Duration(milliseconds: 800 * slow));
    final (_, gotB) = await node(2222, every: Duration(milliseconds: 800 * slow));
    for (var i = 0; i < 5; i++) {
      a.announce([hash(1)]);
      await wait(40);
    }
    a.announce([hash(1), hash(2), Uint8List(19), Uint8List(32)]);
    await wait(250);
    expect(v4(gotB), ['${hex(hash(1))} 127.0.0.1:1111', '${hex(hash(2))} 127.0.0.1:1111']);
    await wait(600);
    a.announce([hash(1)]);
    await wait(300);
    expect(v4(gotB).where((g) => g.startsWith(hex(hash(1)))), hasLength(2));
  });

  test('a noisy network is cut off at the limit per second, and a repeated answer is given once', () async {
    final (_, got) = await node(1111, perSecond: 3);
    await shout(packet(4000, [hex(hash(1)), hex(hash(1))]).codeUnits);
    await shout(packet(4000, [hex(hash(1))]).codeUnits);
    await wait(200);
    expect(got, hasLength(1));
    await shout(packet(4000, [for (var i = 2; i < 12; i++) hex(hash(i))]).codeUnits);
    await wait(300);
    expect(got, hasLength(3));
    await wait(1000);
    await shout(packet(4000, [hex(hash(20))]).codeUnits);
    await wait(300);
    expect(got, hasLength(4));
  });

  test('close stops sending and hearing, and can be called twice', () async {
    final (a, gotA) = await node(1111);
    final (b, gotB) = await node(2222);
    await a.close();
    await a.close();
    a.announce([hash(1)]);
    b.announce([hash(2)]);
    await shout(packet(4000, [hex(hash(3))]).codeUnits);
    await wait(400);
    expect(gotA, isEmpty);
    expect(v4(gotB), ['${hex(hash(3))} 127.0.0.1:4000']);
  });

  test('a port that cannot be opened gives a client that does nothing and says why', () async {
    final taken = [await RawDatagramSocket.bind(InternetAddress.anyIPv4, gport, reuseAddress: false)];
    try {
      taken.add(await RawDatagramSocket.bind(InternetAddress.anyIPv6, gport, reuseAddress: false));
    } on SocketException {
      // on Linux the first one holds the port for both kinds of address
    }
    addTearDown(() {
      for (final s in taken) {
        s.close();
      }
    });
    final l = await Lsd.start(port: 1111, found: (_, _) => fail('heard something'), groupPort: gport, interfaces: lo);
    expect(l.problem, contains('SocketException'));
    l.announce([hash(1)]);
    await wait(100);
    await l.close();
    await l.close();
  }, skip: Platform.isWindows ? 'Windows lets a second program take a port that is in use' : null);

  test('a list of networks that fails is not an error', () async {
    final l = await Lsd.start(
      port: 1111,
      found: (_, _) {},
      groupPort: gport,
      interfaces: () => throw const SocketException('no list'),
    );
    addTearDown(l.close);
    expect(l.problem, isNull);
    await shout(packet(4000, [hex(hash(1))]).codeUnits);
    await wait(100);
  });

  test('an IPv6 packet is heard too', () async {
    final (_, got) = await node(1111);
    final s = await RawDatagramSocket.bind(InternetAddress.loopbackIPv6, 0);
    addTearDown(s.close);
    s.send(packet(4000, [hex(hash(6))]).codeUnits, Lsd.group6, gport);
    await some(got);
    if (got.isEmpty && !Platform.isMacOS) {
      return markTestSkipped('this machine does not carry IPv6 multicast to itself');
    }
    expect(got, ['${hex(hash(6))} [::1]:4000']);
  });

  test('the peer address is the one the packet came from', () async {
    final (_, got) = await node(1111);
    await shout(packet(51413, [hex(hash(9))]).codeUnits);
    await some(got);
    expect(PeerAddress.parse(got.single.split(' ').last), PeerAddress(lo4, 51413));
  });
}
