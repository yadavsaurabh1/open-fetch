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
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../files/disk.dart';
import '../net/link.dart';
import '../net/network.dart';
import '../net/rate.dart';
import '../net/socks.dart';
import 'address.dart';
import 'bencode.dart';
import 'bits.dart';
import 'choker.dart';
import 'metainfo.dart';
import 'peer.dart';
import 'picker.dart';
import 'sha1.dart';
import 'storage.dart';
import 'webseed.dart';
import 'wire.dart';

typedef Dial = Future<Link> Function(Known to);

class SwarmConfig {
  final int maxPeers, dialing;
  final bool exchange, reserve;
  const SwarmConfig({this.maxPeers = 80, this.dialing = 30, this.exchange = true, this.reserve = true});
}

enum Phase { metadata, choosing, checking, downloading, seeding, stopped }

/// Everything that happens around one torrent: its peers, its pieces, and what goes where.
class Swarm {
  static const _metadata = 1, _exchange = 2;

  final Uint8List hash, peerId;
  final String dir;
  final Dial dial;
  final SwarmConfig config;
  final Limiter downLimit, upLimit, ownDown = Limiter(), ownUp = Limiter();

  /// Called on anything the user might want to read later.
  final void Function(String level, String text) log;
  void Function()? onChange;
  void Function(InternetAddress ip, int port)? onNode;
  int listenPort;

  Phase phase = Phase.metadata;

  /// Only the list of what is inside is wanted: nothing is checked, written or downloaded after it.
  bool listOnly = false;
  TorrentInfo? listed;
  Object? failure;
  TorrentInfo? info;
  TorrentStorage? storage;
  Picker? picker;
  final known = <PeerAddress, Known>{};
  final peers = <Peer>{};
  final down = Meter(), up = Meter();
  int wasted = 0;

  final _choker = Choker<Peer>();
  final _random = Random();
  final _writes = <int, List<Future<void>>>{};
  final _from = <int, Set<Object>>{};
  final _who = <int, Map<int, (Object, int)>>{};

  /// Pieces that failed with several senders: who sent each block, and what it looked like.
  final _suspects = <int, Map<int, (Object, int, Uint8List)>>{};
  final webSeeds = <WebSeed>[];
  final Network Function() network;
  Bits? _everything;

  /// How much each file is wanted, in order or not, and the pieces someone is reading right now.
  List<int>? wants;
  bool ordered = false;
  final plays = <(int, int)>[];
  final _waiting = <int, List<Completer<void>>>{};
  final _parts = <int, Uint8List>{};
  final _askedParts = <int, int>{};
  Timer? _timer;
  int _reviewed = 0, _told = 0, _minute = 0;
  bool _stopped = false;

  Swarm({
    required this.hash,
    required this.peerId,
    required this.dir,
    required this.dial,
    this.config = const SwarmConfig(),
    Limiter? down,
    Limiter? up,
    this.listenPort = 0,
    Network Function()? network,
    void Function(String, String)? log,
  }) : downLimit = down ?? Limiter(),
       upLimit = up ?? Limiter(),
       network = network ?? (() => Network.system),
       log = log ?? ((_, _) {});

  int get slots => Choker.slots(ownUp.limited ? ownUp.rate : upLimit.rate);
  bool get complete => picker?.done ?? false;

  /// Bytes still to come of what is wanted. Before the contents are known, a guess that isn't zero.
  int get left {
    final p = picker, i = info;
    if (p == null || i == null) return 1;
    var n = 0;
    for (var k = 0; k < i.pieces; k++) {
      if (p.wants(k)) n += i.sizeOf(k);
    }
    return n;
  }

