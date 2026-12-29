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
import 'dart:math';

const _most = 200; // bytes; leaves room for " (12)" and ".part" under the usual limit of 255
final _reserved = RegExp(r'^(con|prn|aux|nul|com\d|lpt\d)$', caseSensitive: false);

/// A name that every platform accepts, so files can be moved between them. Folders in it are cut
/// off, so a name from outside can never leave the download folder.
String cleanName(String s) {
  s = s.replaceAll(r'\', '/');
  s = s.substring(s.lastIndexOf('/') + 1);
  final out = StringBuffer();
  for (final r in s.runes) {
    // control characters, and those that turn the text around to disguise an ending
    if (r < 0x20 || r >= 0x7f && r < 0xa0 || r == 0xfffd) continue;
    if (r >= 0xd800 && r <= 0xdfff || r >= 0x202a && r <= 0x202e || r >= 0x2066 && r <= 0x2069) continue;
    out.write('<>:"|?*'.runes.contains(r) ? '_' : String.fromCharCode(r));
  }
  s = _trimEnd(out.toString().trim());
  if (_reserved.hasMatch(s.split('.').first.trim())) s = '_$s';
  if (s.isEmpty) return 'download';
  if (utf8.encode(s).length <= _most) return s;
  var (base, end) = splitName(s);
  if (utf8.encode(end).length > 20) (base, end) = (s, '');
  final runes = base.runes.toList();
  while (utf8.encode(String.fromCharCodes(runes)).length > _most - utf8.encode(end).length) {
    runes.removeLast();
  }
  return _trimEnd(String.fromCharCodes(runes)) + end;
}

String _trimEnd(String s) => s.replaceFirst(RegExp(r'[. ]+$'), '');

/// "a.tar.gz" becomes "a" and ".tar.gz".
(String, String) splitName(String s) {
  final dot = s.lastIndexOf('.');
  if (dot <= 0) return (s, '');
  final base = s.substring(0, dot);
  return base.toLowerCase().endsWith('.tar') && base.length > 4
      ? (base.substring(0, base.length - 4), s.substring(base.length - 4))
      : (base, s.substring(dot));
}

final _span = RegExp(r'\[(\d+)-(\d+)(?::(\d+))?\]|\[([a-zA-Z])-([a-zA-Z])\]');

/// "file[01-03].zip" becomes file01.zip, file02.zip and file03.zip. A step can follow a colon,
/// letters work too, and several brackets multiply. At most [most] links come out.
List<String> expandNumbers(String link, {int most = 1000}) {
  final m = _span.firstMatch(link);
  if (m == null) return [link];
  final out = <String>[];
  final before = link.substring(0, m.start), after = link.substring(m.end);
  void put(String middle) {
    for (final rest in expandNumbers(after, most: most - out.length)) {
      if (out.length >= most) return;
      out.add('$before$middle$rest');
    }
  }

  if (m[4] != null) {
    final a = m[4]!.codeUnitAt(0), b = m[5]!.codeUnitAt(0);
    for (var c = a; (a <= b ? c <= b : c >= b) && out.length < most; c += a <= b ? 1 : -1) {
      put(String.fromCharCode(c));
    }
  } else {
    final a = int.parse(m[1]!), b = int.parse(m[2]!), step = max(1, int.tryParse(m[3] ?? '') ?? 1);
    bool padded(String s) => s.length > 1 && s.startsWith('0');
    final width = padded(m[1]!) || padded(m[2]!) ? max(m[1]!.length, m[2]!.length) : 0;
    for (var n = a; (a <= b ? n <= b : n >= b) && out.length < most; n += a <= b ? step : -step) {
      put('$n'.padLeft(width, '0'));
    }
  }
  return out;
}
