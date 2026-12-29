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

import 'dart:math';
import 'dart:typed_data';

import 'package:openfetch_engine/src/torrent/bits.dart';
import 'package:openfetch_engine/src/torrent/wire.dart';
import 'package:test/test.dart';

void main() {
  final data = Uint8List.fromList(List.generate(16384, (i) => i * 7 & 0xff));
  final all = <Message>[
    const KeepAlive(),
    const Choke(),
    const Unchoke(),
    const Interested(),
    const NotInterested(),
    const Have(70000),
    Bitfield(Uint8List.fromList([1, 2, 3])),
    const Request(1, 16384, 16384),
    Piece(5, 32768, data),
    const Cancel(1, 2, 3),
    const DhtPort(6881),
    const Suggest(9),
    const HaveAll(),
    const HaveNone(),
    const Reject(4, 5, 6),
    const AllowedFast(8),
    Extended(3, Uint8List.fromList([100, 101])),
  ];

  test('every message arrives whole, however the bytes are cut', () {
    final stream = [
      for (var i = 0; i < 5; i++)
        for (final m in all) ...encodeMessage(m),
    ];
    for (var seed = 0; seed < 40; seed++) {
      final r = Random(seed), reader = MessageReader(), got = <Message>[];
      for (var i = 0; i < stream.length;) {
        final n = min(stream.length - i, 1 + r.nextInt(seed.isEven ? 9 : 40000));
        reader.add(stream.sublist(i, i += n));
        for (var m = reader.next(); m != null; m = reader.next()) {
          got.add(m);
        }
      }
      expect(got.length, all.length * 5);
      for (var i = 0; i < got.length; i++) {
        expect(encodeMessage(got[i]), encodeMessage(all[i % all.length]));
      }
    }
  });

  test('a message stays intact while more comes in', () {
    final reader = MessageReader()..add(encodeMessage(Piece(0, 0, data)));
    final p = reader.next() as Piece;
    reader.add(Uint8List(100000));
    expect(p.data, data);
  });

  test('nonsense is refused', () {
    for (final bad in [
      [0xff, 0xff, 0xff, 0xff],
      [0, 0, 0, 2, 0, 0],
      [0, 0, 0, 3, 4, 0, 0],
      [0, 0, 0, 5, 7, 0, 0, 0, 0],
      [0, 0, 0, 1, 20],
      [0, 0, 0, 1, 6],
    ]) {
      expect(() => (MessageReader()..add(bad)).next(), throwsFormatException, reason: '$bad');
    }
    expect((MessageReader()..add([0, 0, 0, 2, 99, 1])).next(), isA<Unknown>());
  });

  test('handshake', () {
    final h = Handshake(Uint8List(20)..fillRange(0, 20, 7), Uint8List(20)..fillRange(0, 20, 9), dht: false);
    final back = Handshake.decode(h.encode())!;
    expect(back.hash, h.hash);
    expect(back.peerId, h.peerId);
    expect([back.fast, back.extended, back.dht], [true, true, false]);
    expect(Handshake.decode(Uint8List(68)), null);
    expect(Handshake.decode(Uint8List(10)), null);
  });

  test('bits', () {
    final b = Bits(10);
    b[0] = b[9] = b[9] = true;
    expect(b.bytes, [0x80, 0x40]);
    expect(b.count, 2);
    b[0] = false;
    expect([b.count, b[0], b[9], b.all], [1, false, true, false]);
    b.fill();
    expect([b.all, b.bytes[1]], [true, 0xc0]);
    expect(Bits.from(10, b.bytes).count, 10);
    expect(() => Bits.from(10, Uint8List.fromList([0, 0x20])), throwsFormatException);
    expect(() => Bits.from(10, Uint8List(3)), throwsFormatException);
    expect(() => b[10] = true, throwsRangeError);
  });
}
