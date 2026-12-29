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

import 'dart:typed_data';

/// AES-128 in CBC mode, taking apart only: what encrypted HLS streams need. Written from FIPS 197.
class Aes128 {
  static final Uint8List _box = _makeBox(), _back = _invert(_box);
  final Uint32List _keys = Uint32List(44);

  Aes128(Uint8List key) {
    if (key.length != 16) throw ArgumentError('An AES-128 key has 16 bytes');
    for (var i = 0; i < 4; i++) {
      _keys[i] = key[4 * i] << 24 | key[4 * i + 1] << 16 | key[4 * i + 2] << 8 | key[4 * i + 3];
    }
    var round = 1;
    for (var i = 4; i < 44; i++) {
      var t = _keys[i - 1];
      if (i % 4 == 0) {
        t = (t << 8 | t >> 24) & 0xffffffff;
        t = _box[t >> 24] << 24 | _box[t >> 16 & 255] << 16 | _box[t >> 8 & 255] << 8 | _box[t & 255];
        t ^= round << 24;
        round = _twice(round);
      }
      _keys[i] = _keys[i - 4] ^ t;
    }
  }

  static int _twice(int b) => (b << 1 ^ (b & 0x80 != 0 ? 0x1b : 0)) & 255;

  static int _times(int a, int b) {
    var out = 0;
    for (; b != 0; b >>= 1, a = _twice(a)) {
      if (b & 1 != 0) out ^= a;
    }
    return out;
  }

  static Uint8List _makeBox() {
    final box = Uint8List(256);
    var p = 1, q = 1;
    do {
      p = p ^ _twice(p);
      q ^= q << 1;
      q ^= q << 2;
      q ^= q << 4;
      q &= 255;
      if (q & 0x80 != 0) q ^= 0x09;
      final x = q ^ _roll(q, 1) ^ _roll(q, 2) ^ _roll(q, 3) ^ _roll(q, 4);
      box[p] = x ^ 0x63;
    } while (p != 1);
    box[0] = 0x63;
    return box;
  }

  static int _roll(int b, int n) => (b << n | b >> (8 - n)) & 255;

  static Uint8List _invert(Uint8List box) {
    final out = Uint8List(256);
    for (var i = 0; i < 256; i++) {
      out[box[i]] = i;
    }
    return out;
  }

  void _block(Uint8List s) {
    void addKey(int round) {
      for (var c = 0; c < 4; c++) {
        final k = _keys[round * 4 + c];
        s[4 * c] ^= k >> 24;
        s[4 * c + 1] ^= k >> 16 & 255;
        s[4 * c + 2] ^= k >> 8 & 255;
        s[4 * c + 3] ^= k & 255;
      }
    }

    addKey(10);
    for (var round = 9; round >= 0; round--) {
      // rows back to their places
      var t = s[13];
      s[13] = s[9];
      s[9] = s[5];
      s[5] = s[1];
      s[1] = t;
      t = s[2];
      s[2] = s[10];
      s[10] = t;
      t = s[6];
      s[6] = s[14];
      s[14] = t;
      t = s[3];
      s[3] = s[7];
      s[7] = s[11];
      s[11] = s[15];
      s[15] = t;
      for (var i = 0; i < 16; i++) {
        s[i] = _back[s[i]];
      }
      addKey(round);
      if (round == 0) break;
      for (var c = 0; c < 16; c += 4) {
        final a = s[c], b = s[c + 1], d = s[c + 2], e = s[c + 3];
        s[c] = _times(a, 14) ^ _times(b, 11) ^ _times(d, 13) ^ _times(e, 9);
        s[c + 1] = _times(a, 9) ^ _times(b, 14) ^ _times(d, 11) ^ _times(e, 13);
        s[c + 2] = _times(a, 13) ^ _times(b, 9) ^ _times(d, 14) ^ _times(e, 11);
        s[c + 3] = _times(a, 11) ^ _times(b, 13) ^ _times(d, 9) ^ _times(e, 14);
      }
    }
  }

  /// Takes apart [data] that was locked with [iv], and removes the padding at its end.
  Uint8List open(Uint8List data, Uint8List iv) {
    if (data.length % 16 != 0) throw const FormatException('Encrypted data has to come in blocks of 16 bytes');
    if (iv.length != 16) throw ArgumentError('The start value has 16 bytes');
    final out = Uint8List(data.length), block = Uint8List(16);
    var before = iv;
    for (var at = 0; at < data.length; at += 16) {
      block.setRange(0, 16, data, at);
      _block(block);
      for (var i = 0; i < 16; i++) {
        out[at + i] = block[i] ^ before[i];
      }
      before = Uint8List.sublistView(data, at, at + 16);
    }
    if (out.isEmpty) return out;
    final pad = out.last;
    if (pad < 1 || pad > 16) throw const FormatException('The key does not fit this data');
    for (var i = out.length - pad; i < out.length; i++) {
      if (out[i] != pad) throw const FormatException('The key does not fit this data');
    }
    return Uint8List.sublistView(out, 0, out.length - pad);
  }
}
