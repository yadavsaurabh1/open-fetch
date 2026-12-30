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
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../files/disk.dart';
import '../net/network.dart';
import '../net/packets.dart';
import '../net/rate.dart';
import '../net/utp.dart';
import 'address.dart';
import 'bits.dart';
import 'crypt.dart';
import 'dht.dart';
import 'dialer.dart';
import 'listener.dart';
import 'metainfo.dart';
import 'picker.dart';
import 'storage.dart';
import 'swarm.dart';
import 'tracker.dart';

class ClientSettings {
  int port = 0, maxPeers = 80;
  Crypt crypt = Crypt.prefer;
  bool dht = true, utp = true, exchange = true;
  List<String> dhtHelpers = Dht.helpers;

  /// The way out for everything torrents do: the system's route, or a proxy such as WARP.
  Network Function() route = () => Network.system;
  final down = Limiter(), up = Limiter();
  InternetAddress? on;
  Duration patience = const Duration(seconds: 3);
}

/// What all torrents share: the port, the DHT, and the place where their state is kept.
class TorrentClient {
  final ClientSettings settings;
  final String stateDir;
  final Uint8List peerId;
  final Packets packets;
  final Listener listener;
  final Greeter _greeter;
  final Dialer dialer;
  final UdpTrackers udpTrackers;
  final Utp? utp;
  final Dht? dht;
  final torrents = <String, Torrent>{};
  final Map<String, Swarm> _swarms;
  void Function(Torrent t)? onChange;
  late final Timer _timer;
  bool _closed = false;

  TorrentClient._(
    this.settings,
    this.stateDir,
    this.peerId,
    this.packets,
    this.listener,
    this._greeter,
    this.dialer,
    this.udpTrackers,
    this.utp,
    this.dht,
    this._swarms,
  );

  int get port => listener.port;

  static Future<TorrentClient> start(ClientSettings s, String stateDir, {List<String> nodes = const []}) async {
    final r = Random.secure();
    final id = Uint8List.fromList([...'-OF0100-'.codeUnits, for (var i = 0; i < 12; i++) r.nextInt(256)]);
    final swarms = <String, Swarm>{};
    final greeter = Greeter(swarms, crypt: s.crypt);
    final on = s.on ?? InternetAddress.anyIPv4;
    // both kinds of traffic should have the same port number, so a taken one means a new pair
    Listener? l;
    Packets? p;
    for (var i = 0; p == null; i++) {
      l = await Listener.open(i == 0 ? s.port : 0, greeter, on: on, allow: () => s.route().proxy == null);
      try {
        p = await Packets.open(l.port, on: on, via: () => s.route().proxy);
      } on SocketException {
        await l.close();
        if (i > 20) rethrow;
      }
    }
    final utp = s.utp ? Utp(p) : null;
    utp?.onIncoming = greeter.welcome;
    final dht = s.dht ? Dht(p, patience: s.patience) : null;
    final udp = UdpTrackers(p, patience: s.patience + const Duration(seconds: 1));
    p.onPacket = (b, ip, port) =>
        (dht?.handle(b, ip, port) ?? false) || udp.handle(b) || (utp?.handle(b, ip, port) ?? false);
    final dialer = Dialer(
      crypt: s.crypt,
      network: () => s.route(),
      utp: utp == null ? null : (a) => utp.connect(a.ip, a.port),
    );
    final c = TorrentClient._(s, stateDir, id, p, l!, greeter, dialer, udp, utp, dht, swarms);
    Directory(stateDir).createSync(recursive: true);
    c._timer = Timer.periodic(const Duration(seconds: 1), (_) => c._tick());
    if (dht != null) unawaited(c._enterDht(nodes));
    return c;
  }

  Future<void> _enterDht(List<String> saved) async {
    final at = <PeerAddress>[for (final n in saved) ?PeerAddress.parse(n)];
    for (final h in settings.dhtHelpers) {
      final direct = PeerAddress.parse(h);
      if (direct != null) {
        at.add(direct);
        continue;
      }
      final c = h.lastIndexOf(':');
      try {
        final ips = await settings.route().lookup(h.substring(0, c)).timeout(const Duration(seconds: 10));
        at.addAll([
          for (final ip in ips)
            if (ip.type == InternetAddressType.IPv4) PeerAddress(ip, int.parse(h.substring(c + 1))),
        ]);
      } catch (_) {
        // the others will do
      }
    }
    if (!_closed) await dht!.start(at);
  }

