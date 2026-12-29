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

import 'package:openfetch_engine/src/torrent/crypt.dart';
import 'package:openfetch_engine/src/torrent/dialer.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:openfetch_engine/src/net/packets.dart';
import 'package:openfetch_engine/src/net/rate.dart';
import 'package:openfetch_engine/src/net/utp.dart';
import 'package:openfetch_engine/src/torrent/bits.dart';
import 'package:openfetch_engine/src/torrent/dht.dart';
import 'package:openfetch_engine/src/torrent/tracker.dart';
import 'package:openfetch_engine/src/torrent/address.dart';
import 'package:openfetch_engine/src/torrent/listener.dart';
import 'package:openfetch_engine/src/torrent/metainfo.dart';
import 'package:openfetch_engine/src/torrent/swarm.dart';
import 'package:test/test.dart';

import 'fake_peer.dart';
import 'fake_tracker.dart';
import 'partner.dart';

final _r = Random();
Uint8List newId() => Uint8List.fromList([...'-OF0100-'.codeUnits, for (var i = 0; i < 12; i++) _r.nextInt(256)]);

/// Our side: one torrent with everything around it that the test asks for.
class Ours {
  final Swarm swarm;
  final Listener listener;
  final Packets packets;
  final Dht? dht;
  final Trackers trackers;
  final log = <String>[];
  Utp? utp;
  Timer? _timer;
  Ours._(this.swarm, this.listener, this.packets, this.dht, this.trackers);

  static Future<Ours> start(
    Source s,
    String dir, {
    Limiter? up,
    Limiter? down,
    Crypt crypt = Crypt.prefer,
    List<PeerAddress>? dhtThrough,
    bool utp = false,
    Bits? have,
    SwarmConfig config = const SwarmConfig(),
  }) async {
    final swarms = <String, Swarm>{};
    final dialer = Dialer(crypt: crypt, timeout: const Duration(seconds: 3));
    final greeter = Greeter(swarms, crypt: crypt);
    final l = await Listener.open(0, greeter, on: InternetAddress.loopbackIPv4);
    final packets = await Packets.open(l.port, on: InternetAddress.loopbackIPv4);
    final dht = dhtThrough == null ? null : Dht(packets, patience: const Duration(milliseconds: 500));
    final udp = UdpTrackers(packets, patience: const Duration(milliseconds: 300));
    final carrier = utp ? (Utp(packets)..onIncoming = greeter.welcome) : null;
    if (carrier != null) dialer.utp = (a) => carrier.connect(a.ip, a.port);
    packets.onPacket = (b, ip, port) =>
        (dht?.handle(b, ip, port) ?? false) || udp.handle(b) || (carrier?.handle(b, ip, port) ?? false);
    late final Ours o;
    final w = Swarm(
      hash: s.hash,
      peerId: newId(),
      dir: dir,
      up: up,
      down: down,
      listenPort: l.port,
      config: config,
      dial: (k) => dialer(k, s.hash),
      log: (level, text) => o.log.add('$level: $text'),
    );
    swarms[hex(s.hash)] = w;
    final trackers = Trackers(
      s.trackers.expand((t) => t),
      network: () => Network.system,
      udp: udp,
      about: (e) =>
          Announce(s.hash, w.peerId, port: l.port, up: w.up.total, down: w.down.total, left: w.left, event: e),
      onPeers: (p) => w.addPeers(p, 'tracker'),
      log: (level, text) => o.log.add('$level: $text'),
    );
    o = Ours._(w, l, packets, dht, trackers)..utp = carrier;
    s.webSeeds.forEach(w.addWebSeed);
    await w.start(info: s.info, have: have);
    w.addPeers([for (final p in s.peers) ?PeerAddress.parse(p)], 'link');
    trackers.tick();
    o._timer = Timer.periodic(const Duration(milliseconds: 200), (_) => trackers.tick());
    if (dht != null) {
      await dht.start(dhtThrough!);
      await dht.peers(s.hash, (p) => w.addPeers(p, 'DHT'), port: l.port);
    }
    return o;
  }

