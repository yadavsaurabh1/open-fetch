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

import 'package:openfetch_engine/src/core/core.dart';
import 'package:openfetch_engine/src/files/hash.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:openfetch_engine/src/torrent/metainfo.dart' show hex;
import 'package:test/test.dart';

import 'fake_web.dart' show content;
import 'zip_maker.dart';

/// The place ffmpeg is fetched from: a list of checksums and the packages, in parts when asked.
class Shelf {
  late final HttpServer _s;
  final files = <String, List<int>>{};
  String sums = '';
  int pause = 0, asked = 0;
  String get at => 'http://127.0.0.1:${_s.port}/ff';

  static Future<Shelf> start() async {
    final s = Shelf().._s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    s._s.listen(s._serve);
    return s;
  }

  Future<void> stop() => _s.close(force: true);

  /// Puts a package there and lists its real checksum, or [sum] in its place.
  void put(String name, List<int> data, {String? sum}) {
    files[name] = data;
    sums += '${sum ?? hex((Hasher.of('sha256')!..add(data)).close())}  $name\n';
  }

  Future<void> _serve(HttpRequest q) async {
    final name = q.uri.pathSegments.last, r = q.response;
    try {
      if (name == 'checksums.sha256') {
        r.write('${'a' * 64}  something-else.zip\n$sums');
        return await r.close();
      }
      final data = files[name];
      if (data == null) {
        r.statusCode = 404;
        return await r.close();
      }
      asked++;
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(q.headers.value('range') ?? '');
      final from = m == null ? 0 : int.parse(m[1]!),
          to = m == null || m[2]!.isEmpty ? data.length : int.parse(m[2]!) + 1;
      r
        ..statusCode = m == null ? 200 : 206
        ..headers.set('Accept-Ranges', 'bytes')
        ..headers.set('Content-Length', to - from);
      if (m != null) r.headers.set('Content-Range', 'bytes $from-${to - 1}/${data.length}');
      for (var at = from; at < to; at += 16384) {
        r.add(data.sublist(at, at + 16384 > to ? to : at + 16384));
        await r.flush();
        if (pause > 0) await Future<void>.delayed(Duration(milliseconds: pause));
      }
      await r.close();
    } catch (_) {
      // the engine hung up
    }
  }
}