  void _tick() {
    _greeter.crypt = dialer.crypt = settings.crypt;
    for (final t in torrents.values.toList()) {
      t._tick();
    }
  }

  /// Adds a torrent, or returns the one that is there already with the new trackers added to it.
  /// With [listOnly] it only finds out what is inside and leaves no trace on the disk.
  Torrent add(Source s, String dir, {bool start = true, bool listOnly = false}) {
    final key = hex(s.hash), old = torrents[key];
    if (old != null) {
      s.trackers.expand((t) => t).forEach(old.addTracker);
      return old;
    }
    final t = torrents[key] = Torrent._(this, s.hash, dir)
      ..listOnly = listOnly
      ..name = s.info?.name ?? s.name
      ..info = s.info
      ..trackerUrls.addAll(s.trackers.expand((t) => t))
      ..webSeeds.addAll(s.webSeeds)
      ..peers.addAll(s.peers)
      ..added = DateTime.now().millisecondsSinceEpoch;
    if (start) {
      t.start();
    } else {
      t.save();
    }
    return t;
  }

  /// Brings back what [Torrent.save] wrote. Those that were running run again, unless [start] says
  /// that someone else decides.
  Future<List<Torrent>> restore({bool start = true}) async {
    final out = <Torrent>[];
    for (final f in Directory(stateDir).listSync().whereType<File>().where((f) => f.path.endsWith('.json'))) {
      try {
        final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        final hash = unhex(m['hash'] as String)!;
        if (torrents.containsKey(hex(hash))) continue;
        final t = Torrent._(this, hash, m['dir'] as String).._load(m);
        final raw = File('$stateDir/${hex(hash)}.info');
        if (raw.existsSync()) t.info = TorrentInfo.parse(await raw.readAsBytes());
        if (t.info == null) t._have = null;
        torrents[hex(hash)] = t;
        out.add(t);
        if (start && m['running'] == true) t.start();
      } catch (_) {
        // a damaged entry is left where it is and the rest still loads
      }
    }
    return out;
  }

  Future<void> remove(Torrent t, {bool files = false}) async {
    await t.pause();
    torrents.remove(hex(t.hash));
    for (final end in ['json', 'info']) {
      final f = File('$stateDir/${hex(t.hash)}.$end');
      if (f.existsSync()) f.deleteSync();
    }
    if (files && t.info != null) await TorrentStorage(t.info!, t.dir).delete();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _timer.cancel();
    await Future.wait([for (final t in torrents.values) t._stop(keep: true)]);
    dht?.close();
    utp?.close();
    await listener.close();
    packets.close();
  }

  /// Lets go of everything without saving, as a crash would.
  Future<void> abandon() async {
    _closed = true;
    _timer.cancel();
    for (final t in torrents.values) {
      t._saver?.cancel();
      await t.swarm?.stop();
    }
    dht?.close();
    utp?.close();
    await listener.close();
    packets.close();
  }
}

enum TorrentState { stopped, metadata, checking, downloading, seeding, done, failed }

class LogLine {
  final int at;
  final String level, text;
  const LogLine(this.at, this.level, this.text);
}

/// One torrent, running or not. It outlives its connections and the program.
class Torrent {
  final TorrentClient client;
  final Uint8List hash;
  String dir;
  String? name, failure;
  TorrentInfo? info;
  bool listOnly = false;
  Bits? _have;
  List<int>? _want;
  final trackerUrls = <String>[], webSeeds = <String>[], peers = <String>[];
  final log = <LogLine>[];
  Swarm? swarm;
  Trackers? trackers;
  bool running = false, ordered = false, _clean = true, _wasDownloading = false, _stopping = false;

  /// Seeding ends at this many times the size, or after this long, whichever comes first.
  double? ratioLimit;
  Duration? seedFor;
  bool reachedLimit = false;
  int downLimit = 0, upLimit = 0;
  int added = 0, finishedAt = 0, seededMs = 0, _upBefore = 0, _downBefore = 0, _wastedBefore = 0;
  int _dhtAt = 0, _savedAt = 0, _tickAt = 0;
  Timer? _saver;
  Future<void> _busy = Future.value();

