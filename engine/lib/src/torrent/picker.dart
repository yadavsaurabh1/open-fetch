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
import 'dart:typed_data';

import 'bits.dart';

/// The usual size of a request. Many clients refuse larger ones.
const blockSize = 16 << 10;

class Block {
  final int piece, begin, length;
  const Block(this.piece, this.begin, this.length);

  @override
  bool operator ==(Object other) =>
      other is Block && other.piece == piece && other.begin == begin && other.length == length;
  @override
  int get hashCode => Object.hash(piece, begin, length);
  @override
  String toString() => 'Block($piece, $begin, $length)';
}

/// How much a piece is wanted.
abstract final class Want {
  static const skip = 0, normal = 1, high = 2, now = 3;

  /// Being played right now: before everything else, and in order like [now].
  static const play = 4;
}

class _Active {
  final int piece, size;
  final Bits got;

  /// Who was asked for each block, and when.
  final List<Map<Object, int>> asked;
  _Active(this.piece, this.size)
    : got = Bits((size + blockSize - 1) ~/ blockSize),
      asked = List.generate((size + blockSize - 1) ~/ blockSize, (_) => {});

  Block block(int i) => Block(piece, i * blockSize, min(blockSize, size - i * blockSize));
}

/// Decides what to ask a peer for.
///
/// Pieces that are under way come first, because only whole pieces can be passed on. After those the
/// rarest go first: they are what other peers want from us, and what is lost when their owner leaves.
class Picker {
  final int pieces;
  final int Function(int piece) sizeOf;
  final Bits have;
  final Uint16List seen;
  final Uint8List want;
  final Random _random;

  /// From the start to the end within each level of [want], and not the rarest first.
  bool ordered = false;

  final _active = <int, _Active>{};
  final _byPeer = <Object, Set<Block>>{};

  /// How many peers may be asked for the same block at the very end.
  static const copies = 3;

  Picker(this.pieces, this.sizeOf, {Bits? have, Random? random})
    : have = have ?? Bits(pieces),
      seen = Uint16List(pieces),
      want = Uint8List(pieces)..fillRange(0, pieces, Want.normal),
      _random = random ?? Random();

  bool wants(int piece) => want[piece] != Want.skip && !have[piece];

  bool get done {
    for (var i = 0; i < pieces; i++) {
      if (wants(i)) return false;
    }
    return true;
  }

  /// Whether a peer has anything for us.
  bool useful(Bits has) {
    for (var i = 0; i < pieces; i++) {
      if (has[i] && wants(i)) return true;
    }
    return false;
  }

  void peerHas(int piece) => seen[piece]++;

  void peerJoined(Bits has) {
    for (var i = 0; i < pieces; i++) {
      if (has[i]) seen[i]++;
    }
  }

  void peerLeft(Object peer, Bits has) {
    drop(peer);
    for (var i = 0; i < pieces; i++) {
      if (has[i]) seen[i]--;
    }
  }

  int pending(Object peer) => _byPeer[peer]?.length ?? 0;

  /// How far a piece that is under way has come: blocks here, and blocks someone was asked for.
  String about(int piece) {
    final a = _active[piece];
    if (a == null) return have[piece] ? 'here' : 'not begun';
    return '${a.got.count} of ${a.got.length} blocks here, ${a.asked.where((w) => w.isNotEmpty).length} asked for';
  }

  Iterable<int> get underWay => _active.keys;

  /// Up to [n] blocks for [peer]. [only] limits the choice to pieces it gives without a slot.
  /// Blocks that others were asked for before [lateSince] count as free again.
  List<Block> pick(Object peer, Bits has, int n, {required int now, Set<int>? only, int lateSince = 0}) {
    final out = <Block>[];
    bool may(int p) => has[p] && wants(p) && (only == null || only.contains(p));

    void from(_Active a, bool Function(Map<Object, int>) free) {
      for (var i = 0; i < a.asked.length && out.length < n; i++) {
        final who = a.asked[i];
        if (a.got[i] || who.containsKey(peer) || !free(who)) continue;
        who[peer] = now;
        final b = a.block(i);
        (_byPeer[peer] ??= {}).add(b);
        out.add(b);
      }
    }

    bool free(Map<Object, int> who) => who.isEmpty || who.length < copies && who.values.every((t) => t < lateSince);

    void underWay(int level) {
      final started = [
        for (final a in _active.values)
          if (want[a.piece] == level && may(a.piece)) a,
      ]..sort((a, b) => (a.got.length - a.got.count).compareTo(b.got.length - b.got.count));
      for (final a in started) {
        if (out.length >= n) return;
        from(a, free);
      }
    }

    for (var level = Want.play; level > Want.skip && out.length < n; level--) {
      underWay(level);
      while (out.length < n) {
        final p = _fresh(level, may);
        if (p == null) break;
        from(_active[p] = _Active(p, sizeOf(p)), free);
      }
    }
    if (out.isEmpty && only == null) {
      // Nothing is left that nobody was asked for. Ask for the rest twice rather than wait for the
      // slowest peer; whoever comes second is told to stop.
      final rest = [
        for (final a in _active.values)
          if (may(a.piece)) a,
      ]..shuffle(_random);
      for (final a in rest) {
        if (out.length >= n) break;
        from(a, (who) => who.length < copies);
      }
    }
    return out;
  }

  int? _fresh(int level, bool Function(int) may) {
    int? best;
    var ties = 0;
    for (var i = 0; i < pieces; i++) {
      if (want[i] != level || _active.containsKey(i) || !may(i)) continue;
      if (ordered || level >= Want.now) return i;
      if (best == null || seen[i] < seen[best]) {
        best = i;
        ties = 1;
      } else if (seen[i] == seen[best] && _random.nextInt(++ties) == 0) {
        best = i;
      }
    }
    return best;
  }

  /// Takes note of a block. Null means that it is of no use: not asked for, or here already.
  /// [others] were asked for it too and can be told to stop.
  ({bool complete, List<Object> others})? received(Object peer, Block b) {
    final a = _active[b.piece];
    final i = b.begin ~/ blockSize;
    if (a == null || b.begin % blockSize != 0 || i >= a.asked.length || a.block(i) != b || a.got[i]) {
      _byPeer[peer]?.remove(b);
      return null;
    }
    final others = a.asked[i].keys.where((p) => p != peer).toList();
    for (final p in a.asked[i].keys) {
      _byPeer[p]?.remove(b);
    }
    a.asked[i].clear();
    a.got[i] = true;
    return (complete: a.got.all, others: others);
  }

  /// The hash was right or wrong. A bad piece starts over.
  void checked(int piece, {required bool good}) {
    _active.remove(piece);
    if (good) have[piece] = true;
  }

  /// The peer won't send a block after all.
  void refused(Object peer, Block b) {
    if (_byPeer[peer]?.remove(b) ?? false) _active[b.piece]?.asked[b.begin ~/ blockSize].remove(peer);
  }

  /// Everything asked of [peer] is free for others. Returns what that was.
  List<Block> drop(Object peer) {
    final list = _byPeer.remove(peer)?.toList() ?? const [];
    for (final b in list) {
      _active[b.piece]?.asked[b.begin ~/ blockSize].remove(peer);
    }
    return list;
  }
}
