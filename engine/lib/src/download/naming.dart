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

import '../files/names.dart';
import '../net/http.dart';

const _endings = {
  'video/mp4': '.mp4',
  'video/x-matroska': '.mkv',
  'video/webm': '.webm',
  'audio/mpeg': '.mp3',
  'audio/flac': '.flac', //
  'audio/ogg': '.ogg', 'image/jpeg': '.jpg', 'image/png': '.png', 'image/gif': '.gif', 'image/webp': '.webp',
  'application/pdf': '.pdf', 'application/zip': '.zip', 'application/x-7z-compressed': '.7z', 'application/gzip': '.gz',
  'application/x-rar-compressed': '.rar', 'application/vnd.android.package-archive': '.apk', 'text/html': '.html',
  'text/plain': '.txt',
  'application/json': '.json',
  'application/x-bittorrent': '.torrent',
  'application/epub+zip': '.epub',
  'application/x-iso9660-image': '.iso',
  'application/vnd.microsoft.portable-executable': '.exe',
  'application/x-msdownload': '.exe',
};

/// What to call a download: what the server suggests, else the end of the link, else the site.
String nameFor(Headers h, Uri link) {
  var name = _suggested(h['content-disposition'] ?? '');
  if (name == null || cleanName(name) == 'download') {
    final last = link.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
    name = last ?? link.host.replaceFirst(RegExp(r'^www\.'), '');
  }
  name = cleanName(name);
  final (_, end) = splitName(name);
  final known = _endings[(h['content-type'] ?? '').split(';').first.trim().toLowerCase()];
  if (known != null && (end.isEmpty || known == '.html' && link.pathSegments.where((s) => s.isNotEmpty).isEmpty)) {
    name += known;
  }
  return name;
}

String? _suggested(String disposition) {
  final star = RegExp(r"filename\*\s*=\s*([\w-]+)'[^']*'([^;]+)", caseSensitive: false).firstMatch(disposition);
  if (star != null) {
    try {
      final bytes = <int>[];
      final v = star[2]!.trim();
      for (var i = 0; i < v.length; i++) {
        if (v[i] == '%' && i + 2 < v.length + 0 && int.tryParse(v.substring(i + 1, i + 3), radix: 16) != null) {
          bytes.add(int.parse(v.substring(i + 1, i + 3), radix: 16));
          i += 2;
        } else {
          bytes.add(v.codeUnitAt(i) & 0xff);
        }
      }
      return star[1]!.toLowerCase() == 'iso-8859-1' ? latin1.decode(bytes) : utf8.decode(bytes);
    } on FormatException {
      // the plain name is tried next
    }
  }
  final plain = RegExp(r'filename\s*=\s*("((?:[^"\\]|\\.)*)"|[^;]+)', caseSensitive: false).firstMatch(disposition);
  if (plain == null) return null;
  var v = (plain[2] ?? plain[1]!).trim();
  final coded = RegExp(r'^=\?([\w-]+)\?([bBqQ])\?(.*)\?=$').firstMatch(v);
  if (coded != null) {
    try {
      final raw = coded[2]!.toLowerCase() == 'b'
          ? base64.decode(coded[3]!)
          : latin1.encode(
              coded[3]!
                  .replaceAll('_', ' ')
                  .replaceAllMapped(
                    RegExp(r'=([0-9A-Fa-f]{2})'),
                    (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)),
                  ),
            );
      v = coded[1]!.toLowerCase() == 'utf-8' ? utf8.decode(raw) : latin1.decode(raw);
    } on FormatException {
      // kept as it came
    }
  } else if (v.codeUnits.any((c) => c > 0x7f) && v.codeUnits.every((c) => c < 0x100)) {
    // servers send UTF-8 here although the rules say Latin-1
    try {
      v = utf8.decode(latin1.encode(v));
    } on FormatException {
      // it was Latin-1 after all
    }
  }
  return v.isEmpty ? null : v;
}

/// Makes an empty file under a name that nobody else has, also not with [ending] added, and
/// returns the name it got: "a.zip", then "a (1).zip" and so on. Nothing is ever overwritten.
String claimName(String dir, String name, {String ending = '.part'}) {
  Directory(dir).createSync(recursive: true);
  final (base, end) = splitName(name);
  for (var i = 0; i < 10000; i++) {
    final candidate = i == 0 ? name : '$base ($i)$end';
    final path = '$dir${Platform.pathSeparator}$candidate';
    if (File(path).existsSync() || Directory(path).existsSync() || File('$path$ending').existsSync()) continue;
    try {
      File('$path$ending').createSync(exclusive: true);
      return candidate;
    } on PathExistsException {
      continue;
    }
  }
  throw FileSystemException('No free name left', '$dir${Platform.pathSeparator}$name');
}
