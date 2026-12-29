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

/// Which bytes of a file are there, as a sorted list of stretches that don't touch.
class Ranges {
  final List<(int, int)> _list = [];
  Ranges();

  factory Ranges.fromJson(Object? j) {
    final r = Ranges();
    if (j is! List) return r;
    for (final e in j) {
      if (e is List && e.length == 2 && e[0] is int && e[1] is int) r.add(e[0] as int, e[1] as int);
    }
    return r;
  }

  List<List<int>> toJson() => [
    for (final (a, b) in _list) [a, b],
  ];
  List<(int, int)> get list => List.unmodifiable(_list);
  int get total => _list.fold(0, (n, r) => n + r.$2 - r.$1);
  bool get isEmpty => _list.isEmpty;
  void clear() => _list.clear();
  Ranges copy() => Ranges().._list.addAll(_list);

  /// Adds from [start] up to, not including, [end].
  void add(int start, int end) {
    if (end <= start) return;
    var i = 0;
    while (i < _list.length && _list[i].$2 < start) {
      i++;
    }
    while (i < _list.length && _list[i].$1 <= end) {
      if (_list[i].$1 < start) start = _list[i].$1;
      if (_list[i].$2 > end) end = _list[i].$2;
      _list.removeAt(i);
    }
    _list.insert(i, (start, end));
  }

  bool has(int start, int end) => _list.any((r) => r.$1 <= start && r.$2 >= end);

  /// What is still missing of a file of [size] bytes.
  List<(int, int)> missing(int size) {
    final out = <(int, int)>[];
    var at = 0;
    for (final (a, b) in _list) {
      if (a >= size) break;
      if (a > at) out.add((at, a));
      at = b;
    }
    if (at < size) out.add((at, size));
    return out;
  }
}
