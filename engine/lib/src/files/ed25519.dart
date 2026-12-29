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

import 'hash.dart';

// Checking an Ed25519 signature, after RFC 8032. Only checking: nothing here is secret, so it does
// not matter that these sums take a different time for different numbers.

final _p = (BigInt.one << 255) - BigInt.from(19);
final _order = (BigInt.one << 252) + BigInt.parse('27742317777372353535851937790883648493');
final _d = (-BigInt.from(121665) * BigInt.from(121666).modInverse(_p)) % _p;
final _two = BigInt.two;

/// A point of the curve as (X, Y, Z, T) with x = X/Z, y = Y/Z and xy = T/Z.
typedef _Point = (BigInt, BigInt, BigInt, BigInt);

final _Point _zero = (BigInt.zero, BigInt.one, BigInt.one, BigInt.zero);
final _Point _base = _read(_bytes((BigInt.from(4) * BigInt.from(5).modInverse(_p)) % _p))!;

_Point _add(_Point a, _Point b) {
  final x = ((a.$2 - a.$1) * (b.$2 - b.$1)) % _p, y = ((a.$2 + a.$1) * (b.$2 + b.$1)) % _p;
  final t = (_two * a.$4 * b.$4 * _d) % _p, z = (_two * a.$3 * b.$3) % _p;
  final e = y - x, f = z - t, g = z + t, h = y + x;
  return ((e * f) % _p, (g * h) % _p, (f * g) % _p, (e * h) % _p);
}

_Point _times(BigInt n, _Point a) {
  var out = _zero;
  for (var i = n.bitLength - 1; i >= 0; i--) {
    out = _add(out, out);
    if ((n >> i).isOdd) out = _add(out, a);
  }
  return out;
}

bool _same(_Point a, _Point b) =>
    (a.$1 * b.$3 - b.$1 * a.$3) % _p == BigInt.zero && (a.$2 * b.$3 - b.$2 * a.$3) % _p == BigInt.zero;

BigInt _number(List<int> littleEnd) {
  var n = BigInt.zero;
  for (var i = littleEnd.length - 1; i >= 0; i--) {
    n = (n << 8) | BigInt.from(littleEnd[i]);
  }
  return n;
}

Uint8List _bytes(BigInt n) {
  final out = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    out[i] = ((n >> (8 * i)) & BigInt.from(255)).toInt();
  }
  return out;
}

/// A point from its 32 bytes: y, and in the top bit whether x is odd. Null when no point has that y.
_Point? _read(List<int> b) {
  if (b.length != 32) return null;
  final odd = b[31] >> 7 == 1;
  final y = _number(b) & ((BigInt.one << 255) - BigInt.one);
  if (y >= _p) return null;
  final u = (y * y - BigInt.one) % _p, v = (_d * y * y + BigInt.one) % _p;
  var x = (u * v.modInverse(_p)).modPow((_p + BigInt.from(3)) >> 3, _p);
  if ((v * x * x - u) % _p != BigInt.zero) {
    x = (x * _two.modPow((_p - BigInt.one) >> 2, _p)) % _p;
    if ((v * x * x - u) % _p != BigInt.zero) return null;
  }
  if (x == BigInt.zero && odd) return null;
  if (x.isOdd != odd) x = _p - x;
  return (x, y, BigInt.one, (x * y) % _p);
}

/// Whether [signature] (64 bytes) is what the holder of the secret half of [publicKey] (32 bytes)
/// made for [message].
bool ed25519Verify(List<int> publicKey, List<int> message, List<int> signature) {
  if (signature.length != 64 || publicKey.length != 32) return false;
  final key = _read(publicKey), r = _read(signature.sublist(0, 32));
  final s = _number(signature.sublist(32));
  if (key == null || r == null || s >= _order) return false;
  final h =
      _number(
        (Hasher.of('sha512')!
              ..add(signature.sublist(0, 32))
              ..add(publicKey)
              ..add(message))
            .close(),
      ) %
      _order;
  return _same(_times(s, _base), _add(r, _times(h, key)));
}
