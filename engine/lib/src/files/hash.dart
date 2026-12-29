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
import 'dart:isolate';
import 'dart:typed_data';

/// A checksum that takes its input in parts. Made for checking finished downloads.
abstract class Hasher {
  final int _blockSize;
  final bool _bigEndian;
  final _block = Uint8List(128);
  int _fill = 0, _length = 0;
  Hasher._(this._blockSize, this._bigEndian);

  static Hasher? of(String name) => switch (name.toLowerCase().replaceAll('-', '')) {
    'md5' => _Md5(),
    'sha1' => _Sha1(),
    'sha256' => _Sha256(),
    'sha512' => _Sha512(),
    _ => null,
  };

  void _round(ByteData block, int at);
  Uint8List _result();

  void add(List<int> data) {
    final b = data is Uint8List ? data : Uint8List.fromList(data);
    _length += b.length;
    var at = 0;
    if (_fill > 0) {
      final n = (_blockSize - _fill).clamp(0, b.length);
      _block.setRange(_fill, _fill + n, b);
      _fill += n;
      at = n;
      if (_fill < _blockSize) return;
      _round(ByteData.sublistView(_block), 0);
      _fill = 0;
    }
    final v = ByteData.sublistView(b);
    for (; at + _blockSize <= b.length; at += _blockSize) {
      _round(v, at);
    }
    _block.setRange(0, b.length - at, b, at);
    _fill = b.length - at;
  }

  Uint8List close() {
    final bits = _length * 8;
    // the length goes at the end of a block, in 8 bytes, or 16 for the wide kind
    final room = _blockSize - _blockSize ~/ 8;
    final pad = Uint8List((_fill < room ? room : room + _blockSize) - _fill + _blockSize ~/ 8)..[0] = 0x80;
    ByteData.sublistView(pad).setUint64(pad.length - 8, bits, _bigEndian ? Endian.big : Endian.little);
    add(pad);
    return _result();
  }
}

int _rol(int x, int n) => ((x << n) | (x >> (32 - n))) & 0xffffffff;
int _ror(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xffffffff;

class _Sha1 extends Hasher {
  final _h = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0];
  final _w = Uint32List(80);
  _Sha1() : super._(64, true);

  @override
  void _round(ByteData d, int at) {
    final w = _w;
    for (var i = 0; i < 16; i++) {
      w[i] = d.getUint32(at + i * 4);
    }
    for (var i = 16; i < 80; i++) {
      w[i] = _rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    }
    var a = _h[0], b = _h[1], c = _h[2], e = _h[4], f = _h[3];
    for (var i = 0; i < 80; i++) {
      final int k, x;
      if (i < 20) {
        x = (b & c) | (~b & f);
        k = 0x5a827999;
      } else if (i < 40) {
        x = b ^ c ^ f;
        k = 0x6ed9eba1;
      } else if (i < 60) {
        x = (b & c) | (b & f) | (c & f);
        k = 0x8f1bbcdc;
      } else {
        x = b ^ c ^ f;
        k = 0xca62c1d6;
      }
      final t = (_rol(a, 5) + (x & 0xffffffff) + e + k + w[i]) & 0xffffffff;
      e = f;
      f = c;
      c = _rol(b, 30);
      b = a;
      a = t;
    }
    _h[0] = (_h[0] + a) & 0xffffffff;
    _h[1] = (_h[1] + b) & 0xffffffff;
    _h[2] = (_h[2] + c) & 0xffffffff;
    _h[3] = (_h[3] + f) & 0xffffffff;
    _h[4] = (_h[4] + e) & 0xffffffff;
  }

  @override
  Uint8List _result() {
    final out = ByteData(20);
    for (var i = 0; i < 5; i++) {
      out.setUint32(i * 4, _h[i]);
    }
    return out.buffer.asUint8List();
  }
}