  String get state =>
      '${swarm.phase}, ${swarm.picker?.have.count} of ${swarm.info?.pieces} pieces, failure ${swarm.failure}, peers '
      '${[
        for (final p in swarm.peers) '${p.name} ${p.client} ${p.link.kind} ${p.state} asked ${p.asked.length} has ${p.has?.count} pending ${swarm.picker?.pending(p)} rest ${p.restUntil - ticks()} free ${p.free.length} pipe ${p.pipeline} underway ${[for (final i in swarm.picker?.underWay ?? const <int>[]) '$i: ${swarm.picker!.about(i)}']} wants ${[for (var i = 0; i < (swarm.info?.pieces ?? 0); i++)
            if (swarm.picker!.wants(i)) i]}',
      ]}, known '
      '${[for (final k in swarm.known.values) '${k.address} ${k.last}']}, trackers ${[for (final t in trackers.all) t.state]}, web ${[for (final w in swarm.webSeeds) '${w.url.path} ${w.state} busy ${w.busy} fails ${w.fails}']}, log $log';

  Future<void> finish({int seconds = 20}) => until(
    'finishing',
    () => swarm.phase == Phase.seeding || swarm.failure != null,
    seconds: seconds,
    why: () => state,
  );

  Future<void> stop() async {
    _timer?.cancel();
    await trackers.stop();
    dht?.close();
    await swarm.stop();
    utp?.close();
    await listener.close();
    packets.close();
  }
}

