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

import 'package:openfetch_engine/src/download/naming.dart';
import 'package:openfetch_engine/src/download/ranges.dart';
import 'package:openfetch_engine/src/files/hash.dart';
import 'package:openfetch_engine/src/net/http.dart';
import 'package:test/test.dart';

void main() {
  test('ranges against a plain list of bytes', () {
    final r = Random(4);
    for (var round = 0; round < 300; round++) {
      final size = 1 + r.nextInt(200), have = List.filled(size, false), ranges = Ranges();
      for (var i = r.nextInt(12); i > 0; i--) {
        final a = r.nextInt(size), b = a + r.nextInt(size - a + 1);
        ranges.add(a, b);
        have.fillRange(a, b, true);
      }
      expect(ranges.total, have.where((x) => x).length);
      final missing = List.filled(size, false);
      for (final (a, b) in ranges.missing(size)) {
        expect(a < b, true);
        missing.fillRange(a, b, true);
      }
      expect(missing, [for (final x in have) !x]);
      final l = ranges.list;
      for (var i = 1; i < l.length; i++) {
        expect(l[i - 1].$2 < l[i].$1, true, reason: 'stretches that touch are joined');
      }
      expect(Ranges.fromJson(jsonDecode(jsonEncode(ranges.toJson()))).list, l);
    }
    expect(Ranges.fromJson('nonsense').isEmpty, true);
  });

  test('names', () {
    for (final (disposition, type, link, want) in [
      ('attachment; filename="report.pdf"', '', 'https://x.example/get?id=1', 'report.pdf'),
      (
        'attachment; filename="a.txt"; filename*=UTF-8\'\'%e2%82%ac%20rates.txt',
        '',
        'https://x.example/',
        '€ rates.txt',
      ),
      ('attachment; filename="=?UTF-8?B?w6kudHh0?="', '', 'https://x.example/', 'é.txt'),
      (r'attachment; filename="..\..\evil.exe"', '', 'https://x.example/', 'evil.exe'),
      ('attachment; filename="../../etc/passwd"', '', 'https://x.example/', 'passwd'),
      ('', '', 'https://x.example/files/My%20File.zip?sig=abc', 'My File.zip'),
      ('', 'video/mp4', 'https://x.example/watch', 'watch.mp4'),
      ('', 'text/html; charset=utf-8', 'https://www.x.example/', 'x.example.html'),
      ('', 'application/octet-stream', 'https://x.example/blob', 'blob'),
      ('inline', 'application/zip', 'https://x.example/a.tar.gz', 'a.tar.gz'),
    ]) {
      final h = Headers([
        if (disposition.isNotEmpty) ('Content-Disposition', disposition),
        if (type.isNotEmpty) ('Content-Type', type),
      ]);
      expect(nameFor(h, Uri.parse(link)), want, reason: '$disposition $link');
    }
  });

  test('a name is never taken twice', () {
    final d = Directory.systemTemp.createTempSync('ofn');
    addTearDown(() => d.deleteSync(recursive: true));
    File('${d.path}/a.zip').createSync();
    expect(claimName(d.path, 'a.zip'), 'a (1).zip');
    expect(claimName(d.path, 'a.zip'), 'a (2).zip');
    expect(claimName(d.path, 'b.tar.gz'), 'b.tar.gz');
    expect(claimName(d.path, 'b.tar.gz'), 'b (1).tar.gz');
    expect(File('${d.path}/a (1).zip.part').existsSync(), true);
    expect(File('${d.path}/a.zip').lengthSync(), 0);
  });

  test('checksums, in one go and in odd bites', () async {
    expect(hashOf('md5', utf8.encode('abc')), '900150983cd24fb0d6963f7d28e17f72');
    expect(hashOf('sha1', utf8.encode('abc')), 'a9993e364706816aba3e25717850c26c9cd0d89d');
    expect(hashOf('SHA-256', utf8.encode('abc')), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    expect(hashOf('sha256', []), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
    expect(hashOf('md5', []), 'd41d8cd98f00b204e9800998ecf8427e');
    final million = Uint8List(1000000)..fillRange(0, 1000000, 0x61);
    expect(hashOf('sha256', million), 'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0');
    expect(hashOf('sha1', million), '34aa973cd4c4daa4f61eeb2bdbad27316534016f');
    expect(hashOf('md5', million), '7707d6ae4e027c70eea2a935c2296f21');
    final r = Random(1);
    for (final kind in ['md5', 'sha1', 'sha256']) {
      final h = Hasher.of(kind)!;
      for (var at = 0; at < million.length;) {
        final n = min(million.length - at, r.nextInt(200));
        h.add(Uint8List.sublistView(million, at, at + n));
        at += n;
      }
      expect(h.close().map((x) => x.toRadixString(16).padLeft(2, '0')).join(), hashOf(kind, million));
    }
    final f = File('${Directory.systemTemp.createTempSync('ofh').path}/m')..writeAsBytesSync(million);
    addTearDown(() => f.parent.deleteSync(recursive: true));
    expect(await hashFile(f.path, 'sha256'), hashOf('sha256', million));
    expect(await hashFile(f.path, 'crc32'), null);
  });
}
