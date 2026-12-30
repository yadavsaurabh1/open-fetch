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

import 'package:openfetch_engine/src/torrent/bits.dart';
import 'package:openfetch_engine/src/torrent/choker.dart';
import 'package:openfetch_engine/src/torrent/picker.dart';
import 'package:test/test.dart';

const pieceSize = 4 * blockSize;

Bits full(int n) => Bits(n)..fill();
Bits some(int n, Iterable<int> which) {
  final b = Bits(n);
  for (final i in which) {
    b[i] = true;
  }
  return b;
}

Picker picker(int n, {int last = pieceSize}) => Picker(n, (i) => i == n - 1 ? last : pieceSize, random: Random(1));

void main() {
  test('rarest first, and a piece is finished before the next is begun', () {
    final p = picker(5)
      ..peerJoined(full(5))
      ..peerJoined(some(5, [0, 1, 3, 4]));
    final first = p.pick('a', full(5), 3, now: 1);
    expect(first.map((b) => b.piece), everyElement(2));
    final next = p.pick('b', full(5), 2, now: 1);
    expect(next.first, const Block(2, 3 * blockSize, blockSize));
    expect(next.last.piece, isNot(2));
  });

  test('never asks twice while there is something new', () {
    final p = picker(3, last: 100)..peerJoined(full(3));
    final got = [
      for (final who in ['a', 'b', 'c']) ...p.pick(who, full(3), 3, now: 1),
    ];
    expect(got.toSet().length, 9);
    expect(got.where((b) => b.piece == 2).every((b) => b.length == 100), true);
  });

  test('at the end the rest is asked for twice, and the slower one is told to stop', () {
    final p = picker(1);
    final a = p.pick('a', full(1), 10, now: 1);
    expect(a.length, 4);
    final b = p.pick('b', full(1), 10, now: 1);
    expect(b.toSet(), a.toSet());
    expect(p.received('b', b.first)!.others, ['a']);
    expect(p.received('a', b.first), null);
    expect(p.pending('a'), 3);
  });

  test('without a slot only the pieces that are free', () {
    final p = picker(6);
    expect(p.pick('a', full(6), 99, now: 1, only: {4}).map((b) => b.piece).toSet(), {4});
    expect(p.pick('a', full(6), 99, now: 1, only: {}), isEmpty);
  });

  test('blocks that are late go to someone else', () {
    final p = picker(2);
    final slow = p.pick('slow', some(2, [0]), 4, now: 10);
    final other = p.pick('b', full(2), 4, now: 50, lateSince: 20);
    expect(other.toSet(), slow.toSet());
  });

  test('skipped pieces are never asked for, played ones come first and in order', () {
    final p = picker(6)
      ..want[5] = Want.skip
      ..want[3] = Want.now
      ..want[4] = Want.now
      ..want[0] = Want.high;
    final order = [for (final b in p.pick('a', full(6), 99, now: 1)) b.piece];
    expect(order.toSet().toList().sublist(0, 3), [3, 4, 0]);
    expect(order, isNot(contains(5)));
  });

  test('in order: from the start to the end, files that go first before the rest', () {
    final p = picker(8)
      ..ordered = true
      ..want[2] = Want.skip
      ..want[5] = Want.high
      ..want[6] = Want.high;
    p.have[0] = true;
    final order = {for (final b in p.pick('a', full(8), 999, now: 1)) b.piece};
    expect(order.toList(), [5, 6, 1, 3, 4, 7]);
    // someone who lacks the next piece gives the one after it, nothing waits
    final q = picker(4)..ordered = true;
    expect(q.pick('a', some(4, [2, 3]), 1, now: 1).single.piece, 2);
    expect(q.pick('b', full(4), 1, now: 1).single.piece, 2, reason: 'what is under way is finished first');
    q.ordered = false;
    expect({for (final b in q.pick('c', full(4), 999, now: 1)) b.piece}, {0, 1, 2, 3});
  });

  test('a refusal, a leaving peer and a bad piece all make blocks free again', () {
    final p = picker(1);
    final a = p.pick('a', full(1), 4, now: 1);
    p.refused('a', a.first);
    expect(p.pick('b', full(1), 1, now: 1), [a.first]);
    p.drop('a');
    expect(p.pick('c', full(1), 9, now: 1).toSet(), a.skip(1).toSet());
    for (final b in a) {
      p.received(b == a.first ? 'b' : 'c', b);
    }
    p.checked(0, good: false);
    expect(p.done, false);
    expect(p.pick('c', full(1), 9, now: 1).length, 4);
  });

  test('blocks nobody asked for do no harm', () {
    final p = picker(2);
    p.pick('a', full(2), 1, now: 1);
    for (final b in const [
      Block(1, 0, 5),
      Block(0, 7, blockSize),
      Block(0, 99 * blockSize, blockSize),
      Block(0, 0, 1),
    ]) {
      if (p.underWay.contains(b.piece)) expect(p.received('a', b), null, reason: '$b');
    }
  });

  test('a swarm of unreliable peers still gets everything exactly once', () {
    for (var seed = 0; seed < 60; seed++) {
      final r = Random(seed);
      const n = 40;
      final p = Picker(n, (i) => i == n - 1 ? 20000 : pieceSize, random: r);
      final has = {
        for (var i = 0; i < 6; i++)
          i: i == 0
              ? full(n)
              : some(n, [
                  for (var k = 0; k < n; k++)
                    if (r.nextBool()) k,
                ]),
      };
      has.values.forEach(p.peerJoined);
      final asked = {for (final k in has.keys) k: <Block>[]};
      final blocks = <Block>{};
      for (var t = 0; !p.done; t++) {
        expect(t, lessThan(20000), reason: 'stuck with seed $seed');
        final who = has.keys.elementAt(r.nextInt(has.length));
        switch (r.nextInt(10)) {
          case < 4:
            asked[who]!.addAll(p.pick(who, has[who]!, 1 + r.nextInt(8), now: t, lateSince: t - 200));
          case < 8 when asked[who]!.isNotEmpty:
            final b = asked[who]!.removeAt(0);
            final got = p.received(who, b);
            if (got == null) break;
            expect(blocks.add(b), true, reason: 'twice: $b');
            for (final o in got.others) {
              asked[o]!.remove(b);
            }
            if (got.complete) {
              final good = r.nextInt(8) > 0;
              p.checked(b.piece, good: good);
              if (!good) blocks.removeWhere((x) => x.piece == b.piece);
            }
          case 8 when asked[who]!.isNotEmpty:
            p.refused(who, asked[who]!.removeLast());
          case 9 when who != 0:
            p.peerLeft(who, has[who]!);
            asked[who]!.clear();
            p.peerJoined(has[who]!);
        }
      }
      expect(blocks.fold(0, (s, b) => s + b.length), (n - 1) * pieceSize + 20000);
      expect(p.seen[0], greaterThan(0));
    }
  });

  group('upload slots', () {
    final c = Choker<String>(Random(3));
    Standing<String> s(
      String n, {
      int down = 0,
      bool open = false,
      bool openToUs = false,
      bool useful = true,
      bool interested = true,
      int waited = 100,
      bool never = false,
    }) => Standing(
      n,
      down: down,
      open: open,
      openToUs: openToUs,
      useful: useful,
      interested: interested,
      waited: waited,
      neverHadOne: never,
    );

    test('go to those who send us the most', () {
      final all = [for (var i = 1; i <= 20; i++) s('p$i', down: i * 1000)];
      final got = c.choose(all, slots: 8, seeding: false);
      expect(got.length, 8);
      expect(got, containsAll(['p20', 'p19', 'p18', 'p17', 'p16', 'p15']));
    });

    test('some are kept for peers that could be won over', () {
      final all = [
        for (var i = 1; i <= 20; i++) s('p$i', down: 5000),
        s('new', never: true),
        s('nothing for us', useful: false, waited: 9999),
      ];
      final got = c.choose(all, slots: 8, seeding: false);
      expect(got, contains('new'));
      expect(got, isNot(contains('nothing for us')));
    });

    test('one on trial gets its 30 seconds', () {
      final all = [for (var i = 0; i < 20; i++) s('p$i', never: true), s('trial', open: true, waited: 12)];
      expect(c.choose(all, slots: 4, seeding: false), contains('trial'));
    });

    test('nobody gets one without wanting it, and nobody waits while slots are free', () {
      expect(c.choose([s('a'), s('b', interested: false)], slots: 4, seeding: false), {'a'});
    });

    test('a seed lets everyone have a turn', () {
      final had = <String>{};
      final waited = {for (var i = 0; i < 30; i++) 'p$i': i};
      var open = <String>{};
      for (var t = 0; t < 60; t++) {
        final next = c.choose(
          [for (final e in waited.entries) s(e.key, open: open.contains(e.key), waited: e.value)],
          slots: 5,
          seeding: true,
        );
        for (final k in waited.keys) {
          waited[k] = next.contains(k) && !open.contains(k) ? 0 : waited[k]! + 10;
        }
        had.addAll(open = next);
      }
      expect(had.length, 30);
    });
  });
}
