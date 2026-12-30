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

import 'dart:io';
import 'dart:typed_data';

import 'package:openfetch_engine/src/files/zip.dart';
import 'package:test/test.dart';

import 'fake_web.dart';
import 'zip_maker.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('ofzip'));
  tearDown(() => dir.deleteSync(recursive: true));

  String put(Uint8List zip) => (File('${dir.path}/a.zip')..writeAsBytesSync(zip)).path;

  test('the checksum of zip, against the published value', () {
    expect(crc32('123456789'.codeUnits), 0xCBF43926);
    expect(crc32('6789'.codeUnits, crc32('12345'.codeUnits)), 0xCBF43926);
    expect(crc32(const []), 0);
  });

  for (final pack in [true, false]) {
    test('files come out as they went in, ${pack ? 'packed' : 'stored'}', () async {
      final big = content(0, 3 << 20), text = List.filled(200000, 65);
      final z = await Zip.open(
        put(makeZip({'top/': [], 'top/bin/big.bin': big, 'top/text.txt': text, 'top/empty': []}, pack: pack)),
      );
      expect(z.entries.map((e) => e.name), ['top/', 'top/bin/big.bin', 'top/text.txt', 'top/empty']);
      expect(z.entries[0].folder, true);
      expect(z.entries[2].packed, pack ? lessThan(2000) : 200000);
      for (final (i, want) in [(1, big), (2, text), (3, <int>[])]) {
        await z.write(z.entries[i], '${dir.path}/out$i');
        expect(File('${dir.path}/out$i').readAsBytesSync(), want);
      }
      await z.close();
    });
  }

  test('a zip made by the system reads the same', () async {
    final src = Directory('${dir.path}/src/inner')..createSync(recursive: true);
    final data = content(0, 500000, 3);
    File('${src.path}/data.bin').writeAsBytesSync(data);
    File('${src.path}/words.txt').writeAsStringSync('hello ' * 5000);
    final made = await Process.run('zip', ['-qr', '${dir.path}/sys.zip', 'inner'], workingDirectory: '${dir.path}/src');
    expect(made.exitCode, 0, reason: '${made.stderr}');
    final z = await Zip.open('${dir.path}/sys.zip');
    final e = z.entries.firstWhere((e) => e.name == 'inner/data.bin');
    await z.write(e, '${dir.path}/out');
    expect(File('${dir.path}/out').readAsBytesSync(), data);
    await z.write(z.entries.firstWhere((e) => e.name == 'inner/words.txt'), '${dir.path}/out');
    expect(File('${dir.path}/out').readAsStringSync(), 'hello ' * 5000);
    await z.close();
  }, skip: Platform.isWindows ? 'there is no zip program on Windows' : null);

  test('what is not a zip, or is cut short, is refused in words', () async {
    Matcher says(String part) => throwsA(isA<ZipProblem>().having((e) => e.text, 'text', contains(part)));
    await expectLater(Zip.open(put(content(0, 5000))), says('not a zip'));
    await expectLater(Zip.open(put(Uint8List(0))), says('not a zip'));
    final whole = makeZip({'a.bin': content(0, 100000)});
    await expectLater(Zip.open(put(Uint8List.sublistView(whole, 0, whole.length - 30))), says('not a zip'));
    // the end is there, what it points at is not
    await expectLater(Zip.open(put(Uint8List.sublistView(whole, whole.length - 60))), says('cut short'));
    await expectLater(Zip.open(put(makeZip({'a.bin': content(0, 1000)}, flags: 1))), says('password'));
  });

  test('a file that was damaged inside the zip does not come out', () async {
    final words = [for (var i = 0; i < 40000; i++) ...'line $i of many\n'.codeUnits];
    for (final (data, pack, at) in [
      (content(0, 200000), true, 5000),
      (content(0, 200000), false, 5000),
      (words, true, 60),
    ]) {
      final zip = makeZip({'a.bin': data}, pack: pack);
      zip[at] ^= 0x55;
      final z = await Zip.open(put(zip));
      await expectLater(z.write(z.entries.single, '${dir.path}/out'), throwsA(isA<ZipProblem>()));
      await z.close();
    }
  });

  test('a file that is longer than the list says is stopped there', () async {
    final zip = makeZip({'a.bin': List.filled(1 << 20, 7)});
    final at = zip.length - 22 - (46 + 5) + 24;
    zip.buffer.asByteData().setUint32(at, 1000, Endian.little);
    final z = await Zip.open(put(zip));
    expect(z.entries.single.size, 1000);
    await expectLater(
      z.write(z.entries.single, '${dir.path}/out'),
      throwsA(isA<ZipProblem>().having((e) => e.text, 'text', contains('longer'))),
    );
    expect(File('${dir.path}/out').lengthSync(), lessThan(200000));
    await z.close();
  });
}
