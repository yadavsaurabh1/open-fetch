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
import 'dart:math';
import 'dart:typed_data';

import 'package:openfetch_engine/src/torrent/bencode.dart';
import 'package:openfetch_engine/src/torrent/metainfo.dart';
import 'package:openfetch_engine/src/torrent/sha1.dart';
import 'package:test/test.dart';

Uint8List b(String s) => latin1.encode(s);

void main() {
  test('sha1 matches the published values, and both ways agree', () {
    expect(hex(sha1InDart(b(''))), 'da39a3ee5e6b4b0d3255bfef95601890afd80709');
    expect(hex(sha1InDart(b('abc'))), 'a9993e364706816aba3e25717850c26c9cd0d89d');
    expect(hex(sha1InDart(b('a' * 1000000))), '34aa973cd4c4daa4f61eeb2bdbad27316534016f');
    final r = Random(1);
    for (var n = 0; n < 200; n++) {
      final x = Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
      expect(sha1(x), sha1InDart(x), reason: '$n bytes');
    }
  });

  test('bencode goes both ways', () {
    for (final s in [
      'i0e',
      'i-42e',
      '4:spam',
      '0:',
      'le',
      'de',
      'd3:cow3:moo4:spaml1:a1:bee',
      'i123456789012345678e',
    ]) {
      expect(latin1.decode(Bencode.encode(Bencode.decode(b(s)))), s);
    }
  });

  test('damaged bencode is refused and never crashes', () {
    for (final s in [
      '',
      'i',
      'ie',
      'i-e',
      'i-0e',
      'i1',
      '5:abc',
      '-1:',
      'l',
      'd',
      'd3:cow',
      'x',
      'i1ei2e',
      '99999999999999999999:a',
      'l' * 5000,
    ]) {
      expect(() => Bencode.decode(b(s)), throwsFormatException, reason: s.substring(0, min(9, s.length)));
    }
    final good = Bencode.encode({
      'a': [
        1,
        'two',
        {'c': 3},
      ],
      'info': {'x': 'y'},
    });
    final r = Random(2);
    for (var i = 0; i < 20000; i++) {
      final x = Uint8List.fromList(good)..[r.nextInt(good.length)] = r.nextInt(256);
      try {
        Bencode.decode(x);
      } on FormatException {
        // fine
      }
    }
  });

  Map<String, Object> info([Map<String, Object> more = const {}]) => {
    'name': 'Album',
    'piece length': 16384,
    'pieces': Uint8List(60),
    'files': [
      {
        'path': ['a.bin'],
        'length': 20000,
      },
      {
        'path': ['sub', 'b.txt'],
        'length': 20000,
      },
    ],
    ...more,
  };

  test('torrent file', () {
    final raw = Bencode.encode(info());
    final s = Source.file(
      Bencode.encode({
        'announce': 'http://one/',
        'announce-list': [
          ['http://one/', 'udp://two:80'],
          ['http://three/'],
        ],
        'info': info(),
        'url-list': 'http://seed/',
      }),
    );
    expect(s.hash, sha1(raw));
    expect(s.trackers, [
      ['http://one/', 'udp://two:80'],
      ['http://three/'],
    ]);
    expect(s.webSeeds, ['http://seed/']);
    expect(s.info!.pieces, 3);
    expect(s.info!.sizeOf(2), 40000 - 2 * 16384);
    expect(s.info!.files.last.path, ['Album', 'sub', 'b.txt']);
    expect(s.info!.files.last.offset, 20000);
  });

  test('torrents that do not add up are refused', () {
    for (final more in <Map<String, Object>>[
      {'pieces': Uint8List(40)},
      {'pieces': Uint8List(61)},
      {'piece length': 0},
      {
        'files': [
          {'path': [], 'length': 1},
        ],
      },
      {
        'files': [
          {
            'path': ['a'],
            'length': -5,
          },
        ],
      },
      {'files': []},
    ]) {
      expect(() => TorrentInfo.parse(Bencode.encode(info(more))), throwsFormatException, reason: '$more');
    }
    for (final junk in ['', 'hello', 'de', 'd4:infoi1ee', '<html>']) {
      expect(() => Source.file(b(junk)), throwsFormatException, reason: junk);
    }
  });

  test('magnet links', () {
    const h = '0123456789abcdef0123456789abcdef01234567';
    final m = Source.magnet(
      'magnet:?xt=urn:btih:${h.toUpperCase()}&dn=My+File&tr=udp%3A%2F%2Ft%3A1&tr=http%3A%2F%2Fu&tr=http%3A%2F%2Fu&x.pe=1.2.3.4:5',
    );
    expect(hex(m.hash), h);
    expect(m.name, 'My File');
    expect(m.trackers, [
      ['udp://t:1'],
      ['http://u'],
    ]);
    expect(m.peers, ['1.2.3.4:5']);
    expect(hex(Source.magnet('magnet:?xt=urn:btih:AERUKZ4JVPG66AJDIVTYTK6N54ASGRLH').hash), h);
    for (final junk in [
      '',
      'http://x',
      'magnet:?xt=urn:btih:12',
      'magnet:?dn=x',
      'magnet:?xt=urn:btih:${'z' * 40}',
      '%%%',
    ]) {
      expect(() => Source.magnet(junk), throwsFormatException, reason: junk);
    }
  });
}