  Torrent._(this.client, this.hash, this.dir);

  int get uploaded => _upBefore + (swarm?.up.total ?? 0);
  int get downloaded => _downBefore + (swarm?.down.total ?? 0);
  int get wasted => _wastedBefore + (swarm?.wasted ?? 0);
  Bits? get have => swarm?.picker?.have ?? _have;
  List<int>? get want => _want;
  int get size => info?.size ?? 0;

  /// Bytes that are here and checked.
  int get got {
    final i = info, h = have;
    if (i == null || h == null) return 0;
    var n = h.count * i.pieceSize;
    if (h.count > 0 && h[i.pieces - 1]) n -= i.pieceSize - i.sizeOf(i.pieces - 1);
    return n;
  }

  double get ratio => uploaded / max(1, max(downloaded, size));

  TorrentState get state {
    if (failure != null) return TorrentState.failed;
    final s = swarm;
    if (s == null || !running) return reachedLimit ? TorrentState.done : TorrentState.stopped;
    return switch (s.phase) {
      Phase.metadata || Phase.choosing => TorrentState.metadata,
      Phase.checking => TorrentState.checking,
      Phase.downloading => TorrentState.downloading,
      Phase.seeding => TorrentState.seeding,
      Phase.stopped => TorrentState.stopped,
    };
  }

  void _log(String level, String text) {
    log.add(LogLine(DateTime.now().millisecondsSinceEpoch, level, text));
    if (log.length > 200) log.removeAt(0);
  }

  bool addTracker(String url) {
    if (trackerUrls.contains(url)) return false;
    trackerUrls.add(url);
    return trackers?.add(url) ?? true;
  }

  /// One thing at a time: a pause right after a start waits for the start.
  Future<void> _after(Future<void> Function() what) => _busy = _busy.then((_) => what(), onError: (_) => what());

  void start() {
    if (running) return;
    running = true;
    reachedLimit = false;
    failure = null;
    unawaited(_after(_start));
  }

  Future<void> _start() async {
    if (!running || swarm != null) return;
    final c = client;
    final s = swarm = Swarm(
      hash: hash,
      peerId: c.peerId,
      dir: dir,
      dial: (k) => c.dialer(k, hash),
      config: SwarmConfig(maxPeers: c.settings.maxPeers, exchange: c.settings.exchange),
      down: c.settings.down,
      up: c.settings.up,
      listenPort: c.port,
      network: () => c.settings.route(),
      log: _log,
    );
    s
      ..listOnly = listOnly
      ..ordered = ordered
      ..ownDown.rate = downLimit
      ..ownUp.rate = upLimit
      ..onNode = ((ip, port) => c.dht?.ping(PeerAddress(ip, port)))
      ..onChange = _changed;
    webSeeds.forEach(s.addWebSeed);
    trackers = Trackers(
      trackerUrls,
      network: () => c.settings.route(),
      udp: c.udpTrackers,
      about: (e) => Announce(hash, c.peerId, port: c.port, up: uploaded, down: downloaded, left: s.left, event: e),
      onPeers: (p) => s.addPeers(p, 'tracker'),
      log: _log,
    );
    c._swarms[hex(hash)] = s;
    _wasDownloading = false;
    _dhtAt = 0;
    final doubt = !_clean;
    _clean = false;
    await save();
    _tickAt = ticks();
    await s.start(info: info, have: _have, want: _want, doubt: doubt);
    s.addPeers([for (final p in peers) ?PeerAddress.parse(p)], 'earlier');
    _changed();
  }

  void _changed() {
    final s = swarm;
    if (s == null) return;
    if (info == null && (s.info ?? s.listed) != null) {
      info = s.info ?? s.listed;
      name = info!.name;
      if (!listOnly) File('${client.stateDir}/${hex(hash)}.info').writeAsBytesSync(info!.raw, flush: true);
      _later();
    }
    if (s.failure != null && failure == null) {
      failure = switch (s.failure) {
        final FileSystemException e => diskProblem(e),
        final e => '$e',
      };
      unawaited(_stop());
    }
    if (s.phase == Phase.downloading) _wasDownloading = true;
    if (s.phase == Phase.seeding && _wasDownloading) {
      _wasDownloading = false;
      finishedAt = DateTime.now().millisecondsSinceEpoch;
      _log('info', 'Finished');
      trackers?.completed();
      _later();
    }
    client.onChange?.call(this);
  }

