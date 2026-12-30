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

class ZipProblem implements Exception {
  final String text;
  const ZipProblem(this.text);
  @override
  String toString() => text;
}

class ZipEntry {
  final String name;
  final int method, packed, size, crc, at;
  const ZipEntry(this.name, this.method, this.packed, this.size, this.crc, this.at);
  bool get folder => name.endsWith('/');
}

final _table = () {
  final t = Uint32List(256);
  for (var i = 0; i < 256; i++) {
    var c = i;
    for (var k = 0; k < 8; k++) {
      c = c & 1 == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    t[i] = c;
  }
  return t;
}();

/// The CRC-32 of zip and gzip. [crc] carries it on from an earlier piece.
int crc32(List<int> data, [int crc = 0]) {
  var c = crc ^ 0xFFFFFFFF;
  for (final b in data) {
    c = _table[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

/// Reads a zip file from the disk: the list at its end first, then one file at a time, so a
/// large one never has to fit into memory.
class Zip {
  final RandomAccessFile _f;
  final List<ZipEntry> entries;
  Zip._(this._f, this.entries);

  static Future<Zip> open(String path) async {
    final f = await File(path).open();
    try {
      return Zip._(f, await _list(f));
    } catch (_) {
      await f.close();
      rethrow;
    }
  }

  static Future<Uint8List> _read(RandomAccessFile f, int at, int n) async {
    await f.setPosition(at);
    final b = await f.read(n);
    if (b.length != n) throw const ZipProblem('The zip file is cut short');
    return b;
  }

  static Future<List<ZipEntry>> _list(RandomAccessFile f) async {
    final length = await f.length(), n = length < 65557 ? length : 65557;
    final tail = await _read(f, length - n, n), t = ByteData.sublistView(tail);
    var end = -1;
    for (var i = n - 22; i >= 0; i--) {
      if (t.getUint32(i, Endian.little) == 0x06054b50) {
        end = i;
        break;
      }
    }
    if (end < 0) throw const ZipProblem('This is not a zip file');
    final count = t.getUint16(end + 10, Endian.little),
        size = t.getUint32(end + 12, Endian.little),
        from = t.getUint32(end + 16, Endian.little);
    if (count == 0xFFFF || size == 0xFFFFFFFF || from == 0xFFFFFFFF) {
      throw const ZipProblem('The zip file is of the kind for more than 4 GB, which is not read here');
    }
    if (from + size > length) throw const ZipProblem('The zip file is cut short');
    final list = await _read(f, from, size), d = ByteData.sublistView(list);
    final found = <ZipEntry>[];
    var at = 0;
    for (var i = 0; i < count; i++) {
      if (at + 46 > size || d.getUint32(at, Endian.little) != 0x02014b50) {
        throw const ZipProblem('The list of files in the zip is damaged');
      }
      final flags = d.getUint16(at + 8, Endian.little),
          name = d.getUint16(at + 28, Endian.little),
          extra = d.getUint16(at + 30, Endian.little),
          note = d.getUint16(at + 32, Endian.little);
      if (at + 46 + name > size) throw const ZipProblem('The list of files in the zip is damaged');
      if (flags & 1 == 1) throw const ZipProblem('The zip file is locked with a password');
      found.add(
        ZipEntry(
          utf8.decode(Uint8List.sublistView(list, at + 46, at + 46 + name), allowMalformed: true),
          d.getUint16(at + 10, Endian.little),
          d.getUint32(at + 20, Endian.little),
          d.getUint32(at + 24, Endian.little),
          d.getUint32(at + 16, Endian.little),
          d.getUint32(at + 42, Endian.little),
        ),
      );
      at += 46 + name + extra + note;
    }
    return found;
  }

  /// Unpacks one file to [to], and checks its length and checksum against the list.
  Future<void> write(ZipEntry e, String to) async {
    if (e.method != 0 && e.method != 8) throw ZipProblem('${e.name} is packed in a way that is not known');
    final head = ByteData.sublistView(await _read(_f, e.at, 30));
    if (head.getUint32(0, Endian.little) != 0x04034b50) throw ZipProblem('${e.name} is not where the list says');
    var at = e.at + 30 + head.getUint16(26, Endian.little) + head.getUint16(28, Endian.little);
    final out = await File(to).open(mode: FileMode.write);
    final unpack = e.method == 8 ? RawZLibFilter.inflateFilter(raw: true) : null;
    var left = e.packed, made = 0, crc = 0;
    Future<void> put(List<int> b) async {
      made += b.length;
      if (made > e.size) throw ZipProblem('${e.name} is longer than the list says');
      crc = crc32(b, crc);
      await out.writeFrom(b);
    }

    try {
      while (left > 0) {
        final piece = await _read(_f, at, left < 1 << 20 ? left : 1 << 20);
        at += piece.length;
        left -= piece.length;
        if (unpack == null) {
          await put(piece);
          continue;
        }
        unpack.process(piece, 0, piece.length);
        for (var b = unpack.processed(flush: false); b != null; b = unpack.processed(flush: false)) {
          await put(b);
        }
      }
      if (unpack != null) {
        for (var b = unpack.processed(end: true); b != null; b = unpack.processed(end: true)) {
          await put(b);
        }
      }
      if (made != e.size || crc != e.crc) throw ZipProblem('${e.name} did not come out as the list says');
    } on FormatException {
      throw ZipProblem('${e.name} is damaged');
    } finally {
      await out.close();
    }
  }

  Future<void> close() => _f.close();
}
