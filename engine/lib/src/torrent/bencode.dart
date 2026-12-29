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

/// Reads and writes bencode (BEP 3): ints, byte strings as [Uint8List], lists, and maps with
/// string keys.
class Bencode {
  static const _deepest = 64;

  final Uint8List _b;
  int _at = 0;

  /// Where the value of each key of the outermost map starts and ends. The info hash is made from
  /// the bytes as they were sent, not from writing them again.
  final spans = <String, (int, int)>{};

  Bencode._(this._b);

  static Object decode(List<int> bytes) {
    final d = Bencode.partial(bytes);
    if (d.end != bytes.length) throw const FormatException('Something follows the end');
    return d.value;
  }

  /// Like [decode], but more may follow, as in metadata messages.
  static ({Object value, int end, Map<String, (int, int)> spans}) partial(List<int> bytes) {
    final d = Bencode._(bytes is Uint8List ? bytes : Uint8List.fromList(bytes));
    final v = d._read(0);
    return (value: v, end: d._at, spans: d.spans);
  }

  Never _bad(String why) => throw FormatException(why, null, _at);

  int _peek() => _at < _b.length ? _b[_at] : _bad('Ends too early');

  Object _read(int depth) {
    if (depth > _deepest) _bad('Nested too deeply');
    switch (_peek()) {
      case 0x69: // i
        _at++;
        return _number(0x65);
      case 0x6c: // l
        _at++;
        final out = <Object>[];
        while (_peek() != 0x65) {
          out.add(_read(depth + 1));
        }
        _at++;
        return out;
      case 0x64: // d
        _at++;
        final out = <String, Object>{};
        while (_peek() != 0x65) {
          final key = latin1.decode(_string());
          final from = _at;
          out[key] = _read(depth + 1);
          if (depth == 0) spans[key] = (from, _at);
        }
        _at++;
        return out;
      default:
        return _string();
    }
  }

  int _number(int end) {
    final from = _at;
    var minus = false, n = 0;
    if (_peek() == 0x2d) {
      minus = true;
      _at++;
    }
    final digits = _at;
    while (_peek() != end) {
      final c = _b[_at] - 0x30;
      if (c < 0 || c > 9 || _at - digits > 17) _bad('Not a number');
      n = n * 10 + c;
      _at++;
    }
    if (_at == digits || minus && n == 0) _bad('Not a number at $from');
    _at++;
    return minus ? -n : n;
  }

  Uint8List _string() {
    final n = _number(0x3a);
    if (n < 0 || n > _b.length - _at) _bad('Ends too early');
    return Uint8List.sublistView(_b, _at, _at += n);
  }

  static Uint8List encode(Object value) {
    final out = BytesBuilder();
    _write(out, value);
    return out.takeBytes();
  }

  static void _write(BytesBuilder out, Object? v) {
    switch (v) {
      case int():
        out.add(ascii.encode('i${v}e'));
      case String():
        _write(out, utf8.encode(v));
      case List<int>():
        out
          ..add(ascii.encode('${v.length}:'))
          ..add(v);
      case List():
        out.addByte(0x6c);
        for (final x in v) {
          _write(out, x);
        }
        out.addByte(0x65);
      case Map():
        out.addByte(0x64);
        for (final k in v.keys.cast<String>().toList()..sort()) {
          final key = latin1.encode(k);
          out
            ..add(ascii.encode('${key.length}:'))
            ..add(key);
          _write(out, v[k]);
        }
        out.addByte(0x65);
      default:
        throw ArgumentError('Bencode has no ${v.runtimeType}');
    }
  }
}