  void _later() {
    _saver ??= Timer(const Duration(seconds: 2), () {
      _saver = null;
      unawaited(save());
    });
  }

  void _tick() {
    final s = swarm;
    if (s == null || !running || _stopping) return;
    final now = ticks();
    final passed = now - _tickAt;
    _tickAt = now;
    final hungry = s.phase != Phase.seeding && s.peers.length < 15;
    trackers?.tick(hungry: hungry);
    final dht = client.dht;
    if (dht != null && !(info?.private ?? false) && dht.size > 0 && now >= _dhtAt) {
      _dhtAt = now + (hungry ? 60000 : 900000);
      unawaited(
        dht.peers(hash, (p) => s.addPeers(p, 'DHT'), port: client.settings.route().proxy == null ? client.port : null),
      );
    }
    if (s.phase == Phase.seeding) {
      seededMs += passed;
      final limit = ratioLimit;
      if (limit != null && ratio >= limit || seedFor != null && seededMs >= seedFor!.inMilliseconds) {
        reachedLimit = true;
        _log('info', 'Seeded enough');
        unawaited(pause());
      }
    }
    if (now - _savedAt > 30000) unawaited(save());
  }

  Future<void> pause() {
    running = false;
    return _after(_stop);
  }

  Future<void> _stop({bool keep = false}) async {
    final s = swarm;
    if (s == null || _stopping) return;
    _stopping = true;
    try {
      final wasRunning = running;
      if (!keep) running = false;
      await trackers?.stop();
      peers
        ..clear()
        ..addAll([
          for (final k
              in (s.known.values.where((k) => k.gave > 0 || k.peer != null).toList()
                    ..sort((a, b) => b.gave.compareTo(a.gave)))
                  .take(50))
            '${k.address}',
        ]);
      await s.stop();
      client._swarms.remove(hex(hash));
      _have = s.picker?.have ?? _have;
      _upBefore += s.up.total;
      _downBefore += s.down.total;
      _wastedBefore += s.wasted;
      swarm = null;
      trackers = null;
      _clean = true;
      await save(running: keep && wasRunning);
      client.onChange?.call(this);
    } finally {
      _stopping = false;
    }
  }

  /// Moves what is here to another folder and carries on from there.
  Future<void> moveTo(String to) async {
    if (to == dir) return;
    final was = running;
    await pause();
    await _after(() async {
      final i = info;
      if (i != null) await TorrentStorage(i, dir).move(to);
      dir = to;
      _log('info', 'Moved to $to');
      await save(running: was);
    });
    if (was) start();
  }

  /// Looks at every piece again, for when the files were touched from outside.
  Future<void> recheck() async {
    final was = running;
    await pause();
    _have = null;
    reachedLimit = false;
    if (was) start();
  }

  /// How much each file is wanted: [Want.skip], [Want.normal] or [Want.high].
  void choose(List<int> want) {
    _want = want;
    reachedLimit = false;
    swarm?.choose(want);
    _later();
  }

  void setOrdered(bool on) {
    ordered = on;
    swarm
      ?..ordered = on
      ..replan();
    _later();
  }

  void setLimits({int? down, int? up}) {
    downLimit = down ?? downLimit;
    upLimit = up ?? upLimit;
    swarm?.ownDown.rate = downLimit;
    swarm?.ownUp.rate = upLimit;
    _later();
  }

