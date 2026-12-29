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

final _turns = <String, Future<void>>{};

/// Writes a state file so that a crash leaves either the old one or the new one, never half.
/// Two writes of one file happen one after the other, and the later one wins.
Future<void> writeJson(String path, Object? value) {
  final text = utf8.encode(const JsonEncoder.withIndent(' ').convert(value));
  final before = _turns[path] ?? Future<void>.value();
  late final Future<void> mine;
  mine = before.catchError((_) {}).then((_) => _write(path, text)).whenComplete(() {
    if (identical(_turns[path], mine)) _turns.remove(path);
  });
  return _turns[path] = mine;
}

Future<void> _write(String path, List<int> text) async {
  final f = File(path);
  await f.parent.create(recursive: true);
  final tmp = File('$path.new');
  final out = await tmp.open(mode: FileMode.write);
  try {
    await out.writeFrom(text);
    await out.flush();
  } finally {
    await out.close();
  }
  await tmp.rename(path);
}

/// Null when there is nothing. A file that cannot be read is moved aside, not deleted.
Object? readJson(String path) {
  final f = File(path);
  if (!f.existsSync()) return null;
  try {
    return jsonDecode(f.readAsStringSync());
  } on FormatException {
    try {
      f.renameSync('$path.damaged');
    } on FileSystemException {
      // then it stays
    }
    return null;
  } on FileSystemException {
    return null;
  }
}