const _k256 = [
  0x428a2f98,
  0x71374491,
  0xb5c0fbcf,
  0xe9b5dba5,
  0x3956c25b,
  0x59f111f1,
  0x923f82a4,
  0xab1c5ed5,
  0xd807aa98,
  0x12835b01, //
  0x243185be,
  0x550c7dc3,
  0x72be5d74,
  0x80deb1fe,
  0x9bdc06a7,
  0xc19bf174,
  0xe49b69c1,
  0xefbe4786,
  0x0fc19dc6,
  0x240ca1cc,
  0x2de92c6f,
  0x4a7484aa,
  0x5cb0a9dc,
  0x76f988da,
  0x983e5152,
  0xa831c66d,
  0xb00327c8,
  0xbf597fc7,
  0xc6e00bf3,
  0xd5a79147,
  0x06ca6351,
  0x14292967,
  0x27b70a85,
  0x2e1b2138,
  0x4d2c6dfc,
  0x53380d13,
  0x650a7354,
  0x766a0abb,
  0x81c2c92e,
  0x92722c85,
  0xa2bfe8a1,
  0xa81a664b,
  0xc24b8b70,
  0xc76c51a3,
  0xd192e819,
  0xd6990624,
  0xf40e3585,
  0x106aa070,
  0x19a4c116,
  0x1e376c08,
  0x2748774c,
  0x34b0bcb5,
  0x391c0cb3,
  0x4ed8aa4a,
  0x5b9cca4f,
  0x682e6ff3,
  0x748f82ee,
  0x78a5636f,
  0x84c87814,
  0x8cc70208,
  0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

class _Sha256 extends Hasher {
  final _h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
  final _w = Uint32List(64);
  _Sha256() : super._(64, true);

  @override
  void _round(ByteData d, int at) {
    final w = _w;
    for (var i = 0; i < 16; i++) {
      w[i] = d.getUint32(at + i * 4);
    }
    for (var i = 16; i < 64; i++) {
      final a = w[i - 15], b = w[i - 2];
      w[i] =
          (w[i - 16] + (_ror(a, 7) ^ _ror(a, 18) ^ (a >> 3)) + w[i - 7] + (_ror(b, 17) ^ _ror(b, 19) ^ (b >> 10))) &
          0xffffffff;
    }
    var a = _h[0], b = _h[1], c = _h[2], d2 = _h[3], e = _h[4], f = _h[5], g = _h[6], h = _h[7];
    for (var i = 0; i < 64; i++) {
      final t1 =
          (h + (_ror(e, 6) ^ _ror(e, 11) ^ _ror(e, 25)) + ((e & f) ^ (~e & 0xffffffff & g)) + _k256[i] + w[i]) &
          0xffffffff;
      final t2 = ((_ror(a, 2) ^ _ror(a, 13) ^ _ror(a, 22)) + ((a & b) ^ (a & c) ^ (b & c))) & 0xffffffff;
      h = g;
      g = f;
      f = e;
      e = (d2 + t1) & 0xffffffff;
      d2 = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xffffffff;
    }
    final add = [a, b, c, d2, e, f, g, h];
    for (var i = 0; i < 8; i++) {
      _h[i] = (_h[i] + add[i]) & 0xffffffff;
    }
  }

  @override
  Uint8List _result() {
    final out = ByteData(32);
    for (var i = 0; i < 8; i++) {
      out.setUint32(i * 4, _h[i]);
    }
    return out.buffer.asUint8List();
  }
}

const _shift5 = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21];
final _k5 = [
  0xd76aa478,
  0xe8c7b756,
  0x242070db,
  0xc1bdceee,
  0xf57c0faf,
  0x4787c62a,
  0xa8304613,
  0xfd469501,
  0x698098d8,
  0x8b44f7af, //
  0xffff5bb1,
  0x895cd7be,
  0x6b901122,
  0xfd987193,
  0xa679438e,
  0x49b40821,
  0xf61e2562,
  0xc040b340,
  0x265e5a51,
  0xe9b6c7aa,
  0xd62f105d,
  0x02441453,
  0xd8a1e681,
  0xe7d3fbc8,
  0x21e1cde6,
  0xc33707d6,
  0xf4d50d87,
  0x455a14ed,
  0xa9e3e905,
  0xfcefa3f8,
  0x676f02d9,
  0x8d2a4c8a,
  0xfffa3942,
  0x8771f681,
  0x6d9d6122,
  0xfde5380c,
  0xa4beea44,
  0x4bdecfa9,
  0xf6bb4b60,
  0xbebfbc70,
  0x289b7ec6,
  0xeaa127fa,
  0xd4ef3085,
  0x04881d05,
  0xd9d4d039,
  0xe6db99e5,
  0x1fa27cf8,
  0xc4ac5665,
  0xf4292244,
  0x432aff97,
  0xab9423a7,
  0xfc93a039,
  0x655b59c3,
  0x8f0ccc92,
  0xffeff47d,
  0x85845dd1,
  0x6fa87e4f,
  0xfe2ce6e0,
  0xa3014314,
  0x4e0811a1,
  0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
];