  /// Starts right away for a magnet link. With [info] the files are looked at first: [have] is what
  /// was there last time, and without it everything on the disk is checked.
  /// [doubt] after a crash: what [have] says is believed, and the rest is looked at as well.
  Future<void> start({TorrentInfo? info, Bits? have, List<int>? want, bool doubt = false}) async {
    if (want != null) wants = want;
    if (info != null) await _open(info, have: have, doubt: doubt);
    if (_stopped) return;
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) => _tick());
    _tick();
  }

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    _timer?.cancel();
    for (final p in peers.toList()) {
      _drop(p, 'stopped');
    }
    for (final w in webSeeds) {
      w.close();
    }
    for (final c in _waiting.values.expand((l) => l)) {
      c.completeError(StateError('The torrent is not running'));
    }
    _waiting.clear();
    await Future.wait([for (final w in _writes.values) ...w]).catchError((_) => <void>[]);
    try {
      await storage?.flush();
    } finally {
      await storage?.close();
      phase = Phase.stopped;
    }
  }

  void _fail(Object e) {
    if (_stopped || failure != null) return;
    failure = e;
    log('error', isDiskFull(e) ? 'The disk is full' : 'Could not write the files: $e');
    unawaited(stop().catchError((_) {}));
    onChange?.call();
  }

  Future<void> _open(TorrentInfo i, {Bits? have, bool doubt = false}) async {
    final s = TorrentStorage(i, dir), p = Picker(i.pieces, i.sizeOf);
    storage = s;
    _apply(p, i, s);
    phase = Phase.checking;
    onChange?.call();
    final there = [for (var f = 0; f < i.files.length; f++) s.exists(f)];
    for (var f = 0; f < i.files.length; f++) {
      if (!there[f]) continue;
      final (from, to) = s.piecesOf(f);
      for (var n = from; n < to && !_stopped; n++) {
        if (p.have[n]) continue;
        final sure = have != null && have[n] && s.whole(f);
        if (sure || (have == null || doubt || !s.whole(f)) && await s.check(n)) p.have[n] = true;
      }
    }
    // a file that vanished takes its pieces with it
    for (var f = 0; f < i.files.length; f++) {
      if (there[f] || i.files[f].padding || i.files[f].size == 0) continue;
      final (from, to) = s.piecesOf(f);
      for (var n = from; n < to; n++) {
        p.have[n] = false;
      }
    }
    if (_stopped) return;
    if (config.reserve) {
      for (var f = 0; f < i.files.length; f++) {
        final (from, to) = s.piecesOf(f);
        if (from < to &&
            Iterable.generate(to - from, (k) => p.want[from + k]).any((w) => w != Want.skip) &&
            (wants == null || wants!.length != i.files.length || wants![f] != Want.skip)) {
          s.create(f);
        }
      }
    }
    await s.reopen(p.have);
    await s.settle(p.have);
    // what was asked for while the check ran, a player's first request for one, counts from here
    _apply(p, i, s);
    info = i;
    picker = p;
    phase = p.done ? Phase.seeding : Phase.downloading;
    for (final peer in peers.toList()) {
      _learn(peer);
    }
    onChange?.call();
  }

  void _apply(Picker p, TorrentInfo i, TorrentStorage s) {
    final want = wants?.length == i.files.length ? wants : null;
    p.want.fillRange(0, i.pieces, want == null ? Want.normal : Want.skip);
    for (var f = 0; want != null && f < i.files.length; f++) {
      if (i.files[f].padding) continue;
      final (from, to) = s.piecesOf(f);
      for (var n = from; n < to; n++) {
        p.want[n] = max(p.want[n], want[f]);
      }
    }
    p.ordered = ordered;
    for (final (from, to) in plays) {
      p.want.fillRange(from.clamp(0, i.pieces), to.clamp(0, i.pieces), Want.play);
    }
  }

  /// How much each file is wanted, by its place in the torrent.
  void choose(List<int> want) {
    wants = want;
    replan();
  }

  /// Works out again which pieces to get first, after [wants], [ordered] or [plays] changed.
  void replan() {
    final p = picker, i = info, s = storage;
    if (p == null || i == null || s == null || _stopped) return;
    _apply(p, i, s);
    final want = wants?.length == i.files.length ? wants : null;
    try {
      for (var f = 0; f < i.files.length; f++) {
        final (from, to) = s.piecesOf(f);
        final wanted = want == null ? !i.files[f].padding : want[f] != Want.skip;
        final played = plays.any((r) => r.$1 < to && r.$2 > from);
        if (config.reserve && (wanted || played) && i.files[f].size > 0 && !s.finished(f)) s.create(f);
      }
    } catch (e) {
      return _fail(e);
    }
    phase = p.done ? Phase.seeding : Phase.downloading;
    if (_playing) peers.forEach(_makeWay);
    peers.forEach(_wish);
    peers.forEach(_ask);
    onChange?.call();
  }

  /// A player is waiting for a piece that is not here yet.
  bool get _playing {
    final p = picker;
    if (p == null) return false;
    for (final (from, to) in plays) {
      for (var n = max(0, from); n < to && n < p.have.length; n++) {
        if (!p.have[n]) return true;
      }
    }
    return false;
  }

  /// Peers answer their queue in whatever order they like. So that what a player waits for is not
  /// stuck behind hundreds of other blocks, most of those are taken back.
  void _makeWay(Peer p) {
    final k = picker;
    if (k == null) return;
    var others = 0;
    for (final b in p.asked.keys.toList()) {
      if (k.want[b.piece] == Want.play || ++others <= _beside) continue;
      p.asked.remove(b);
      k.refused(p, b);
      p.send(Cancel(b.piece, b.begin, b.length));
    }
  }

  /// How many other blocks may be on their way from a peer next to those a player waits for.
  static const _beside = 16;

  /// Done once a piece is here and checked.
  Future<void> whenHave(int piece) {
    if (picker?.have[piece] ?? false) return Future.value();
    if (_stopped) return Future.error(StateError('The torrent is not running'));
    final c = Completer<void>();
    (_waiting[piece] ??= []).add(c);
    return c.future;
  }

  void addPeers(Iterable<PeerAddress> list, String source) {
    for (final a in list) {
      if (known.length > 4000) break;
      known.putIfAbsent(a, () => Known(a, source));
    }
    if (_timer != null) _connect();
  }

  // --- connecting ---

  void _connect() {
    if (_stopped) return;
    final now = ticks();
    var dialing = known.values.where((k) => k.dialing).length;
    var room = config.maxPeers - peers.length - dialing;
    if (room <= 0) {
      if (!_makeRoom()) return;
      room = 1;
    }
    final next = [
      for (final k in known.values)
        if (k.peer == null && !k.dialing && !k.banned && k.next <= now) k,
    ]..shuffle(_random);
    if (next.isEmpty && peers.isEmpty && dialing == 0 && !complete) {
      // nobody at all, and data still missing: waiting out the long pauses helps no one, so the
      // peers that are known are asked again after a short while
      next.addAll([
        for (final k in known.values)
          if (k.peer == null && !k.banned && now - k.tried >= 5000 * min(k.fails, 6)) k,
      ]);
    }
    // those who gave us something before come first, those who never answered last
    next.sort((a, b) => a.gave != b.gave ? b.gave.compareTo(a.gave) : a.fails.compareTo(b.fails));
    for (final k in next) {
      if (dialing >= config.dialing || room-- <= 0) return;
      dialing++;
      _dial(k);
    }
  }

  Future<void> _dial(Known k) async {
    k
      ..dialing = true
      ..tried = ticks();
    try {
      final link = await dial(k);
      k.dialing = false;
      if (_stopped || k.peer != null || k.banned) return link.close();
      join(Peer(link, known: k));
    } on ProxyDown catch (e) {
      k
        ..dialing = false
        ..next = ticks() + 5000
        ..last = '$e';
    } catch (e) {
      k
        ..dialing = false
        ..fails += 1
        ..next = ticks() + min(1800000, 15000 << min(k.fails, 7))
        ..last = e is SocketException ? e.osError?.message ?? e.message : '$e';
    }
  }

  /// Makes a place for someone new by giving up a connection that has done nothing for a minute.
  /// Making us wait for a slot is no reason: it may be about to give us one.
  bool _makeRoom() {
    final now = ticks();
    Peer? worst;
    for (final p in peers) {
      if (p.want || p.wantsUs || now - p.joined < 60000) continue;
      if (worst == null || p.joined < worst.joined) worst = p;
    }
    if (worst == null || !known.values.any((k) => k.peer == null && !k.dialing && !k.banned && k.next <= now)) {
      return false;
    }
    _drop(worst, 'made room for others');
    return true;
  }

  /// Takes a new connection. For one that came to us, [Peer.hello] has been read already.
  void join(Peer p) {
    if (_stopped || p.incoming && peers.length >= config.maxPeers && !_makeRoom()) return p.link.close();
    peers.add(p);
    p.known?.peer = p;
    p.link.add(Handshake(hash, peerId).encode());
    late final StreamSubscription<Uint8List> sub;
    sub = p.link.input.listen(
      (b) {
        _heard(p, b);
        if (downLimit.limited || ownDown.limited) {
          sub.pause(Future.wait([downLimit.take(b.length), ownDown.take(b.length)]));
        }
      },
      onError: (Object e) => _drop(p, 'the connection broke'),
      onDone: () => _drop(p, 'hung up'),
    );
    if (p.hello != null) {
      _greet(p);
      _heard(p, Uint8List(0));
    }
  }

  void _drop(Peer p, String why) {
    if (p.gone) return;
    p.gone = true;
    peers.remove(p);
    p.link.close();
    p.queue.clear();
    picker?.peerLeft(p, p.has ?? Bits(info?.pieces ?? 0));
    final k = p.known;
    if (k != null) {
      k.peer = null;
      k.last = why;
      k.gave += p.down.total;
      if (p.hello == null) {
        k.fails++;
        k.next = ticks() + min(1800000, 15000 << min(k.fails, 7));
      } else {
        k.fails = 0;
        k.next = ticks() + (p.down.total > 0 ? 5000 : 60000);
      }
    }
  }

  void _ban(Peer p, String why) {
    // one that left already is still not let back in
    final news = !p.shutOut;
    p
      ..known?.banned = true
      ..shutOut = true;
    if (news) log('warn', '${p.name} is shut out: $why');
    if (p.gone) return;
    _drop(p, why);
  }

  // --- talking ---

  void _heard(Peer p, Uint8List b) {
    if (p.gone) return;
    p.heard = ticks();
    p.reader.add(b);
    try {
      if (p.hello == null) {
        final raw = p.reader.take(Handshake.length);
        if (raw == null) return;
        final h = Handshake.decode(raw);
        if (h == null || !_same(h.hash, hash)) return _drop(p, 'does not have this torrent');
        p.hello = h;
        _greet(p);
      }
      for (Message? m; !p.gone && (m = p.reader.next()) != null;) {
        _handle(p, m!);
      }
    } on FormatException catch (e) {
      _ban(p, 'makes no sense: ${e.message}');
    }
  }

  static bool _same(Uint8List a, Uint8List b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _greet(Peer p) {
    final id = p.hello!.peerId;
    if (_same(id, peerId)) {
      p.known?.banned = true;
      return _drop(p, 'that is us');
    }
    if (peers.any((o) => o != p && o.hello != null && _same(o.hello!.peerId, id))) return _drop(p, 'connected already');
    if (p.hello!.extended) {
      p.send(
        Extended(
          0,
          Bencode.encode({
            'm': {'ut_metadata': _metadata, if (config.exchange && !(info?.private ?? false)) 'ut_pex': _exchange},
            'v': 'OpenFetch 0.1',
            'reqq': 500,
            if (listenPort > 0) 'p': listenPort,
            if (info != null) 'metadata_size': info!.raw.length,
          }),
        ),
      );
    }
    final have = picker?.have;
    if (p.fast && (have == null || have.none)) {
      p.send(const HaveNone());
    } else if (p.fast && have!.all) {
      p.send(const HaveAll());
    } else if (have != null && !have.none) {
      p.send(Bitfield(Uint8List.fromList(have.bytes)));
    }
    if (info != null) _learn(p);
  }

  /// Makes sense of what a peer said before we knew what the torrent contains.
  void _learn(Peer p) {
    if (p.hello == null || p.has != null) return;
    final n = info!.pieces;
    p.has = Bits(n);
    if (p.fast) {
      p.given = freePieces(p.link.remote.rawAddress, hash, n);
      for (final i in p.given) {
        if (picker!.have[i]) p.send(AllowedFast(i));
      }
    }
    final early = p.early.toList();
    p.early.clear();
    for (final m in early) {
      if (!p.gone) _handle(p, m);
    }
  }

  void _handle(Peer p, Message m) {
    final n = info?.pieces;
    if (p.has == null && (m is Have || m is Bitfield || m is HaveAll || m is AllowedFast)) {
      if (p.early.length > 20000) throw const FormatException('too much talk');
      return p.early.add(m);
    }
    void known(int piece) => piece < n! ? null : throw const FormatException('no such piece');
    switch (m) {
      case Choke():
        p
          ..openToUs = false
          ..changed = ticks();
        if (!p.fast) {
          picker?.drop(p);
          p.asked.clear();
        }
      case Unchoke():
        p
          ..openToUs = true
          ..changed = ticks();
        final open = peers.where((o) => o.open).length;
        if (!p.open && !complete && Choker.answerNow(interested: p.wantsUs, useful: p.want, open: open, slots: slots)) {
          _setOpen(p, true);
        }
        _ask(p);
      case Interested():
        p.wantsUs = true;
        if (!p.open && peers.where((o) => o.open).length < slots) _setOpen(p, true);
      case NotInterested():
        p.wantsUs = false;
      case Have():
        known(m.piece);
        if (p.has![m.piece]) return;
        p.has![m.piece] = true;
        picker!.peerHas(m.piece);
        if (!p.want && picker!.wants(m.piece)) _wish(p);
      case Bitfield():
        if (!p.has!.none) throw const FormatException('a second bitfield');
        picker!.peerJoined(p.has = Bits.from(n!, m.bits));
        _wish(p);
      case HaveAll():
        if (!p.has!.none) throw const FormatException('a second bitfield');
        p.has!.fill();
        picker!.peerJoined(p.has!);
        _wish(p);
      case HaveNone() || KeepAlive() || Suggest() || Unknown():
        break;
      case AllowedFast():
        known(m.piece);
        p.free.add(m.piece);
        _ask(p);
      case Request():
        _wanted(p, m);
      case Cancel():
        if (p.queue.remove(Block(m.piece, m.begin, m.length)) && p.fast) p.send(Reject(m.piece, m.begin, m.length));
      case Reject():
        final b = Block(m.piece, m.begin, m.length);
        if (p.asked.remove(b) == null) return;
        picker!.refused(p, b);
        p.free.remove(m.piece);
        p.restUntil = ticks() + 1000;
      case Piece():
        _arrived(p, m);
      case DhtPort():
        onNode?.call(p.link.remote, m.port);
      case Extended():
        _extended(p, m);
    }
  }

  void _wish(Peer p) {
    final has = p.has;
    if (has == null || p.gone) return;
    final want = !complete && picker!.useful(has);
    if (want != p.want) {
      p.want = want;
      p.send(want ? const Interested() : const NotInterested());
    }
    if (want) _ask(p);
  }

  void _ask(Peer p) {
    final has = p.has;
    if (has == null || !p.want || p.gone || phase != Phase.downloading || ticks() < p.restUntil) return;
    if (!p.openToUs && p.free.isEmpty) return;
    // while a player waits, and when pieces are wanted in order, the queue is kept to about a second:
    // with more, order means little and the next piece can sit behind minutes of a slow peer's work
    final playing = _playing;
    final most = playing || ordered ? min(p.pipeline, max(32, p.down.rate ~/ blockSize + 8)) : p.pipeline;
    final room = most - p.asked.length;
    if (room <= 0 || p.asked.length > most * 3 ~/ 4) return;
    final now = ticks();
    var blocks = picker!.pick(p, has, room, now: now, only: p.openToUs ? null : p.free, lateSince: now - 15000);
    if (playing) {
      final want = picker!.want;
      var others = p.asked.keys.where((b) => want[b.piece] != Want.play).length;
      final kept = <Block>[];
      for (final b in blocks) {
        if (want[b.piece] == Want.play || ++others <= _beside) {
          kept.add(b);
        } else {
          picker!.refused(p, b);
        }
      }
      blocks = kept;
    }
    if (blocks.isEmpty) return;
    final out = BytesBuilder(copy: false);
    for (final b in blocks) {
      p.asked[b] = now;
      out.add(encodeMessage(Request(b.piece, b.begin, b.length)));
    }
    p.link.add(out.takeBytes());
    p.said = now;
  }

  void _arrived(Peer p, Piece m) {
    final b = Block(m.piece, m.begin, m.data.length);
    p.asked.remove(b);
    p.down.add(b.length);
    p.fed = ticks();
    p.stalled = false;
    _keep(p, b, m.data);
    _ask(p);
  }

  /// Takes a block from a peer or a web seed. False when it was of no use.
  bool _keep(Object from, Block b, Uint8List data) {
    final got = picker?.received(from, b);
    if (got == null) {
      wasted += b.length;
      return false;
    }
    down.add(b.length);
    for (final o in got.others.whereType<Peer>()) {
      o.asked.remove(b);
      o.send(Cancel(b.piece, b.begin, b.length));
    }
    (_from[b.piece] ??= {}).add(from);
    (_who[b.piece] ??= {})[b.begin] = (from, b.length);
    final w = storage!.write(b.piece, b.begin, data);
    (_writes[b.piece] ??= []).add(w);
    w.catchError(_fail);
    if (got.complete) unawaited(_finish(b.piece).catchError(_fail));
    return true;
  }

  bool addWebSeed(String url) {
    final u = Uri.tryParse(url.trim());
    if (u == null || u.host.isEmpty || !const {'http', 'https'}.contains(u.scheme) || webSeeds.any((w) => w.url == u)) {
      return false;
    }
    webSeeds.add(WebSeed(u));
    return true;
  }

  Future<void> _feed(WebSeed w) async {
    w.busy = true;
    try {
      while (!_stopped && phase == Phase.downloading && !w.retired) {
        final i = info!, now = ticks();
        final all = picker!.pick(w, _everything ??= (Bits(i.pieces)..fill()), 64, now: now, lateSince: now - 15000);
        if (all.isEmpty) break;
        // one request for blocks that follow each other, the others go back
        final run = [all.first];
        for (final b in all.skip(1)) {
          b.piece == run.last.piece && b.begin == run.last.begin + run.last.length ? run.add(b) : picker!.refused(w, b);
        }
        w.state = 'sending';
        final start = run.first.piece * i.pieceSize + run.first.begin, length = run.fold(0, (n, b) => n + b.length);
        final data = Uint8List(length);
        for (final f in i.files) {
          final from = max(start, f.offset), to = min(start + length, f.offset + f.size);
          if (from >= to || f.padding) continue;
          final got = await w.part(network(), w.fileUrl(i, f), from - f.offset, to - from, f.size, [
            downLimit,
            ownDown,
          ]);
          data.setAll(from - start, got);
        }
        if (_stopped) return;
        w.fails = 0;
        for (final b in run) {
          final at = b.piece * i.pieceSize + b.begin - start;
          _keep(w, b, Uint8List.sublistView(data, at, at + b.length));
        }
      }
      if (!w.retired) w.state = complete ? 'done' : 'waiting';
    } catch (e) {
      picker?.drop(w);
      w.close();
      w
        ..fails += 1
        ..next = ticks() + min(600000, 5000 << min(w.fails, 7))
        ..state = e is SocketException ? e.message : '$e';
      if (e is Gone || e is HandshakeException || w.fails >= 8) {
        w.retired = true;
        log('warn', 'Web seed ${w.url.host} is left out: ${w.state}');
      }
    } finally {
      w.busy = false;
    }
  }

  Future<void> _finish(int piece) async {
    await Future.wait(_writes.remove(piece) ?? const []);
    if (_stopped) return;
    final good = await storage!.check(piece);
    if (_stopped) return;
    final from = _from.remove(piece) ?? const {};
    final who = _who.remove(piece) ?? const <int, (Object, int)>{};
    if (!good && from.length > 1 && _suspects.length < 64) {
      // it cannot be told yet who is to blame: the blocks are remembered and compared with the
      // piece once it has arrived whole
      final seen = <int, (Object, int, Uint8List)>{};
      for (final e in who.entries) {
        final data = await storage!.read(piece, e.key, e.value.$2);
        if (data != null) seen[e.key] = (e.value.$1, e.value.$2, sha1(data));
      }
      if (_stopped) return;
      _suspects[piece] = seen;
    } else if (good && _suspects.containsKey(piece)) {
      final guilty = <Object>{}, cleared = <Object>{};
      for (final e in _suspects.remove(piece)!.entries) {
        final data = await storage!.read(piece, e.key, e.value.$2);
        if (data == null) continue;
        (_same(sha1(data), e.value.$3) ? cleared : guilty).add(e.value.$1);
      }
      if (_stopped) return;
      for (final p in guilty) {
        if (p is Peer) _ban(p, 'sent damaged data');
        if (p is WebSeed && !p.retired) {
          p
            ..retired = true
            ..state = 'sent damaged data';
          log('warn', 'Web seed ${p.url.host} is left out: it sent damaged data');
        }
      }
      for (final p in cleared.difference(guilty).whereType<Peer>()) {
        p.doubts = 0;
      }
    }
    picker!.checked(piece, good: good);
    if (!good) {
      wasted += info!.sizeOf(piece);
      log('warn', 'Piece $piece was damaged and is fetched again');
      // One who was caught before had a hand in this piece too: then the others are not to blame.
      // Without this an honest peer is shut out for the pieces it shared with a bad one.
      final caught = from.any((p) => p is Peer && p.shutOut || p is WebSeed && p.retired);
      for (final p in from) {
        if (caught) break;
        if (p is Peer && (from.length == 1 || ++p.doubts >= 3)) _ban(p, 'sent damaged data');
        if (p is WebSeed && from.length == 1 && !p.retired) {
          p
            ..retired = true
            ..state = 'sent damaged data';
          log('warn', 'Web seed ${p.url.host} is left out: it sent damaged data');
        }
      }
      return;
    }
    for (final p in from.whereType<Peer>()) {
      p.doubts = 0;
    }
    for (final p in peers) {
      if (p.has != null && !p.has![piece]) p.send(Have(piece));
    }
    for (final c in _waiting.remove(piece) ?? const <Completer<void>>[]) {
      c.complete();
    }
    await storage!.settle(picker!.have);
    if (complete && phase == Phase.downloading) {
      phase = Phase.seeding;
      await storage!.flush();
    }
    onChange?.call();
  }

  // --- giving ---

  void _setOpen(Peer p, bool open) {
    if (p.open == open) return;
    p
      ..open = open
      ..everOpen = p.everOpen || open
      ..changed = ticks()
      ..send(open ? const Unchoke() : const Choke());
    if (open) return;
    for (final b in p.queue.toList()) {
      if (p.fast && p.given.contains(b.piece)) continue;
      p.queue.remove(b);
      if (p.fast) p.send(Reject(b.piece, b.begin, b.length));
    }
  }

  void _wanted(Peer p, Request m) {
    final i = info;
    if (i == null ||
        m.piece >= i.pieces ||
        m.length < 1 ||
        m.length > 128 << 10 ||
        m.begin + m.length > i.sizeOf(m.piece)) {
      throw const FormatException('asked for something that does not exist');
    }
    final may = p.open || p.fast && p.given.contains(m.piece);
    if (!may || !picker!.have[m.piece] || p.queue.length >= 500) {
      if (p.fast) p.send(Reject(m.piece, m.begin, m.length));
      return;
    }
    p.queue.add(Block(m.piece, m.begin, m.length));
    unawaited(_pump(p));
  }

  Future<void> _pump(Peer p) async {
    if (p.pumping) return;
    p.pumping = true;
    try {
      while (p.queue.isNotEmpty && !p.gone) {
        await p.link.ready;
        if (p.queue.isEmpty) break;
        final b = p.queue.removeFirst();
        final data = await storage!.read(b.piece, b.begin, b.length);
        if (data == null) return _fail(const FileSystemException('A finished file is gone'));
        await upLimit.take(b.length);
        await ownUp.take(b.length);
        if (p.gone) return;
        p.send(Piece(b.piece, b.begin, data));
        p.up.add(b.length);
        up.add(b.length);
      }
    } catch (e) {
      if (!_stopped) _fail(e);
    } finally {
      p.pumping = false;
    }
  }

  void _review() {
    final now = ticks();
    final all = [
      for (final p in peers)
        if (p.has != null)
          Standing<Peer>(
            p,
            interested: p.wantsUs,
            useful: p.want,
            openToUs: p.openToUs,
            open: p.open,
            down: p.down.rate,
            up: p.up.rate,
            waited: (now - p.changed) ~/ 1000,
            neverHadOne: !p.everOpen,
          ),
    ];
    final chosen = _choker.choose(all, slots: slots, seeding: complete);
    for (final p in peers.toList()) {
      _setOpen(p, chosen.contains(p));
    }
  }

  // --- extensions ---

  void _extended(Peer p, Extended m) {
    if (m.id == 0) {
      final d = Bencode.partial(m.payload).value;
      if (d is! Map<String, Object>) return;
      if (d['m'] case final Map<String, Object> ids) {
        int id(String k) => ids[k] is int ? ids[k] as int : 0;
        p.metadataId = id('ut_metadata');
        p.pexId = id('ut_pex');
      }
      if (d['v'] case final Uint8List v) p.client = String.fromCharCodes(v.take(60).where((c) => c >= 32 && c < 127));
      if (d['reqq'] case final int n when n > 0) p.most = min(n, 1000);
      if (d['metadata_size'] case final int n when n > 0 && n <= 32 << 20) p.metadataSize = n;
      if (p.incoming && d['p'] is int) {
        final port = d['p'] as int;
        if (port > 0 && port < 65536) addPeers([PeerAddress(p.link.remote, port)], 'came to us');
      }
      _askMetadata();
    } else if (m.id == _metadata) {
      _metadataMessage(p, m.payload);
    } else if (m.id == _exchange && config.exchange && !(info?.private ?? false)) {
      final d = Bencode.partial(m.payload).value;
      if (d is! Map<String, Object>) return;
      if (d['added'] case final Uint8List b) addPeers(PeerAddress.compact(b).take(100), 'other peers');
      if (d['added6'] case final Uint8List b) addPeers(PeerAddress.compact(b, v6: true).take(100), 'other peers');
    }
  }

  void _askMetadata() {
    if (info != null || _stopped) return;
    final able = [
      for (final p in peers)
        if (p.metadataId > 0 && p.metadataSize > 0) p,
    ]..shuffle(_random);
    if (able.isEmpty) return;
    final now = ticks();
    for (final (i, p) in able.indexed) {
      final n = (p.metadataSize + blockSize - 1) ~/ blockSize;
      for (var k = 0; k < n; k++) {
        if (_parts.containsKey(k) || now - (_askedParts[k] ?? -9999) < 3000 || k % able.length != i) continue;
        _askedParts[k] = now;
        p.send(Extended(p.metadataId, Bencode.encode({'msg_type': 0, 'piece': k})));
      }
    }
  }

  void _metadataMessage(Peer p, Uint8List payload) {
    final d = Bencode.partial(payload);
    final m = d.value;
    if (m is! Map<String, Object> || m['piece'] is! int) return;
    final k = m['piece'] as int;
    if (m['msg_type'] == 0) {
      final raw = info?.raw;
      if (p.metadataId == 0) return;
      if (raw == null || k < 0 || k * blockSize >= raw.length) {
        return p.send(Extended(p.metadataId, Bencode.encode({'msg_type': 2, 'piece': k})));
      }
      final part = Uint8List.sublistView(raw, k * blockSize, min(raw.length, (k + 1) * blockSize));
      p.send(
        Extended(
          p.metadataId,
          Uint8List.fromList([
            ...Bencode.encode({'msg_type': 1, 'piece': k, 'total_size': raw.length}),
            ...part,
          ]),
        ),
      );
    } else if (m['msg_type'] == 1 && info == null && k >= 0 && k * blockSize < p.metadataSize) {
      final data = Uint8List.sublistView(payload, d.end);
      if (data.length != min(blockSize, p.metadataSize - k * blockSize)) return;
      _parts[k] = Uint8List.fromList(data);
      final n = (p.metadataSize + blockSize - 1) ~/ blockSize;
      if (_parts.length < n) return;
      final all = BytesBuilder();
      for (var i = 0; i < n; i++) {
        all.add(_parts[i] ?? const []);
      }
      _parts.clear();
      _askedParts.clear();
      final raw = all.takeBytes();
      if (!_same(sha1(raw), hash)) return log('warn', 'The contents list was damaged, asking again');
      final TorrentInfo i;
      try {
        i = TorrentInfo.parse(raw);
      } on FormatException catch (e) {
        failure = e;
        log('error', e.message);
        unawaited(stop());
        return onChange?.call();
      }
      log('info', '${i.name}: ${i.files.length} files, ${i.pieces} pieces');
      if (listOnly) {
        // that was all: everything here ends, and nobody who greets us late meets a half-made torrent
        listed = i;
        unawaited(stop());
        return onChange?.call();
      }
      unawaited(_open(i).catchError(_fail));
    }
  }

  void _gossip() {
    if (!config.exchange || (info?.private ?? false)) return;
    final good = {
      for (final p in peers)
        if (p.known != null && p.hello != null) p.known!.address,
    };
    for (final p in peers) {
      if (p.pexId == 0) continue;
      final added = good.difference(p.told).where((a) => a != p.known?.address).take(50).toList(),
          left = p.told.difference(good);
      if (added.isEmpty && left.isEmpty) continue;
      p.told
        ..addAll(added)
        ..removeAll(left);
      Uint8List pack(Iterable<PeerAddress> l, bool v6) => Uint8List.fromList([
        for (final a in l)
          if (a.v6 == v6) ...a.bytes,
      ]);
      p.send(
        Extended(
          p.pexId,
          Bencode.encode({
            'added': pack(added, false),
            'added.f': Uint8List(added.where((a) => !a.v6).length),
            'added6': pack(added, true),
            'dropped': pack(left, false),
            'dropped6': pack(left, true),
          }),
        ),
      );
    }
  }

  // --- time ---

  void _tick() {
    if (_stopped) return;
    final now = ticks();
    _connect();
    if (info == null) _askMetadata();
    final second = now - _told >= 1000;
    if (second) _told = now;
    for (final p in peers.toList()) {
      if (p.hello == null && now - p.joined > 10000) {
        _drop(p, 'never said hello');
      } else if (now - p.heard > 180000) {
        _drop(p, 'went silent');
      } else if (complete && p.has != null && p.has!.all && now - p.joined > 5000) {
        _drop(p, 'has everything, and so do we');
      } else {
        if (p.openToUs && p.asked.isNotEmpty && now - max(max(p.fed, p.changed), p.askedAgain) > 30000) {
          // Our requests may have been lost on its side. They are taken back and a few are made
          // again, which costs nothing if it is merely slow.
          p
            ..askedAgain = now
            ..stalled = true;
          for (final b in p.asked.keys) {
            p.send(Cancel(b.piece, b.begin, b.length));
          }
          p.asked.clear();
          picker?.drop(p);
        }
        if (now - p.said > 100000) p.send(const KeepAlive());
        if (second) _wish(p);
        _ask(p);
      }
    }
    if (phase == Phase.downloading) {
      for (final w in webSeeds) {
        if (!w.busy && !w.retired && now >= w.next) unawaited(_feed(w));
      }
    }
    if (now - _reviewed >= Choker.review.inMilliseconds) {
      _reviewed = now;
      _review();
    }
    if (now - _minute >= 60000) {
      _minute = now;
      _gossip();
    }
  }
}
