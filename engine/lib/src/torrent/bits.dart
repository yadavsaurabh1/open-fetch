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

/// Which pieces someone has, in the order the protocol uses: the first piece is the highest bit.
class Bits {
  final int length;
  final Uint8List bytes;
  int _count = 0;

  Bits(this.length) : bytes = Uint8List((length + 7) >> 3);

  /// Throws a [FormatException] when the size is wrong or bits past the end are set.
  factory Bits.from(int length, Uint8List from) {
    final b = Bits(length);
    if (from.length != b.bytes.length || length % 8 != 0 && from.last & (0xff >> length % 8) != 0) {
      throw const FormatException('This bitfield is for another torrent');
    }
    b.bytes.setAll(0, from);
    for (var i = 0; i < length; i++) {
      if (b[i]) b._count++;
    }
    return b;
  }

  int get count => _count;
  bool get all => _count == length;
  bool get none => _count == 0;

  bool operator [](int i) => bytes[i >> 3] & (0x80 >> (i & 7)) != 0;

  void operator []=(int i, bool on) {
    RangeError.checkValidIndex(i, this, null, length);
    if (this[i] == on) return;
    bytes[i >> 3] ^= 0x80 >> (i & 7);
    _count += on ? 1 : -1;
  }

  void fill() {
    for (var i = 0; i < length; i++) {
      this[i] = true;
    }
  }
}
