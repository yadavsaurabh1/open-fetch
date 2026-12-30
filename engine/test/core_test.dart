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

import 'dart:convert';
import 'dart:io';

import 'package:openfetch_engine/src/core/core.dart';
import 'package:openfetch_engine/src/core/rss.dart';
import 'package:openfetch_engine/src/core/settings.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:openfetch_engine/src/net/socks.dart';
import 'package:test/test.dart';

import 'fake_web.dart';
import 'partner.dart';
import 'socks_server.dart';

const mb = 1 << 20;

void main() {
  late Directory state, files;
  late List<Network> nets;
  var warp = false;
  var now = DateTime(2027, 1, 4, 12);
  final cores = <Core>[];
  final servers = <FakeWeb>[];
  final proxies = <SocksServer>[];
  Settings? first;

  setUp(() {
    state = Directory.systemTemp.createTempSync('ofc');
    files = Directory.systemTemp.createTempSync('ofcf');
    nets = [Network.system];
    warp = false;
    now = DateTime(2027, 1, 4, 12);
    first = null;
  });
  tearDown(() async {
    for (final c in cores) {
      await c.close();
    }
    cores.clear();
    for (final s in servers) {
      await s.stop();
    }
    servers.clear();
    for (final p in proxies) {
      await p.stop();
    }
    proxies.clear();
    state.deleteSync(recursive: true);
    files.deleteSync(recursive: true);
  });

  Future<Core> open() async {
    final c = await Core.open(
      state.path,
      files.path,
      prepare: (c) {
        c
          ..list = (() async => nets)
          ..checkOnline = ((n) async => null)
          ..warpAnswers = ((_) async => warp)
          ..clock = (() => now)
          ..tuneTorrents = (s) => s
            ..on = InternetAddress.loopbackIPv4
            ..dhtHelpers = []
            ..patience = const Duration(milliseconds: 400);
        if (first != null) c.settings = first!;
      },
    );
    cores.add(c);
    return c;
  }

  Future<FakeWeb> web(int size, {int speed = 0}) async {
    final s = await FakeWeb.start(size)
      ..speed = speed;
    servers.add(s);
    return s;
  }

  Future<(SocksServer, Network)> proxy(String id, {bool metered = false, bool isDefault = false}) async {
    final p = await SocksServer.start();
    proxies.add(p);
    return (p, Network(id, id, NetKind.other, proxy: Socks(p.address), metered: metered, isDefault: isDefault));
  }

  Map<String, Object?> rowOf(Core c, String id) => c.row(c.item(id));
  String about(Core c) => [
    for (final it in c.items)
      '${it.id} ${it.status} want ${it.want} waiting "${it.waiting}" ${c.row(it)['got']} ${c.row(it)['fault']}',
  ].join('; ');
  Future<void> reach(Core c, String id, String status, {int seconds = 30}) =>
      until('$id $status', () => c.item(id).status == status, seconds: seconds, why: () => about(c));
  Future<void> waits(Core c, String id, String why) =>
      until('$id waits for $why', () => c.item(id).waiting == why, why: () => about(c));

  test('only so many run at a time, in the order of the list', () async {
    first = Settings(files.path)..active = 2;
    final c = await open();
    final f = await web(3 * mb, speed: mb ~/ 2);
    final ids = [for (var i = 0; i < 4; i++) await c.add(AddRequest(url: '${f.url}?n=$i'))];
    await reach(c, ids[1], 'running');
    await waits(c, ids[2], 'queue');
    expect([for (final id in ids) c.item(id).status], ['running', 'running', 'paused', 'paused']);
    expect(c.item(ids[3]).waiting, 'queue');
    // the last one is moved to the front: it runs as soon as there is room
    await c.move(ids[3], 0);
    await c.want(ids[0], false);
    await reach(c, ids[3], 'running');
    expect(c.item(ids[2]).status, 'paused');
    f.speed = 0;
    await c.want(ids[0], true);
    for (final id in ids) {
      await reach(c, id, 'done');
    }
    expect(files.listSync().length, 4);
    await until('the queue lets go of them', () => c.items.every((i) => !i.want));
    jsonEncode(c.state());
    jsonEncode(c.detail(ids[0]));
  });

  test('closing and opening again: what ran runs on, what was paused stays paused', () async {
    var c = await open();
    final f = await web(4 * mb, speed: mb ~/ 2);
    final a = await c.add(AddRequest(url: '${f.url}?a')),
        b = await c.add(AddRequest(url: '${f.url}?b', name: 'mine.bin'));
    final later = await c.add(AddRequest(url: '${f.url}?c', later: true));
    await until(
      'some of both',
      () => (rowOf(c, a)['got'] as int) > mb ~/ 4 && (rowOf(c, b)['got'] as int) > mb ~/ 4,
      why: () => about(c),
    );
    await c.want(b, false);
    final got = rowOf(c, a)['got'] as int;
    await c.close();
    cores.clear();
    f.speed = 0;
    final asked = f.asked.length;
    c = await open();
    expect([for (final it in c.items) it.id], [a, b, later]);
    expect((c.item(b).status, c.item(later).status, rowOf(c, b)['name']), ('paused', 'paused', 'mine.bin'));
    await reach(c, a, 'done');
    expect(
      f.asked.skip(asked).where((r) => r.path.isNotEmpty && r.from == 0 && r.to == null).length,
      0,
      reason: 'nothing starts over, got was $got',
    );
    expect((c.item(b).status, c.item(b).want), ('paused', false));
    await c.remove(b);
    await c.remove(later);
    await c.remove(a, files: true);
    expect(c.items, isEmpty);
    expect(files.listSync().map((e) => e.path).toList(), isEmpty);
    expect(Directory('${state.path}/items').listSync(), isEmpty);
  });

  test('the schedule holds everything and sets the speed', () async {
    first = Settings(files.path)
      ..down = 5 * mb
      ..rules = [Schedule(from: 11 * 60, to: 13 * 60, pause: true), Schedule(from: 13 * 60, to: 14 * 60, down: mb)];
    final c = await open();
    final f = await web(2 * mb);
    final id = await c.add(AddRequest(url: f.url));
    await waits(c, id, 'schedule');
    expect((c.state()['held'], c.item(id).status, f.asked.length), (true, 'paused', 0));
    now = DateTime(2027, 1, 4, 13, 1);
    final w = Stopwatch()..start();
    await reach(c, id, 'done');
    expect(w.elapsedMilliseconds, greaterThan(1200), reason: 'the entry for this hour allows 1 MB a second');
    expect((c.state()['limitDown'], c.state()['rule']), (mb, 1));
    now = DateTime(2027, 1, 4, 15);
    await until('the usual limit', () => c.state()['limitDown'] == 5 * mb);
  });

  test('a running download is stopped when the schedule says so', () async {
    final c = await open();
    final f = await web(4 * mb, speed: mb ~/ 2);
    final id = await c.add(AddRequest(url: f.url));
    await reach(c, id, 'running');
    await c.setSettings(Settings(files.path)..rules = [Schedule(from: 0, to: 1439, pause: true)]);
    await waits(c, id, 'schedule');
    await until('it has stopped', () => c.item(id).status == 'paused');
    expect(c.item(id).want, true);
    await until('the server is left alone', () => f.open == 0);
  });

  test('mobile data only when allowed, and networks that are switched off', () async {
    final (pm, mobile) = await proxy('mobile', metered: true);
    nets = [mobile];
    final c = await open();
    final f = await web(mb);
    final id = await c.add(AddRequest(url: f.url));
    await waits(c, id, 'metered');
    expect((pm.tcp, c.item(id).status), (0, 'paused'));
    await c.setSettings(Settings(files.path)..metered = true);
    await reach(c, id, 'done');
    expect(pm.tcp > 0, true);

    await c.setSettings(
      Settings(files.path)
        ..offNetworks = ['mobile']
        ..metered = true,
    );
    final id2 = await c.add(AddRequest(url: f.url, again: true));
    await waits(c, id2, 'network');
    final (_, wifi) = await proxy('wifi');
    nets = [mobile, wifi];
    await c.networksChanged();
    await reach(c, id2, 'done');
    expect((c.state()['networks'] as List).map((n) => (n as Map)['used']).toList(), [false, true]);
  });

  test('several networks: both are used, one that wants a sign-in is left out, the switch turns it off', () async {
    final (p1, one) = await proxy('one', isDefault: true);
    final (p2, two) = await proxy('two');
    final (p3, three) = await proxy('three');
    nets = [one, two, three];
    final f = await web(6 * mb, speed: mb);
    first = Settings(files.path);
    var c = await Core.open(
      state.path,
      files.path,
      prepare: (c) => c
        ..list = (() async => nets)
        ..checkOnline = ((n) async => n.id == 'three' ? 'This network wants you to sign in first' : null)
        ..warpAnswers = ((_) async => false),
    );
    cores.add(c);
    final id = await c.add(AddRequest(url: f.url));
    await reach(c, id, 'done');
    expect((p1.carried > mb, p2.carried > mb, p3.tcp), (true, true, 0));
    final shown = {for (final n in c.state()['networks'] as List) (n as Map)['id']: (n['used'], n['error'])};
    expect(shown, {
      'one': (true, null),
      'two': (true, null),
      'three': (false, 'This network wants you to sign in first'),
    });

    // the check can be wrong, on a network that blocks what it asks for: then the user's word counts
    await c.setSettings(Settings(files.path)..trustedNetworks = ['three']);
    final id3 = await c.add(AddRequest(url: f.url, again: true));
    await reach(c, id3, 'done');
    expect(p3.carried > mb ~/ 2, true, reason: 'the third one carried ${p3.carried}');
    final trusted = {for (final n in c.state()['networks'] as List) (n as Map)['id']: (n['used'], n['error'])};
    expect(trusted['three'], (
      true,
      'This network wants you to sign in first',
    ), reason: 'what the check said stays visible');
    expect(Settings.fromJson(c.settings.toJson().cast(), files.path).trustedNetworks, ['three']);

    await c.setSettings(Settings(files.path)..combine = false);
    final before = p2.carried;
    final id2 = await c.add(AddRequest(url: f.url, again: true));
    await reach(c, id2, 'done');
    expect(p2.carried, before, reason: 'with the switch off only the main network is used');
  });

  test('WARP: only, always, and as the last resort', () async {
    final (pw, _) = await proxy('warp');
    final (pd, direct) = await proxy('direct');
    nets = [direct];
    final f = await web(mb);
    Settings s(String mode) => Settings(files.path)
      ..warpAddress = '127.0.0.1:${pw.address.port}'
      ..warpDownloads = mode;
    first = s(Warp.only);
    final c = await open();
    var id = await c.add(AddRequest(url: f.url));
    await waits(c, id, 'warp');
    expect((pd.tcp, pw.tcp), (0, 0), reason: 'nothing goes around WARP when only WARP is allowed');
    warp = true;
    await c.networksChanged();
    await reach(c, id, 'done');
    expect((pd.tcp, pw.tcp > 0), (0, true));

    await c.setSettings(s(Warp.always));
    var before = pd.tcp;
    id = await c.add(AddRequest(url: f.url, again: true));
    await reach(c, id, 'done');
    expect(pd.tcp, before);
    warp = false;
    await c.networksChanged();
    id = await c.add(AddRequest(url: f.url, again: true));
    await reach(c, id, 'done');
    expect(pd.tcp > before, true, reason: 'always means whenever it runs: without it the direct way is taken');

    // the direct way is dead: after a while WARP is tried, and not before
    warp = true;
    await c.setSettings(s(Warp.fallback));
    final warpBefore = pw.tcp;
    id = await c.add(AddRequest(url: f.url, again: true));
    await reach(c, id, 'done');
    expect(pw.tcp, warpBefore, reason: 'the direct way works, so WARP is left alone');
    pd.deaf = true;
    id = await c.add(AddRequest(url: f.url, again: true));
    await reach(c, id, 'done', seconds: 40);
    expect(pw.tcp > warpBefore, true);
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('no network at all: it fails, waits, and goes on when one comes back', () async {
    final (p, net) = await proxy('one');
    nets = [net];
    first = Settings(files.path)..giveUpMinutes = 1;
    final c = await open();
    final f = await web(mb);
    await p.stop();
    final id = await c.add(AddRequest(url: f.url));
    await until(
      'trouble shows',
      () => (c.detail(id)['log'] as List).isNotEmpty || c.item(id).status == 'failed',
      seconds: 30,
      why: () => about(c),
    );
    expect(c.item(id).want, true);
    final (_, back) = await proxy('two');
    nets = [back];
    await c.networksChanged();
    await reach(c, id, 'done');
  });

  test('adding: what is refused and what is there twice', () async {
    final c = await open();
    final f = await web(mb, speed: mb ~/ 4);
    for (final bad in ['', 'hello', 'ftp://a/b', 'http://', 'magnet:?xt=urn:btih:zz']) {
      await expectLater(c.add(AddRequest(url: bad)), throwsA(isA<Refused>()), reason: bad);
    }
    await expectLater(c.add(AddRequest(url: f.url, dir: 'relative')), throwsA(isA<Refused>()));
    await expectLater(c.add(AddRequest(url: f.url, mirrors: ['nope'])), throwsA(isA<Refused>()));
    expect(c.items, isEmpty);
    final id = await c.add(AddRequest(url: f.url));
    await expectLater(c.add(AddRequest(url: f.url)), throwsA(isA<Twice>().having((t) => t.id, 'id', id)));
    final id2 = await c.add(AddRequest(url: f.url, again: true));
    expect(id2 == id, false);
    expect(() => c.item('nothing'), throwsA(isA<Refused>()));
    expect(() => c.chooseFiles(id, [1]), throwsA(isA<Refused>()));
    f.speed = 0;
    await reach(c, id, 'done');
    await reach(c, id2, 'done');
    expect({rowOf(c, id)['name'], rowOf(c, id2)['name']}, {'data.bin', 'data (1).bin'});
    // a finished one does not stand in the way of fetching it again
    final id3 = await c.add(AddRequest(url: f.url));
    await reach(c, id3, 'done');
  });

  test('folders by kind, a look before adding, and settings that last', () async {
    final videos = Directory('${files.path}/Videos');
    var c = await open();
    await expectLater(c.setSettings(Settings(files.path)..conns = 0), throwsA(isA<Refused>()));
    await c.setSettings(
      Settings(files.path)
        ..folders = {'video': videos.path}
        ..conns = 3,
    );
    final f = await web(mb)
      ..disposition = 'attachment; filename="clip.mp4"';
    final seen = await c.inspect(text: f.url);
    expect(
      (seen['kind'], seen['name'], seen['size'], seen['resumable'], seen['dir'], seen['id']),
      ('file', 'clip.mp4', mb, true, videos.path, null),
    );
    await expectLater(c.inspect(text: 'nonsense'), throwsA(isA<Refused>()));
    final id = await c.add(AddRequest(url: 'http://127.0.0.1:${f.port}/a/film.mkv'));
    await reach(c, id, 'done');
    expect(File('${videos.path}/clip.mp4').existsSync(), true, reason: 'the folder goes by the name in the link');
    expect(f.peak <= 3, true);
    await c.close();
    cores.clear();
    c = await open();
    expect(c.settings.conns, 3);
    expect(c.settings.folders, {'video': videos.path});
    await c.close();
    cores.clear();
    File('${state.path}/settings.json').writeAsStringSync('{"conns": 0}');
    c = await open();
    expect(c.settings.conns, 8, reason: 'settings that make no sense give way to the usual ones');
  });

  group('feeds', () {
    late HttpServer feed;
    var body = '';
    var code = 200;
    setUp(() async {
      code = 200;
      feed = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      feed.listen((r) {
        r.response
          ..statusCode = code
          ..write(body)
          ..close();
      });
    });
    tearDown(() => feed.close(force: true));
    String rss(FakeWeb f, List<String> titles) =>
        '<rss><channel><title>Releases</title>${titles.map((t) => '<item><title>$t</title><guid>$t</guid><enclosure url="${f.url}?${Uri.encodeComponent(t)}"/></item>').join()}</channel></rss>';

    test('the first look adds nothing, later ones add what the rules ask for', () async {
      final c = await open();
      final f = await web(mb ~/ 4);
      final url = 'http://127.0.0.1:${feed.port}/feed.xml';
      body = rss(f, ['Ubuntu 26.04 desktop', 'Ubuntu 26.04 server']);
      await expectLater(
        c.setFeeds([
          Feed(url, rules: [FeedRule(include: '')]),
        ]),
        throwsA(isA<Refused>()),
      );
      await expectLater(c.setFeeds([Feed(url), Feed(url)]), throwsA(isA<Refused>()));
      await expectLater(c.setFeeds([Feed('nope')]), throwsA(isA<Refused>()));
      final sub = Directory('${files.path}/isos');
      await c.setFeeds([
        Feed(
          url,
          rules: [FeedRule(include: 'ubuntu desktop', exclude: 'beta', dir: sub.path)],
        ),
      ]);
      expect(await c.checkFeed(url), null);
      expect((c.items.length, c.feeds.single.name, c.feeds.single.items!.length), (0, 'Releases', 2));
      body = rss(f, [
        'Ubuntu 26.10 desktop',
        'Ubuntu 26.10 desktop beta',
        'Ubuntu 26.10 server',
        'Ubuntu 26.04 desktop',
      ]);
      await c.checkFeed(url);
      expect(c.items.length, 1);
      await reach(c, c.items.single.id, 'done');
      expect(sub.listSync().length, 1);
      expect(c.feeds.single.items!.map((i) => i.added).toList(), [true, false, false, false]);
      await c.checkFeed(url);
      expect(c.items.length, 1, reason: 'seen once is seen');

      // the list survives a restart, and so does what was seen
      await c.close();
      cores.clear();
      final d = await open();
      expect(
        (d.feeds.single.url, d.feeds.single.rules.single.include, d.feeds.single.items!.first.added),
        (url, 'ubuntu desktop', true),
      );
      await d.checkFeed(url);
      expect(d.items.length, 1);

      body = 'this is no feed';
      expect(await d.checkFeed(url), contains('not a feed'));
      code = 500;
      expect(await d.checkFeed(url), contains('500'));
      expect(d.feeds.single.items!.length, 4, reason: 'an error keeps what was there');
      await expectLater(d.checkFeed('http://127.0.0.1:1/x'), throwsA(isA<Refused>()));
    });

    test('a feed is looked at on its own when its time has come', () async {
      final c = await open();
      final f = await web(1000);
      final url = 'http://127.0.0.1:${feed.port}/feed.xml';
      body = rss(f, ['one']);
      await c.setFeeds([
        Feed(url, minutes: 5, rules: [FeedRule(include: 'two')]),
      ]);
      await until('the first look', () => c.feeds.single.items != null, why: () => c.feeds.single.error);
      body = rss(f, ['one', 'two']);
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(c.items, isEmpty, reason: 'not before its time');
      now = now.add(const Duration(minutes: 6));
      await until('the new entry is added', () => c.items.length == 1);
    });
  });

  group('torrents', () {
    test('a magnet runs through the queue, survives a restart, and is removed with its files', () async {
      if (Partner.missing) return markTestSkipped('the Go partner is not built');
      final src = Directory.systemTemp.createTempSync('ofcs');
      addTearDown(() => src.deleteSync(recursive: true));
      final made = makeFiles(src, {'Album/a.bin': 6 * mb, 'Album/b.txt': 3000});
      final go = await Partner.start(['-piece', '65536', '-up', '2000000', 'seed', src.path]);
      addTearDown(go.stop);
      first = Settings(files.path)..active = 1;
      var c = await open();
      final f = await web(4 * mb, speed: mb ~/ 4);
      final id = await c.add(AddRequest(url: go.magnet));
      expect(id, go.hash);
      await expectLater(c.add(AddRequest(url: go.magnet)), throwsA(isA<Twice>()));
      final fileId = await c.add(AddRequest(url: f.url));
      await until('data comes', () => (rowOf(c, id)['got'] as int) > mb, why: () => about(c));
      expect(c.item(fileId).waiting, 'queue', reason: 'a torrent takes a place in the queue like a download');
      final d = c.detail(id);
      jsonEncode(d);
      expect(((d['files'] as List).length, (d['peers'] as List).length, d['name']), (2, 1, 'Album'));
      final seen = await c.inspect(text: go.magnet);
      expect((seen['kind'], seen['id']), ('torrent', id));

      await c.close();
      cores.clear();
      c = await open();
      expect([for (final it in c.items) (it.id, it.want)], [(id, true), (fileId, true)]);
      await reach(c, id, 'seeding', seconds: 60);
      expect(equal(File('${files.path}/Album/a.bin').readAsBytesSync(), made['Album/a.bin']!), true);
      f.speed = 0;
      await reach(c, fileId, 'done');
      expect(rowOf(c, id)['got'], 6 * mb + 3000);

      await c.want(id, false);
      expect(c.item(id).status, 'paused');
      await c.remove(id, files: true);
      expect((Directory('${files.path}/Album').existsSync(), c.items.length), (false, 1));
      await c.close();
      cores.clear();
      c = await open();
      expect(c.items.length, 1, reason: 'a removed torrent does not come back');
    }, timeout: const Timeout(Duration(seconds: 120)));

    test('a torrent file with a choice of files, and WARP only keeps torrents in', () async {
      if (Partner.missing) return markTestSkipped('the Go partner is not built');
      final src = Directory.systemTemp.createTempSync('ofcs');
      addTearDown(() => src.deleteSync(recursive: true));
      makeFiles(src, {'Set/a.bin': 2 * mb, 'Set/b.bin': 2 * mb});
      final go = await Partner.start(['-piece', '65536', 'seed', src.path]);
      addTearDown(go.stop);
      first = Settings(files.path)..warpTorrents = Warp.only;
      final c = await open();
      final seen = await c.inspect(torrent: go.torrent);
      expect((seen['name'], seen['size'], (seen['files'] as List).length), ('Set', 4 * mb, 2));
      final id = await c.add(AddRequest(torrent: go.torrent, files: [0, 1]));
      expect(() => c.addPeer(id, 'somewhere'), throwsA(isA<Refused>()));
      c.addPeer(id, '127.0.0.1:${go.port}');
      await waits(c, id, 'warp');
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(
        (rowOf(c, id)['got'], c.item(id).status),
        (0, 'paused'),
        reason: 'WARP is not running, so the torrent has to wait',
      );
      await c.setSettings(Settings(files.path)..warpTorrents = Warp.never);
      await until(
        'the chosen file is here',
        () => File('${files.path}/Set/b.bin').existsSync() && c.item(id).status == 'seeding',
        seconds: 40,
        why: () => about(c),
      );
      expect(File('${files.path}/Set/a.bin').existsSync(), false, reason: 'a file that was not chosen is not made');
      expect(() => c.chooseFiles(id, [1]), throwsA(isA<Refused>()));
      c.chooseFiles(id, [1, 1]);
      await until('the other file too', () => rowOf(c, id)['got'] == 4 * mb, seconds: 40, why: () => about(c));
    }, timeout: const Timeout(Duration(seconds: 120)));
  });
}