/// The numbers SHA-512 is built on are the first 64 bits after the point of the square roots (to start
/// from) and the cube roots (one for each round) of the first primes. They are worked out here
/// once instead of being written down.
final (List<int>, List<int>) _wide = () {
  final primes = <int>[];
  for (var n = 2; primes.length < 80; n++) {
    if (primes.every((p) => n % p != 0)) primes.add(n);
  }
  BigInt root(BigInt x, int k) {
    var r = BigInt.one << (x.bitLength ~/ k + 1);
    for (;;) {
      final next = (r * BigInt.from(k - 1) + x ~/ r.pow(k - 1)) ~/ BigInt.from(k);
      if (next >= r) return r;
      r = next;
    }
  }

  int part(int p, int k) => root(BigInt.from(p) << (64 * k), k).toSigned(64).toInt();
  return ([for (final p in primes.take(8)) part(p, 2)], [for (final p in primes) part(p, 3)]);
}();

int _ror64(int x, int n) => (x >>> n) | (x << (64 - n));

class _Sha512 extends Hasher {
  final _h = List.of(_wide.$1);
  final _w = Int64List(80);
  _Sha512() : super._(128, true);

  @override
  void _round(ByteData d, int at) {
    final w = _w, k = _wide.$2;
    for (var i = 0; i < 16; i++) {
      w[i] = d.getInt64(at + i * 8);
    }
    for (var i = 16; i < 80; i++) {
      final x = w[i - 15], y = w[i - 2];
      w[i] =
          w[i - 16] +
          (_ror64(x, 1) ^ _ror64(x, 8) ^ (x >>> 7)) +
          w[i - 7] +
          (_ror64(y, 19) ^ _ror64(y, 61) ^ (y >>> 6));
    }
    var a = _h[0], b = _h[1], c = _h[2], e0 = _h[3], e = _h[4], f = _h[5], g = _h[6], h = _h[7];
    for (var i = 0; i < 80; i++) {
      final t1 = h + (_ror64(e, 14) ^ _ror64(e, 18) ^ _ror64(e, 41)) + ((e & f) ^ (~e & g)) + k[i] + w[i];
      final t2 = (_ror64(a, 28) ^ _ror64(a, 34) ^ _ror64(a, 39)) + ((a & b) ^ (a & c) ^ (b & c));
      h = g;
      g = f;
      f = e;
      e = e0 + t1;
      e0 = c;
      c = b;
      b = a;
      a = t1 + t2;
    }
    _h[0] += a;
    _h[1] += b;
    _h[2] += c;
    _h[3] += e0;
    _h[4] += e;
    _h[5] += f;
    _h[6] += g;
    _h[7] += h;
  }

  @override
  Uint8List _result() {
    final out = ByteData(64);
    for (var i = 0; i < 8; i++) {
      out.setInt64(i * 8, _h[i]);
    }
    return out.buffer.asUint8List();
  }
}

class _Md5 extends Hasher {
  final _h = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476];
  _Md5() : super._(64, false);

  @override
  void _round(ByteData d, int at) {
    var a = _h[0], b = _h[1], c = _h[2], e = _h[3];
    for (var i = 0; i < 64; i++) {
      final int f, g;
      if (i < 16) {
        f = (b & c) | (~b & 0xffffffff & e);
        g = i;
      } else if (i < 32) {
        f = (e & b) | (~e & 0xffffffff & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = b ^ c ^ e;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | (~e & 0xffffffff));
        g = (7 * i) % 16;
      }
      final t = e;
      e = c;
      c = b;
      b =
          (b +
              _rol(
                (a + f + _k5[i] + d.getUint32(at + g * 4, Endian.little)) & 0xffffffff,
                _shift5[(i >> 4) * 4 + i % 4],
              )) &
          0xffffffff;
      a = t;
    }
    _h[0] = (_h[0] + a) & 0xffffffff;
    _h[1] = (_h[1] + b) & 0xffffffff;
    _h[2] = (_h[2] + c) & 0xffffffff;
    _h[3] = (_h[3] + e) & 0xffffffff;
  }

  @override
  Uint8List _result() {
    final out = ByteData(16);
    for (var i = 0; i < 4; i++) {
      out.setUint32(i * 4, _h[i], Endian.little);
    }
    return out.buffer.asUint8List();
  }
}

String _hex(List<int> b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();

/// The checksum of a file as hex, worked out off to the side so that nothing else waits for it.
/// Null when the kind is not known.
Future<String?> hashFile(String path, String kind) {
  if (Hasher.of(kind) == null) return Future.value();
  return Isolate.run(() {
    final h = Hasher.of(kind)!, f = File(path).openSync(), buffer = Uint8List(1 << 20);
    try {
      for (int n; (n = f.readIntoSync(buffer)) > 0;) {
        h.add(Uint8List.sublistView(buffer, 0, n));
      }
    } finally {
      f.closeSync();
    }
    return _hex(h.close());
  });
}

String hashOf(String kind, List<int> data) => _hex((Hasher.of(kind)!..add(data)).close());
