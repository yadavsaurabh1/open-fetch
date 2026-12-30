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

import 'package:openfetch_engine/src/files/zip.dart';

/// A zip file with these names and contents, packed or not. A name that ends in / is a folder.
Uint8List makeZip(Map<String, List<int>> files, {bool pack = true, int flags = 0}) {
  final out = BytesBuilder(), list = BytesBuilder();
  Uint8List two(int v) => Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);
  Uint8List four(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);
  files.forEach((name, data) {
    final packed = pack && data.isNotEmpty ? ZLibEncoder(raw: true).convert(data) : data;
    final n = utf8.encode(name), at = out.length;
    final common = [
      ...two(flags),
      ...two(pack && data.isNotEmpty ? 8 : 0),
      ...four(0),
      ...four(crc32(data)),
      ...four(packed.length),
      ...four(data.length),
      ...two(n.length),
    ];
    out
      ..add(four(0x04034b50))
      ..add(two(20))
      ..add(common)
      ..add(two(0))
      ..add(n)
      ..add(packed);
    list
      ..add(four(0x02014b50))
      ..add(two(20))
      ..add(two(20))
      ..add(common)
      ..add(two(0))
      ..add(two(0))
      ..add(two(0))
      ..add(two(0))
      ..add(four(0))
      ..add(four(at))
      ..add(n);
  });
  final from = out.length, l = list.takeBytes();
  out
    ..add(l)
    ..add(four(0x06054b50))
    ..add(two(0))
    ..add(two(0))
    ..add(two(files.length))
    ..add(two(files.length))
    ..add(four(l.length))
    ..add(four(from))
    ..add(two(0));
  return out.takeBytes();
}