void main() {
  late Directory a, b;
  setUp(() {
    a = Directory.systemTemp.createTempSync('ofa');
    b = Directory.systemTemp.createTempSync('ofb');
  });
  tearDown(() {
    a.deleteSync(recursive: true);
    b.deleteSync(recursive: true);
  });
  const album = {
    'Album/one.bin': 3 << 20,
    'Album/sub/two.bin': (1 << 20) + 17,
    'Album/three.txt': 900,
    'Album/none': 0,
  };

  void check(Directory d, Map<String, Uint8List> files) {
    for (final e in files.entries) {
      expect(equal(File('${d.path}/${e.key}').readAsBytesSync(), e.value), true, reason: e.key);
    }
  }

  group('with the Go client', skip: Partner.missing ? 'build it with: go build -o .bin/partner ./cmd/partner' : null, () {
    test('a magnet link, from nothing but a peer', () async {
      final files = makeFiles(a, album);
      final go = await Partner.start(['-piece', '65536', 'seed', a.path]);
      addTearDown(go.stop);
      final us = await Ours.start(Source.magnet(go.magnet), b.path);
      addTearDown(us.stop);
      await us.finish();
      check(b, files);
      expect(us.swarm.peers.first.client, isNotEmpty);
    });

    test('they download from us', () async {
      final files = makeFiles(a, album);
      final go = await Partner.start(['seed', a.path]);
      final source = Source.file(go.torrent);
      await go.stop();
      final us = await Ours.start(source, a.path);
      addTearDown(us.stop);
      expect(us.swarm.phase, Phase.seeding);
      final get = await Partner.start([
        'get',
        b.path,
        'magnet:?xt=urn:btih:${go.hash}&x.pe=127.0.0.1:${us.listener.port}',
      ]);
      addTearDown(get.stop);
      final done = await get.more.firstWhere((m) => m['done'] == true).timeout(const Duration(seconds: 20));
      print('they needed ${done['seconds']} s');
      check(b, files);
      expect(us.swarm.up.total, greaterThan(4 << 20));
    });

    for (final (ours, theirs) in [
      (Crypt.require, 'prefer'),
      (Crypt.require, 'require'),
      (Crypt.prefer, 'require'),
      (Crypt.prefer, 'off'),
      (Crypt.off, 'prefer'),
    ]) {
      test('encryption: we ${ours.name}, they $theirs', () async {
        final files = makeFiles(a, album);
        final go = await Partner.start(['-crypt', theirs, 'seed', a.path]);
        addTearDown(go.stop);
        final us = await Ours.start(Source.magnet(go.magnet), b.path, crypt: ours);
        await us.finish();
        check(b, files);
        final kind = us.swarm.peers.first.link.kind;
        expect(
          kind,
          ours == Crypt.require
              ? 'TCP, encrypted'
              : theirs == 'off' || ours == Crypt.off
              ? 'TCP'
              : startsWith('TCP, encrypted'),
          reason: us.state,
        );
        await go.stop();
        // and the other way around: they come to us
        final c = Directory.systemTemp.createTempSync('ofc');
        addTearDown(() => c.deleteSync(recursive: true));
        final get = await Partner.start([
          '-crypt',
          theirs,
          'get',
          c.path,
          'magnet:?xt=urn:btih:${go.hash}&x.pe=127.0.0.1:${us.listener.port}',
        ]);
        addTearDown(get.stop);
        addTearDown(us.stop);
        await get.more
            .firstWhere((m) => m['done'] == true)
            .timeout(const Duration(seconds: 20), onTimeout: () => fail(us.state));
        check(c, files);
      });
    }

    test('encryption that neither side gives up on', () async {
      makeFiles(a, album);
      final go = await Partner.start(['-crypt', 'require', 'seed', a.path]);
      addTearDown(go.stop);
      final us = await Ours.start(Source.magnet(go.magnet), b.path, crypt: Crypt.off);
      addTearDown(us.stop);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(us.swarm.info, null, reason: us.state);
    });

    for (final kind in ['http', 'udp']) {
      test('found through a tracker ($kind), with honest numbers', () async {
        final files = makeFiles(a, album);
        final tracker = await FakeTracker.start();
        addTearDown(tracker.stop);
        final url = kind == 'http' ? tracker.http : tracker.udp;
        final go = await Partner.start(['-tracker', url, 'seed', a.path]);
        addTearDown(go.stop);
        await until('their announce', () => tracker.told.isNotEmpty);
        if (kind == 'udp') tracker.deaf = 1;
        final us = await Ours.start(
          Source.magnet('magnet:?xt=urn:btih:${go.hash}&tr=${Uri.encodeQueryComponent(url)}'),
          b.path,
        );
        await us.finish();
        check(b, files);
        us.trackers.completed();
        await until('telling the tracker', () => tracker.of('completed').length == 1, why: () => '${tracker.told}');
        await us.stop();
        final total = files.values.fold(0, (n, f) => n + f.length);
        final mine = tracker.told.where((t) => t.from.port == us.listener.port).toList();
        expect(mine.map((t) => t.event), ['started', 'completed', 'stopped'], reason: '${tracker.told}');
        expect((mine[0].left > 0, mine[1].left, mine[1].down, mine[2].up), (true, 0, total, 0), reason: '$mine');
        expect(us.trackers.all.single.seeds, 1);
      });
    }

    test('trackers that fail in every way', () async {
      final tracker = await FakeTracker.start();
      final dead = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = dead.port;
      await dead.close();
      final files = makeFiles(a, album);
      final go = await Partner.start(['seed', a.path]);
      addTearDown(go.stop);
      tracker.failure = 'unregistered torrent';
      final us = await Ours.start(
        Source.magnet(
          'magnet:?xt=urn:btih:${go.hash}&tr=${tracker.http}&tr=${tracker.udp}&tr=http://127.0.0.1:$deadPort/a&tr=udp://127.0.0.1:$deadPort'
          '&tr=udp://no-such-host.invalid:1&tr=wss://x.example&tr=nonsense&x.pe=127.0.0.1:${go.port}',
        ),
        b.path,
      );
      addTearDown(us.stop);
      addTearDown(tracker.stop);
      await us.finish();
      check(b, files);
      await until(
        'every tracker to give up',
        () => us.trackers.all.every((t) => !t.busy && t.fails > 0),
        seconds: 25,
        why: () => us.state,
      );
      final states = {
        for (final t in us.trackers.all) '${t.url.scheme}:${t.url.port == tracker.port ? 'fake' : t.url.host}': t.state,
      };
      expect(states['http:fake'], 'unregistered torrent');
      expect(states['udp:fake'], 'unregistered torrent');
      expect(states['udp:127.0.0.1'], 'No answer');
      expect(states['http:127.0.0.1'], 'Connection refused');
      expect(states['udp:no-such-host.invalid'], contains('no-such-host.invalid'));
      expect(us.trackers.all.length, 5);
      tracker
        ..failure = null
        ..garbage = true;
      us.trackers.all.first.next = 0;
      us.trackers.tick();
      await until('the answer', () => us.trackers.all.first.state.contains('something else'), why: () => us.state);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('found through the DHT, both ways', () async {
      final files = makeFiles(a, album);
      // an own node for them to tell, which then tells a second one of ours
      final middle = await Packets.open(0, on: InternetAddress.loopbackIPv4);
      final node = Dht(middle, patience: const Duration(milliseconds: 500));
      middle.onPacket = node.handle;
      addTearDown(() {
        node.close();
        middle.close();
      });
      final go = await Partner.start(['-dht', '-dhtnodes', '127.0.0.1:${middle.port}', 'seed', a.path]);
      addTearDown(go.stop);
      await until('them to tell our node', () => node.stored(go.hashBytes) > 0, seconds: 40);
      final us = await Ours.start(
        Source.magnet('magnet:?xt=urn:btih:${go.hash}'),
        b.path,
        dhtThrough: [PeerAddress(InternetAddress.loopbackIPv4, middle.port)],
      );
      addTearDown(us.stop);
      await us.finish();
      check(b, files);
      expect(us.swarm.known.values.map((k) => k.source), contains('DHT'), reason: us.state);
      await go.stop();

      // now they ask their way to us: a client of theirs that only knows our node
      final c = Directory.systemTemp.createTempSync('ofc');
      addTearDown(() => c.deleteSync(recursive: true));
      await us.dht!.peers(go.hashBytes, (_) {}, port: us.listener.port);
      final get = await Partner.start([
        '-dht',
        '-dhtnodes',
        '127.0.0.1:${middle.port}',
        'get',
        c.path,
        'magnet:?xt=urn:btih:${go.hash}',
      ]);
      addTearDown(get.stop);
      await get.more
          .firstWhere((m) => m['done'] == true)
          .timeout(const Duration(seconds: 40), onTimeout: () => fail('${us.state} nodes ${node.size}'));
      check(c, files);
    }, timeout: const Timeout(Duration(seconds: 120)));

    for (final crypt in [Crypt.off, Crypt.require]) {
      test('uTP only, encryption ${crypt.name}, both ways', () async {
        final files = makeFiles(a, {'Big/a.bin': 24 << 20, 'Big/b.bin': 77});
        final go = await Partner.start(['-tcp=false', '-utp', '-piece', '262144', 'seed', a.path]);
        var w = Stopwatch()..start();
        final us = await Ours.start(Source.magnet(go.magnet), b.path, utp: true, crypt: crypt);
        addTearDown(us.stop);
        await us.finish(seconds: 60);
        final link = us.swarm.peers.first.link;
        print(
          '24 MB in over uTP: ${24000 ~/ w.elapsedMilliseconds} MB/s, ${link.kind}, port opened again ${us.packets.reopened} times',
        );
        expect(link.kind, crypt == Crypt.off ? 'uTP' : 'uTP, encrypted');
        check(b, files);
        await go.stop();
        final c = Directory.systemTemp.createTempSync('ofc');
        addTearDown(() => c.deleteSync(recursive: true));
        w = Stopwatch()..start();
        final get = await Partner.start([
          '-tcp=false',
          '-utp',
          'get',
          c.path,
          'magnet:?xt=urn:btih:${go.hash}&x.pe=127.0.0.1:${us.listener.port}',
        ]);
        addTearDown(get.stop);
        await get.more
            .firstWhere((m) => m['done'] == true)
            .timeout(const Duration(seconds: 60), onTimeout: () => fail(us.state));
        print(
          '24 MB out over uTP: ${24000 ~/ w.elapsedMilliseconds} MB/s, port opened again ${us.packets.reopened} times',
        );
        check(c, files);
      }, timeout: const Timeout(Duration(seconds: 150)));
    }

    test('web seeds: one good, one that lies, one that has nothing', () async {
      final files = makeFiles(a, album);
      final go = await Partner.start(['-piece', '65536', 'seed', a.path]);
      final torrent = Source.file(go.torrent);
      await go.stop();
      final asked = <String>[];
      Future<HttpServer> serve(String mode) async {
        final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => s.close(force: true));
        s.listen((r) async {
          final f = File('${a.path}${Uri.decodeComponent(r.uri.path).substring(mode.length + 1)}');
          final range = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(r.headers.value('range') ?? '');
          asked.add('$mode ${r.uri.path} ${r.headers.value('range')}');
          if (mode == 'none' || !f.existsSync() || range == null) {
            r.response.statusCode = 404;
          } else {
            final from = int.parse(range[1]!), to = int.parse(range[2]!) + 1;
            final b = f.readAsBytesSync().sublist(from, to);
            if (mode == 'lies') b[b.length ~/ 2] ^= 1;
            r.response
              ..statusCode = 206
              ..contentLength = b.length
              ..add(b);
          }
          await r.response.close();
        });
        return s;
      }

      final good = await serve('good'), lies = await serve('lies'), none = await serve('none');
      String at(HttpServer s, String mode) => 'http://127.0.0.1:${s.port}/$mode';
      final us = await Ours.start(
        Source(
          torrent.hash,
          info: torrent.info,
          webSeeds: [at(lies, 'lies'), at(none, 'none/'), at(good, 'good'), 'ftp://x/y', at(good, 'good')],
        ),
        b.path,
      );
      addTearDown(us.stop);
      await us.finish(seconds: 40);
      check(b, files);
      final by = {for (final w in us.swarm.webSeeds) w.url.path: w};
      expect(by.length, 3);
      expect((by['/lies']!.retired, by['/lies']!.state), (true, 'sent damaged data'), reason: us.state);
      expect(by['/none/']!.retired, true);
      expect(by['/none/']!.state, contains('404'), reason: us.state);
      expect(us.log.where((l) => l.contains('damaged data')).length, 1, reason: us.state);
      expect(by['/good']!.retired, false);
      expect(asked.where((x) => x.startsWith('good')).every((x) => x.contains('/good/Album/')), true, reason: '$asked');
      expect(us.swarm.peers, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 60)));

    group('peers that misbehave', () {
      late Source torrent;
      late Uint8List data;
      late Map<String, Uint8List> files;
      setUp(() async {
        files = makeFiles(a, {'One/big.bin': (2 << 20) + 5});
        final go = await Partner.start(['-piece', '65536', 'seed', a.path]);
        torrent = Source.file(go.torrent);
        await go.stop();
        data = files.values.single;
      });
      Future<Ours> withPeers(List<FakePeer> peers) async {
        for (final p in peers) {
          addTearDown(p.stop);
        }
        final us = await Ours.start(
          Source(torrent.hash, info: torrent.info, peers: [for (final p in peers) p.address]),
          b.path,
        );
        addTearDown(us.stop);
        return us;
      }

      test('one sends damaged data, one is honest', () async {
        final bad = await FakePeer.start(torrent.info!, data, Manner.corrupt),
            good = await FakePeer.start(torrent.info!, data, Manner.honest);
        final us = await withPeers([bad, good]);
        await us.finish();
        check(b, files);
        final known = us.swarm.known[PeerAddress.parse(bad.address)]!;
        expect((known.banned, us.swarm.wasted > 0, us.swarm.peers.length), (true, true, 1), reason: us.state);
        final before = bad.connections;
        await Future<void>.delayed(const Duration(milliseconds: 600));
        expect(bad.connections, before, reason: 'a banned peer is not called again');
      });

      test('one takes the slot away half way, one goes silent, one never gives a slot', () async {
        final chokes = await FakePeer.start(torrent.info!, data, Manner.chokesAfter, after: 30);
        final silent = await FakePeer.start(torrent.info!, data, Manner.silentAfter, after: 30);
        final mute = await FakePeer.start(torrent.info!, data, Manner.mute);
        final us = await withPeers([chokes, silent, mute]);
        await until('both to stop giving', () => chokes.served >= 30 && silent.served >= 30, why: () => us.state);
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(us.swarm.phase, Phase.downloading);
        // nobody is dropped for making us wait
        expect(us.swarm.peers.length, 3, reason: us.state);
        expect(us.swarm.peers.map((p) => p.state), containsAll(['waiting for a slot']), reason: us.state);
        final good = await FakePeer.start(torrent.info!, data, Manner.honest);
        addTearDown(good.stop);
        us.swarm.addPeers([PeerAddress.parse(good.address)!], 'test');
        await us.finish(seconds: 40);
        check(b, files);
      }, timeout: const Timeout(Duration(seconds: 70)));

      test('the only peer loses our requests and is asked again', () async {
        final peer = await FakePeer.start(torrent.info!, data, Manner.forgets, after: 30);
        final us = await withPeers([peer]);
        final w = Stopwatch()..start();
        await us.finish(seconds: 50);
        check(b, files);
        expect(w.elapsed.inSeconds, inInclusiveRange(29, 40));
        expect(us.swarm.peers.single.stalled, false);
      }, timeout: const Timeout(Duration(seconds: 70)));

      test('nonsense and the wrong torrent', () async {
        final garbage = await FakePeer.start(torrent.info!, data, Manner.garbage),
            other = await FakePeer.start(torrent.info!, data, Manner.otherTorrent);
        final us = await withPeers([garbage, other]);
        await until(
          'both to be dropped',
          () => us.swarm.known.values.every((k) => k.last != null) && us.swarm.peers.isEmpty,
          why: () => us.state,
        );
        expect(us.swarm.known[PeerAddress.parse(garbage.address)]!.banned, true);
        expect(us.swarm.known[PeerAddress.parse(other.address)]!.last, 'does not have this torrent');
        expect(us.swarm.phase, Phase.downloading);
      });
    });

    test('speed both ways', () async {
      final files = makeFiles(a, {'Big/a.bin': 200 << 20});
      final go = await Partner.start(['-piece', '1048576', 'seed', a.path]);
      final w = Stopwatch()..start();
      final us = await Ours.start(Source.magnet(go.magnet), b.path);
      await us.finish(seconds: 40);
      final took = w.elapsedMilliseconds;
      await go.stop();
      expect(us.swarm.failure, null);
      expect(equal(File('${b.path}/Big/a.bin').readAsBytesSync(), files.values.first), true);
      final c = Directory.systemTemp.createTempSync('ofc');
      final get = await Partner.start([
        'get',
        c.path,
        'magnet:?xt=urn:btih:${go.hash}&x.pe=127.0.0.1:${us.listener.port}',
      ]);
      final done = await get.more
          .firstWhere((m) => m['done'] == true)
          .timeout(const Duration(seconds: 40), onTimeout: () => {'seconds': null});
      print('200 MB in: ${200 * 1000 ~/ took} MB/s, wasted ${us.swarm.wasted}; 200 MB out: ${done['seconds']} s');
      await get.stop();
      await us.stop();
      c.deleteSync(recursive: true);
      expect(done['seconds'], isNotNull);
    }, timeout: const Timeout(Duration(seconds: 100)));
  });
}
