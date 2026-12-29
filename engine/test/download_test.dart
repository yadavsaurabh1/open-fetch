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

import 'package:openfetch_engine/src/download/ranges.dart';
import 'package:openfetch_engine/src/download/task.dart';
import 'package:openfetch_engine/src/files/hash.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:openfetch_engine/src/net/rate.dart';
import 'package:openfetch_engine/src/net/socks.dart';
import 'package:test/test.dart';

import 'fake_web.dart';
import 'partner.dart' show until, equal;
import 'socks_server.dart';

const mb = 1 << 20;

void main() {
  late Directory dir;
  late Map<String, Object?> saved;
  late List<Network> networks;
  late DownloadConfig config;
  late DownloadEnv env;
  var ids = 0;
  final servers = <FakeWeb>[];
  final running = <Download>[];
  setUp(() {
    dir = Directory.systemTemp.createTempSync('ofd');
    saved = {};
    networks = [Network.system];
    config = DownloadConfig()
      ..stallAfter = const Duration(seconds: 1)
      ..giveUp = const Duration(seconds: 4)
      ..backoff = const Duration(milliseconds: 50)
      ..saveEvery = const Duration(milliseconds: 200)
      ..minPart = 64 << 10;
    env = DownloadEnv(networks: () => networks, config: () => config, save: (m) => saved = m);
  });
  tearDown(() async {
    for (final d in running) {
      await d.pause();
    }
    running.clear();
    for (final s in servers) {
      await s.stop();
    }
    servers.clear();
    dir.deleteSync(recursive: true);
  });
  Future<FakeWeb> web(int size, {int seed = 0}) async {
    final s = await FakeWeb.start(size, seed: seed);
    servers.add(s);
    return s;
  }

  Download make(String url, {Map<String, String>? headers}) {
    final d = Download(env, id: 'd${++ids}', url: Uri.parse(url), dir: dir.path, headers: headers);
    running.add(d);
    return d;
  }

  Download again() {
    final d = Download.fromJson(env, Map<String, dynamic>.from(saved));
    running.add(d);
    return d;
  }

  String about(Download d) =>
      '${d.status.name} ${d.got} of ${d.size}, fault ${d.fault}, connections ${[for (final c in d.connections) '${c.network.id} ${c.state} ${c.at}-${c.to}']}, log ${d.log.map((e) => e.text).toList()}';
  Future<void> reach(Download d, DownloadStatus s, {int seconds = 30}) =>
      until(s.name, () => d.status == s, seconds: seconds, why: () => about(d));
  Future<void> some(Download d, int n) => until('a part of it', () => d.got > n, why: () => about(d));
  void checkFile(Download d, FakeWeb f) {
    expect(d.path.endsWith('.part'), false);
    expect(
      equal(File(d.path).readAsBytesSync(), content(0, f.size, f.seed)),
      true,
      reason: 'the file has the wrong bytes',
    );
  }

  /// Nothing may be fetched that was there already.
  void onlyGaps(FakeWeb f, Ranges had, int from) {
    for (final a in f.asked.skip(from)) {
      if (a.from == null) fail('asked for the whole file');
      for (final (x, y) in had.list) {
        final end = a.to ?? f.size;
        // samples that compare with what is there are small
        if (a.from! < y && end > x && end - a.from! > 65536) fail('asked for $a although $x-$y was there');
      }
    }
  }

  Future<Network> via(SocksServer p, String id) async => Network(id, id, NetKind.other, proxy: Socks(p.address));

  test('many connections fill one file that has its full size from the start', () async {
    final f = await web(8 * mb)
      ..speed = 2 * mb
      ..etag = '"a"'
      ..modified = 'Wed, 21 Oct 2015 07:28:00 GMT';
    final d = make(f.url);
    await d.start();
    await some(d, mb);
    expect((File(d.path).lengthSync(), d.path.endsWith('data.bin.part'), d.resumable), (8 * mb, true, true));
    await until('more connections', () => d.connections.length >= 6, why: () => about(d));
    expect(d.connections.first.journey?.connect != null, true);
    await reach(d, DownloadStatus.done);
    checkFile(d, f);
    expect(f.peak, inInclusiveRange(6, 8));
    expect(f.sent, lessThan(8 * mb + 2 * mb), reason: 'little is fetched twice');
    expect(File(d.path).lastModifiedSync().toUtc().year, 2015);
    expect((saved['status'], Ranges.fromJson(saved['done']).total), ('done', 8 * mb));
  });

  test('a file big enough that its room is made off to the side', () async {
    final f = await web(72 * mb);
    final d = make(f.url);
    final steps = <String>{};
    final watch = Timer.periodic(const Duration(milliseconds: 1), (_) => steps.add(d.step));
    await d.start();
    await reach(d, DownloadStatus.done, seconds: 60);
    watch.cancel();
    expect(d.fault, null);
    expect(File(d.path).lengthSync(), 72 * mb);
    checkFile(d, f);
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('pause, restart of the program, and only the rest is fetched', () async {
    final f = await web(6 * mb)
      ..speed = mb;
    var d = make(f.url);
    await d.start();
    await some(d, mb);
    await d.pause();
    final got = d.got, had = d.done.copy(), n = f.asked.length;
    expect((d.status, Ranges.fromJson(saved['done']).total), (DownloadStatus.paused, got));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(f.open, 0, reason: 'paused means no connection stays');
    d = again();
    expect((d.status, d.got, d.wasRunning), (DownloadStatus.paused, got, false));
    f.speed = 0;
    await d.start();
    await reach(d, DownloadStatus.done);
    checkFile(d, f);
    onlyGaps(f, had, n);
  });

  test('killed without pausing: what was saved is true', () async {
    final f = await web(6 * mb)
      ..speed = mb;
    final d = make(f.url);
    await d.start();
    await some(d, 2 * mb);
    final snapshot = Map<String, dynamic>.from(saved);
    final had = Ranges.fromJson(snapshot['done']);
    expect(had.total > 0, true);
    final bytes = File(d.path).readAsBytesSync();
    for (final (a, b) in had.list) {
      expect(
        equal(Uint8List.sublistView(bytes, a, b), content(a, b)),
        true,
        reason: 'saved as done but not on the disk',
      );
    }
    await d.pause();
    final e = Download.fromJson(env, snapshot);
    running.add(e);
    expect(e.wasRunning, true);
    f.speed = 0;
    await e.start();
    await reach(e, DownloadStatus.done);
    checkFile(e, f);
  });

  test('a server that keeps hanging up, and one whose answers stop dead', () async {
    var f = await web(3 * mb)
      ..dropAt = 300000
      ..drops = 12;
    var d = make(f.url);
    await d.start();
    await reach(d, DownloadStatus.done);
    checkFile(d, f);
    f = await web(3 * mb)
      ..hang = 3;
    d = make(f.url);
    await d.start();
    await reach(d, DownloadStatus.done);
    checkFile(d, f);
  });

  test('a server that allows three connections', () async {
    final f = await web(6 * mb)
      ..speed = mb
      ..most = 3;
    final d = make(f.url);
    await d.start();
    await reach(d, DownloadStatus.done);
    checkFile(d, f);
    expect(f.peak, 3);
    expect(d.log.map((e) => e.text), contains(contains('connections at a time')));
  });

  test('a server without parts: one connection, no resume, start over', () async {
    final f = await web(3 * mb)
      ..noParts = true
      ..speed = 3 * mb;
    final d = make(f.url);
    await d.start();
    await some(d, mb ~/ 2);
    expect(d.resumable, false);
    await d.pause();
    await d.start();
    await reach(d, DownloadStatus.failed);
    expect(d.fault!.code, Fault.noResume);
    await d.restart();
    await reach(d, DownloadStatus.done);
    checkFile(d, f);
    expect(f.peak, 1);
  });

  test('a server that says it sends parts and then does not', () async {
    final f = await web(3 * mb)
      ..liar = true
      ..speed = 3 * mb;
    final d = make(f.url);
    await d.start();
    await reach(d, DownloadStatus.done);
    checkFile(d, f);
    expect(d.resumable, false);
  });

  test('unknown size, empty and tiny files', () async {
    var f = await web(2 * mb + 3)
      ..noParts = true
      ..noSize = true;
    var d = make(f.url);
    await d.start();
    await reach(d, DownloadStatus.done);
    checkFile(d, f);
    expect(d.size, 2 * mb + 3);
    for (final size in [0, 1, 100]) {
      f = await web(size);
      d = make(f.url);
      await d.start();
      await reach(d, DownloadStatus.done);
      checkFile(d, f);
    }
  });

  test('a link that stopped working is replaced, but only by the same file', () async {
    final old = await web(6 * mb)
      ..speed = mb;
    final d = make(old.url);
    await d.start();
    await some(d, mb);
    old.status = 403;
    await d.pause();
    await d.start();
    await reach(d, DownloadStatus.failed);
    expect(d.fault!.code, Fault.link);
    final got = d.got, had = d.done.copy();
    final otherSize = await web(6 * mb + 1), otherFile = await web(6 * mb, seed: 9);
    await expectLater(d.relink(otherSize.url), throwsStateError);
    await expectLater(d.relink(otherFile.url), throwsStateError);
    await expectLater(d.relink('ftp//x'), throwsFormatException);
    await expectLater(d.relink(otherSize.url, force: true), throwsStateError);
    expect((d.got, d.status), (got, DownloadStatus.failed), reason: 'refused links change nothing');
    final good = await web(6 * mb)
      ..etag = '"new"';
    final report = await d.relink(good.url);
    expect((report.samples > 0, report.matched), (true, report.samples));
    final n = good.asked.length;
    await d.start();
    await reach(d, DownloadStatus.done);
    checkFile(d, good);
    onlyGaps(good, had, n);
  });

  test('a new link while it runs', () async {
    final a = await web(5 * mb)
          ..speed = mb,
        b = await web(5 * mb);
    final d = make(a.url);
    await d.start();
    await some(d, mb);
    await d.relink(b.url);
    await reach(d, DownloadStatus.done);
    checkFile(d, b);
    expect(b.sent > mb, true);
  });

  test('the file on the server changed, or only its label did', () async {
    var f = await web(5 * mb)
      ..speed = mb
      ..etag = '"1"';
    var d = make(f.url);
    await d.start();
    await some(d, mb);
    await d.pause();
    f
      ..etag = '"2"'
      ..speed = 0;
    await d.start();
    await reach(d, DownloadStatus.done);
    checkFile(d, f);

    f = await web(5 * mb)
      ..speed = mb
      ..etag = '"1"';
    d = make(f.url);
    await d.start();
    await some(d, mb);
    await d.pause();
    f
      ..etag = '"2"'
      ..seed = 5;
    await d.start();
    await reach(d, DownloadStatus.failed);
    expect(d.fault!.code, Fault.changed);
    f.size = 4 * mb;
    await d.start();
    await reach(d, DownloadStatus.failed);
    expect(d.fault!.code, Fault.changed);
  });

  test('an address behind the link that runs out is asked for again', () async {
    final signed = await web(5 * mb)
      ..speed = mb;
    final front = await web(0);
    var key = 'k1';
    front.redirect = (_) => 'http://127.0.0.1:${signed.port}/$key/movie.mkv';
    signed.redirect = (r) => null;
    final d = make('http://127.0.0.1:${front.port}/get');
    await d.start();
    await some(d, mb);
    await d.pause();
    expect(d.finalUrl.toString(), contains('/k1/'));
    // the old address dies and the link now leads to a new one
    final fresh = await web(5 * mb);
    signed.status = 403;
    key = 'k2';
    front.redirect = (_) => 'http://127.0.0.1:${fresh.port}/$key/movie.mkv';
    await d.start();
    await reach(d, DownloadStatus.done);
    expect(d.name, 'movie.mkv');
    checkFile(d, fresh);
    expect(d.log.map((e) => e.text), contains(contains('ran out')));
  });

  test('cookies and passwords stay with the site they were given for', () async {
    final other = await web(2 * mb), front = await web(0);
    front
      ..needs = 'secret-cookie'
      ..redirect = (r) => r.headers.value('cookie') == null ? null : 'http://localhost:${other.port}/a.bin';
    final d = make(
      'http://127.0.0.1:${front.port}/get',
      headers: {'Cookie': 'id=secret-cookie', 'Authorization': 'Bearer secret-token'},
    );
    await d.start();
    await reach(d, DownloadStatus.done);
    checkFile(d, other);
    expect(front.asked.every((a) => a.headers['cookie'] == 'id=secret-cookie'), true);
    for (final a in other.asked) {
      expect((a.headers['cookie'], a.headers['authorization']), (null, null), reason: 'sent to another site');
    }
  });

  test('mirrors help, and a wrong one is left out', () async {
    final a = await web(6 * mb)
          ..speed = mb,
        b = await web(6 * mb)
          ..speed = mb,
        wrong = await web(6 * mb + 5);
    final d = make(a.url)..mirrors.addAll([Uri.parse(b.url), Uri.parse(wrong.url)]);
    await d.start();
    await reach(d, DownloadStatus.done);
    checkFile(d, a);
    expect((a.sent > mb, b.sent > mb, d.mirrors.length), (true, true, 1));
  });

  group('several networks', () {
    late SocksServer one, two;
    late FakeWeb f;
    setUp(() async {
      one = await SocksServer.start();
      two = await SocksServer.start();
      networks = [await via(one, 'one'), await via(two, 'two')];
      f = await web(6 * mb);
    });
    tearDown(() async {
      await one.stop();
      await two.stop();
    });

    test('add up', () async {
      one.limit.rate = mb;
      two.limit.rate = mb;
      final d = make(f.url);
      final w = Stopwatch()..start();
      await d.start();
      await reach(d, DownloadStatus.done);
      checkFile(d, f);
      // the clock is only trusted on a machine that does nothing else
      if (!Platform.environment.containsKey('CI')) {
        expect(w.elapsedMilliseconds, lessThan(4800), reason: 'one network alone needs 6 seconds');
      }
      expect((one.carried > 2 * mb, two.carried > 2 * mb), (true, true), reason: '${one.carried} ${two.carried}');
    });

    test('one is dead, or goes away half way', () async {
      two.deaf = true;
      var d = make(f.url);
      await d.start();
      await reach(d, DownloadStatus.done);
      checkFile(d, f);
      expect(two.carried, 0);

      two.deaf = false;
      one.limit.rate = mb;
      two.limit.rate = mb;
      d = make(f.url);
      await d.start();
      await some(d, mb);
      await two.stop();
      networks = [networks.first];
      await reach(d, DownloadStatus.done);
      checkFile(d, f);
    });

    test('a download tied to one network uses only that one', () async {
      final d = make(f.url)..network = 'two';
      await d.start();
      await reach(d, DownloadStatus.done);
      expect((one.carried, two.carried > 5 * mb), (0, true));
      final e = make(f.url)..network = 'none';
      await e.start();
      await reach(e, DownloadStatus.failed);
      expect(e.fault!.code, Fault.network);
    });

    test('everything is offline', () async {
      await one.stop();
      await two.stop();
      final d = make(f.url);
      await d.start();
      await reach(d, DownloadStatus.failed);
      expect((d.fault!.code, d.name, dir.listSync().length), (Fault.network, '', 0));
    });

    test('the slow end of a fast download is taken over', () async {
      one.limit.rate = 4 * mb;
      two.limit.rate = 60000;
      final d = make(f.url);
      final w = Stopwatch()..start();
      await d.start();
      await reach(d, DownloadStatus.done);
      checkFile(d, f);
      expect(
        w.elapsedMilliseconds,
        lessThan(6000),
        reason: 'left to the slow network, its share would take far longer',
      );
    });
  });

  test('speed limits, for one download and for all', () async {
    final f = await web(3 * mb);
    var d = make(f.url)..setLimit(mb);
    var w = Stopwatch()..start();
    await d.start();
    await reach(d, DownloadStatus.done);
    expect(w.elapsedMilliseconds, inInclusiveRange(2000, 4500));
    env = DownloadEnv(networks: () => networks, config: () => config, save: (m) => saved = m, limiter: Limiter(mb));
    d = make(f.url);
    w = Stopwatch()..start();
    await d.start();
    await reach(d, DownloadStatus.done);
    expect(w.elapsedMilliseconds, inInclusiveRange(2000, 4500));
  });

  test('the number of connections changes while it runs', () async {
    final f = await web(8 * mb)
      ..speed = mb;
    final d = make(f.url)..setConnections(2);
    await d.start();
    await some(d, mb ~/ 2);
    expect(f.peak, 2);
    d.setConnections(6);
    await until('more', () => f.open >= 5, why: () => about(d));
    await reach(d, DownloadStatus.done);
    checkFile(d, f);
  });

  test('checksum', () async {
    final f = await web(mb);
    final right = hashOf('sha256', content(0, mb));
    var d = make(f.url)..checksum = 'sha256:$right';
    await d.start();
    await reach(d, DownloadStatus.done);
    d = make(f.url)..checksum = 'md5:${'0' * 32}';
    await d.start();
    await reach(d, DownloadStatus.failed);
    expect((d.fault!.code, d.path.endsWith('.part')), (Fault.checksum, true));
  });

  test('the unfinished file was deleted or cut by something else', () async {
    for (final harm in [
      (String p) => File(p).deleteSync(),
      (String p) => File(p).writeAsBytesSync([1, 2, 3]),
    ]) {
      final f = await web(4 * mb)
        ..speed = mb;
      final d = make(f.url);
      await d.start();
      await some(d, mb ~/ 2);
      await d.pause();
      harm(d.path);
      await d.start();
      await reach(d, DownloadStatus.failed);
      expect(d.fault!.code, Fault.missing);
      f.speed = 0;
      await d.restart();
      await reach(d, DownloadStatus.done);
      checkFile(d, f);
    }
  });

  test('too big for the disk, and a folder that cannot be written', () async {
    final f = await web(1 << 50);
    var d = make(f.url);
    await d.start();
    await reach(d, DownloadStatus.failed);
    expect((d.fault!.code, dir.listSync().length), (Fault.diskFull, 0));
    File('${dir.path}/blocked').writeAsStringSync('a file where a folder should be');
    final g = await web(mb);
    d = Download(env, id: 'x', url: Uri.parse(g.url), dir: '${dir.path}/blocked/sub');
    running.add(d);
    await d.start();
    await reach(d, DownloadStatus.failed);
    expect(d.fault!.code, Fault.disk);
  });

  test('the same name twice, a name taken at the last moment, and deleting', () async {
    final f = await web(mb)
      ..disposition = 'attachment; filename="report.pdf"';
    final a = make(f.url), b = make(f.url);
    await a.start();
    await b.start();
    await reach(a, DownloadStatus.done);
    await reach(b, DownloadStatus.done);
    expect({a.name, b.name}, {'report.pdf', 'report (1).pdf'});
    checkFile(a, f);
    checkFile(b, f);

    f.speed = mb ~/ 2;
    final c = make(f.url);
    await c.start();
    await some(c, 1000);
    final claimed = c.name;
    File('${dir.path}/$claimed').writeAsStringSync('mine');
    await reach(c, DownloadStatus.done);
    expect(c.name == claimed, false);
    expect(File('${dir.path}/$claimed').readAsStringSync(), 'mine', reason: 'nothing is overwritten');
    checkFile(c, f);

    final e = make(f.url);
    await e.start();
    await some(e, 1000);
    final part = e.path;
    await e.delete();
    expect(File(part).existsSync(), false);
    await a.delete();
    expect(File(a.path).existsSync(), true, reason: 'a finished file stays unless asked');
    await a.delete(file: true);
    expect(File(a.path).existsSync(), false);
  });

  test('start and pause in a rush', () async {
    final f = await web(4 * mb)
      ..speed = 2 * mb;
    final d = make(f.url);
    for (var i = 0; i < 30; i++) {
      unawaited(d.start());
      if (i % 3 == 0) await Future<void>.delayed(const Duration(milliseconds: 7));
      unawaited(d.pause());
    }
    await d.start();
    await reach(d, DownloadStatus.done);
    checkFile(d, f);
    expect(dir.listSync().length, 1);
  });

  test('asking what is behind a link', () async {
    final f = await web(5 * mb)
      ..type = 'video/mp4'
      ..disposition = 'attachment; filename="clip"';
    final p = await Download.probe(env, f.url);
    expect((p.name, p.size, p.resumable, dir.listSync().length), ('clip.mp4', 5 * mb, true, 0));
    f.status = 404;
    await expectLater(Download.probe(env, f.url), throwsA(anything));
  });
}
