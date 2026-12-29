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

import 'dart:math';

/// What the choice of upload slots is based on.
class Standing<T> {
  final T peer;

  /// It wants something from us. / It has something for us.
  final bool interested, useful;

  /// It gives us a slot right now.
  final bool openToUs;

  /// We give it one right now.
  final bool open;

  /// Bytes per second from it and to it.
  final int down, up;

  /// Seconds since it last got a slot from us, or since it connected when it never had one.
  final int waited;
  final bool neverHadOne;

  const Standing(
    this.peer, {
    this.interested = true,
    this.useful = true,
    this.openToUs = false,
    this.open = false,
    this.down = 0,
    this.up = 0,
    this.waited = 0,
    this.neverHadOne = false,
  });
}

/// Hands out upload slots.
///
/// Most peers give their slots to whoever gives them the most, and look again every ten seconds. So
/// while we download, slots go first to those who send to us, then to those who just opened up for
/// us, and a few are spent on peers that could: they have what we need, want what we have, and only
/// have to be won over. A seed has nothing to win and shares its slots out in turn.
class Choker<T> {
  final Random _random;
  Choker([Random? random]) : _random = random ?? Random();

  static const review = Duration(seconds: 10);

  /// How many slots a certain upload speed is good for. Too many and each is too thin to be worth
  /// answering, too few and the line isn't used up.
  static int slots(int upload) => upload <= 0 ? 8 : (upload / (24 << 10)).round().clamp(3, 40);

  Set<T> choose(List<Standing<T>> all, {required int slots, required bool seeding}) {
    final want = [
      for (final p in all)
        if (p.interested) p,
    ]..shuffle(_random);
    if (want.length <= slots) return {for (final p in want) p.peer};
    final out = <T>{};
    if (seeding) {
      // Those with a slot keep it for a minute, long enough to get whole pieces out of it.
      want.sort((a, b) {
        final ka = a.open && a.waited < 60, kb = b.open && b.waited < 60;
        if (ka != kb) return ka ? -1 : 1;
        return ka ? b.up.compareTo(a.up) : b.waited.compareTo(a.waited);
      });
      return {for (final p in want.take(slots)) p.peer};
    }
    final chances = max(1, slots ~/ 4);
    final paying = [
      for (final p in want)
        if (p.down > 0) p,
    ]..sort((a, b) => b.down.compareTo(a.down));
    out.addAll(paying.take(slots - chances).map((p) => p.peer));
    final opened = [
      for (final p in want)
        if (p.openToUs && p.useful && !out.contains(p.peer)) p,
    ];
    out.addAll(opened.take(max(0, slots - chances - out.length)).map((p) => p.peer));

    int hope(Standing<T> p) => (p.useful ? 2 : 0) + (p.neverHadOne ? 1 : 0);
    final rest =
        [
          for (final p in want)
            if (!out.contains(p.peer)) p,
        ]..sort((a, b) {
          // one that is on trial keeps the slot for 30 seconds, or it could never pay back
          final ta = a.open && a.waited < 30, tb = b.open && b.waited < 30;
          if (ta != tb) return ta ? -1 : 1;
          final h = hope(b).compareTo(hope(a));
          return h != 0 ? h : b.waited.compareTo(a.waited);
        });
    out.addAll(rest.take(slots - out.length).map((p) => p.peer));
    return out;
  }

  /// Whether a peer that just opened up for us should get a slot at once, without waiting for the
  /// next review. It goes over the usual number by a few at most.
  static bool answerNow({required bool interested, required bool useful, required int open, required int slots}) =>
      interested && useful && open < slots + 4;
}