  /// A file's bytes from [start], also while it is still coming in: what the reader is waiting for
  /// is fetched first. This is what a player gets.
  Stream<Uint8List> read(int file, {int start = 0, int? end}) async* {
    final i = info;
    if (i == null) throw StateError('What the torrent contains is not known yet');
    final f = i.files[file];
    final to = min(end ?? f.size, f.size);
    final s = swarm;
    if (s == null || s.storage == null) {
      final store = TorrentStorage(i, dir);
      final (a, b) = store.piecesOf(file);
      if (Iterable.generate(b - a, (k) => a + k).any((p) => !(have?[p] ?? false))) {
        throw StateError('Start the torrent to play this file');
      }
      yield* File(store.finished(file) ? store.pathOf(file) : '${store.pathOf(file)}.part')
          .openRead(start, to)
          .map((b) => b is Uint8List ? b : Uint8List.fromList(b));
      return;
    }
    // a few megabytes ahead, so that playing doesn't stop at every piece
    final ahead = max(2, (8 << 20) ~/ i.pieceSize);
    (int, int)? window;
    try {
      for (var at = f.offset + start; at < f.offset + to;) {
        final piece = at ~/ i.pieceSize;
        final next = (piece, min(piece + ahead, (f.offset + f.size - 1) ~/ i.pieceSize + 1));
        if (next != window) {
          s.plays.remove(window);
          s.plays.add(window = next);
          s.replan();
        }
        await s.whenHave(piece);
        final begin = at - piece * i.pieceSize, n = min(i.sizeOf(piece) - begin, f.offset + to - at);
        final data = await s.storage!.read(piece, begin, n);
        if (data == null) throw const FileSystemException('The file is gone');
        yield data;
        at += n;
      }
    } finally {
      if (s.plays.remove(window)) s.replan();
    }
  }

  Map<String, Object?> _json({required bool running}) => {
    'hash': hex(hash),
    'dir': dir,
    'name': name,
    'running': running,
    'clean': _clean,
    'ordered': ordered,
    'reachedLimit': reachedLimit,
    'trackers': trackers == null ? trackerUrls : [for (final t in trackers!.all) '${t.url}'],
    'webSeeds': webSeeds,
    'peers': peers,
    'want': _want,
    'ratioLimit': ratioLimit,
    'seedFor': seedFor?.inSeconds,
    'downLimit': downLimit,
    'upLimit': upLimit,
    'added': added,
    'finishedAt': finishedAt,
    'seededMs': seededMs,
    'uploaded': uploaded,
    'downloaded': downloaded,
    'wasted': wasted,
  };

  void _load(Map<String, dynamic> m) {
    name = m['name'] as String?;
    _clean = m['clean'] == true;
    ordered = m['ordered'] == true;
    reachedLimit = m['reachedLimit'] == true;
    trackerUrls.addAll((m['trackers'] as List? ?? const []).cast<String>());
    webSeeds.addAll((m['webSeeds'] as List? ?? const []).cast<String>());
    peers.addAll((m['peers'] as List? ?? const []).cast<String>());
    _want = (m['want'] as List?)?.cast<int>();
    ratioLimit = (m['ratioLimit'] as num?)?.toDouble();
    seedFor = m['seedFor'] == null ? null : Duration(seconds: m['seedFor'] as int);
    downLimit = m['downLimit'] as int? ?? 0;
    upLimit = m['upLimit'] as int? ?? 0;
    added = m['added'] as int? ?? 0;
    finishedAt = m['finishedAt'] as int? ?? 0;
    seededMs = m['seededMs'] as int? ?? 0;
    _upBefore = m['uploaded'] as int? ?? 0;
    _downBefore = m['downloaded'] as int? ?? 0;
    _wastedBefore = m['wasted'] as int? ?? 0;
    final bits = m['have'] as String?, pieces = m['pieces'] as int?;
    if (bits != null && pieces != null) {
      try {
        _have = Bits.from(pieces, base64.decode(bits));
      } on FormatException {
        _have = null;
      }
    }
  }

  Future<void> _saving = Future.value();

  /// Writes down where the torrent stands. Pieces only count once they are safely on the disk, so
  /// the list is taken first and the files are flushed before it is written.
  Future<void> save({bool? running}) => _saving = _saving.then((_) => _save(running), onError: (_) => _save(running));

  Future<void> _save(bool? runs) async {
    if (listOnly) return;
    _savedAt = ticks();
    final m = _json(running: runs ?? running);
    final h = have;
    if (h != null && info != null) {
      final bits = Uint8List.fromList(h.bytes);
      try {
        await swarm?.storage?.flush();
      } on FileSystemException {
        return;
      }
      m['have'] = base64.encode(bits);
      m['pieces'] = h.length;
    }
    final path = '${client.stateDir}/${hex(hash)}.json';
    try {
      await File('$path.new').writeAsString(jsonEncode(m), flush: true);
      await File('$path.new').rename(path);
    } on FileSystemException {
      // the next save tries again
    }
  }
}
