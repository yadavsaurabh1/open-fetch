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
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:openfetch_engine/src/net/http.dart';
import 'package:openfetch_engine/src/net/link.dart';
import 'package:openfetch_engine/src/net/native.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:openfetch_engine/src/net/outbox.dart';
import 'package:openfetch_engine/src/net/packets.dart';
import 'package:openfetch_engine/src/net/rate.dart';
import 'package:openfetch_engine/src/net/socks.dart';
import 'package:openfetch_engine/src/torrent/address.dart';
import 'package:test/test.dart';

import 'partner.dart' show until;
import 'socks_server.dart';

final here = InternetAddress.loopbackIPv4;

/// Answers every request on a connection with the next of [answers], in bites of [bite] bytes.
Future<ServerSocket> web(List<String> answers, {int bite = 1 << 20, bool hangUp = false, List<String>? heard}) async {
  final l = await ServerSocket.bind(here, 0);
  final left = answers.toList();
  l.listen((c) {
    var got = '';
    var busy = Future<void>.value();
    c.listen((b) {
      got += latin1.decode(b);
      while (got.contains('\r\n\r\n') && left.isNotEmpty) {
        final n = got.indexOf('\r\n\r\n') + 4;
        heard?.add(got.substring(0, n));
        got = got.substring(n);
        final a = latin1.encode(left.removeAt(0));
        busy = busy
            .then((_) async {
              for (var i = 0; i < a.length; i += bite) {
                c.add(a.sublist(i, (i + bite).clamp(0, a.length)));
                if (bite < a.length) await c.flush();
              }
              if (hangUp) await c.close();
            })
            .catchError((_) {});
      }
    }, onError: (_) {});
    c.done.ignore();
  });
  return l;
}

Future<String> text(Answer a) async => latin1.decode([await for (final b in a.body) ...b]);

