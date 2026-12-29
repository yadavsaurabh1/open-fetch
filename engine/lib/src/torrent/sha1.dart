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

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// SHA-1 through macOS, which is some 15 times faster, or our own everywhere else.
Uint8List sha1(Uint8List data) => (_system ?? sha1InDart)(data);

final Uint8List Function(Uint8List)? _system = _find();

Uint8List Function(Uint8List)? _find() {
  if (!Platform.isMacOS) return null;
  try {
    final f = DynamicLibrary.process()
        .lookupFunction<
          Pointer<Uint8> Function(Pointer<Uint8>, Uint32, Pointer<Uint8>),
          Pointer<Uint8> Function(Pointer<Uint8>, int, Pointer<Uint8>)
        >('CC_SHA1');
    return (data) => using((a) {
      final from = a<Uint8>(data.length + 1), to = a<Uint8>(20);
      from.asTypedList(data.length).setAll(0, data);
      f(from, data.length, to);
      return Uint8List.fromList(to.asTypedList(20));
    });
  } on ArgumentError {
    return null;
  }
}

final _w = Uint32List(80);

Uint8List sha1InDart(Uint8List data) {
  final h = Uint32List.fromList([0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0]);
  final whole = data.length & ~63;
  final view = ByteData.sublistView(data);
  for (var i = 0; i < whole; i += 64) {
    _block(h, view, i);
  }
  final rest = data.length - whole;
  final tail = Uint8List(rest < 56 ? 64 : 128)..setRange(0, rest, data, whole);
  tail[rest] = 0x80;
  final end = ByteData.sublistView(tail)..setUint64(tail.length - 8, data.length * 8);
  for (var i = 0; i < tail.length; i += 64) {
    _block(h, end, i);
  }
  final out = ByteData(20);
  for (var i = 0; i < 5; i++) {
    out.setUint32(i * 4, h[i]);
  }
  return out.buffer.asUint8List();
}

void _block(Uint32List h, ByteData v, int at) {
  const m = 0xffffffff;
  final w = _w;
  for (var i = 0; i < 16; i++) {
    w[i] = v.getUint32(at + i * 4);
  }
  for (var i = 16; i < 80; i++) {
    final x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16];
    w[i] = (x << 1) | (x >>> 31);
  }
  var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
  for (var i = 0; i < 80; i++) {
    final f = i < 20
        ? ((b & c) | (~b & m & d)) + 0x5a827999
        : i < 40
        ? (b ^ c ^ d) + 0x6ed9eba1
        : i < 60
        ? ((b & c) | (b & d) | (c & d)) + 0x8f1bbcdc
        : (b ^ c ^ d) + 0xca62c1d6;
    final t = (((a << 5) | (a >>> 27)) + f + e + w[i]) & m;
    e = d;
    d = c;
    c = ((b << 30) | (b >>> 2)) & m;
    b = a;
    a = t;
  }
  h[0] += a;
  h[1] += b;
  h[2] += c;
  h[3] += d;
  h[4] += e;
}
