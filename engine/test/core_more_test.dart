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

import 'package:openfetch_engine/src/core/awake.dart';
import 'package:openfetch_engine/src/core/core.dart';
import 'package:openfetch_engine/src/core/settings.dart';
import 'package:openfetch_engine/src/files/names.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:test/test.dart';

import 'fake_web.dart';
import 'partner.dart';
import 'socks_server.dart';

const mb = 1 << 20;

/// An HTTP proxy that only knows CONNECT, with an optional login.
class ConnectProxy {
  final ServerSocket _l;
  final String? login;
  int tunnels = 0;
  final _open = <Socket>{};
  ConnectProxy._(this._l, this.login) {
    _l.listen((c) {
      _open.add(c);
      c.done.catchError((_) {});
      final head = <int>[];
      Socket? out;
      c.listen(
        (b) async {
          if (out != null) return out!.add(b);
          head.addAll(b);
          final text = latin1.decode(head);
          if (!text.contains('\r\n\r\n')) return;
          final lines = text.split('\r\n'), first = lines.first.split(' ');
          final auth = lines.where((l) => l.toLowerCase().startsWith('proxy-authorization: basic ')).firstOrNull;
          if (login != null && auth?.substring(27) != base64.encode(utf8.encode(login!))) {
            c.add(utf8.encode('HTTP/1.1 407 Proxy Authentication Required\r\n\r\n'));
            return c.destroy();
          }
          final to = first[1].split(':');
          try {
            final o = await Socket.connect(to[0], int.parse(to[1]));
            _open.add(o);
            o.done.catchError((_) {});
            tunnels++;
            c.add(utf8.encode('HTTP/1.1 200 Connection established\r\n\r\n'));
            o.listen(c.add, onDone: c.destroy, onError: (_) => c.destroy());
            out = o;
          } catch (_) {
            c.add(utf8.encode('HTTP/1.1 502 Bad Gateway\r\n\r\n'));
            c.destroy();
          }
        },
        onDone: () => out?.destroy(),
        onError: (_) => out?.destroy(),
      );
    });
  }
  static Future<ConnectProxy> start({String? login}) async =>
      ConnectProxy._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0), login);
  int get port => _l.port;
  Future<void> stop() async {
    await _l.close();
    for (final c in _open.toList()) {
      c.destroy();
    }
  }
}