void main() {
  late Directory state, files, work;
  late Shelf shelf;
  Core? core;
  final arm = Platform.version.contains('arm64');
  final forLinux = Core.ffmpegPackage('linux', arm: arm)!, forWindows = Core.ffmpegPackage('windows', arm: arm)!;

  setUp(() async {
    state = Directory.systemTemp.createTempSync('oft');
    files = Directory.systemTemp.createTempSync('oftf');
    work = Directory.systemTemp.createTempSync('oftw');
    shelf = await Shelf.start();
  });
  tearDown(() async {
    await core?.close();
    core = null;
    await shelf.stop();
    for (final d in [state, files, work]) {
      d.deleteSync(recursive: true);
    }
  });

  Future<Core> open(String system, {bool? tries}) async => core = await Core.open(
    state.path,
    files.path,
    prepare: (c) => c
      ..list = (() async => [Network.system])
      ..checkOnline = ((n) async => null)
      ..warpAnswers = ((_) async => false)
      ..ffmpegSource = shelf.at
      ..toolSystem = system
      ..triesTool = tries,
  );

  /// The Linux package as its makers lay it out, with shell scripts for the programs.
  Future<List<int>> tarball({
    String ffmpeg = '#!/bin/sh\necho ffmpeg version 1 for the test\n',
    bool withIt = true,
  }) async {
    final top = forLinux.replaceAll('.tar.xz', '');
    final root = Directory('${work.path}/t${DateTime.now().microsecondsSinceEpoch}')..createSync();
    Directory('${root.path}/$top/bin').createSync(recursive: true);
    Directory('${root.path}/$top/doc').createSync();
    File('${root.path}/$top/LICENSE.txt').writeAsStringSync('free');
    File('${root.path}/$top/doc/ffmpeg').writeAsStringSync('not the program');
    for (final (name, text) in [
      if (withIt) ('ffmpeg', ffmpeg),
      ('ffprobe', '#!/bin/sh\necho ffprobe\n'),
      ('ffplay', '#!/bin/sh\necho ffplay\n'),
    ]) {
      File('${root.path}/$top/bin/$name').writeAsStringSync(text);
    }
    final r = await Process.run('tar', ['-cJf', '${root.path}/p.tar.xz', '-C', root.path, top]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return File('${root.path}/p.tar.xz').readAsBytesSync();
  }

  Matcher refused(String part) => throwsA(isA<Refused>().having((e) => e.text, 'text', contains(part)));
  List<String> inTools() {
    final d = Directory('${state.path}/tools');
    return d.existsSync()
        ? (d.listSync().map((f) => f.uri.pathSegments.lastWhere((s) => s.isNotEmpty)).toList()..sort())
        : [];
  }

  test('each system gets the package made for it, and a Mac gets none', () {
    expect(Core.ffmpegPackage('windows', arm: false), 'ffmpeg-master-latest-win64-gpl-shared.zip');
    expect(Core.ffmpegPackage('windows', arm: true), 'ffmpeg-master-latest-winarm64-gpl-shared.zip');
    expect(Core.ffmpegPackage('linux', arm: false), 'ffmpeg-master-latest-linux64-gpl.tar.xz');
    expect(Core.ffmpegPackage('linux', arm: true), 'ffmpeg-master-latest-linuxarm64-gpl.tar.xz');
    expect(Core.ffmpegPackage('macos', arm: true), null);
    expect(Core.ffmpegPackage('android', arm: true), null);
  });

  test('on a Mac it says where ffmpeg is to be had, and fetches nothing', () async {
    final c = await open('macos');
    expect(c.state()['fetchable'], ['yt-dlp']);
    await expectLater(c.getTool('ffmpeg'), refused('Homebrew'));
    await expectLater(c.getTool('deno'), refused('Only yt-dlp and ffmpeg'));
    expect(shelf.asked, 0);
    expect(inTools(), isEmpty);
  });

  group('the Linux package', () {
    test('is fetched, compared, unpacked and found, and only the two programs are kept', () async {
      shelf.put(forLinux, await tarball());
      final c = await open('linux', tries: true);
      expect(c.state()['fetchable'], ['yt-dlp', 'ffmpeg']);
      final path = await c.getTool('ffmpeg');
      expect(path, '${state.path}/tools/ffmpeg-build/ffmpeg');
      expect(inTools(), ['ffmpeg-build']);
      expect(Directory('${state.path}/tools/ffmpeg-build').listSync().map((f) => f.uri.pathSegments.last).toSet(), {
        'ffmpeg',
        'ffprobe',
      });
      expect((await Process.run(path, const [])).stdout, 'ffmpeg version 1 for the test\n');
      expect((await Process.run('${state.path}/tools/ffmpeg-build/ffprobe', const [])).stdout, 'ffprobe\n');
      expect(c.program('ffmpeg'), path, reason: 'the one in the app folder comes before any other');
      expect(c.toolState, null);
      expect(c.report(), contains('ffmpeg was fetched'));
    });

    test('with another checksum than the published one nothing is kept', () async {
      shelf.put(forLinux, await tarball(), sum: '0' * 64);
      final c = await open('linux', tries: true);
      await expectLater(c.getTool('ffmpeg'), refused('checksum is different'));
      expect(inTools(), isEmpty);
      expect(c.program('ffmpeg'), isNot(startsWith(state.path)));
      expect(c.toolState, null);
    });

    test('a list that does not name the package, and a package that is not there', () async {
      final c = await open('linux', tries: true);
      await expectLater(c.getTool('ffmpeg'), refused('does not name'));
      expect(shelf.asked, 0);
      shelf.sums = '${'1' * 64}  $forLinux\n';
      await expectLater(c.getTool('ffmpeg'), refused('could not be fetched'));
      expect(inTools(), isEmpty);
    });

    test('a package without ffmpeg in it, and one that is no package at all', () async {
      shelf.put(forLinux, await tarball(withIt: false));
      final c = await open('linux', tries: true);
      await expectLater(c.getTool('ffmpeg'), refused('no ffmpeg in it'));
      expect(inTools(), isEmpty);
      shelf
        ..sums = ''
        ..put(forLinux, List.generate(50000, (i) => i * 7 & 255));
      await expectLater(c.getTool('ffmpeg'), refused('could not be unpacked'));
      expect(inTools(), isEmpty);
    });

    test('one that does not run here is not kept, and the one from before stays', () async {
      shelf.put(forLinux, await tarball());
      final c = await open('linux', tries: true);
      final path = await c.getTool('ffmpeg');
      shelf
        ..sums = ''
        ..put(forLinux, await tarball(ffmpeg: '#!/bin/sh\necho "cannot open shared object file" >&2\nexit 127\n'));
      await expectLater(c.getTool('ffmpeg'), refused('does not run on this machine: cannot open shared object file'));
      expect(inTools(), ['ffmpeg-build']);
      expect((await Process.run(path, const [])).stdout, 'ffmpeg version 1 for the test\n');
      shelf
        ..sums = ''
        ..put(forLinux, await tarball(ffmpeg: '#!/bin/sh\necho ffmpeg version 2\n'));
      expect(await c.getTool('ffmpeg'), path);
      expect((await Process.run(path, const [])).stdout, 'ffmpeg version 2\n', reason: 'a newer one takes its place');
      expect(inTools(), ['ffmpeg-build']);
    });

    test('it can be stopped half way, leaves nothing, and works when asked again', () async {
      final ball = await tarball();
      shelf
        ..put(forLinux, [...ball, ...List.filled(600000, 0)])
        ..pause = 100;
      final c = await open('linux', tries: true);
      final asked = c.getTool('ffmpeg');
      final twice = c.getTool('ffmpeg');
      unawaited(asked.then((_) {}, onError: (_) {}));
      unawaited(twice.then((_) {}, onError: (_) {}));
      for (var i = 0; i < 200 && (c.toolState?['got'] as int? ?? 0) == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final s = c.toolState!;
      expect(s['step'], 'Fetching');
      expect(s['size'], ball.length + 600000);
      expect(s['got'], inExclusiveRange(0, ball.length + 600000));
      expect(c.state()['tool'], isNotNull);
      await c.stopTool();
      await expectLater(asked, refused('Stopped'));
      await expectLater(twice, refused('Stopped'), reason: 'asking twice is one fetch');
      expect(inTools(), isEmpty);
      expect(c.toolState, null);
      shelf
        ..pause = 0
        ..sums = ''
        ..put(forLinux, ball);
      expect(await c.getTool('ffmpeg'), endsWith('ffmpeg'));
    });
  }, skip: Platform.isWindows ? 'shell scripts stand in for the programs' : null);

  group('the Windows package', () {
    Uint8List zip(Map<String, List<int>> more) {
      final top = forWindows.replaceAll('.zip', '');
      return makeZip({
        '$top/': [],
        '$top/LICENSE.txt': 'free'.codeUnits,
        '$top/bin/': [],
        '$top/bin/avcodec-63.dll': List.generate(300000, (i) => i * 13 & 255),
        '$top/bin/ffplay.exe': 'the player'.codeUnits,
        '$top/bin/ffprobe.exe': 'the prober'.codeUnits,
        '$top/doc/ffmpeg.exe': 'not the program'.codeUnits,
        '$top/bin/deeper/other.dll': 'too deep'.codeUnits,
        '../bin/evil.exe': 'outside'.codeUnits,
        '$top/bin/..\\evil.dll': 'outside too'.codeUnits,
        '$top/bin/notes.txt': 'words'.codeUnits,
        ...more,
      });
    }

    final sep = Platform.pathSeparator;

    test('comes out of its zip: the programs and their libraries, nothing else, nowhere else', () async {
      final top = forWindows.replaceAll('.zip', '');
      shelf.put(forWindows, zip({'$top/bin/ffmpeg.exe': 'the program'.codeUnits}));
      final c = await open('windows', tries: false);
      final path = await c.getTool('ffmpeg');
      expect(path, '${state.path}${sep}tools${sep}ffmpeg-build${sep}ffmpeg.exe');
      expect(File(path).readAsStringSync(), 'the program');
      final build = Directory('${state.path}${sep}tools${sep}ffmpeg-build');
      expect(build.listSync().map((f) => f.uri.pathSegments.last).toSet(), {
        'ffmpeg.exe',
        'ffprobe.exe',
        'avcodec-63.dll',
      });
      expect(File('${build.path}${sep}avcodec-63.dll').readAsBytesSync(), List.generate(300000, (i) => i * 13 & 255));
      expect(inTools(), ['ffmpeg-build']);
      expect(Directory(state.path).listSync(recursive: true).where((f) => f.path.contains('evil')), isEmpty);
    });

    test('a zip without ffmpeg.exe, a damaged one, and one with the wrong checksum keep nothing', () async {
      shelf.put(forWindows, zip({}));
      final c = await open('windows', tries: false);
      await expectLater(c.getTool('ffmpeg'), refused('no ffmpeg in it'));
      expect(inTools(), isEmpty);

      final top = forWindows.replaceAll('.zip', '');
      final bad = zip({'$top/bin/ffmpeg.exe': content(0, 100000)});
      bad[bad.length - 50000] ^= 0x55;
      shelf
        ..sums = ''
        ..put(forWindows, bad);
      await expectLater(c.getTool('ffmpeg'), refused('could not be unpacked'));
      expect(inTools(), isEmpty);

      shelf
        ..sums = ''
        ..put(forWindows, zip({'$top/bin/ffmpeg.exe': 'the program'.codeUnits}), sum: 'f' * 64);
      await expectLater(c.getTool('ffmpeg'), refused('checksum is different'));
      expect(inTools(), isEmpty);
    });

    test('a program that cannot start on this machine is not kept', () async {
      final top = forWindows.replaceAll('.zip', '');
      shelf.put(forWindows, zip({'$top/bin/ffmpeg.exe': 'this is no program'.codeUnits}));
      final c = await open('windows', tries: true);
      await expectLater(c.getTool('ffmpeg'), refused('on this machine'));
      expect(inTools(), isEmpty);
    });
  });
}
