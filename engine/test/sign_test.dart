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
import 'dart:typed_data';

import 'package:openfetch_engine/src/files/ed25519.dart';
import 'package:openfetch_engine/src/files/hash.dart';
import 'package:test/test.dart';

Uint8List unhex(String s) =>
    Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

void main() {
  test('SHA-512 gives the published answers, whatever the length', () {
    expect(
      hashOf('sha512', const []),
      'cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce'
      '47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e',
    );
    expect(
      hashOf('sha512', utf8.encode('abc')),
      'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a'
      '2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f',
    );
    expect(
      hashOf(
        'sha512',
        utf8.encode(
          'abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno'
          'ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu',
        ),
      ),
      '8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018'
      '501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909',
    );
    // every length around the end of a block, in one go and in uneven parts
    for (var n = 100; n < 270; n++) {
      final data = Uint8List.fromList([for (var i = 0; i < n; i++) (i * 7 + n) & 255]);
      final parts = Hasher.of('sha512')!;
      for (var at = 0; at < n; at += 37) {
        parts.add(data.sublist(at, at + 37 > n ? n : at + 37));
      }
      expect(parts.close(), (Hasher.of('sha512')!..add(data)).close(), reason: '$n bytes');
    }
    expect(hashOf('sha256', utf8.encode('abc')), startsWith('ba7816bf8f01cfea'), reason: 'the others still work');
    expect(hashOf('md5', utf8.encode('abc')), '900150983cd24fb0d6963f7d28e17f72');
  });

  group('Ed25519', () {
    // the test cases of RFC 8032, section 7.1: public key, message, signature
    const cases = [
      (
        'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
        '',
        'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155'
            '5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
      ),
      (
        '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c',
        '72',
        '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da'
            '085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00',
      ),
      (
        'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025',
        'af82',
        '6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac'
            '18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a',
      ),
    ];

    test('a true signature is taken', () {
      for (final (key, message, sig) in cases) {
        expect(ed25519Verify(unhex(key), unhex(message), unhex(sig)), true, reason: key);
      }
    });

    test('what openssl signs is taken too', () {
      expect(
        ed25519Verify(
          unhex('5591535f2b815a8c8639c2ae8d778065718cbb79b168ab6431198318a2c1428c'),
          utf8.encode('hello openfetch'),
          unhex(
            'ec4918c143bf3f6db0d0c8ebf366e0b437184177fc2991f0f0489a786cb949e9'
            '0da58af645241f12da815b9e4d264dd8fc6848486da97e31462be325d4c5050f',
          ),
        ),
        true,
      );
    });

    test('anything else is refused', () {
      final (key, message, sig) = cases[2];
      final k = unhex(key), m = unhex(message), s = unhex(sig);
      expect(ed25519Verify(k, unhex('af83'), s), false, reason: 'another message');
      expect(ed25519Verify(unhex(cases[0].$1), m, s), false, reason: 'another key');
      for (final at in [0, 31, 32, 63]) {
        final bad = Uint8List.fromList(s)..[at] ^= 1;
        expect(ed25519Verify(k, m, bad), false, reason: 'a changed byte at $at');
      }
      expect(ed25519Verify(k, m, s.sublist(0, 63)), false, reason: 'too short');
      expect(ed25519Verify(k.sublist(1), m, s), false);
      expect(ed25519Verify(k, m, Uint8List(64)), false, reason: 'all zeroes');
      // the same signature with the size of the group added to its second half would pass a careless check
      final order = (BigInt.one << 252) + BigInt.parse('27742317777372353535851937790883648493');
      var n = BigInt.zero;
      for (var i = 63; i >= 32; i--) {
        n = (n << 8) | BigInt.from(s[i]);
      }
      n += order;
      final twin = Uint8List.fromList(s);
      for (var i = 0; i < 32; i++) {
        twin[32 + i] = ((n >> (8 * i)) & BigInt.from(255)).toInt();
      }
      expect(ed25519Verify(k, m, twin), false, reason: 'a second form of the same signature');
      expect(ed25519Verify(Uint8List.fromList(List.filled(32, 255)), m, s), false, reason: 'a key that is no point');
    });
  });
}
