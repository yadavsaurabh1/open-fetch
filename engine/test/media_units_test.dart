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

import 'package:openfetch_engine/src/media/aes.dart';
import 'package:openfetch_engine/src/media/hls.dart';
import 'package:test/test.dart';

Uint8List hex(String s) =>
    Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

void main() {
  group('AES-128', () {
    test('agrees with openssl on random data of many lengths', () async {
      final tmp = Directory.systemTemp.createTempSync('ofaes');
      addTearDown(() => tmp.deleteSync(recursive: true));
      for (final n in [0, 1, 15, 16, 17, 31, 32, 1000, 65536 + 3]) {
        final plain = Uint8List.fromList(List.generate(n, (i) => (i * 131 + n * 7 + i ~/ 251) & 255));
        final key = hex('2b7e151628aed2a6abf7158809cf4f3c'), iv = hex('000102030405060708090a0b0c0d0e0f');
        File('${tmp.path}/p').writeAsBytesSync(plain);
        final r = await Process.run('openssl', [
          'enc',
          '-aes-128-cbc',
          '-K',
          '2b7e151628aed2a6abf7158809cf4f3c',
          '-iv',
          '000102030405060708090a0b0c0d0e0f',
          '-in',
          '${tmp.path}/p',
          '-out',
          '${tmp.path}/c',
        ]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
        final locked = File('${tmp.path}/c').readAsBytesSync();
        expect(Aes128(key).open(locked, iv), plain, reason: 'length $n');
      }
    });

    test('the wrong key is noticed', () async {
      final key = hex('2b7e151628aed2a6abf7158809cf4f3c'), iv = Uint8List(16);
      final tmp = Directory.systemTemp.createTempSync('ofaes');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('${tmp.path}/p').writeAsBytesSync(utf8.encode('some words that are longer than one block of sixteen'));
      await Process.run('openssl', [
        'enc',
        '-aes-128-cbc',
        '-K',
        '2b7e151628aed2a6abf7158809cf4f3c',
        '-iv',
        '0' * 32,
        '-in',
        '${tmp.path}/p',
        '-out',
        '${tmp.path}/c',
      ]);
      final locked = File('${tmp.path}/c').readAsBytesSync();
      expect(utf8.decode(Aes128(key).open(locked, iv)), startsWith('some words'));
      var caught = 0;
      for (var i = 0; i < 20; i++) {
        final other = Uint8List.fromList(key)..[3] ^= i + 1;
        try {
          Aes128(other).open(locked, iv);
        } on FormatException {
          caught++;
        }
      }
      expect(caught, greaterThan(15), reason: 'a wrong key nearly always leaves broken padding');
      expect(() => Aes128(key).open(Uint8List(17), iv), throwsFormatException);
    });
  });

  group('stream lists', () {
    final at = Uri.parse('https://cdn.example.org/show/master.m3u8?token=abc');

    test('a list of qualities with separate sound', () {
      final m = readMaster('''
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",LANGUAGE="en",DEFAULT=YES,URI="audio/en.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Deutsch",LANGUAGE="de",URI="audio/de.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,CODECS="avc1.4d401e,mp4a.40.2",AUDIO="aud"
low/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=5000000,AVERAGE-BANDWIDTH=4200000,RESOLUTION=1920x1080,FRAME-RATE=59.94,CODECS="avc1.640028,mp4a.40.2",AUDIO="aud"

# a remark in between
https://other.example.net/high/index.m3u8
''', at);
      expect(m.variants.length, 2);
      expect(m.variants[0].url.toString(), 'https://cdn.example.org/show/low/index.m3u8');
      expect(m.variants[0].height, 360);
      expect(m.variants[1].url.host, 'other.example.net');
      expect(m.variants[1].bandwidth, 4200000);
      expect(m.variants[1].frames, closeTo(59.94, 0.001));
      expect(m.variants[1].audio, 'aud');
      expect(m.audio.length, 2);
      expect(m.audio[0].usual, true);
      expect(m.audio[1].url.toString(), 'https://cdn.example.org/show/audio/de.m3u8');
      expect(isMaster('#EXTM3U\n#EXTINF:4,\na.ts'), false);
    });

    test('segments with keys, numbers, stretches of one file and a start piece', () {
      final p = readPlaylist('''
#EXTM3U
#EXT-X-TARGETDURATION:6
#EXT-X-MEDIA-SEQUENCE:7
#EXT-X-MAP:URI="init.mp4",BYTERANGE="720@0"
#EXT-X-KEY:METHOD=AES-128,URI="key.bin"
#EXTINF:6.0,
seg7.m4s
#EXT-X-KEY:METHOD=AES-128,URI="/keys/2",IV=0x000000000000000000000000000000ff
#EXTINF:5.5,title
seg8.m4s
#EXT-X-KEY:METHOD=NONE
#EXT-X-BYTERANGE:1000@5000
#EXTINF:4,
big.mp4
#EXT-X-BYTERANGE:500
#EXTINF:4,
big.mp4
#EXT-X-ENDLIST
''', at);
      expect(p.ended, true);
      expect(p.segments.length, 4);
      expect(p.start!.url.toString(), 'https://cdn.example.org/show/init.mp4');
      expect((p.start!.from, p.start!.length), (0, 720));
      expect(p.segments[0].number, 7);
      expect(p.segments[0].key!.url.toString(), 'https://cdn.example.org/show/key.bin');
      expect(ivOf(p.segments[0]), [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7]);
      expect(p.segments[1].key!.url.path, '/keys/2');
      expect(ivOf(p.segments[1]).last, 255);
      expect(p.segments[2].key, null);
      expect((p.segments[2].from, p.segments[2].length), (5000, 1000));
      expect((p.segments[3].from, p.segments[3].length), (6000, 500), reason: 'goes on where the one before ended');
      expect(p.seconds, closeTo(19.5, 0.001));
    });

    test('what cannot be downloaded says so', () {
      expect(() => readPlaylist('<html>', at), throwsA(isA<StreamProblem>()));
      expect(() => readPlaylist('#EXTM3U\n#EXT-X-ENDLIST', at), throwsA(isA<StreamProblem>()));
      expect(
        () => readPlaylist('#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://x"\n#EXTINF:4,\na.ts', at),
        throwsA(predicate((e) => '$e'.contains('copy protected'))),
      );
      expect(() => readMaster('#EXTM3U\n', at), throwsA(isA<StreamProblem>()));
      final live = readPlaylist('#EXTM3U\n#EXTINF:4,\na.ts', at);
      expect(live.ended, false);
    });

    test('settings on a tag line', () {
      expect(attributes('A=1,B="x,y",C=0x1F,D-E=YES'), {'A': '1', 'B': 'x,y', 'C': '0x1F', 'D-E': 'YES'});
    });
  });
}
