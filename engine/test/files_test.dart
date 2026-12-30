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
import 'dart:math';
import 'dart:typed_data';

import 'package:openfetch_engine/src/files/disk.dart';
import 'package:openfetch_engine/src/files/names.dart';
import 'package:openfetch_engine/src/torrent/bencode.dart';
import 'package:openfetch_engine/src/torrent/bits.dart';
import 'package:openfetch_engine/src/torrent/metainfo.dart';
import 'package:openfetch_engine/src/torrent/sha1.dart';
import 'package:openfetch_engine/src/torrent/storage.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('of'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('names', () {
    for (final (from, to) in [
      ('', 'download'),
      ('...', 'download'),
      ('con.txt', '_con.txt'),
      ('LPT1', '_LPT1'),
      ('a:b?.zip', 'a_b_.zip'),
      ('name. ', 'name'),
      ('tab\there', 'tabhere'),
      ('photo\u202egpj.exe', 'photogpj.exe'),
      ('console.log', 'console.log'),
      ('../../etc/passwd', 'passwd'),
      (r'..\..\evil.exe', 'evil.exe'),
      ('..', 'download'),
      ('é.txt', 'é.txt'),
      ('😀.png', '😀.png'),
    ]) {
      expect(cleanName(from), to, reason: from);
    }
    final long = cleanName('${'é😀' * 100}.tar.gz');
    expect(utf8.encode(long).length, lessThanOrEqualTo(200));
    expect(long, endsWith('.tar.gz'));
    expect(splitName('a.tar.gz'), ('a', '.tar.gz'));
    expect(splitName('.hidden'), ('.hidden', ''));
  });

  test('a file has its full size at once, and never replaces one', () {
    final p = '${dir.path}/deep/er/x.bin';
    createFull(p, 50 << 20);
    expect(File(p).lengthSync(), 50 << 20);
    expect(() => createFull(p, 5), throwsA(isA<FileSystemException>()));
    expect(File(p).lengthSync(), 50 << 20);
    createFull('${dir.path}/empty', 0);
    if (!Platform.isWindows) {
      final blocks = int.parse('${Process.runSync('du', ['-k', p]).stdout}'.split('\t').first);
      expect(blocks, greaterThan(50000), reason: 'the room should be taken');
    }
  });

  test('a file that cannot fit is refused and leaves nothing behind', () {
    final free = freeSpace(dir.path)!;
    expect(free, greaterThan(1 << 20));
    expect(freeSpace('${dir.path}/not/there'), isNotNull);
    expect(() => createFull('${dir.path}/huge', free * 4), throwsA(predicate(isDiskFull)));
    expect(dir.listSync(), isEmpty);
  });

  ({TorrentInfo info, Uint8List all}) torrent(List<(List<String>, int)> files, {Set<int> pads = const {}}) {
    final r = Random(5), all = BytesBuilder();
    for (final (i, f) in files.indexed) {
      all.add(pads.contains(i) ? Uint8List(f.$2) : List.generate(f.$2, (_) => r.nextInt(256)));
    }
    final bytes = all.takeBytes(), pieces = BytesBuilder();
    for (var i = 0; i < bytes.length; i += 16384) {
      pieces.add(sha1(Uint8List.sublistView(bytes, i, min(bytes.length, i + 16384))));
    }
    final info = TorrentInfo.parse(
      Bencode.encode({
        'name': 'T',
        'piece length': 16384,
        'pieces': pieces.takeBytes(),
        'files': [
          for (final (i, f) in files.indexed) {'path': f.$1, 'length': f.$2, if (pads.contains(i)) 'attr': 'p'},
        ],
      }),
    );
    return (info: info, all: bytes);
  }

  test('pieces land in the right files, whatever the order', () async {
    final t = torrent(
      [
        (['a'], 10000),
        (['pad'], 6384),
        (['empty'], 0),
        (['sub', 'b'], 50000),
        (['tiny'], 3),
        (['c'], 40000),
      ],
      pads: {1},
    );
    final s = TorrentStorage(t.info, dir.path), have = Bits(t.info.pieces);
    for (final i in [0, 3, 4, 5]) {
      expect(s.create(i), true);
    }
    expect(File('${dir.path}/T/sub/b.part').lengthSync(), 50000);
    final order = [for (var i = 0; i < t.info.pieces; i++) i]..shuffle(Random(1));
    await Future.wait([
      for (final p in order)
        () async {
          final at = p * 16384, n = t.info.sizeOf(p);
          expect(await s.check(p), false);
          for (var b = 0; b < n; b += 5000) {
            await s.write(p, b, Uint8List.sublistView(t.all, at + b, at + min(n, b + 5000)));
          }
          expect(await s.check(p), true, reason: 'piece $p');
        }(),
    ]);
    for (final p in order) {
      have[p] = true;
    }
    expect(await s.settle(have), [0, 2, 3, 4, 5]);
    expect(File('${dir.path}/T/sub/b').readAsBytesSync(), t.all.sublist(16384, 66384));
    expect(File('${dir.path}/T/empty').lengthSync(), 0);
    expect(File('${dir.path}/T/pad').existsSync(), false);
    expect(await s.read(1, 100, 200), t.all.sublist(16484, 16684));

    final again = TorrentStorage(t.info, dir.path);
    expect([again.finished(0), await again.check(2)], [true, true]);
    await again.close();
    File('${dir.path}/T/mine').writeAsStringSync('x');
    await s.delete();
    expect([for (final e in dir.listSync(recursive: true)) e.path.split(Platform.pathSeparator).last], ['T', 'mine']);
  });

  test('names from a torrent stay in the folder and apart from each other', () {
    final t = torrent([
      (['..', '..', 'up'], 5),
      (['A.txt'], 5),
      (['a.txt'], 5),
      (['a?.txt'], 5),
      (['a_.txt'], 5),
      (['/etc/x'], 5),
    ]);
    final s = TorrentStorage(t.info, dir.path);
    final paths = [for (var i = 0; i < 6; i++) s.pathOf(i)];
    expect(
      paths.every(
        (p) => p.startsWith('${dir.path}${Platform.pathSeparator}T${Platform.pathSeparator}') && !p.contains('..'),
      ),
      true,
      reason: '$paths',
    );
    expect(paths.map((p) => p.toLowerCase()).toSet().length, 6);
  });

  test('a file that was never made is written to all the same, folder and all', () async {
    final t = torrent([
      (['a'], 20000),
      (['deep', 'er', 'b'], 9000),
      (['c'], 30000),
    ]);
    final s = TorrentStorage(t.info, dir.path);
    s.create(0);
    // the second piece holds the end of a, all of b and the start of c
    await s.write(1, 0, Uint8List.sublistView(t.all, 16384, 32768));
    expect(await s.check(1), true);
    expect(File('${dir.path}/T/deep/er/b.part').lengthSync(), 9000);
    await s.close();
  });

  test('many files, few of them open at a time', () async {
    final t = torrent([
      for (var i = 0; i < 300; i++) (['f$i'], 700),
    ]);
    final s = TorrentStorage(t.info, dir.path), have = Bits(t.info.pieces);
    var most = 0;
    await Future.wait([
      for (var p = 0; p < t.info.pieces; p++)
        () async {
          final at = p * 16384;
          await s.write(p, 0, Uint8List.sublistView(t.all, at, at + t.info.sizeOf(p)));
          most = max(most, s.open);
          expect(await s.check(p), true, reason: 'piece $p');
          have[p] = true;
        }(),
    ]);
    expect(most, lessThanOrEqualTo(TorrentStorage.mostOpen + 1));
    expect(s.open, lessThanOrEqualTo(TorrentStorage.mostOpen));
    expect((await s.settle(have)).length, 300);
    for (var p = 0; p < t.info.pieces; p++) {
      expect(await s.check(p), true, reason: 'piece $p after the files have their names');
    }
    expect(s.open, lessThanOrEqualTo(TorrentStorage.mostOpen));
    expect(File('${dir.path}/T/f299').readAsBytesSync(), t.all.sublist(299 * 700));
    await s.close();
  });

  test('a file that vanished does not count as downloaded', () async {
    final t = torrent([
      (['a'], 40000),
    ]);
    final s = TorrentStorage(t.info, dir.path);
    expect(await s.read(0, 0, 10), null);
    expect(await s.check(0), false);
    expect(await s.settle(Bits(3)..fill()), isEmpty);
  });
}
