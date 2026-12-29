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

import 'dart:async';
import 'dart:math';

final _clock = Stopwatch()..start();

/// Milliseconds since the program started. Unlike the time of day, it never jumps.
int ticks() => _clock.elapsedMilliseconds;

/// A speed limit that can change while it is in use. Zero is no limit.
class Limiter {
  int _rate;
  double _left = 0;
  int _at = ticks();
  Future<void> _turn = Future.value();
  Limiter([this._rate = 0]);

  int get rate => _rate;
  set rate(int v) {
    _refill();
    _rate = max(0, v);
  }

  bool get limited => _rate > 0;

  void _refill() {
    final now = ticks();
    _left = min(max(_rate / 4, 16384), _left + _rate * (now - _at) / 1000);
    _at = now;
  }

  /// Done once [n] bytes may pass. Whoever asks first is served first.
  Future<void> take(int n) => limited ? _turn = _turn.then((_) => _wait(n)) : Future.value();

  Future<void> _wait(int n) async {
    _refill();
    _left -= n;
    while (limited && _left < 0) {
      await Future<void>.delayed(Duration(milliseconds: (-_left * 1000 / _rate).ceil().clamp(1, 200)));
      _refill();
    }
  }
}

/// Speed over the last three seconds.
class Meter {
  static const _slot = 250, _slots = 12;
  final _n = List.filled(_slots, 0);
  int _at = -1, _first = 0, total = 0;

  void _roll() {
    final at = ticks() ~/ _slot;
    if (_at < 0) {
      _at = at;
      _first = ticks();
    }
    for (var i = min(at - _at, _slots); i > 0; i--) {
      _n[(at - i + 1) % _slots] = 0;
    }
    _at = at;
  }

  void add(int n) {
    _roll();
    _n[_at % _slots] += n;
    total += n;
  }

  int get rate {
    if (_at < 0) return 0;
    _roll();
    final span = (ticks() - _first).clamp(_slot, _slot * _slots);
    return _n.fold(0, (a, b) => a + b) * 1000 ~/ span;
  }
}
