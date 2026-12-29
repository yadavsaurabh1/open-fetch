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
import 'dart:typed_data';

import 'package:openfetch_engine/src/torrent/bencode.dart';
import 'package:openfetch_engine/src/torrent/create.dart';
import 'package:openfetch_engine/src/torrent/metainfo.dart';
import 'package:openfetch_engine/src/torrent/sha1.dart';
import 'package:test/test.dart';

import 'partner.dart';

class StopsAt extends Making {
  final int at;
  StopsAt(this.at);
  int _done = 0;

  @override
  int get done => _done;

  @override
  set done(int v) {
    _done = v;
    if (v >= at) stop();
  }
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('openfetch_create'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String pieces(List<Uint8List> files, int size) {
    final all = Uint8List.fromList([for (final f in files) ...f]);
    return [for (var i = 0; i < all.length; i += size) hex(sha1InDart(all.sublist(i, (i + size).clamp(0, all.length))))]
        .join();
  }

  String got(TorrentInfo info) => [for (var i = 0; i < info.pieces; i++) hex(info.hashOf(i))].join();

  Map<String, Object> top(Uint8List torrent) => Bencode.decode(torrent) as Map<String, Object>;
  String text(Object? v) => utf8.decode(v as Uint8List);

  test('the piece size follows the total size', () {
    expect(pieceSizeFor(0), 16384);
    expect(pieceSizeFor(1), 16384);
    expect(pieceSizeFor(16384 * 2000), 16384);
    expect(pieceSizeFor(16384 * 2000 + 1), 32768);
    expect(pieceSizeFor(1 << 30), 1 << 20);
    expect(pieceSizeFor(1 << 50), 1 << 24);
    for (var total = 40 << 20; total < 20 << 30; total = total * 3 + 7) {
      final p = pieceSizeFor(total);
      expect(p & (p - 1), 0, reason: '$total');
      expect(total / p, inInclusiveRange(1000, 2000), reason: '$total');
    }
  });

  test('a single file', () async {
    final data = makeFiles(tmp, {'song.flac': 100000})['song.flac']!;
    final torrent = await makeTorrent('${tmp.path}/song.flac');
    final s = Source.file(torrent), info = s.info!;
    expect(info.name, 'song.flac');
    expect(info.size, 100000);
    expect(info.pieceSize, 16384);
    expect(info.pieces, 7);
    expect(info.files.map((f) => (f.path.join('/'), f.size)), [('song.flac', 100000)]);
    expect(got(info), pieces([data], 16384));
    expect(info.private, false);
    expect(s.trackers, isEmpty);
    expect(s.webSeeds, isEmpty);

    final m = top(torrent), i = m['info'] as Map<String, Object>;
    expect(m.keys, ['created by', 'creation date', 'info']);
    expect(text(m['created by']), 'OpenFetch');
    expect(m['creation date'], closeTo(DateTime.now().millisecondsSinceEpoch ~/ 1000, 5));
    expect(i.keys, ['length', 'name', 'piece length', 'pieces']);
    expect(i['length'], 100000);
  });

  test('a folder: sorted, with an empty file, without junk and links', () async {
    final sizes = {
      'b.bin': 30000,
      'a/z.bin': 5,
      'a/B.bin': 20000,
      'a/deep/er/x.bin': 1,
      'a.txt': 40000,
      'Z.bin': 7,
      'empty': 0,
      '.DS_Store': 100,
      'a/Thumbs.db': 100,
      'a/desktop.ini': 100,
      'a/half.mkv.part': 5000,
      'ü.bin': 300,
    };
    final dir = Directory('${tmp.path}/album');
    final data = makeFiles(dir, sizes);
    Directory('${dir.path}/nothing here').createSync();
    Link('${dir.path}/link.bin').createSync('${dir.path}/b.bin');
    Link('${dir.path}/linked folder').createSync('${dir.path}/a');

    const order = ['Z.bin', 'a/B.bin', 'a/deep/er/x.bin', 'a/z.bin', 'a.txt', 'b.bin', 'empty', 'ü.bin'];
    final torrent = await makeTorrent('${dir.path}/', pieceSize: 16384);
    final info = Source.file(torrent).info!;
    expect(info.name, 'album');
    expect(info.files.map((f) => f.path.join('/')), order.map((p) => 'album/$p'));
    expect(info.files.map((f) => f.size), order.map((p) => sizes[p]));
    expect(info.size, 90313);
    expect(got(info), pieces([for (final p in order) data[p]!], 16384));

    final i = top(torrent)['info'] as Map<String, Object>;
    expect(i.keys, ['files', 'name', 'piece length', 'pieces']);
    final first = (i['files'] as List<Object>)[1] as Map<String, Object>;
    expect(first.keys, ['length', 'path']);
    expect((first['path'] as List<Object>).map(text), ['a', 'B.bin']);
  });

  test('pieces run across file borders and end on a short one', () async {
    final dir = Directory('${tmp.path}/d');
    final data = makeFiles(dir, {'1': 10000, '2': 10000, '3': 1, '4': 50000, '5': 16383}, seed: 3);
    final info = Source.file(await makeTorrent(dir.path, pieceSize: 16384)).info!;
    expect(info.pieces, 6);
    expect(info.sizeOf(5), 86384 - 5 * 16384);
    expect(got(info), pieces(data.values.toList(), 16384));
  });

  test('an exact multiple of the piece size has no extra piece', () async {
    final dir = Directory('${tmp.path}/d');
    final data = makeFiles(dir, {'1': 20000, '2': 16384 * 3 - 20000});
    final info = Source.file(await makeTorrent(dir.path, pieceSize: 16384)).info!;
    expect(info.pieces, 3);
    expect(got(info), pieces(data.values.toList(), 16384));

    final one = makeFiles(tmp, {'one': 32768})['one']!;
    final single = Source.file(await makeTorrent('${tmp.path}/one', pieceSize: 32768)).info!;
    expect(single.pieces, 1);
    expect(got(single), pieces([one], 32768));
  });

  test('a file larger than one read, with a large piece', () async {
    final data = makeFiles(tmp, {'big': (5 << 20) + 123})['big']!;
    final making = Making();
    final info = Source.file(await makeTorrent('${tmp.path}/big', pieceSize: 4 << 20, making: making)).info!;
    expect(info.pieces, 2);
    expect(got(info), pieces([data], 4 << 20));
    expect((making.done, making.total), (data.length, data.length));
  });

  test('everything comes back out of the torrent file', () async {
    makeFiles(tmp, {'f/a': 1000, 'f/b': 2000});
    final torrent = await makeTorrent(
      '${tmp.path}/f',
      trackers: ['http://one.example/announce', ' udp://two.example:6969 ', '', 'http://one.example/announce'],
      webSeeds: ['https://seed.example/files/', 'https://other.example/f'],
      private: true,
      comment: 'Für dich',
      name: 'Größe 大',
    );
    final s = Source.file(torrent), info = s.info!;
    expect(info.name, 'Größe 大');
    expect(info.private, true);
    expect(info.files.map((f) => (f.path.join('/'), f.size, f.offset)), [
      ('Größe 大/a', 1000, 0),
      ('Größe 大/b', 2000, 1000),
    ]);
    expect(s.trackers, [
      ['http://one.example/announce'],
      ['udp://two.example:6969'],
    ]);
    expect(s.webSeeds, ['https://seed.example/files/', 'https://other.example/f']);

    final m = top(torrent);
    expect(m.keys, ['announce', 'announce-list', 'comment', 'created by', 'creation date', 'info', 'url-list']);
    expect(text(m['announce']), 'http://one.example/announce');
    expect(text(m['comment']), 'Für dich');
    expect((m['info'] as Map<String, Object>)['private'], 1);
    expect(Bencode.encode(m), torrent, reason: 'keys are in order');
  });

  test('the info hash stays the same, and the private flag changes it', () async {
    makeFiles(tmp, {'f/a': 50000, 'f/b': 2000});
    final path = '${tmp.path}/f';
    final a = Source.file(await makeTorrent(path));
    final b = Source.file(await makeTorrent(path, trackers: ['http://t.example/a'], comment: 'again'));
    final c = Source.file(await makeTorrent(path, private: true));
    expect(hex(b.hash), hex(a.hash));
    expect(hex(c.hash), isNot(hex(a.hash)));
    expect(got(c.info!), got(a.info!));
    expect((Bencode.decode(a.info!.raw) as Map).containsKey('private'), false);
  });

  test('stopping', () async {
    makeFiles(tmp, {'big': 6 << 20});
    final path = '${tmp.path}/big';
    final before = Making()..stop();
    await expectLater(
      makeTorrent(path, making: before),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'stopped')),
    );
    expect(before.done, 0);

    final during = StopsAt(2 << 20);
    await expectLater(makeTorrent(path, making: during), throwsStateError);
    expect(during.total, 6 << 20);
    expect(during.done, inInclusiveRange(2 << 20, 3 << 20));

    final dir = Directory('${tmp.path}/many');
    makeFiles(dir, {for (var i = 0; i < 50; i++) '$i': 1000});
    final late = StopsAt(50000);
    await expectLater(makeTorrent(dir.path, making: late), throwsStateError, reason: 'even after the last byte');
  });

  test('a bad piece size is refused', () async {
    makeFiles(tmp, {'f': 1000});
    for (final size in [-16384, 1, 8192, 16383, 16385, 49152, 1 << 25]) {
      await expectLater(makeTorrent('${tmp.path}/f', pieceSize: size), throwsFormatException, reason: '$size');
    }
    for (final size in [16384, 1 << 20, 1 << 24]) {
      expect(Source.file(await makeTorrent('${tmp.path}/f', pieceSize: size)).info!.pieceSize, size);
    }
  });

  test('nothing to make a torrent from', () async {
    Matcher says(String words) => throwsA(isA<FormatException>().having((e) => e.message, 'message', contains(words)));
    await expectLater(makeTorrent('${tmp.path}/missing'), says('There is no file or folder'));
    Directory('${tmp.path}/empty/inside').createSync(recursive: true);
    File('${tmp.path}/empty/.DS_Store').writeAsBytesSync([1, 2, 3]);
    await expectLater(makeTorrent('${tmp.path}/empty'), says('no files'));
    File('${tmp.path}/zero').createSync();
    await expectLater(makeTorrent('${tmp.path}/zero'), says('empty'));
    Directory('${tmp.path}/zeroes').createSync();
    File('${tmp.path}/zeroes/a').createSync();
    await expectLater(makeTorrent('${tmp.path}/zeroes'), says('empty'));
  });

  test('a file that cannot be read gives words, not a crash', skip: Platform.isWindows, () async {
    makeFiles(tmp, {'f/a': 1000, 'f/b': 1000});
    Process.runSync('chmod', ['000', '${tmp.path}/f/b']);
    addTearDown(() => Process.runSync('chmod', ['600', '${tmp.path}/f/b']));
    await expectLater(makeTorrent('${tmp.path}/f'), throwsFormatException);
  });

  test(
    'the Go client makes the same torrent from the same folder',
    skip: Partner.missing ? 'build it with: go build -o .bin/partner ./cmd/partner' : null,
    () async {
      makeFiles(tmp, {
        'album/01.flac': 300000,
        'album/02.flac': 150001,
        'album/art/cover.jpg': 70000,
        'album/notes': 0,
      });
      final go = await Partner.start(['-piece', '65536', 'seed', tmp.path]);
      addTearDown(go.stop);
      final theirs = Source.file(go.torrent).info!;
      final ours = Source.file(await makeTorrent('${tmp.path}/album', pieceSize: 65536)).info!;
      expect(ours.files.map((f) => (f.path.join('/'), f.size)), theirs.files.map((f) => (f.path.join('/'), f.size)));
      expect(got(ours), got(theirs));
      expect(hex(ours.hash), go.hash);
    },
  );
}