void main() {
  late Directory state, files;
  var now = DateTime(2027, 1, 4, 12);
  final cores = <Core>[];
  final closers = <Future<void> Function()>[];
  Settings? first;

  setUp(() {
    state = Directory.systemTemp.createTempSync('ofm');
    files = Directory.systemTemp.createTempSync('ofmf');
    now = DateTime(2027, 1, 4, 12);
    first = null;
  });
  tearDown(() async {
    for (final c in cores) {
      await c.close();
    }
    cores.clear();
    // last in, first out: a folder can only go once the program that reads it has
    final all = closers.reversed.toList();
    closers.clear();
    for (final s in all) {
      await s();
    }
    state.deleteSync(recursive: true);
    files.deleteSync(recursive: true);
  });

  Future<Core> open() async {
    final c = await Core.open(
      state.path,
      files.path,
      prepare: (c) {
        c
          ..list = (() async => [Network.system])
          ..checkOnline = ((n) async => null)
          ..warpAnswers = ((_) async => false)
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
    closers.add(s.stop);
    return s;
  }

  String about(Core c) => [
    for (final it in c.items)
      '${it.id} ${it.status} want ${it.want} waiting "${it.waiting}" ${c.row(it)['got']} ${c.row(it)['fault']}',
  ].join('; ');
  Future<void> reach(Core c, String id, String status, {int seconds = 30}) =>
      until('$id $status', () => c.item(id).status == status, seconds: seconds, why: () => about(c));
  String sep = Platform.pathSeparator;

  test('numbered links', () {
    expect(expandNumbers('http://a/f[01-03].zip'), ['http://a/f01.zip', 'http://a/f02.zip', 'http://a/f03.zip']);
    expect(expandNumbers('http://a/f[8-11].zip'), [
      'http://a/f8.zip',
      'http://a/f9.zip',
      'http://a/f10.zip',
      'http://a/f11.zip',
    ]);
    expect(expandNumbers('http://a/[3-1]'), ['http://a/3', 'http://a/2', 'http://a/1']);
    expect(expandNumbers('http://a/[0-10:5]'), ['http://a/0', 'http://a/5', 'http://a/10']);
    expect(expandNumbers('http://a/[a-c][1-2]'), [
      'http://a/a1',
      'http://a/a2',
      'http://a/b1',
      'http://a/b2',
      'http://a/c1',
      'http://a/c2',
    ]);
    expect(expandNumbers('http://[::1]:80/x'), ['http://[::1]:80/x']);
    expect(expandNumbers('http://a/plain'), ['http://a/plain']);
    expect(expandNumbers('http://a/[1-9999999]').length, 1000);
    expect(expandNumbers('http://a/[1-100][1-100]').length, 1000);
    expect(expandNumbers('http://a/[0-5:0]').length, 6, reason: 'a step of nothing would never end');
    expect(expandNumbers('http://a/[5-5]'), ['http://a/5']);
  });

  test('the slow set of limits wins over the schedule, except where the schedule pauses', () {
    final s = Settings(Platform.isWindows ? r'C:\x' : '/x')
      ..down = 5000
      ..up = 700
      ..slowDown = 100
      ..slowUp = 10
      ..rules = [Schedule(from: 0, to: 60, pause: true), Schedule(from: 60, to: 120, down: 9)];
    expect(s.at(DateTime(2027, 1, 4, 12)).down, 5000);
    expect(s.at(DateTime(2027, 1, 4, 1, 30)).down, 9);
    s.slow = true;
    final l = s.at(DateTime(2027, 1, 4, 12));
    expect((l.down, l.up, l.slow), (100, 10, true));
    expect(s.at(DateTime(2027, 1, 4, 1, 30)).down, 100);
    expect(s.at(DateTime(2027, 1, 4, 0, 30)).paused, true);
    final back = Settings.fromJson(
      jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>,
      Platform.isWindows ? r'C:\x' : '/x',
    );
    expect((back.slow, back.slowDown, back.slowUp), (true, 100, 10));
  });

  test('settings that are refused', () {
    Settings s() => Settings(Platform.isWindows ? r'C:\x' : '/x');
    expect((s()..proxyKind = 'socks5').check(), contains('address'));
    expect(
      (s()
            ..proxyKind = 'http'
            ..proxyHost = 'http://a')
          .check(),
      contains('without'),
    );
    expect(
      (s()
            ..proxyKind = 'http'
            ..proxyHost = 'a'
            ..proxyPort = 0)
          .check(),
      contains('port'),
    );
    expect((s()..seedEnd = 'x').check(), isNotNull);
    expect((s()..trackers = ['nonsense']).check(), contains('tracker'));
    expect((s()..trackers = ['udp://t.example:6969/announce']).check(), isNull);
    expect((s()..watchDir = 'relative').check(), contains('full path'));
    expect(s().check(), isNull);
  });

  test('a SOCKS proxy with a login carries downloads, and nothing goes around it', () async {
    final p = await SocksServer.start(user: 'me', password: 'secret');
    closers.add(p.stop);
    final f = await web(mb);
    Settings s(String password, {String host = '127.0.0.1'}) => Settings(files.path)
      ..proxyKind = 'socks5'
      ..proxyHost = host
      ..proxyPort = p.address.port
      ..proxyUser = 'me'
      ..proxyPassword = password;
    first = s('secret');
    final c = await open();
    var id = await c.add(AddRequest(url: f.url));
    await reach(c, id, 'done');
    expect(p.tcp > 0, true);
    expect(c.state()['proxy'], isNull);

    // the wrong password: nothing arrives, and no connection is made around the proxy
    final asked = f.asked.length;
    await c.setSettings(s('wrong')..giveUpMinutes = 1);
    id = await c.add(AddRequest(url: f.url, again: true));
    await until(
      'it says what is wrong',
      () => '${c.row(c.item(id))['fault']}${c.detail(id)['log']}'.contains('password'),
    );
    expect(f.asked.length, asked);
    await c.remove(id);

    // a proxy that cannot be found holds everything
    await c.setSettings(s('secret', host: 'no-such-host.invalid'));
    id = await c.add(AddRequest(url: f.url, again: true));
    await until('waits for the proxy', () => c.item(id).waiting == 'proxy', why: () => about(c));
    expect(c.state()['proxy'], contains('no-such-host.invalid'));
    expect(f.asked.length, asked);

    // downloads set free from it go the direct way
    final before = p.tcp;
    await c.setSettings(s('secret', host: 'no-such-host.invalid')..proxyDownloads = false);
    await reach(c, id, 'done');
    expect(p.tcp, before);
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('an HTTP proxy, with and without the right login', () async {
    final p = await ConnectProxy.start(login: 'me:secret');
    closers.add(p.stop);
    final f = await web(mb);
    Settings s(String password) => Settings(files.path)
      ..proxyKind = 'http'
      ..proxyHost = 'localhost'
      ..proxyPort = p.port
      ..proxyUser = 'me'
      ..proxyPassword = password;
    first = s('secret');
    final c = await open();
    final seen = await c.inspect(text: f.url);
    expect(seen['size'], mb);
    var id = await c.add(AddRequest(url: f.url));
    await reach(c, id, 'done');
    expect(p.tunnels > 0, true);
    final n = p.tunnels, asked = f.asked.length;
    await c.setSettings(s('nope'));
    await expectLater(c.inspect(text: f.url), throwsA(isA<Refused>()));
    expect((p.tunnels, f.asked.length), (n, asked));
  });

  test('moving and renaming a download: finished, half way, and onto a name that is taken', () async {
    final c = await open();
    final f = await web(4 * mb, speed: mb);
    final other = Directory('${files.path}${sep}other')..createSync();
    final id = await c.add(AddRequest(url: '${f.url}?a', name: 'one.bin'));
    await until('some of it is here', () => (c.row(c.item(id))['got'] as int) > mb ~/ 2, why: () => about(c));
    await c.relocate(id, dir: other.path, name: 'two');
    expect(File('${other.path}${sep}two.bin.part').existsSync(), true, reason: 'the ending is kept when none is given');
    expect(File('${files.path}${sep}one.bin.part').existsSync(), false);
    f.speed = 0;
    await reach(c, id, 'done');
    final got = File('${other.path}${sep}two.bin');
    expect(got.lengthSync(), 4 * mb);
    expect(
      equal(got.readAsBytesSync(), content(0, 4 * mb)),
      true,
      reason: 'what was fetched before the move is still right',
    );

    // finished: back to the first folder, where a file of that name is waiting
    File('${files.path}${sep}two.bin').writeAsStringSync('mine');
    await c.relocate(id, dir: files.path);
    expect(File('${files.path}${sep}two.bin').readAsStringSync(), 'mine');
    expect(File('${files.path}${sep}two (1).bin').lengthSync(), 4 * mb);
    expect(c.row(c.item(id))['path'], '${files.path}${sep}two (1).bin');
    expect(got.existsSync(), false);

    await expectLater(c.relocate(id, name: '  '), throwsA(isA<Refused>()));
    await expectLater(c.relocate(id, dir: 'relative'), throwsA(isA<Refused>()));
    await c.relocate(id, name: '../../escape.bin');
    expect(File('${files.path}${sep}escape.bin').existsSync(), true, reason: 'a name cannot leave its folder');

    // before anything is known about it
    final later = await c.add(AddRequest(url: '${f.url}?b', later: true));
    await c.relocate(later, dir: other.path, name: 'early.dat');
    await c.want(later, true);
    await reach(c, later, 'done');
    expect(File('${other.path}${sep}early.dat').lengthSync(), 4 * mb);

    // and it all survives a restart
    await c.close();
    cores.clear();
    final again = await open();
    expect(again.row(again.item(id))['path'], '${files.path}${sep}escape.bin');
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('a backup brings the settings, the feeds and the unfinished entries back', () async {
    final f = await web(mb, speed: 1000);
    first = Settings(files.path)
      ..active = 7
      ..trackers = ['udp://t.example:6969/announce'];
    final c = await open();
    await c.setFeeds([]);
    final a = await c.add(AddRequest(url: '${f.url}?a', name: 'a.bin', checksum: 'sha256:00', later: true));
    await c.add(AddRequest(url: 'magnet:?xt=urn:btih:${'ab' * 20}&dn=thing&tr=udp%3A%2F%2Fx.example%3A1', later: true));
    final b = jsonDecode(jsonEncode(c.backup())) as Map<String, dynamic>;
    expect((b['list'] as List).length, 2);
    await c.close();
    cores.clear();
    state.deleteSync(recursive: true);
    state.createSync();
    first = null;

    final d = await open();
    expect(d.items, isEmpty);
    expect(d.settings.active, 3);
    var r = await d.restore(b);
    expect((r['added'], r['skipped'], r['note']), (2, 0, null));
    expect(d.settings.active, 7);
    expect(d.items.every((i) => !i.want), true, reason: 'restored entries wait for the user');
    final file = d.items.firstWhere((i) => i.file != null).file!;
    expect((file.asName, file.checksum), ('a.bin', 'sha256:00'));
    expect(d.items.any((i) => i.isTorrent && i.id == 'ab' * 20), true);
    r = await d.restore(b);
    expect((r['added'], r['skipped']), (0, 2), reason: 'a second time adds nothing twice');

    // a backup from a machine with other folders keeps this machine's folders
    b['settings']['dir'] = '${files.path}${sep}not there';
    (b['list'] as List)[0]['dir'] = '/nowhere/at/all';
    (b['list'] as List)[0]['url'] = '${f.url}?c';
    r = await d.restore(b);
    expect(d.settings.dir, files.path);
    expect(d.items.last.file!.dir, files.path);
    await expectLater(d.restore({'something': 'else'}), throwsA(isA<Refused>()));
    expect(a, isNotEmpty);
  });

  test('keeping the machine awake starts a holder while something runs and ends it after', () async {
    final a = Awake()..command = ['sleep', '600'];
    if (Platform.isWindows) return markTestSkipped('needs sleep');
    Future<int> holders() async => (await Process.run('pgrep', [
      '-P',
      '$pid',
      '-f',
      'sleep 600',
    ])).stdout.toString().trim().split('\n').where((l) => l.isNotEmpty).length;
    a.set(true);
    a.set(true);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await holders(), 1);
    a.set(false);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await holders(), 0);
    // off before the holder is even up
    a
      ..set(true)
      ..set(false);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await holders(), 0);
  });

  test('a torrent made from a folder is checked and offered from where it lies', () async {
    final src = Directory('${files.path}${sep}mine')..createSync();
    makeFiles(src, {'a.bin': 300000, 'deep/b.bin': 70000});
    final c = await open();
    final made = await c.makeTorrent(src.path, trackers: ['http://127.0.0.1:9/announce'], comment: 'hello', seed: true);
    final id = made['id'] as String;
    final seen = await c.inspect(torrent: made['torrent'] as Uint8List);
    expect((seen['name'], seen['size'], seen['id']), ('mine', 370000, id));
    await until('it seeds', () => c.item(id).status == 'seeding', why: () => about(c));
    expect(c.row(c.item(id))['got'], 370000);
    expect(c.row(c.item(id))['dir'], files.path);
    expect(c.state()['making'], isNull);
    await expectLater(c.makeTorrent('${files.path}${sep}nothing'), throwsA(isA<Refused>()));
    await expectLater(c.makeTorrent('relative'), throwsA(isA<Refused>()));
    // a second one of the same folder is the same torrent
    expect((await c.makeTorrent('${src.path}$sep', seed: true))['id'], id);
    expect(c.items.length, 1);
  });

  group('torrents', () {
    test('the watched folder, own trackers, moving, and removing at the seeding limit', () async {
      if (Partner.missing) return markTestSkipped('the Go partner is not built');
      final src = Directory.systemTemp.createTempSync('ofms');
      closers.add(() async => src.deleteSync(recursive: true));
      final want = makeFiles(src, {'film${sep}a.bin': 300000, 'film${sep}sub${sep}b.bin': 200000});
      final go = await Partner.start(['-piece', '65536', '-up', '150000', 'seed', src.path]);
      closers.add(go.stop);
      final watch = Directory('${files.path}${sep}watch')..createSync();
      final other = Directory('${files.path}${sep}moved');
      first = Settings(files.path)
        ..watchDir = watch.path
        ..trackers = ['http://127.0.0.1:9/announce']
        ..seedEnd = 'remove';
      final c = await open();
      File('${watch.path}${sep}junk.torrent').writeAsStringSync('not a torrent');
      File('${watch.path}${sep}t.torrent').writeAsBytesSync(go.torrent);
      File('${watch.path}${sep}left.txt').writeAsStringSync('alone');
      // files that were just written are left for the next look
      await until('it is picked up', () => c.items.isNotEmpty, seconds: 15);
      final id = c.items.single.id;
      await until(
        'both are marked',
        () =>
            File('${watch.path}${sep}junk.torrent.bad').existsSync() &&
            File('${watch.path}${sep}t.torrent.added').existsSync(),
      );
      expect(File('${watch.path}${sep}left.txt').existsSync(), true);
      expect(watch.listSync().length, 3);
      expect([
        for (final t in c.detail(id)['trackers'] as List) (t as Map)['url'],
      ], contains('http://127.0.0.1:9/announce'));
      c.addPeer(id, '127.0.0.1:${go.port}');
      await until('some of it is here', () => (c.row(c.item(id))['got'] as int) > 100000, why: () => about(c));
      await c.relocate(id, dir: other.path);
      expect(Directory('${files.path}${sep}film').existsSync(), false);
      expect(c.row(c.item(id))['dir'], other.path);
      await expectLater(c.relocate(id, name: 'x'), throwsA(isA<Refused>()));
      c.addPeer(id, '127.0.0.1:${go.port}');
      c.setSeeding(id, minutes: 0, ratio: 0.0001);
      await until('seeding', () => c.item(id).status == 'seeding' || c.items.isEmpty, seconds: 40, why: () => about(c));
      for (final e in want.entries) {
        expect(equal(File('${other.path}$sep${e.key}').readAsBytesSync(), e.value), true, reason: e.key);
      }
    }, timeout: const Timeout(Duration(seconds: 120)));

    test('what is inside a magnet is asked before adding, and only the chosen file comes', () async {
      if (Partner.missing) return markTestSkipped('the Go partner is not built');
      final src = Directory.systemTemp.createTempSync('ofmi');
      closers.add(() async => src.deleteSync(recursive: true));
      final want = makeFiles(src, {'set${sep}a.bin': 300000, 'set${sep}b.bin': 200000});
      final go = await Partner.start(['-piece', '65536', 'seed', src.path]);
      closers.add(go.stop);
      final c = await open();
      await expectLater(c.magnetInfo('magnet:?xt=nothing'), throwsA(isA<Refused>()));
      final seen = await c.magnetInfo(go.magnet).timeout(const Duration(seconds: 30));
      expect(seen['hash'], go.hash);
      expect(seen['size'], 500000);
      expect([for (final f in seen['files'] as List) (f as Map)['path']], ['set/a.bin', 'set/b.bin']);
      // looking leaves nothing behind
      expect(c.items, isEmpty);
      expect(Directory('${state.path}${sep}torrents').listSync(), isEmpty);
      expect(files.listSync(), isEmpty);
      final raw = base64.decode(seen['torrent'] as String);
      final again = await c.inspect(torrent: raw);
      expect(again['hash'], go.hash);
      final id = await c.add(AddRequest(url: go.magnet, torrent: raw, files: [0, 1]));
      await reach(c, id, 'seeding');
      expect(equal(File('${files.path}${sep}set${sep}b.bin').readAsBytesSync(), want['set${sep}b.bin']!), true);
      final a = File('${files.path}${sep}set${sep}a.bin');
      expect(!a.existsSync() || !equal(a.readAsBytesSync(), want['set${sep}a.bin']!), true);
      // one that is in the list answers from what it has
      expect((await c.magnetInfo(go.magnet))['size'], 500000);
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('asking a magnet nobody has can be stopped, and adding it meanwhile takes over', () async {
      if (Partner.missing) return markTestSkipped('the Go partner is not built');
      final c = await open();
      final nobody = 'magnet:?xt=urn:btih:${'ab' * 20}&x.pe=127.0.0.1:9';
      final asked = c.magnetInfo(nobody);
      final ended = expectLater(asked, throwsA(isA<Refused>()));
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await c.stopMagnetInfo(nobody);
      await ended;
      expect(c.items, isEmpty);
      expect(Directory('${state.path}${sep}torrents').listSync(), isEmpty);

      final second = c.magnetInfo(nobody);
      final over = expectLater(second, throwsA(isA<Refused>()));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final id = await c.add(AddRequest(url: nobody, later: true));
      await over;
      expect(c.items.single.id, id);
      expect(c.item(id).torrent!.listOnly, false);
      expect(File('${state.path}${sep}torrents$sep$id.json').existsSync(), true);
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}
