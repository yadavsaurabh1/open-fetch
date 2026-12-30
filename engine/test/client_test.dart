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
import 'dart:typed_data';

import 'package:openfetch_engine/src/net/network.dart';
import 'package:openfetch_engine/src/net/socks.dart';
import 'package:openfetch_engine/src/torrent/client.dart';
import 'package:openfetch_engine/src/torrent/create.dart';
import 'package:openfetch_engine/src/torrent/metainfo.dart';
import 'package:openfetch_engine/src/torrent/peer.dart';
import 'package:openfetch_engine/src/torrent/picker.dart';
import 'package:test/test.dart';

import 'fake_peer.dart';
import 'fake_tracker.dart';
import 'partner.dart';
import 'socks_server.dart';

void main() {
  late Directory a, b, state;
  final open = <TorrentClient>[];
  setUp(() {
    a = Directory.systemTemp.createTempSync('ofa');
    b = Directory.systemTemp.createTempSync('ofb');
    state = Directory.systemTemp.createTempSync('ofs');
  });
  tearDown(() async {
    for (final c in open) {
      await c.close();
    }
    open.clear();
    for (final d in [a, b, state]) {
      d.deleteSync(recursive: true);
    }
  });
  ClientSettings quiet() => ClientSettings()
    ..on = InternetAddress.loopbackIPv4
    ..dhtHelpers = []
    ..patience = const Duration(milliseconds: 400);
  Future<TorrentClient> client([ClientSettings? s]) async {
    final c = await TorrentClient.start(s ?? quiet(), state.path);
    open.add(c);
    return c;
  }

  const album = {
    'Album/one.bin': 3 << 20,
    'Album/sub/two.bin': (1 << 20) + 17,
    'Album/three.txt': 900,
    'Album/none': 0,
  };
  void check(Directory d, Map<String, Uint8List> files, {Iterable<String>? only}) {
    for (final e in files.entries) {
      if (only != null && !only.contains(e.key)) continue;
      final f = File('${d.path}/${e.key}');
      expect(
        f.existsSync(),
        true,
        reason: '${e.key} is not among ${[for (final x in d.listSync(recursive: true)) x.path]}',
      );
      expect(equal(f.readAsBytesSync(), e.value), true, reason: e.key);
    }
  }

  String about(Torrent t) =>
      '${t.state} ${t.got} of ${t.size}, failure ${t.failure}, peers ${[for (final p in t.swarm?.peers ?? {}) '${p.name} ${p.state}']}, '
      'known ${[for (final k in t.swarm?.known.values ?? <Known>[]) '${k.address} ${k.last}']}, log ${t.log.map((l) => l.text).toList()}';
  Future<void> reach(Torrent t, TorrentState s, {int seconds = 30}) =>
      until(s.name, () => t.state == s || t.failure != null, seconds: seconds, why: () => about(t));

  /// Our own client as the seed. It answers in the order it was asked, which the Go one does not,
  /// so the order pieces arrive in says something.
  Future<(TorrentClient, Uint8List)> seed(String folder, int up) async {
    final s = await TorrentClient.start(quiet(), '${state.path}/seed');
    open.add(s);
    final file = await makeTorrent('${a.path}/$folder', pieceSize: 262144);
    final t = s.add(Source.file(file), a.path)..setLimits(up: up);
    await reach(t, TorrentState.seeding);
    return (s, file);
  }

  test('sequential download, switched on while it runs', () async {
    final files = makeFiles(a, {'Show/a.bin': 24 << 20});
    final (s, file) = await seed('Show', 3000000);
    final c = await client();
    final t = c.add(Source.file(file), b.path, start: false);
    t.swarm?.addPeers([], '');
    t.peers.add('127.0.0.1:${s.port}');
    t.start();
    List<int> here() => [
      for (var i = 0; i < t.info!.pieces; i++)
        if (t.have?[i] == true) i,
    ];
    await until('a few pieces', () => here().length >= 3, why: () => about(t));
    final scattered = here();
    expect(scattered.last, greaterThan(12), reason: 'without the switch they must not come in order: $scattered');

    t.setOrdered(true);
    // what was asked for before the switch still arrives, from anywhere
    final begun = t.swarm!.picker!.underWay.toSet();
    final open = [
      for (var i = 0; i < t.info!.pieces; i++)
        if (!scattered.contains(i) && !begun.contains(i)) i,
    ];
    await until('twenty more', () => here().where(open.contains).length >= 20, why: () => about(t));
    final fresh = here().where(open.contains).toList();
    expect(fresh, open.take(fresh.length), reason: 'begun before the switch: $begun');
    expect(t.got < t.size, true, reason: 'it had finished already, so this proves nothing');

    t.setOrdered(false);
    await reach(t, TorrentState.seeding);
    check(b, files);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('sequential download with one file put first', () async {
    const each = 5 << 20, per = each ~/ 262144;
    final files = makeFiles(a, {'Show/a.bin': each, 'Show/b.bin': each, 'Show/c.bin': each});
    final (s, file) = await seed('Show', 2000000);
    final c = await client();
    final t = c.add(Source.file(file), b.path, start: false);
    final names = [for (final f in t.info!.files) f.path.last];
    t
      ..setOrdered(true)
      ..choose([for (final n in names) n == 'c.bin' ? Want.high : Want.normal]);
    t.swarm?.addPeers([], '');
    t.peers.add('127.0.0.1:${s.port}');
    t.start();
    int of(String name) {
      final f = names.indexOf(name);
      return Iterable.generate(per, (i) => f * per + i).where((p) => t.have?[p] == true).length;
    }

    await until('the file that goes first', () => of('c.bin') == per, why: () => about(t));
    // before the seed lets us in it names a few pieces that may be asked for at once, from anywhere
    final early = of('a.bin') + of('b.bin');
    expect(early, lessThan(3), reason: 'the others came before the first one was here');
    await until('the next', () => of('a.bin') == per, why: () => about(t));
    expect(of('b.bin'), lessThanOrEqualTo(early), reason: 'the last file came before the one in front of it');
    await reach(t, TorrentState.seeding);
    check(b, files);
  }, timeout: const Timeout(Duration(seconds: 60)));

  group('with the Go client', skip: Partner.missing ? 'the Go partner is not built' : null, () {
    test('a magnet link from start to finish, kept after a restart', () async {
      final files = makeFiles(a, album);
      final go = await Partner.start(['-piece', '65536', 'seed', a.path]);
      addTearDown(go.stop);
      var c = await client();
      var t = c.add(Source.magnet(go.magnet), b.path);
      await reach(t, TorrentState.seeding);
      check(b, files);
      expect(
        (t.got, t.size, t.name, t.downloaded >= t.size),
        (t.size, files.values.fold(0, (n, f) => n + f.length), 'Album', true),
      );
      await c.close();
      open.clear();
      c = await client();
      t = (await c.restore()).single;
      await reach(t, TorrentState.seeding);
      expect(
        (t.swarm!.down.total, t.downloaded >= t.size, t.name),
        (0, true, 'Album'),
        reason: 'nothing is fetched or checked again',
      );
    });

    test('pause, restart of the program, and going on where it was', () async {
      final files = makeFiles(a, {'Big/a.bin': 12 << 20});
      final go = await Partner.start(['-piece', '262144', '-up', '3000000', 'seed', a.path]);
      addTearDown(go.stop);
      var c = await client();
      var t = c.add(Source.magnet(go.magnet), b.path);
      await until('a part of it', () => t.got > 2 << 20, why: () => about(t));
      await t.pause();
      final got = t.got;
      expect(
        (t.state, got < t.size, File('${b.path}/Big/a.bin.part').lengthSync()),
        (TorrentState.stopped, true, 12 << 20),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(t.got, got, reason: 'paused means nothing comes in');
      await c.close();
      open.clear();
      c = await client();
      t = (await c.restore()).single;
      expect((t.state, t.got), (TorrentState.stopped, got), reason: 'it was paused, so it stays paused');
      t.start();
      await reach(t, TorrentState.seeding);
      check(b, files);
      expect(t.swarm!.down.total, lessThanOrEqualTo((12 << 20) - got + (1 << 20)), reason: 'only the rest is fetched');
      expect(File('${b.path}/Big/a.bin.part').existsSync(), false);
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('after a crash, what is on the disk is found again', () async {
      final files = makeFiles(a, {'Big/a.bin': 12 << 20});
      final go = await Partner.start(['-piece', '262144', '-up', '3000000', 'seed', a.path]);
      addTearDown(go.stop);
      var c = await client();
      var t = c.add(Source.magnet(go.magnet), b.path);
      await until('a part of it', () => t.got > 3 << 20, why: () => about(t));
      final got = t.got;
      await c.abandon();
      open.clear();
      c = await client();
      t = (await c.restore()).single;
      await until(
        'the check',
        () => t.state == TorrentState.downloading || t.state == TorrentState.seeding,
        why: () => about(t),
      );
      expect(t.got, greaterThanOrEqualTo(got - (1 << 20)), reason: about(t));
      await reach(t, TorrentState.seeding);
      check(b, files);
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('choosing files', () async {
      final files = makeFiles(a, album);
      final go = await Partner.start(['-piece', '65536', 'seed', a.path]);
      addTearDown(go.stop);
      final c = await client();
      final t = c.add(Source.file(go.torrent), b.path, start: false);
      final names = [for (final f in t.info!.files) f.path.join('/')];
      t.choose([for (final n in names) n.endsWith('two.bin') ? Want.normal : Want.skip]);
      t.swarm?.addPeers([], '');
      t.peers.add('127.0.0.1:${go.port}');
      t.start();
      await reach(t, TorrentState.seeding);
      check(b, files, only: ['Album/sub/two.bin']);
      expect(File('${b.path}/Album/one.bin').existsSync() || File('${b.path}/Album/one.bin.part').existsSync(), false);
      expect(t.got < t.size, true);
      t.choose([for (final _ in names) Want.normal]);
      await until('going on', () => t.state == TorrentState.downloading || t.got == t.size, why: () => about(t));
      await reach(t, TorrentState.seeding);
      check(b, files);
    });

    test('a skipped file in a folder of its own, next to one that is wanted', () async {
      // the piece on the border belongs to both, so a part of the skipped file has to be written too
      final files = makeFiles(a, {'Show/film.bin': (1 << 20) + 700, 'Show/Subs/words.txt': 200000});
      final go = await Partner.start(['-piece', '65536', 'seed', a.path]);
      addTearDown(go.stop);
      final c = await client();
      final t = c.add(Source.file(go.torrent), b.path, start: false);
      final names = [for (final f in t.info!.files) f.path.last];
      t.choose([for (final n in names) n == 'film.bin' ? Want.normal : Want.skip]);
      t.swarm?.addPeers([], '');
      t.peers.add('127.0.0.1:${go.port}');
      t.start();
      await until('the film', () => t.got >= (1 << 20) + 700 || t.failure != null, why: () => about(t));
      expect(t.failure, null);
      // the name comes a moment after the last piece: the file is closed and renamed first
      await until('the film under its own name', () => File('${b.path}/Show/film.bin').existsSync());
      check(b, files, only: ['Show/film.bin']);
      expect(File('${b.path}/Show/Subs/words.txt').existsSync(), false);
      expect(t.got < t.size, true);
      t.choose([for (final _ in names) Want.normal]);
      await reach(t, TorrentState.seeding);
      check(b, files);
    });

    test('what a player asks for comes first, also from a seed that answers in no order', () async {
      final files = makeFiles(a, {'Film/film.bin': 12 << 20, 'Film/note.txt': 50});
      final go = await Partner.start(['-piece', '262144', '-up', '1500000', 'seed', a.path]);
      addTearDown(go.stop);
      final c = await client();
      final t = c.add(Source.magnet(go.magnet), b.path);
      await until('what is in it', () => t.info != null, why: () => about(t));
      final at = [for (final f in t.info!.files) f.path.last].indexOf('film.bin');
      // players read the end of a file first, often before the torrent has looked at its folder
      final w = Stopwatch()..start();
      final got = BytesBuilder();
      await for (final part in t.read(at, start: (12 << 20) - 100000)) {
        got.add(part);
      }
      expect(equal(got.takeBytes(), Uint8List.sublistView(files['Film/film.bin']!, (12 << 20) - 100000)), true);
      expect(w.elapsedMilliseconds, lessThan(2500), reason: 'the whole torrent takes 8 seconds');
      expect(t.got < 6 << 20, true);
      await reach(t, TorrentState.seeding);
      check(b, files);
      expect(t.wasted < 2 << 20, true, reason: 'taking requests back must not throw much away: ${t.wasted}');
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('playing from the middle while it downloads', () async {
      final files = makeFiles(a, {'Film/film.bin': 16 << 20, 'Film/note.txt': 50});
      final go = await Partner.start(['-piece', '262144', '-up', '2000000', 'seed', a.path]);
      addTearDown(go.stop);
      final c = await client();
      final t = c.add(Source.magnet(go.magnet), b.path)..setOrdered(true);
      await reach(t, TorrentState.downloading);
      final at = [for (final f in t.info!.files) f.path.last].indexOf('film.bin');
      final got = BytesBuilder();
      await for (final part in t.read(at, start: 10 << 20, end: (10 << 20) + 700000)) {
        got.add(part);
      }
      expect(
        equal(got.takeBytes(), Uint8List.sublistView(files['Film/film.bin']!, 10 << 20, (10 << 20) + 700000)),
        true,
      );
      expect(t.got < t.size, true, reason: 'it had finished already, so this proves nothing');
      expect(t.swarm!.plays, isEmpty);
      await t.pause();
      await expectLater(t.read(at).first, throwsA(isA<StateError>()));
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('seeding ends at the limit and stays ended', () async {
      makeFiles(a, album);
      final go = await Partner.start(['seed', a.path]);
      addTearDown(go.stop);
      final c = await client();
      final t = c.add(Source.magnet(go.magnet), b.path)..seedFor = const Duration(seconds: 2);
      await reach(t, TorrentState.done);
      expect(t.finishedAt > 0, true);
      await t.pause();
      expect(t.state, TorrentState.done);
      await c.close();
      open.clear();
      final again = (await (await client()).restore()).single;
      expect(again.state, TorrentState.done);
    });

    test('a finished file that is gone or cut short is noticed and fetched again', () async {
      final files = makeFiles(a, album);
      final go = await Partner.start(['-piece', '65536', 'seed', a.path]);
      addTearDown(go.stop);
      final c = await client();
      final t = c.add(Source.magnet(go.magnet), b.path);
      await reach(t, TorrentState.seeding);
      await t.pause();
      File('${b.path}/Album/sub/two.bin').deleteSync();
      final one = File('${b.path}/Album/one.bin');
      one.writeAsBytesSync(one.readAsBytesSync().sublist(0, 1 << 20));
      t.start();
      await until(
        'noticing',
        () => t.state == TorrentState.downloading || t.swarm?.down.total != 0,
        why: () => about(t),
      );
      await reach(t, TorrentState.seeding);
      check(b, files);
    });

    test('trackers, checking again, and deleting with the files', () async {
      final files = makeFiles(a, album);
      final tracker = await FakeTracker.start();
      addTearDown(tracker.stop);
      final go = await Partner.start(['-tracker', tracker.http, 'seed', a.path]);
      addTearDown(go.stop);
      await until('their announce', () => tracker.told.isNotEmpty);
      final c = await client();
      final t = c.add(Source.file(go.torrent), b.path);
      expect(c.add(Source.magnet('magnet:?xt=urn:btih:${go.hash}&tr=${tracker.udp}'), 'elsewhere'), same(t));
      await reach(t, TorrentState.seeding);
      check(b, files);
      await until(
        'both trackers',
        () => t.trackers!.all.length == 2 && t.trackers!.all.every((x) => x.state == 'working'),
        why: () => '${[for (final x in t.trackers!.all) x.state]}',
      );
      // someone changes a file behind our back
      final f = File('${b.path}/Album/three.txt');
      f.writeAsBytesSync(f.readAsBytesSync()..[5] ^= 1);
      await t.recheck();
      await until(
        'the damage to be found',
        () => t.swarm != null && t.swarm!.down.total > 0 && t.state == TorrentState.seeding,
        why: () => about(t),
      );
      check(b, files);
      File('${b.path}/Album/mine.txt').writeAsStringSync('not part of the torrent');
      await c.remove(t, files: true);
      expect(tracker.of('stopped').where((x) => x.from.port == c.port), isNotEmpty);
      expect(
        Directory(b.path)
            .listSync(recursive: true)
            .map((e) => e.path.substring(b.path.length).replaceAll(r'\', '/'))
            .toList(),
        ['/Album', '/Album/mine.txt'],
      );
      expect(state.listSync(), isEmpty);
      expect(c.torrents, isEmpty);
    });

    test('a port that is taken, and a second program on the same folder of files', () async {
      final busy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(busy.close);
      final c = await client(quiet()..port = busy.port);
      expect(c.port, isNot(busy.port));
      expect(c.packets.port, c.port);
      final d = await TorrentClient.start(quiet()..port = c.port, '${state.path}/second');
      open.add(d);
      expect((d.port == c.port, d.packets.port), (false, d.port));
    });

    test('only through the proxy, and nothing at all when the proxy is dead', () async {
      final files = makeFiles(a, album);
      final go = await Partner.start(['-piece', '65536', 'seed', a.path]);
      addTearDown(go.stop);
      final torrent = Source.file(go.torrent);
      var proxy = await SocksServer.start();
      final at = proxy.address;
      final tracker = await FakeTracker.start();
      addTearDown(tracker.stop);
      final c = await client(quiet()..route = () => Network('warp', 'WARP', NetKind.warp, proxy: Socks(at)));
      var t = c.add(Source.magnet('${go.magnet}&tr=${tracker.udp}&tr=${tracker.http}'), b.path);
      await reach(t, TorrentState.seeding);
      check(b, files);
      await until(
        'both trackers',
        () => tracker.told.where((x) => x.from.port != go.port).length >= 2,
        why: () => '${tracker.told}',
      );
      expect((proxy.tcp > 0, proxy.udp > 0), (true, true), reason: 'connections and packets both went through it');
      await c.remove(t, files: true);
      await proxy.stop();

      final peer = await FakePeer.start(torrent.info!, files.values.first, Manner.mute);
      addTearDown(peer.stop);
      final before = tracker.told.length;
      t = c.add(
        Source.magnet(
          'magnet:?xt=urn:btih:${go.hash}&x.pe=127.0.0.1:${go.port}&x.pe=${peer.address}&tr=${tracker.udp}&tr=${tracker.http}',
        ),
        b.path,
      );
      await Future<void>.delayed(const Duration(seconds: 3));
      expect((t.info, peer.connections, tracker.told.length), (null, 0, before), reason: about(t));
      proxy = await SocksServer.start(port: at.port);
      addTearDown(proxy.stop);
      await reach(t, TorrentState.seeding, seconds: 40);
      expect(proxy.tcp > 0, true);
    }, timeout: const Timeout(Duration(seconds: 120)));
  });
}