void main() {
  group('http', () {
    Future<(HttpLine, Uri)> to(ServerSocket s) async {
      final u = Uri.parse('http://127.0.0.1:${s.port}/a?b=c');
      addTearDown(s.close);
      final l = await HttpLine.open(Network.system, u);
      addTearDown(l.close);
      return (l, u);
    }

    for (final bite in [1, 3, 1 << 20]) {
      test('answers in bites of $bite', () async {
        final heard = <String>[];
        final (l, u) = await to(
          await web(
            [
              'HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 5\r\nX-Note: a\r\n  b\r\n\r\nhello',
              'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4;x=1\r\nWiki\r\n5\r\npedia\r\n0\r\nTrailer: 1\r\n\r\n',
              'HTTP/1.1 204 No Content\r\n\r\n',
              'HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nagain',
              '\r\nHTTP/1.0 200\r\n\r\nuntil the end',
            ],
            bite: bite,
            heard: heard,
          ),
        );
        var a = await l.send('GET', u, {'Range': 'bytes=0-'});
        expect((a.code, a.length, a.headers['x-note'], await text(a)), (200, 5, 'a b', 'hello'));
        a = await l.send('GET', u, {});
        expect((a.length, await text(a)), (null, 'Wikipedia'));
        a = await l.send('GET', u, {});
        expect((a.code, await text(a)), (204, ''));
        expect(l.usable, true);
        // read slowly, the way a speed limit does, and the connection must still be good for the next
        a = await l.send('GET', u, {});
        var slow = '';
        await for (final b in a.body) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
          slow += latin1.decode(b);
        }
        expect(slow, 'again');
        a = await l.send('GET', u, {}, timeout: const Duration(seconds: 3));
        expect((a.code, a.length), (200, null));
        expect(heard.first, 'GET /a?b=c HTTP/1.1\r\nHost: 127.0.0.1:${u.port}\r\nRange: bytes=0-\r\n\r\n');
      });
    }

    test('an answer that ends when the server hangs up', () async {
      final (l, u) = await to(await web(['HTTP/1.0 200 OK\r\n\r\nall of it'], hangUp: true));
      expect(await text(await l.send('GET', u, {})), 'all of it');
      expect(l.usable, false);
    });

    for (final (what, answer) in [
      ('a length', 'HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\nhalf'),
      ('a chunk', 'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n50\r\nhalf'),
      ('chunks', 'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nhalf\r\n'),
    ]) {
      test('cut off inside $what is an error', () async {
        final (l, u) = await to(await web([answer], hangUp: true));
        final a = await l.send('GET', u, {});
        await expectLater(text(a), throwsA(isA<HttpProblem>()));
      });
    }

    test('nonsense, silence and endless headers', () async {
      var (l, u) = await to(await web(['SSH-2.0-OpenSSH\r\n\r\n']));
      await expectLater(l.send('GET', u, {}), throwsA(isA<HttpProblem>()));
      (l, u) = await to(await web([]));
      await expectLater(
        l.send('GET', u, {}, timeout: const Duration(milliseconds: 200)),
        throwsA(isA<SocketException>()),
      );
      (l, u) = await to(await web(['HTTP/1.1 200 OK\r\n${'X: ${'y' * 100}\r\n' * 1000}\r\n']));
      await expectLater(l.send('GET', u, {}), throwsA(isA<HttpProblem>()));
      (l, u) = await to(await web([]));
      expect(() => l.send('GET', u, {'Cookie': 'a\r\nHost: other'}), throwsA(isA<HttpProblem>()));
    });

    test('a paused reader holds the server back', () async {
      final l = await ServerSocket.bind(here, 0);
      addTearDown(l.close);
      const size = 64 << 20;
      l.listen((c) async {
        c.add(latin1.encode('HTTP/1.1 200 OK\r\nContent-Length: $size\r\n\r\n'));
        for (var i = 0; i < size >> 16; i++) {
          c.add(Uint8List(1 << 16));
          await c.flush().catchError((_) {});
        }
      }, onError: (_) {});
      final line = await HttpLine.open(Network.system, Uri.parse('http://127.0.0.1:${l.port}/'));
      final a = await line.send('GET', Uri.parse('http://127.0.0.1/'), {});
      var n = 0;
      final done = Completer<void>();
      final sub = a.body.listen((b) => n += b.length, onDone: done.complete, onError: done.completeError);
      sub.pause();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final before = n;
      sub.resume();
      await done.future;
      expect(before, lessThan(8 << 20));
      expect(n, size);
    });

    test('small things: redirects, gzip, limits', () async {
      final zip = latin1.decode(gzip.encode(utf8.encode('feed')));
      final s = await web([
        'HTTP/1.1 302 Found\r\nLocation: /next\r\nContent-Length: 0\r\n\r\n',
        'HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: ${zip.length}\r\n\r\n$zip',
      ]);
      addTearDown(s.close);
      final r = await fetch(Network.system, Uri.parse('http://127.0.0.1:${s.port}/'));
      expect((utf8.decode(r.body), r.at.path), ('feed', '/next'));

      final bomb = latin1.decode(gzip.encode(Uint8List(20 << 20)));
      final t = await web(['HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: ${bomb.length}\r\n\r\n$bomb']);
      addTearDown(t.close);
      await expectLater(
        fetch(Network.system, Uri.parse('http://127.0.0.1:${t.port}/'), most: 1 << 20),
        throwsA(isA<HttpProblem>()),
      );

      final loop = await web(List.filled(20, 'HTTP/1.1 302 Found\r\nLocation: /\r\nContent-Length: 0\r\n\r\n'));
      addTearDown(loop.close);
      await expectLater(
        fetch(Network.system, Uri.parse('http://127.0.0.1:${loop.port}/')),
        throwsA(isA<HttpProblem>()),
      );
    });
  });

  group('one network at a time', testOn: 'mac-os || linux', () {
    late int lo;
    setUpAll(
      () async =>
          lo = (await NetworkInterface.list(includeLoopback: true))
              .firstWhere((i) => i.addresses.any((a) => a.isLoopback))
              .index,
    );
    final name = Platform.isMacOS ? 'lo0' : 'lo';

    test('400 connections, 40 at a time', () async {
      final l = await ServerSocket.bind(here, 0, backlog: 200);
      addTearDown(l.close);
      l.listen((c) => c.addStream(c).then((_) => c.close()).ignore());
      var ok = 0;
      final w = Stopwatch()..start();
      Future<void> some() async {
        for (var i = 0; i < 10; i++) {
          final p = await connectOver(here, l.port, index: lo, device: name);
          final link = TcpLink(p.socket, p.events);
          final got = BytesBuilder();
          final all = Completer<void>();
          link.input.listen((b) {
            got.add(b);
            if (got.length == 1000) all.complete();
          });
          link.add(Uint8List(1000)..fillRange(0, 1000, i));
          await all.future.timeout(const Duration(seconds: 5));
          if (got.toBytes().every((x) => x == i)) ok++;
          link.close();
        }
      }

      await Future.wait([for (var i = 0; i < 40; i++) some()]);
      print('400 connections in ${w.elapsedMilliseconds} ms');
      expect(ok, 400);
    });

    test('refused, and no way there', () async {
      final l = await ServerSocket.bind(here, 0);
      final port = l.port;
      await l.close();
      await expectLater(
        connectOver(here, port, index: lo, device: name),
        throwsA(isA<SocketException>().having((e) => e.message, 'message', 'Connection refused')),
      );
      final w = Stopwatch()..start();
      await expectLater(
        connectOver(InternetAddress('192.0.2.1'), 80, index: lo, device: name, timeout: const Duration(seconds: 1)),
        throwsA(isA<SocketException>()),
      );
      expect(w.elapsedMilliseconds, lessThan(1500));
    });
  });

  test('the next address does not wait for a slow one', () async {
    final l = await ServerSocket.bind(here, 0);
    addTearDown(l.close);
    l.listen((c) => c.destroy());
    final w = Stopwatch()..start();
    final p = await Network.system.connect(
      [InternetAddress('192.0.2.1'), here],
      l.port,
      timeout: const Duration(seconds: 3),
    );
    p.socket.close();
    expect(w.elapsedMilliseconds, lessThan(1500));
    await expectLater(Network.system.connect([], 1), throwsA(isA<SocketException>()));
  });

  test('which networks may be used', () {
    const wifi = Network('wifi', 'Wi-Fi', NetKind.wifi),
        wifiDefault = Network('wifi', 'Wi-Fi', NetKind.wifi, isDefault: true);
    const lan = Network('lan', 'LAN', NetKind.ethernet),
        lanDefault = Network('lan', 'LAN', NetKind.ethernet, isDefault: true);
    const vpn = Network('tun0', 'Work VPN', NetKind.vpn, isDefault: true),
        split = Network('tun0', 'Work VPN', NetKind.vpn);
    String ids(({List<Network> networks, String? vpn}) r) => '${r.networks.map((n) => n.id).join(',')} ${r.vpn}';
    expect(ids(usable([wifi, lanDefault])), 'lan,wifi null');
    expect(ids(usable([wifi, lan, vpn])), 'system Work VPN');
    expect(ids(usable([wifi, lan, vpn], aroundVpn: true)), 'wifi,lan Work VPN');
    expect(ids(usable([wifiDefault, split])), 'wifi null');
    expect(ids(usable([])), 'system null');
    final ports = parsePorts(
      '\nHardware Port: Wi-Fi\nDevice: en0\nEthernet Address: 00\n\nHardware Port: iPhone USB\nDevice: en7\n',
    );
    expect((portKind(ports['en0']!), portKind(ports['en7']!), ports.length), (NetKind.wifi, NetKind.mobile, 2));
  });

  test('a phone plugged into a Mac gets its name at once, not half a minute later', () async {
    var asked = 0, plugged = false;
    final names = PortNames(() async {
      asked++;
      return 'Hardware Port: Wi-Fi\nDevice: en0\n${plugged ? '\nHardware Port: Pixel 7a\nDevice: en5\n' : ''}';
    });
    expect(await names.of(['en0'], 1000), {'en0': 'Wi-Fi'});
    await names.of(['en0'], 4000);
    await names.of(['en0', 'utun3'], 7000);
    expect(asked, 1, reason: 'nothing new, and a tunnel never has a port');

    plugged = true;
    expect((await names.of(['en0', 'en5'], 10000))['en5'], 'Pixel 7a');
    expect(asked, 2);
    await names.of(['en0', 'en5'], 13000);
    expect(asked, 2);

    // a bridge of a virtual machine never gets a name: asking stops after a quarter of a minute
    await names.of(['en0', 'en5', 'bridge100'], 16000);
    await names.of(['en0', 'en5', 'bridge100'], 19000);
    expect(asked, 4);
    await names.of(['en0', 'en5', 'bridge100'], 31500);
    await names.of(['en0', 'en5', 'bridge100'], 34500);
    expect(asked, 4);
    await names.of(['en0', 'en5', 'bridge100'], 62000);
    expect(asked, 5, reason: 'and every half minute anyway');

    // the port is not listed yet when the interface shows up: asked again on the next look
    plugged = false;
    final slow = PortNames(() async {
      asked++;
      return 'Hardware Port: Wi-Fi\nDevice: en0\n${plugged ? '\nHardware Port: Pixel 7a\nDevice: en5\n' : ''}';
    });
    await slow.of(['en0', 'en5'], 1000);
    plugged = true;
    expect((await slow.of(['en0', 'en5'], 4000))['en5'], 'Pixel 7a');

    // networksetup fails once: what was known stays
    var broken = false;
    final shaky = PortNames(() async => broken ? null : 'Hardware Port: Wi-Fi\nDevice: en0\n');
    await shaky.of(['en0'], 1000);
    broken = true;
    expect(await shaky.of(['en0'], 40000), {'en0': 'Wi-Fi'});
  });

  test('the rest of the network tables', () {
    expect(
      defaultRoutes(
        'Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\nwlan0\t00000000\t0100A8C0\t0003\t0\t0\t600\t00000000\t0\t0\t0\ndocker0\t000011AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n',
        '${'0' * 32} 00 ${'0' * 32} 00 fe800000000000000000000000000001 00000400 00000001 00000000 00000003 eth0\n${'0' * 32} 00 ${'0' * 32} 00 ${'0' * 32} ffffffff 00000001 00000000 00200200 lo\n',
      ),
      {'wlan0', 'eth0'},
    );
  });

  test('the networks of this computer', () async {
    final all = await listNetworks();
    print(all.map((n) => '$n: ${n.addresses.length} addresses').join('\n'));
    if (sourceFor(InternetAddress('1.1.1.1')) != null) expect(all.where((n) => n.isDefault), isNotEmpty);
  }, testOn: 'mac-os || linux || windows');

  group('proxy', () {
    test('carries connections, and looks names up itself', () async {
      final p = await SocksServer.start(user: 'me', password: 'secret');
      addTearDown(p.stop);
      final s = await web(['HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nhi']);
      addTearDown(s.close);
      final net = Network(
        'p',
        'Proxy',
        NetKind.other,
        proxy: Socks(p.address, user: 'me', password: 'secret'),
      );
      final r = await fetch(net, Uri.parse('http://files.example:${s.port}/'));
      expect('${latin1.decode(r.body)} ${p.asked}', 'hi [files.example]');
      await expectLater(
        Socks(p.address, user: 'me', password: 'wrong').connect('a', 1),
        throwsA(isA<SocketException>()),
      );
      await expectLater(Socks(p.address).connect('a', 1), throwsA(isA<SocketException>()));
      await s.close();
      await expectLater(
        Socks(p.address, user: 'me', password: 'secret').connect('127.0.0.1', s.port),
        throwsA(isA<SocketException>().having((e) => e.message, 'message', 'Connection refused')),
      );
    });

    test('that is not a proxy, or says nothing', () async {
      final a = await ServerSocket.bind(here, 0), b = await ServerSocket.bind(here, 0);
      addTearDown(() => (a.close(), b.close()).wait);
      a.listen((c) {
        c.listen((_) {}, onError: (_) {});
        c.done.ignore();
        c.write('HTTP/1.1 400 Bad\r\n\r\n');
      });
      b.listen((_) {});
      await expectLater(Socks(PeerAddress(here, a.port)).connect('x', 1), throwsA(isA<SocketException>()));
      await expectLater(
        Socks(PeerAddress(here, b.port)).connect('x', 1, timeout: const Duration(milliseconds: 300)),
        throwsA(anything),
      );
    });
  });

  group('packets', () {
    test('what a socket does not take at once waits and leaves in order', () async {
      // like Windows: one at a time, free again a moment later
      var busy = false;
      final left = <int>[];
      int take(int n) {
        if (busy) return 0;
        busy = true;
        Timer(const Duration(milliseconds: 1), () => busy = false);
        left.add(n);
        return 1;
      }

      final out = Outbox(room: 5);
      addTearDown(out.close);
      expect(
        [for (var i = 0; i < 8; i++) out.add(() => take(i))],
        [true, true, true, true, true, true, false, false],
        reason: 'one leaves, five wait, and there is no room for more',
      );
      await until('all six', () => left.length == 6, seconds: 5);
      expect(left, [0, 1, 2, 3, 4, 5]);
      expect(out.waiting, 0);

      // one that cannot be sent at all is dropped, and the rest goes on
      expect(out.add(() => throw const SocketException('no way there')), false);
      expect(out.add(() => take(10)), true);
      expect(out.add(() => take(11)), true);
      expect(out.add(() => throw const SocketException('no way there')), true, reason: 'not known yet');
      expect(out.add(() => -1), true);
      expect(out.add(() => take(12)), true);
      await until('the rest', () => left.length == 9, seconds: 5);
      expect(left.sublist(6), [10, 11, 12]);
      expect(out.waiting, 0);

      // a socket that takes nothing any more is given up, and does not hold the next ones for ever
      var asked = 0;
      final dead = Outbox();
      addTearDown(dead.close);
      final took = Stopwatch()..start();
      expect(dead.add(() => 0 * asked++), true);
      expect(dead.add(() => take(13)), true);
      await until('giving up', () => dead.waiting == 0, seconds: 5);
      expect(took.elapsedMilliseconds, inInclusiveRange(240, 2000));
      expect(asked, greaterThan(20));
      expect(left.contains(13), false);
      expect(dead.add(() => take(14)), true);
      expect(left.last, 14);

      // closed: nothing is taken and what waited is forgotten
      busy = true;
      final shut = Outbox();
      expect(shut.add(() => take(15)), true);
      shut.close();
      expect(shut.add(() => take(16)), false);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(left.last, 14);
    });

    test('a burst leaves whole and in order, also where the system takes one packet at a time', () async {
      final got = <int>[];
      final a = await Packets.open(0, onPacket: (d, _, _) => got.add(d[0] << 8 | d[1]));
      final b = await Packets.open(0);
      addTearDown(() {
        a.close();
        b.close();
      });
      for (var i = 0; i < 300; i++) {
        final packet = Uint8List(200)
          ..[0] = i >> 8
          ..[1] = i & 0xff;
        expect(b.send(packet, here, a.port), true);
      }
      await until('all of them', () => got.length == 300, seconds: 10, why: () => 'got ${got.length}');
      expect(got, [for (var i = 0; i < 300; i++) i]);
    });

    test('an unreachable address does not stop the rest', () async {
      final got = <String>[], bad = <String>[];
      final a = await Packets.open(0, onPacket: (d, _, _) => got.add(utf8.decode(d)));
      final b = await Packets.open(0)
        ..onUnreachable = (to) => bad.add('$to');
      addTearDown(() {
        a.close();
        b.close();
      });
      final port = b.port;
      void say(String s) => b.send(utf8.encode(s), here, a.port);
      say('one');
      await until('the first', () => got.length == 1);
      final nowhere = InternetAddress('255.255.255.255'); // not allowed without asking for it
      b.send(Uint8List(1), nowhere, 9);
      await until('opening again', () => b.reopened == 1);
      expect('${b.port} ${b.send(Uint8List(1), nowhere, 9)} $bad', '$port false [255.255.255.255:9]');
      say('two');
      await until('the second', () => got.length == 2);
      expect(got, ['one', 'two']);
    });

    test('go through a proxy, and nowhere else when it dies', () async {
      var p = await SocksServer.start();
      final proxyPort = p.address.port;
      final got = <(String, int)>[];
      final server = await RawDatagramSocket.bind(here, 0);
      final direct = <int>[];
      server.listen((_) {
        for (Datagram? d; (d = server.receive()) != null;) {
          direct.add(d!.port);
          server.send(d.data, d.address, d.port);
        }
      });
      Socks? via = Socks(p.address);
      final a = await Packets.open(0, via: () => via, onPacket: (d, _, port) => got.add((utf8.decode(d), port)));
      addTearDown(() {
        a.close();
        server.close();
      });
      Future<void> say(String s) => until('hearing $s', () {
        if (ticks() % 5 == 0) a.send(utf8.encode(s), here, server.port);
        return got.any((g) => g == (s, server.port));
      }, seconds: 8);
      await say('through');
      expect(direct, isNot(contains(a.port)));
      await p.stop();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final before = direct.length;
      for (var i = 0; i < 20; i++) {
        a.send(utf8.encode('leak'), here, server.port);
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(direct.length, before);
      p = await SocksServer.start(port: proxyPort);
      await say('again');
      via = null;
      await say('straight');
      expect(direct, contains(a.port));
      await p.stop();
    });
  });

  test('speed limit', () async {
    final l = Limiter(1 << 20);
    final w = Stopwatch()..start();
    for (var i = 0; i < 64; i++) {
      await l.take(16 << 10);
    }
    expect(w.elapsedMilliseconds, inInclusiveRange(700, 1300));
    final slow = l.take(100 << 20);
    l.rate = 0;
    await slow.timeout(const Duration(seconds: 1));
  });
}
