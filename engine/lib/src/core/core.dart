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

import '../download/task.dart';
import '../files/disk.dart';
import '../files/hash.dart';
import '../files/names.dart';
import '../files/zip.dart';
import '../media/dash.dart';
import '../media/hls.dart';
import '../media/media.dart';
import '../media/page.dart';
import '../media/tool.dart';
import '../net/http.dart';
import '../net/network.dart';
import '../net/network.dart' as net show usable;
import '../net/portmap.dart';
import '../net/rate.dart';
import '../net/socks.dart';
import '../net/windows.dart';
import '../torrent/address.dart';
import '../torrent/bencode.dart';
import '../torrent/bits.dart';
import '../torrent/client.dart';
import '../torrent/create.dart' as create;
import '../torrent/crypt.dart';
import '../torrent/lsd.dart';
import '../torrent/metainfo.dart';
import '../torrent/picker.dart';
import 'awake.dart';
import 'journal.dart';
import 'measure.dart';
import 'rss.dart';
import 'settings.dart';
import 'store.dart';
import 'update.dart';

/// Thrown by [Core.add] when the same thing is in the list already.
class Twice implements Exception {
  final String id;
  const Twice(this.id);
  @override
  String toString() => 'This is already in the list';
}

/// Thrown for anything the user got wrong, with words for them.
class Refused implements Exception {
  final String text;
  const Refused(this.text);
  @override
  String toString() => text;
}

class AddRequest {
  String url, name, dir, checksum;
  Uint8List? torrent;
  Map<String, String> headers;
  List<String> mirrors;
  int conns, limit;

  /// For torrents: fetch in order, and how much each file is wanted.
  bool ordered;
  List<int>? files;

  /// Do not start yet.
  bool later;

  /// Even though it is in the list already.
  bool again;

  /// For a film or sound from a page: what was chosen from what [Core.inspect] offered.
  Map<String, Object?>? media;
  AddRequest({
    this.url = '',
    this.torrent,
    this.name = '',
    this.dir = '',
    this.checksum = '',
    Map<String, String>? headers,
    List<String>? mirrors,
    this.conns = 0,
    this.limit = 0,
    this.ordered = false,
    this.files,
    this.later = false,
    this.again = false,
    this.media,
  }) : headers = headers ?? {},
       mirrors = mirrors ?? [];

  factory AddRequest.fromJson(Map<String, dynamic> m) => AddRequest(
    url: '${m['url'] ?? ''}',
    torrent: m['torrent'] is String ? base64.decode(m['torrent'] as String) : m['torrent'] as Uint8List?,
    name: '${m['name'] ?? ''}',
    dir: '${m['dir'] ?? ''}',
    checksum: '${m['checksum'] ?? ''}',
    headers: (m['headers'] as Map?)?.map((k, v) => MapEntry('$k', '$v')),
    mirrors: [...(m['mirrors'] as List? ?? const []).map((e) => '$e')],
    conns: m['conns'] as int? ?? 0,
    limit: m['limit'] as int? ?? 0,
    ordered: m['ordered'] == true,
    files: (m['files'] as List?)?.cast<int>(),
    later: m['later'] == true,
    again: m['again'] == true,
    media: (m['media'] as Map?)?.cast<String, Object?>(),
  );
}

class Item {
  final String id;
  final Download? file;
  final Torrent? torrent;
  final Media? media;

  /// The user wants it to run. Whether it does is up to the queue.
  bool want;

  /// Why it does not run although it is wanted: queue, schedule, network, metered, warp, retry.
  String waiting = '';
  int _retryAt = 0, _still = 0, _lastGot = -1, _gotAt = 0, _gotSeen = -1;
  bool _tryWarp = false, _gone = false, _trackers = false, _quiet = false;
  String _told = '';
  Object? _toldLine;
  Future<void> _saving = Future.value();
  Item._(this.id, {this.file, this.torrent, this.media, this.want = false});

  bool get isTorrent => torrent != null;

  String get status {
    if (file != null) return file!.status.name;
    if (media != null) return media!.status.name;
    return switch (torrent!.state) {
      TorrentState.stopped => 'paused',
      final s => s.name,
    };
  }
}

/// Everything behind the app: the list of downloads and torrents, which of them run, over which
/// networks and how fast.
class Core {
  static const checkUrl = 'http://connectivitycheck.gstatic.com/generate_204';

  final String dir;
  Settings settings;
  final items = <Item>[];
  List<Feed> feeds = [];
  Limits rule = const Limits(0, 0);
  final _ts = ClientSettings();
  TorrentClient? _client;
  String torrentProblem = '';

  List<Network> all = [], usable = [];
  Map<String, String> offline = {};
  String? vpn;
  bool warpUp = false;
  String _checkedFor = '';
  int _checkedAt = 0;

  DateTime Function() clock = DateTime.now;
  Future<List<Network>> Function() list = listNetworks;
  Future<String?> Function(Network n) checkOnline = _online;
  Future<bool> Function(Settings s) warpAnswers = _warpAnswers;
  void Function()? onChange;

  /// For tests: a last word on how the torrent side is set up.
  void Function(ClientSettings s)? tuneTorrents;

  Timer? _timer, _netTimer, _feedTimer;
  bool _stepping = false, _again = false, _looking = false, _closed = false, _feeding = false, _watching = false;
  final awake = Awake();
  PortMap? _map;
  Lsd? _lsd;
  int _mapped = 0, _toldAt = 0;
  int busy = 0;
  Network? _proxy;
  String _proxyFor = '', proxyProblem = '';
  (int, int?) _free = (0, null);
  final _random = Random.secure();

  Core._(this.dir, this.settings);

  late final journal = Journal(dir)..clock = (() => clock());
  int _jottedAt = 0;

  Limiter get down => _ts.down;
  Limiter get up => _ts.up;
  String _path(String name) => '$dir${Platform.pathSeparator}$name';
  String _itemPath(String id) => _path('items${Platform.pathSeparator}$id.json');

  /// [prepare] runs before anything starts, for tests that put their own networks in.
  static Future<Core> open(String dir, String downloads, {void Function(Core c)? prepare}) async {
    Directory(dir).createSync(recursive: true);
    var s = Settings(downloads);
    final saved = readJson('$dir${Platform.pathSeparator}settings.json');
    if (saved is Map<String, dynamic>) {
      try {
        final read = Settings.fromJson(saved, downloads);
        if (read.check() == null) s = read;
      } catch (_) {
        // settings that cannot be read give way to the usual ones
      }
    }
    final c = Core._(dir, s);
    prepare?.call(c);
    await c._begin();
    return c;
  }

  Future<void> _begin() async {
    _applyTorrentSettings();
    await _lookAtNetworks(force: true);
    final f = readJson(_path('feeds.json'));
    if (f is List) {
      feeds = [
        for (final m in f)
          if (m is Map) Feed.fromJson(m.cast()),
      ];
    }
    final q = readJson(_path('queue.json'));
    final torrents = <String, Torrent>{};
    if (Directory(_path('torrents')).existsSync() && Directory(_path('torrents')).listSync().isNotEmpty) {
      final k = await _torrents();
      if (k != null) {
        for (final t in await k.restore(start: false)) {
          torrents[hex(t.hash)] = t;
        }
      }
    }
    for (final x in q is List ? q : const []) {
      if (x is! Map) continue;
      final id = '${x['id']}', want = x['want'] == true;
      if (x['kind'] == 'torrent') {
        final t = torrents.remove(id);
        if (t != null) items.add(Item._(id, torrent: t, want: want));
        continue;
      }
      final m = readJson(_itemPath(id));
      if (m is! Map<String, dynamic> || m['id'] != id) continue;
      late final Item it;
      try {
        it = x['kind'] == 'media'
            ? Item._(id, media: Media.fromJson(_env(() => it), program, m), want: want)
            : Item._(id, file: Download.fromJson(_env(() => it), m), want: want);
      } catch (_) {
        continue;
      }
      items.add(it);
    }
    // torrents that were saved but never made it into the list file
    for (final t in torrents.values) {
      items.add(Item._(hex(t.hash), torrent: t));
    }
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _step());
    _netTimer = Timer.periodic(const Duration(seconds: 3), (_) => _lookAtNetworks());
    _feedTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      _watchFeeds();
      _watchFolder();
    });
    // what the entries said before this start is in the journal already
    for (final it in items) {
      it._toldLine = (it.file?.log ?? it.media?.log)?.lastOrNull ?? it.torrent?.log.lastOrNull;
    }
    journal.note(
      'Started on ${Platform.operatingSystem} ${Platform.operatingSystemVersion} with ${items.length} in the list. ${_networkWords()}',
    );
    unawaited(_readPolicy());
    await _step();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    measure?.stop();
    _jot();
    journal
      ..note('Closed')
      ..flush();
    _timer?.cancel();
    _netTimer?.cancel();
    _feedTimer?.cancel();
    awake.set(false);
    await _stepDone.catchError((_) {});
    await Future.wait([?_map?.close(), ?_lsd?.close()]);
    await Future.wait([
      for (final it in items)
        if (it.file != null) it.file!.pause(),
      for (final it in items)
        if (it.media != null) it.media!.pause(),
    ]);
    final k = _client;
    if (k != null) {
      final nodes = k.dht?.saved ?? const <String>[];
      if (nodes.isNotEmpty) await writeJson(_path('dht.json'), nodes);
      await k.close();
    }
    await Future.wait([for (final it in items) it._saving]);
    await _saveQueue();
  }

  // --- saving ---

  void _write(Item it, Map<String, Object?> state) {
    it._saving = it._saving.then((_) async {
      if (it._gone) return;
      try {
        await writeJson(_itemPath(it.id), {...state, 'id': it.id});
      } on FileSystemException {
        // the next save may work
      }
    });
  }

  Future<void> _saveQueue() async {
    try {
      await writeJson(_path('queue.json'), [
        for (final it in items)
          {
            'id': it.id,
            'kind': it.isTorrent
                ? 'torrent'
                : it.media != null
                ? 'media'
                : 'file',
            'want': it.want,
          },
      ]);
    } on FileSystemException {
      // the next save may work
    }
  }

  DownloadEnv _env(Item Function() it) => DownloadEnv(
    networks: () => _networksFor(it()),
    limiter: down,
    save: (m) => _write(it(), m),
    config: () => DownloadConfig()
      ..conns = settings.conns
      ..minPart = settings.minPart
      ..partEnding = settings.partEnding
      ..keepTime = settings.keepTime
      ..stallAfter = Duration(seconds: settings.stallSeconds)
      ..giveUp = Duration(minutes: settings.giveUpMinutes)
      ..userAgent = settings.userAgent.isEmpty ? userAgent : settings.userAgent,
  );

  // --- torrents ---

  void _applyTorrentSettings() {
    _ts
      ..port = settings.port
      ..maxPeers = settings.maxPeers
      ..crypt = switch (settings.encryption) {
        'require' => Crypt.require,
        'off' => Crypt.off,
        _ => Crypt.prefer,
      }
      ..dht = settings.dht
      ..utp = settings.utp
      ..exchange = settings.exchange
      ..route = _torrentRoute;
    tuneTorrents?.call(_ts);
  }

  static final _noProxy = Network(
    'proxy',
    'Proxy',
    NetKind.other,
    proxy: Socks(PeerAddress(InternetAddress.loopbackIPv4, 1)),
  );

  bool _proxied(bool torrent) => settings.proxyOn && (torrent ? settings.proxyTorrents : settings.proxyDownloads);

  /// The proxy from the settings as a way out. A name is looked up once and kept.
  Future<void> _findProxy() async {
    final s = settings;
    if (!s.proxyOn) {
      _proxy = null;
      _proxyFor = proxyProblem = '';
      return;
    }
    final key = [s.proxyKind, s.proxyHost, s.proxyPort, s.proxyUser, s.proxyPassword].join('\n');
    if (key == _proxyFor && _proxy != null) return;
    try {
      var ip = InternetAddress.tryParse(s.proxyHost);
      if (ip == null) {
        final all = await InternetAddress.lookup(s.proxyHost).timeout(const Duration(seconds: 8));
        ip = all.where((a) => a.type == InternetAddressType.IPv4).firstOrNull ?? all.first;
      }
      _proxy = Network(
        'proxy',
        'Proxy ${s.proxyHost}',
        NetKind.other,
        proxy: Socks(
          PeerAddress(ip, s.proxyPort),
          user: s.proxyUser.isEmpty ? null : s.proxyUser,
          password: s.proxyUser.isEmpty ? null : s.proxyPassword,
          http: s.proxyKind == 'http',
        ),
      );
      proxyProblem = '';
    } catch (_) {
      if (key != _proxyFor) _proxy = null;
      proxyProblem = 'The proxy ${s.proxyHost} could not be found';
    }
    _proxyFor = key;
  }

  /// With "only", torrents go to WARP even when it is down: then they wait and nothing slips out.
  /// The same holds for a proxy that cannot be found.
  Network _torrentRoute() {
    if (_proxied(true)) return _proxy ?? _noProxy;
    final w = settings.warpTorrents, at = settings.warp;
    if (at != null && (w == Warp.only || w == Warp.always && warpUp)) return Network.warp(at);
    return Network.system;
  }

  bool get _torrentsMayRun => _proxied(true)
      ? _proxy != null
      : settings.warpTorrents == Warp.only
      ? warpUp
      : usable.isNotEmpty || warpUp && settings.warpTorrents == Warp.always;

  Future<TorrentClient?> _torrents() async {
    if (_client != null) return _client;
    try {
      final nodes = readJson(_path('dht.json'));
      final k = _client = await TorrentClient.start(
        _ts,
        _path('torrents'),
        nodes: nodes is List ? nodes.cast<String>() : const [],
      );
      k.onChange = (_) => _wake();
      torrentProblem = '';
      return k;
    } on SocketException catch (e) {
      torrentProblem = 'Torrents cannot start: ${e.osError?.message ?? e.message}';
      return null;
    }
  }

  /// Asking the router for the port and telling the local network only happen when torrents go
  /// out the plain way: not through a proxy, not next to a VPN, and never in tests on one machine.
  bool get _plainWay =>
      _client != null &&
      _ts.on == null &&
      _torrentRoute().proxy == null &&
      (vpn == null || settings.aroundVpn) &&
      usable.isNotEmpty;

  void _reachOut(int now) {
    final k = _client, plain = _plainWay;
    if (plain && settings.forward && k != null) {
      if (_mapped != k.port) {
        _mapped = k.port;
        (_map ??= PortMap()..onChange = (() => onChange?.call())).open(k.port);
      }
    } else if (_mapped != 0) {
      _mapped = 0;
      _map?.close();
    }
    if (plain && settings.local && k != null) {
      if (_lsd == null) {
        _toldAt = now;
        Lsd.start(port: k.port, found: _foundNear).then((l) {
          if (_closed || _lsd != null) return l.close();
          _lsd = l;
        });
      } else if (_lsd!.port != k.port) {
        _lsd!.close();
        _lsd = null;
      } else if (now - _toldAt >= 60000 || _toldAt == 0) {
        _toldAt = now;
        _lsd!.announce([
          for (final it in items)
            if (it.torrent?.swarm != null && it.torrent!.info?.private != true) it.torrent!.hash,
        ]);
      }
    } else if (_lsd != null) {
      _lsd!.close();
      _lsd = null;
    }
  }

  void _foundNear(Uint8List hash, PeerAddress peer) {
    final t = items.where((i) => i.id == hex(hash)).firstOrNull?.torrent;
    if (t == null || t.info?.private == true || !_plainWay) return;
    t.swarm?.addPeers([peer], 'local network');
  }

  Future<void> _reopenTorrents() async {
    final old = _client;
    if (old == null) return;
    final mine = [
      for (final it in items)
        if (it.isTorrent) it,
    ];
    await old.close();
    _client = null;
    final k = await _torrents();
    final back = {for (final t in k == null ? const <Torrent>[] : await k.restore(start: false)) hex(t.hash): t};
    for (final it in mine) {
      final at = items.indexOf(it), t = back[it.id];
      if (at < 0) continue;
      if (t == null) {
        items.removeAt(at);
      } else {
        items[at] = Item._(it.id, torrent: t, want: it.want);
      }
    }
  }

  // --- networks ---

  static Future<String?> _online(Network n) async {
    HttpLine? line;
    try {
      final to = Uri.parse(checkUrl);
      line = await HttpLine.open(n, to, timeout: const Duration(seconds: 6));
      final a = await line.send('GET', to, {'User-Agent': userAgent}, timeout: const Duration(seconds: 6));
      return a.code == 204 ? null : 'This network wants you to sign in first';
    } catch (e) {
      return 'No internet on this network';
    } finally {
      line?.close();
    }
  }

  static Future<bool> _warpAnswers(Settings s) async {
    final at = s.warp;
    if (at == null) return false;
    Socket? c;
    try {
      c = await Socket.connect(at.ip, at.port, timeout: const Duration(milliseconds: 500));
      c.add([5, 1, 0]);
      final b = await c.first.timeout(const Duration(seconds: 1));
      return b.length == 2 && b[0] == 5 && b[1] == 0;
    } catch (_) {
      return false;
    } finally {
      c?.destroy();
    }
  }

  static String _names(List<Network> n) => n.map((x) => x.id).join('\n');

  /// Asks the networks to be looked at again now, after the app heard of a change.
  Future<void> networksChanged() => _lookAtNetworks(force: true);

  Future<void> _lookAtNetworks({bool force = false}) async {
    if (_looking || _closed) return;
    _looking = true;
    try {
      final List<Network> found;
      try {
        found = await list();
      } catch (_) {
        return;
      }
      final s = settings, before = _names(usable), warpBefore = warpUp;
      final u = usable_(found, s);
      var allowed = u.networks;
      var down = offline;
      if (allowed.length > 1) {
        final now = ticks();
        if (force || _names(allowed) != _checkedFor || now - _checkedAt > 60000) {
          final answers = await Future.wait([for (final n in allowed) checkOnline(n)]);
          down = {
            for (var i = 0; i < allowed.length; i++)
              if (answers[i] != null) allowed[i].id: answers[i]!,
          };
          _checkedFor = _names(allowed);
          _checkedAt = now;
        }
        final up = [
          for (final n in allowed)
            if (!down.containsKey(n.id) || s.trustedNetworks.contains(n.id)) n,
        ];
        // when the check itself cannot get out, it says nothing about the networks
        if (up.isNotEmpty) allowed = up;
      } else {
        down = {};
      }
      if (allowed.length == 1 && allowed.first.isDefault) allowed = const [Network.system];
      final warp = await warpAnswers(s);
      final proxyBefore = _proxy;
      await _findProxy();
      if (_closed) return;
      all = found;
      usable = allowed;
      vpn = u.vpn;
      offline = down;
      warpUp = warp;
      if (_names(allowed) != before || warp != warpBefore || !identical(_proxy, proxyBefore)) {
        if (_timer != null) journal.note('The networks changed. ${_networkWords()}');
        for (final it in items) {
          if (it._retryAt != 0) it._retryAt = 1;
        }
        _wake();
      }
    } finally {
      _looking = false;
    }
  }

  /// The networks of the system that the settings let us use.
  static ({List<Network> networks, String? vpn}) usable_(List<Network> found, Settings s) {
    final u = net.usable(found, aroundVpn: s.aroundVpn);
    var allowed = [
      for (final n in u.networks)
        if (!s.offNetworks.contains(n.id) && (s.metered || !n.metered)) n,
    ];
    if (!s.combine && allowed.length > 1) allowed = [allowed.first];
    return (networks: allowed, vpn: u.vpn);
  }

  List<Network> _networksFor(Item it) {
    if (it.isTorrent) return _torrentsMayRun ? [_torrentRoute()] : const [];
    return _downloadNetworks(tryWarp: it._tryWarp);
  }

  List<Network> _downloadNetworks({bool tryWarp = false}) {
    if (_proxied(false)) return _proxy == null ? const [] : [_proxy!];
    final at = settings.warp;
    final warp = at == null ? null : Network.warp(at);
    switch (settings.warpDownloads) {
      case Warp.only:
        return warpUp && warp != null ? [warp] : const [];
      case Warp.always:
        if (warpUp && warp != null) return [warp];
      case Warp.fallback:
        if (tryWarp && warpUp && warp != null) return [...usable, warp];
    }
    return usable;
  }

  String _whyNoNetwork(Item it) {
    if (_proxied(it.isTorrent)) return 'proxy';
    if ((it.isTorrent ? settings.warpTorrents : settings.warpDownloads) == Warp.only) return 'warp';
    if (!settings.metered && all.any((n) => n.metered)) return 'metered';
    return 'network';
  }

  // --- speed test ---

  Measure? measure;

  /// For tests: somewhere else to measure against.
  Uri? measureServer;

  /// Measures the networks downloads go over, each alone and then all at once. The result fills in
  /// under `speedTest` in [state] while it runs.
  void startSpeedTest({bool upload = true}) {
    if (measure?.running == true) return;
    final nets = _downloadNetworks();
    if (nets.isEmpty) throw const Refused('No network is usable right now');
    final m = measure = Measure(nets, server: measureServer, upload: upload, onChange: () => onChange?.call());
    journal.note('Speed test over ${nets.map((n) => n.name).join(', ')}');
    unawaited(
      m.run().whenComplete(() {
        journal.note(
          'Speed test: ${[for (final r in m.rows) '${r.name} ${r.error ?? '${((r.down ?? 0) * 8 / 1e6).toStringAsFixed(1)} down, ${((r.up ?? 0) * 8 / 1e6).toStringAsFixed(1)} up Mbit/s'}'].join('; ')}',
        );
      }),
    );
  }

  void stopSpeedTest() => measure?.stop();

  // --- the journal ---

  String _networkWords() => [
    usable.isEmpty ? 'No network is usable' : 'In use: ${usable.map((n) => n.name).join(', ')}',
    if (all.length > usable.length) 'seen: ${all.map((n) => '${n.name}${n.metered ? ' (metered)' : ''}').join(', ')}',
    if (offline.isNotEmpty) 'without internet: ${offline.entries.map((e) => '${e.key} (${e.value})').join(', ')}',
    if (vpn != null) 'VPN: $vpn',
    if (warpUp) 'WARP answers',
    if (proxyProblem.isNotEmpty) 'proxy: $proxyProblem',
  ].join('. ');

  String _label(Item it) {
    final name = '${row(it)['name']}';
    return '[${it.id.length > 6 ? it.id.substring(0, 6) : it.id}] ${name.length > 60 ? '${name.substring(0, 60)}...' : name}';
  }

  /// Writes down what changed since the last look: states, new lines of each entry's own log,
  /// downloads that get nothing, and stretches in which the program did not run at all.
  void _jot() {
    final wall = clock().millisecondsSinceEpoch;
    if (_jottedAt != 0 && wall - _jottedAt > 20000) {
      journal.note('Nothing ran for ${(wall - _jottedAt) ~/ 1000} s: the machine slept or the program was held up');
    }
    _jottedAt = wall;
    for (final it in items) {
      final t = it.torrent;
      final fault = it.file?.fault?.text ?? it.media?.fault?.text ?? t?.failure;
      final state = [
        it.status,
        if (it.want) 'wanted',
        if (it.waiting.isNotEmpty) 'waits for ${it.waiting}',
        ?fault,
      ].join(', ');
      final lines = [
        for (final e in it.file?.log ?? it.media?.log ?? const <Event>[]) (e as Object, '${e.level}: ${e.text}'),
        for (final e in t?.log ?? const <LogLine>[]) (e as Object, '${e.level}: ${e.text}'),
      ];
      final from = lines.indexWhere((l) => identical(l.$1, it._toldLine)) + 1;
      if (state == it._told && from == lines.length && !it.want) continue;
      final label = _label(it);
      for (final l in lines.skip(from)) {
        journal.note('$label: ${l.$2}');
      }
      if (lines.isNotEmpty) it._toldLine = lines.last.$1;
      if (state != it._told) {
        final got = it.file?.got ?? it.media?.got ?? t!.got, size = it.file?.size ?? t?.size ?? -1;
        journal.note('$label is now $state, $got of ${size < 0 ? 'an unknown number of' : size} bytes');
        it._told = state;
      }
      final got = it.file?.got ?? it.media?.got ?? t!.got;
      final running = it.want && it.waiting.isEmpty && _counts(it) && it.status != 'checking';
      if (!running || got != it._gotSeen) {
        if (it._quiet && running) journal.note('$label gets data again');
        it
          .._quiet = false
          .._gotSeen = got
          .._gotAt = wall;
      } else if (!it._quiet && wall - it._gotAt > 60000) {
        it._quiet = true;
        journal.note('$label got nothing for a minute, with ${row(it)['conns']} connections');
      }
    }
  }

  /// The journal with what is known about this machine in front of it, for sending to whoever
  /// looks into a problem.
  String report({String app = ''}) {
    final out = StringBuffer()
      ..writeln('OpenFetch report, ${clock()}')
      ..writeln(app.isEmpty ? 'Version not known' : app)
      ..writeln(
        '${Platform.operatingSystem} ${Platform.operatingSystemVersion}, ${Platform.numberOfProcessors} processors',
      )
      ..writeln(_networkWords())
      ..writeln('${items.length} in the list, $busy running')
      ..writeln(torrentProblem.isEmpty ? 'Torrents: port ${_client?.port ?? 'not open'}' : 'Torrents: $torrentProblem');
    if (keepsBoth != null) out.writeln('Windows ${keepsBoth! ? 'is told to keep' : 'may drop'} Wi-Fi next to a cable');
    for (final it in items) {
      out.writeln('${_label(it)}: ${it._told}');
    }
    try {
      final trouble = File(_path('trouble.log'));
      if (trouble.existsSync()) {
        out
          ..writeln('\n--- errors nothing was prepared for ---')
          ..writeln(trouble.readAsStringSync());
      }
    } on FileSystemException {
      // then without them
    }
    out
      ..writeln('\n--- what happened ---')
      ..write(journal.read());
    return out.toString();
  }

  // --- the queue ---

  void _wake() {
    if (_closed) return;
    scheduleMicrotask(_step);
  }

  bool _counts(Item it) => !const {'seeding', 'done', 'paused', 'failed'}.contains(it.status);
  bool _finished(Item it) => it.torrent != null && it.torrent!.finishedAt != 0;

  Future<void> _step() {
    if (_closed) return Future.value();
    if (_stepping) {
      _again = true;
      return _stepDone;
    }
    return _stepDone = _oneStep();
  }

  Future<void> _stepDone = Future.value();

  Future<void> _oneStep() async {
    _stepping = true;
    try {
      final now = ticks();
      final lim = rule = settings.at(clock());
      down.rate = lim.down;
      up.rate = lim.up;
      final pause = <Item>[], ready = <Item>[], start = <Item>[], leave = <Item>[];
      var running = 0, changed = false;
      for (final it in items) {
        final st = it.status;
        it.waiting = '';
        if (it._trackers && it.torrent?.info != null) {
          it._trackers = false;
          if (!it.torrent!.info!.private) settings.trackers.forEach(it.torrent!.addTracker);
        }
        if (!it.want) continue;
        var hold = '';
        if (lim.paused) {
          hold = 'schedule';
        } else if (_networksFor(it).isEmpty) {
          hold = _whyNoNetwork(it);
        }
        switch (st) {
          case 'done':
            it.want = false;
            changed = true;
            if (it.isTorrent && settings.seedEnd == 'remove') leave.add(it);
          case 'failed':
            final f = it.file?.fault ?? it.media?.fault;
            if (f == null || f.code != Fault.network) {
              it.want = false;
              changed = true;
              continue;
            }
            if (it._retryAt == 0) it._retryAt = now + 60000;
            if (now < it._retryAt || hold.isNotEmpty) {
              it.waiting = 'retry';
              continue;
            }
            ready.add(it);
          case 'paused':
            it.waiting = hold;
            if (hold.isEmpty) ready.add(it);
          default:
            if (hold.isNotEmpty) {
              it.waiting = hold;
              pause.add(it);
              continue;
            }
            if (_counts(it) && ++running > settings.active) {
              running--;
              it.waiting = 'queue';
              pause.add(it);
              continue;
            }
            _watchProgress(it, now);
        }
      }
      for (final it in ready) {
        if (!_finished(it)) {
          if (running >= settings.active) {
            it.waiting = 'queue';
            continue;
          }
          running++;
        }
        it._retryAt = it._still = 0;
        it._lastGot = -1;
        start.add(it);
      }
      busy = running;
      _reachOut(now);
      if (!Platform.isAndroid) awake.set(settings.awake && running > 0);
      for (final it in leave) {
        unawaited(remove(it.id).catchError((_) {}));
      }
      if (changed) await _saveQueue();
      await Future.wait([for (final it in pause) it.file?.pause() ?? it.media?.pause() ?? it.torrent!.pause()]);
      for (final it in start) {
        if (it._gone || _closed) continue;
        if (it.file != null) {
          await it.file!.start();
        } else if (it.media != null) {
          await it.media!.start();
        } else {
          it.torrent!.start();
        }
      }
    } finally {
      _stepping = false;
    }
    _jot();
    onChange?.call();
    if (_again) {
      _again = false;
      _wake();
    }
  }

  /// A download that gets nothing for a while may try WARP, when the settings allow that.
  void _watchProgress(Item it, int now) {
    final got = it.file?.got ?? it.media?.got;
    if (got == null) return;
    if (got != it._lastGot || it._still == 0) {
      it._lastGot = got;
      it._still = now;
    } else if (now - it._still > 12000) {
      it._tryWarp = true;
    }
  }

  // --- what the user does ---

  Item item(String id) =>
      items.firstWhere((i) => i.id == id, orElse: () => throw const Refused('This is not in the list any more'));
  Download _file(String id) => item(id).file ?? (throw const Refused('This only works for plain downloads'));
  Torrent _torrent(String id) => item(id).torrent ?? (throw const Refused('This is not a torrent'));

  static Uri checkLink(String link) {
    final u = Uri.tryParse(link.trim());
    if (u == null || !const {'http', 'https'}.contains(u.scheme) || u.host.isEmpty) {
      throw const Refused('This is not a link');
    }
    return u;
  }

  String _newId() => hex(Uint8List.fromList([for (var i = 0; i < 6; i++) _random.nextInt(256)]));

  String _folder(String name) {
    final f = settings.folders[kindOf(name)] ?? '';
    return f.isEmpty ? settings.dir : f;
  }

  Future<Uint8List> _fetch(
    String link, {
    Map<String, String>? headers,
    int most = 20 << 20,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final to = checkLink(link);
    Object? last;
    final probe = Item._('');
    for (final n in [
      ..._networksFor(probe),
      if (!_proxied(false) && settings.warpDownloads == Warp.fallback && warpUp && settings.warp != null)
        Network.warp(settings.warp!),
    ]) {
      try {
        final r = await fetch(n, to, headers: headers ?? const {}, most: most, timeout: timeout);
        if (r.code != 200) throw Refused('The server answered ${r.code}');
        return r.body;
      } catch (e) {
        last = e;
      }
    }
    throw last ?? const Refused('No network has internet');
  }

  Future<String> add(AddRequest a) async {
    final text = a.url.trim();
    if (a.torrent != null || text.toLowerCase().startsWith('magnet:')) return _addTorrent(a);
    final to = checkLink(text);
    if (to.path.toLowerCase().endsWith('.torrent')) {
      try {
        final b = await _fetch(text, headers: a.headers);
        Source.file(b);
        a.torrent = b;
        return await _addTorrent(a);
      } catch (_) {
        // not a torrent after all: then it is a file like any other
      }
    }
    for (final m in a.mirrors) {
      checkLink(m);
    }
    if (a.dir.isNotEmpty && !File(a.dir).isAbsolute) throw const Refused('The folder needs a full path');
    if (a.media != null) return _addMedia(a, to);
    if (!a.again) {
      final old = items.where((i) => i.file != null && i.file!.url == to && i.status != 'done').firstOrNull;
      if (old != null) throw Twice(old.id);
    }
    final guess = a.name.isNotEmpty ? a.name : (to.pathSegments.isEmpty ? '' : to.pathSegments.last);
    late final Item it;
    final d =
        Download(
            _env(() => it),
            id: _newId(),
            url: to,
            dir: a.dir.isNotEmpty ? a.dir : _folder(guess),
            headers: a.headers,
          )
          ..asName = a.name.trim().isEmpty ? '' : cleanName(a.name)
          ..mirrors.addAll(a.mirrors.map(checkLink))
          ..conns = a.conns.clamp(0, 64)
          ..checksum = a.checksum.trim().isEmpty ? null : a.checksum.trim();
    d.own.rate = max(0, a.limit);
    it = Item._(d.id, file: d, want: !a.later);
    items.add(it);
    _write(it, d.toJson());
    await _saveQueue();
    _wake();
    return it.id;
  }

  Future<String> _addMedia(AddRequest a, Uri to) async {
    final m = a.media!;
    final how = '${m['how']}', choice = '${m['choice'] ?? ''}';
    if (!const {Media.hls, Media.dash, Media.tool}.contains(how) || choice.isEmpty) {
      throw const Refused('Choose what to fetch first');
    }
    if (how != Media.tool) checkLink(choice);
    final sound = m['sound'] as String?;
    if (sound != null) checkLink(sound);
    if (!a.again) {
      final old = items
          .where((i) => i.media != null && i.media!.page == to && i.media!.choice == choice && i.status != 'done')
          .firstOrNull;
      if (old != null) throw Twice(old.id);
    }
    final title = '${m['title'] ?? ''}'.trim();
    var name = cleanName(a.name.trim().isNotEmpty ? a.name.trim() : (title.isNotEmpty ? title : to.host));
    final audio = m['audioOnly'] == true;
    if (kindOf(name) != (audio ? 'music' : 'video')) name = '$name.${audio ? 'm4a' : 'mp4'}';
    late final Item it;
    final id = _newId();
    final d = Media(
      _env(() => it),
      program,
      page: to,
      how: how,
      choice: choice,
      sound: sound,
      dir: a.dir.isNotEmpty ? a.dir : _folder(name),
      name: name,
      title: title,
      site: '${m['site'] ?? ''}',
      picture: m['picture'] as String?,
      headers: a.headers,
      extras: how != Media.tool
          ? const []
          : [
              if (m['subs'] == true) ...['--write-subs', '--sub-langs', 'en.*,-live_chat'],
              if (m['subs'] == true && program('ffmpeg') != null) ...['--convert-subs', 'srt', '--embed-subs'],
              if (m['sponsor'] == true && program('ffmpeg') != null) ...['--sponsorblock-remove', 'sponsor'],
            ],
    );
    d.own.rate = max(0, a.limit);
    it = Item._(id, media: d, want: !a.later);
    items.add(it);
    _write(it, {...d.toJson(), 'id': id});
    await _saveQueue();
    _wake();
    return id;
  }

  // --- helper programs ---

  final _programs = <String, (int, String?)>{};

  /// Tests say here which helper programs there are.
  String? Function(String name)? findTool;

  /// Where a helper program such as yt-dlp or ffmpeg is. Phones cannot run them.
  String? program(String name) {
    if (findTool != null) return findTool!(name);
    if (Platform.isAndroid || Platform.isIOS) return null;
    if (_programs[name] case (final until, final path) when until > ticks()) return path;
    final tools = '$dir${Platform.pathSeparator}tools';
    final path = findProgram(name, extra: [tools, '$tools${Platform.pathSeparator}ffmpeg-build']);
    _programs[name] = (ticks() + 30000, path);
    return path;
  }

  // --- updates of the app itself ---

  late final updates = Updates(
    _path('updates'),
    (link, {most = 1 << 20, timeout = const Duration(seconds: 30)}) => _fetch(link, most: most, timeout: timeout),
  );

  /// The newest release: its version and the size of each kind of package.
  Future<Map<String, Object?>> checkUpdate() => _updating(updates.check);

  /// Fetches the newest release's package for this system, checked against the signed list.
  Future<String> getUpdate(String kind) => _updating(() => updates.fetch(kind));

  Future<T> _updating<T>(Future<T> Function() what) async {
    try {
      return await what();
    } on UpdateProblem catch (e) {
      throw Refused(e.text);
    } catch (e) {
      throw Refused('The update could not be fetched: ${_words(e)}');
    }
  }

  // --- Windows and its habit of dropping Wi-Fi when a cable goes in ---

  /// Tests put a stand-in for Windows here.
  BothNetworks? windows = Platform.isWindows ? BothNetworks() : null;

  /// Whether Windows is told to keep every network. Null where the question does not come up.
  bool? keepsBoth;

  Future<void> _readPolicy() async {
    final w = windows;
    if (w == null) return;
    keepsBoth = await w.read();
  }

  /// Tells Windows to keep Wi-Fi next to a cable, or to go back to its own way. Windows asks the
  /// user for administrator rights.
  Future<bool> keepBoth(bool on) async {
    final w = windows;
    if (w == null) throw const Refused('Only Windows drops one network for another');
    try {
      await w.set(on);
    } on PolicyProblem catch (e) {
      journal.note('Keeping both networks: ${e.text}');
      throw Refused(e.text);
    } finally {
      await _readPolicy();
    }
    journal.note(
      on ? 'Windows was told to keep Wi-Fi next to a cable' : 'Windows decides about Wi-Fi next to a cable again',
    );
    return keepsBoth == true;
  }

  /// Where yt-dlp is published by its makers, and where they publish ffmpeg for Windows and Linux.
  String toolSource = 'https://github.com/yt-dlp/yt-dlp/releases/latest/download';
  String ffmpegSource = 'https://github.com/yt-dlp/FFmpeg-Builds/releases/latest/download';

  /// The system helper programs are fetched for. Tests say another one here, and whether what
  /// came is started once to see that it runs.
  String toolSystem = Platform.operatingSystem;
  bool? triesTool;
  final _getting = <String, Future<String>>{};
  Download? _package;
  String _toolStep = '';
  bool _toolStopped = false;
  Completer<void>? _toolOver;

  /// Fetches yt-dlp or ffmpeg into the app's own folder, compares it with the published checksum,
  /// and says where it is. Nothing outside the app's folder is touched.
  Future<String> getTool(String name) async {
    if (name != 'yt-dlp' && name != 'ffmpeg') throw const Refused('Only yt-dlp and ffmpeg can be fetched from here');
    if (Platform.isAndroid || Platform.isIOS) throw Refused('Phones cannot run $name');
    return _getting[name] ??= (name == 'ffmpeg' ? _getFfmpeg() : _getTool()).whenComplete(() {
      _getting.remove(name);
    });
  }

  /// How far the fetching of ffmpeg is. Null when none is on its way.
  Map<String, Object?>? get toolState => _toolStep.isEmpty
      ? null
      : {
          'name': 'ffmpeg',
          'step': _toolStep,
          'got': _package?.got ?? 0,
          'size': _package?.size ?? -1,
          'speed': _package?.speed.rate ?? 0,
        };

  /// Gives up the fetching of ffmpeg and throws away what came so far.
  Future<void> stopTool() async {
    _toolStopped = true;
    await _package?.pause();
    if (_toolOver?.isCompleted == false) _toolOver!.complete();
  }

  /// The package of ffmpeg for a system, or null where its makers have none.
  static String? ffmpegPackage(String system, {required bool arm}) => switch (system) {
    'windows' => 'ffmpeg-master-latest-win${arm ? 'arm64' : '64'}-gpl-shared.zip',
    'linux' => 'ffmpeg-master-latest-linux${arm ? 'arm64' : '64'}-gpl.tar.xz',
    _ => null,
  };

  Future<String> _getFfmpeg() async {
    final file = ffmpegPackage(toolSystem, arm: Platform.version.contains('arm64'));
    if (file == null) {
      throw const Refused(
        'The makers of yt-dlp publish ffmpeg for Windows and Linux only. On a Mac, Homebrew has it: brew install ffmpeg',
      );
    }
    final sep = Platform.pathSeparator;
    final folder = Directory('$dir${sep}tools'), fresh = Directory('${folder.path}${sep}ffmpeg-new');
    final exe = toolSystem == 'windows' ? '.exe' : '';
    _toolStopped = false;
    _toolStep = 'Asking for the checksum';
    Download? d;
    void clear() {
      for (final f in folder.existsSync() ? folder.listSync() : const <FileSystemEntity>[]) {
        final name = f.path.split(sep).last;
        try {
          if (name.startsWith('ffmpeg-master-') || name == 'ffmpeg-new' || name == 'ffmpeg-old') {
            f.deleteSync(recursive: true);
          }
        } on FileSystemException {
          // in the way next time as well, and said then
        }
      }
    }

    try {
      final String want;
      try {
        final sums = utf8.decode(await _fetch('$ffmpegSource/checksums.sha256', most: 1 << 20), allowMalformed: true);
        want = sums
            .split('\n')
            .map((l) => l.trim().split(RegExp(r'\s+')))
            .firstWhere((p) => p.length == 2 && p[1] == file, orElse: () => const [''])[0]
            .toLowerCase();
      } catch (e) {
        throw Refused('ffmpeg could not be fetched: ${_words(e)}');
      }
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(want)) {
        throw Refused('The list of checksums does not name $file. Nothing was fetched.');
      }
      if (_toolStopped) throw const Refused('Stopped');
      folder.createSync(recursive: true);
      clear();
      final probe = Item._('');
      final over = _toolOver = Completer<void>();
      d = _package =
          Download(
              DownloadEnv(
                networks: () => _networksFor(probe),
                config: _env(() => probe).config,
                limiter: down,
                save: (_) {},
              ),
              id: 'ffmpeg',
              url: Uri.parse('$ffmpegSource/$file'),
              dir: folder.path,
            )
            ..asName = file
            ..checksum = 'sha256:$want';
      d.onChange = () {
        final s = d!.status;
        if (s == DownloadStatus.checking) _toolStep = 'Comparing the checksum';
        if (over.isCompleted || s == DownloadStatus.running || s == DownloadStatus.checking) return;
        over.complete();
      };
      _toolStep = 'Fetching';
      await d.start();
      await over.future;
      if (_toolStopped) throw const Refused('Stopped');
      if (d.status != DownloadStatus.done) {
        final f = d.fault;
        throw Refused(
          f?.code == Fault.checksum
              ? 'What came is not what was published: the checksum is different. Nothing was kept.'
              : 'ffmpeg could not be fetched: ${f?.text ?? 'it stopped'}',
        );
      }
      _toolStep = 'Unpacking';
      fresh.createSync();
      if (file.endsWith('.zip')) {
        await _unzipFfmpeg(d.path, fresh.path);
      } else {
        await _untarFfmpeg(d.path, fresh.path);
      }
      if (!File('${fresh.path}${sep}ffmpeg$exe').existsSync()) {
        throw const Refused('The package came whole, but there is no ffmpeg in it. Nothing was kept.');
      }
      if (triesTool ?? toolSystem == Platform.operatingSystem) {
        final String said;
        try {
          final r = await Process.run('${fresh.path}${sep}ffmpeg$exe', const ['-version']);
          said = r.exitCode == 0 ? '' : '${r.stderr}'.trim().split('\n').last;
        } on ProcessException catch (e) {
          throw Refused('ffmpeg was fetched, but does not start on this machine: ${e.message}. Nothing was kept.');
        }
        if (said.isNotEmpty) {
          throw Refused('ffmpeg was fetched, but does not run on this machine: $said. Nothing was kept.');
        }
      }
      final place = Directory('${folder.path}${sep}ffmpeg-build'), old = Directory('${folder.path}${sep}ffmpeg-old');
      try {
        if (place.existsSync()) place.renameSync(old.path);
        fresh.renameSync(place.path);
      } on FileSystemException catch (e) {
        throw Refused('The ffmpeg that is there could not be replaced, it may be at work. ${diskProblem(e)}');
      }
      _programs.clear();
      journal.note('ffmpeg was fetched into ${place.path}');
      return '${place.path}${sep}ffmpeg$exe';
    } on Refused catch (e) {
      if (e.text != 'Stopped') journal.note('Fetching ffmpeg: ${e.text}');
      rethrow;
    } on FileSystemException catch (e) {
      journal.note('Fetching ffmpeg: ${diskProblem(e)}');
      throw Refused(diskProblem(e));
    } finally {
      try {
        await d?.delete(file: true);
      } catch (_) {
        // cleared below all the same
      }
      _package = null;
      _toolStep = '';
      clear();
    }
  }

  Future<void> _unzipFfmpeg(String from, String to) async {
    final Zip z;
    try {
      z = await Zip.open(from);
    } on ZipProblem catch (e) {
      throw Refused('The package could not be unpacked: ${e.text}');
    }
    try {
      for (final e in z.entries) {
        final m = RegExp(r'^(?!\.)[^/\\]+/bin/([^/\\]+\.(?:exe|dll))$', caseSensitive: false).firstMatch(e.name);
        if (m == null || m[1]!.toLowerCase() == 'ffplay.exe') continue;
        await z.write(e, '$to${Platform.pathSeparator}${m[1]}');
      }
    } on ZipProblem catch (e) {
      throw Refused('The package could not be unpacked: ${e.text}');
    } finally {
      await z.close();
    }
  }

  /// The Linux package is a tar packed with xz, which the system's own tar opens.
  Future<void> _untarFfmpeg(String from, String to) async {
    Future<String> tar(List<String> args) async {
      final ProcessResult r;
      try {
        r = await Process.run('tar', args);
      } on ProcessException {
        throw const Refused('The package could not be unpacked: there is no tar on this machine');
      }
      if (r.exitCode != 0) {
        final why = '${r.stderr}'.trim().split('\n').where((l) => l.trim().isNotEmpty).firstOrNull ?? 'no reason given';
        throw Refused('The package could not be unpacked. tar said: $why');
      }
      return '${r.stdout}';
    }

    final inside = (await tar(['-tf', from]))
        .split('\n')
        .map((l) => l.trim())
        .where((l) => RegExp(r'^[^/]+/bin/ff(mpeg|probe)$').hasMatch(l) && !l.contains('..'))
        .toList();
    if (inside.isEmpty) return;
    await tar(['-xf', from, '-C', to, ...inside]);
    for (final name in inside) {
      final f = File('$to/$name');
      await f.rename('$to/${name.split('/').last}');
    }
    Directory('$to/${inside.first.split('/').first}').deleteSync(recursive: true);
    await Process.run('chmod', ['755', for (final name in inside) '$to/${name.split('/').last}']);
  }

  Future<String> _getTool() async {
    final arm = Platform.version.contains('arm64');
    final file = Platform.isWindows
        ? (arm ? 'yt-dlp_arm64.exe' : 'yt-dlp.exe')
        : Platform.isMacOS
        ? 'yt-dlp_macos'
        : (arm ? 'yt-dlp_linux_aarch64' : 'yt-dlp_linux');
    final Uint8List body;
    final String sums;
    try {
      sums = utf8.decode(await _fetch('$toolSource/SHA2-256SUMS', most: 1 << 20), allowMalformed: true);
      body = await _fetch('$toolSource/$file', most: 200 << 20, timeout: const Duration(minutes: 10));
    } catch (e) {
      throw Refused('yt-dlp could not be fetched: ${_words(e)}');
    }
    final sum = hex((Hasher.of('sha256')!..add(body)).close());
    final listed = sums
        .split('\n')
        .map((l) => l.trim().split(RegExp(r'\s+')))
        .where((p) => p.length == 2 && p[1] == file);
    if (listed.isEmpty || listed.first[0].toLowerCase() != sum) {
      throw const Refused('What came is not what yt-dlp published: the checksum is different. Nothing was kept.');
    }
    final folder = Directory('$dir${Platform.pathSeparator}tools')..createSync(recursive: true);
    final path = '${folder.path}${Platform.pathSeparator}yt-dlp${Platform.isWindows ? '.exe' : ''}';
    try {
      final tmp = File('$path.new');
      await tmp.writeAsBytes(body, flush: true);
      if (!Platform.isWindows) await Process.run('chmod', ['755', tmp.path]);
      await tmp.rename(path);
    } on FileSystemException catch (e) {
      throw Refused(_words(e));
    }
    _programs.clear();
    return path;
  }

  /// Asks yt-dlp what is behind a link. Null when it is not there or knows nothing.
  Future<Told?> _tell(Uri to, Map<String, String>? headers) async {
    final exe = program('yt-dlp');
    if (exe == null) return null;
    final nets = _networksFor(Item._(''));
    if (nets.isEmpty) return null;
    final net = nets.first, proxy = net.proxy, deno = program('deno');
    Process? p;
    try {
      p = await Process.start(exe, [
        '-J',
        '--flat-playlist',
        '--no-warnings',
        '--ignore-config',
        '--no-update',
        '--socket-timeout',
        '15',
        if (deno != null) ...['--js-runtimes', 'deno:$deno'],
        if (proxy != null) ...[
          '--proxy',
          proxy.url,
        ] else if (!net.isDefault && net.addresses.isNotEmpty) ...[
          '--source-address',
          net.addresses.first.address,
        ],
        for (final e in (headers ?? const <String, String>{}).entries) ...['--add-headers', '${e.key}:${e.value}'],
        to.toString(),
      ]);
      final out = p.stdout.transform(utf8.decoder).join();
      unawaited(p.stderr.drain<void>().catchError((_) {}));
      final code = await p.exitCode.timeout(const Duration(seconds: 60));
      if (code != 0) return null;
      return readTold(await out, canJoin: program('ffmpeg') != null);
    } catch (_) {
      p?.kill();
      return null;
    }
  }

  static String _quality(Variant v) => v.height > 0
      ? '${v.height}p${v.frames > 31 ? ' ${v.frames.round()}' : ''}'
      : v.bandwidth > 0
      ? '${(v.bandwidth / 1000).round()} kbit/s'
      : 'The stream';

  /// The qualities of a DASH list. Sound comes as a list of its own there, so the best one that
  /// is not protected goes with every picture.
  List<Map<String, Object?>> _dashChoices(String text, Uri at) {
    final m = readMpd(text, at);
    final video = [...m.video.where((r) => !r.protected)], audio = [...m.audio.where((r) => !r.protected)];
    if (video.isEmpty && audio.isEmpty) {
      throw const StreamProblem('This stream is protected and cannot be fetched');
    }
    if (m.live) throw const StreamProblem('This is a live stream. It can be fetched once it has ended.');
    String link(Rep r) => at.replace(fragment: Uri.encodeComponent(r.id)).toString();
    String rate(Rep r) => r.bandwidth > 0 ? '${(r.bandwidth / 1e6).toStringAsFixed(1)} Mbit/s' : '';
    final seen = <String>{};
    return [
      for (final r in video)
        if (seen.add('${r.height} ${r.mime}'))
          {
            'id': link(r),
            'how': Media.dash,
            'label': r.height > 0 ? '${r.height}p${r.frames > 31 ? ' ${r.frames.round()}' : ''}' : 'Picture',
            'note': [rate(r), if (r.mime.contains('webm')) 'WebM'].where((s) => s.isNotEmpty).join(', '),
            'size': -1,
            'height': r.height,
            'audioOnly': false,
            'sound': audio.isEmpty
                ? null
                : link(
                    audio.where((a) => a.mime.contains('webm') == r.mime.contains('webm')).firstOrNull ?? audio.first,
                  ),
          },
      if (audio.isNotEmpty)
        {
          'id': link(audio.first),
          'how': Media.dash,
          'label': 'Sound only',
          'note': rate(audio.first),
          'size': -1,
          'height': 0,
          'audioOnly': true,
        },
    ];
  }

  /// The qualities of a stream as things to choose from, the best first.
  Future<List<Map<String, Object?>>> _streamChoices(Uri at, Map<String, String>? headers) async {
    final text = utf8.decode(await _fetch(at.toString(), headers: headers, most: 4 << 20), allowMalformed: true);
    if (at.path.toLowerCase().endsWith('.mpd') || text.contains('<MPD')) return _dashChoices(text, at);
    if (!isMaster(text)) {
      final p = readPlaylist(text, at);
      return [
        {
          'id': at.toString(),
          'how': Media.hls,
          'label': 'The stream',
          'note': p.ended ? _minutes(p.seconds) : 'live, still running',
          'size': -1,
          'height': 0,
          'audioOnly': false,
        },
      ];
    }
    final m = readMaster(text, at);
    final list = [...m.variants]
      ..sort((a, b) => b.height != a.height ? b.height - a.height : b.bandwidth - a.bandwidth);
    final seen = <String>{};
    return [
      for (final v in list)
        if (seen.add(_quality(v)))
          {
            'id': v.url.toString(),
            'how': Media.hls,
            'label': _quality(v),
            'note': v.bandwidth > 0 ? '${(v.bandwidth / 1e6).toStringAsFixed(1)} Mbit/s' : '',
            'size': -1,
            'height': v.height,
            'audioOnly': v.audioOnly,
            'sound':
                (m.audio.where((t) => t.group == v.audio && t.usual && t.url != null).firstOrNull ??
                        m.audio.where((t) => t.group == v.audio && t.url != null).firstOrNull)
                    ?.url
                    .toString(),
          },
    ];
  }

  static String _minutes(double seconds) {
    final s = seconds.round();
    return s >= 3600 ? '${s ~/ 3600} h ${s % 3600 ~/ 60} min' : '${s ~/ 60} min ${s % 60} s';
  }

  /// What can be fetched from a page or a stream list, or null when it is a file like any other.
  Future<Map<String, Object?>?> _inspectMedia(Uri to, Probed p, Map<String, String>? headers) async {
    Map<String, Object?> answer(
      String title,
      String via,
      List<Map<String, Object?>> choices, {
      Told? told,
      String? picture,
    }) {
      final name = cleanName(title.isEmpty ? to.host : title);
      return {
        'kind': 'media',
        'via': via,
        'name': name,
        'title': title,
        'site': told?.site ?? p.at.host,
        'uploader': told?.uploader ?? '',
        'picture': told?.picture ?? picture,
        'seconds': told?.seconds ?? 0,
        'live': told?.live ?? false,
        'choices': choices,
        'entries': [
          for (final e in told?.entries ?? const <({String title, String url, double seconds})>[])
            {'title': e.title, 'url': e.url, 'seconds': e.seconds},
        ],
        'what': 'video',
        'dir': _folder('$name.mp4'),
        'tools': {'yt-dlp': program('yt-dlp') != null, 'ffmpeg': program('ffmpeg') != null},
      };
    }

    if (looksLikeStream(p.type, p.at) || looksLikeDash(p.type, p.at)) {
      try {
        final last = p.at.pathSegments.where((s) => s.isNotEmpty).toList();
        final title = last.length > 1 ? last[last.length - 2] : p.at.host;
        return answer(title, 'OpenFetch', await _streamChoices(p.at, headers));
      } on StreamProblem catch (e) {
        throw Refused(e.text);
      }
    }
    if (!looksLikePage(p.type)) return null;
    final asked = _tell(to, headers);
    PageFinds? finds;
    try {
      final html = utf8.decode(await _fetch(to.toString(), headers: headers, most: 6 << 20), allowMalformed: true);
      finds = lookThrough(html, p.at);
    } catch (_) {
      // the page could not be read a second time: then only yt-dlp can say something
    }
    final told = await asked;
    if (told != null &&
        !const {'generic', 'html5mediaembed'}.contains(told.site.toLowerCase()) &&
        (told.choices.isNotEmpty || told.entries.isNotEmpty)) {
      return answer(told.title, 'yt-dlp', [
        for (final c in told.choices) {...c.toJson(), 'how': Media.tool},
      ], told: told);
    }
    if (finds != null && !finds.isEmpty) {
      final choices = <Map<String, Object?>>[];
      final refer = {...?headers, 'Referer': to.toString()};
      for (final s in finds.streams.take(2)) {
        try {
          choices.addAll(await _streamChoices(s, refer));
          break;
        } catch (_) {
          // a list that cannot be read is not offered
        }
      }
      for (final f in finds.files.take(6)) {
        choices.add({
          'id': f.toString(),
          'how': 'file',
          'label': 'File ${f.pathSegments.last}',
          'note': f.host,
          'size': -1,
          'height': 0,
          'audioOnly': kindOf(f.pathSegments.last) == 'music',
        });
      }
      if (choices.isNotEmpty) return answer(finds.title, 'OpenFetch', choices, picture: finds.picture);
    }
    if (told != null && told.choices.isNotEmpty) {
      return answer(told.title, 'yt-dlp', [
        for (final c in told.choices) {...c.toJson(), 'how': Media.tool},
      ], told: told);
    }
    return null;
  }

  Future<String> _addTorrent(AddRequest a) async {
    final Source s;
    try {
      s = a.torrent != null ? Source.file(a.torrent!) : Source.magnet(a.url.trim());
    } on FormatException catch (e) {
      throw Refused(e.message);
    }
    final id = hex(s.hash);
    final old = items.where((i) => i.id == id).firstOrNull;
    final k = await _torrents();
    if (k == null) throw Refused(torrentProblem);
    if (a.dir.isNotEmpty && !File(a.dir).isAbsolute) throw const Refused('The folder needs a full path');
    await _endPeek(id);
    final t = k.add(
      s,
      a.dir.isNotEmpty
          ? a.dir
          : (settings.folders['torrents'] ?? '').isNotEmpty
          ? settings.folders['torrents']!
          : settings.dir,
      start: false,
    );
    if (old != null) {
      // its trackers were added to the one that is there
      if (!a.again) throw Twice(id);
      return id;
    }
    t
      ..ratioLimit = settings.ratio > 0 ? settings.ratio : null
      ..seedFor = settings.seedMinutes > 0 ? Duration(minutes: settings.seedMinutes) : null;
    if (a.torrent != null && a.url.trim().toLowerCase().startsWith('magnet:')) {
      // the file came out of this magnet: what the magnet knows about where to find peers still counts
      try {
        final m = Source.magnet(a.url.trim());
        if (hex(m.hash) == id) {
          m.trackers.expand((l) => l).forEach(t.addTracker);
          t.peers.addAll(m.peers.where((p) => !t.peers.contains(p)));
        }
      } on FormatException {
        // then the file alone has to do
      }
    }
    if (a.files != null) t.choose(a.files!);
    // for a magnet this waits until its details say whether it is private
    if (s.info != null && !s.info!.private) settings.trackers.forEach(t.addTracker);
    if (a.ordered) t.setOrdered(true);
    if (a.limit > 0) t.setLimits(down: a.limit);
    await t.save();
    items.add(Item._(id, torrent: t, want: !a.later).._trackers = s.info == null);
    await _saveQueue();
    _wake();
    return id;
  }

  final _peeks = <String, Torrent>{};

  Future<void> _endPeek(String id) async {
    final t = _peeks.remove(id), k = _client;
    if (t == null) return;
    await t.pause();
    if (k != null && identical(k.torrents[id], t)) k.torrents.remove(id);
  }

  /// Asks peers what is inside a magnet, without adding it. The answer is a torrent file, so that
  /// adding it afterwards does not have to ask again. It waits for as long as it takes, until
  /// [stopMagnetInfo] or the adding of the same magnet ends it.
  Future<Map<String, Object?>> magnetInfo(String text) async {
    final Source s;
    try {
      s = Source.magnet(text.trim());
    } on FormatException catch (e) {
      throw Refused(e.message);
    }
    final id = hex(s.hash);
    Map<String, Object?> answer(TorrentInfo i) {
      final b = BytesBuilder()..add(utf8.encode('d'));
      if (s.trackers.isNotEmpty) {
        b
          ..add(utf8.encode('13:announce-list'))
          ..add(Bencode.encode(s.trackers));
      }
      b
        ..add(utf8.encode('4:info'))
        ..add(i.raw);
      if (s.webSeeds.isNotEmpty) {
        b
          ..add(utf8.encode('8:url-list'))
          ..add(Bencode.encode(s.webSeeds));
      }
      b.add(utf8.encode('e'));
      return {
        'hash': id,
        'name': i.name,
        'size': i.size,
        'files': [
          for (final f in i.files)
            if (!f.padding) {'path': f.path.join('/'), 'size': f.size},
        ],
        'torrent': base64.encode(b.takeBytes()),
      };
    }

    final here = items.where((i) => i.id == id).firstOrNull?.torrent;
    if (here != null) {
      if (here.info == null) throw const Refused('This is in the list already and still getting its details');
      return answer(here.info!);
    }
    final k = await _torrents();
    if (k == null) throw Refused(torrentProblem);
    await _endPeek(id);
    final t = k.add(s, Directory.systemTemp.path, start: false, listOnly: true);
    _peeks[id] = t;
    t.start();
    try {
      while (t.info == null) {
        if (_closed || !identical(_peeks[id], t)) throw const Refused('Stopped');
        if (t.failure != null) throw Refused(t.failure!);
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      return answer(t.info!);
    } finally {
      if (identical(_peeks[id], t)) await _endPeek(id);
    }
  }

  /// How the asking is going, for the window that waits for it.
  Map<String, Object?> magnetState(String text) {
    try {
      final t = _peeks[hex(Source.magnet(text.trim()).hash)], s = t?.swarm;
      if (t == null) return const {};
      return {
        'found': s?.known.length ?? 0,
        'connected': s?.peers.where((p) => p.hello != null).length ?? 0,
        'trackers': t.trackers?.all.where((x) => x.state == 'working').length ?? 0,
      };
    } on FormatException {
      return const {};
    }
  }

  Future<void> stopMagnetInfo(String text) async {
    try {
      await _endPeek(hex(Source.magnet(text.trim()).hash));
    } on FormatException {
      // nothing was asked for it then
    }
  }

  /// Looks at a link, a magnet or a torrent file before anything is added.
  Future<Map<String, Object?>> inspect({String text = '', Uint8List? torrent, Map<String, String>? headers}) async {
    text = text.trim();
    Map<String, Object?> ofTorrent(Source s, {Uint8List? raw}) => {
      'kind': 'torrent',
      'name': s.info?.name ?? s.name ?? hex(s.hash),
      'size': s.info?.size ?? -1,
      'hash': hex(s.hash),
      'files': [
        for (final f in s.info?.files ?? const <TorrentFile>[])
          if (!f.padding) {'path': f.path.join('/'), 'size': f.size},
      ],
      'torrent': raw == null ? null : base64.encode(raw),
      'dir': (settings.folders['torrents'] ?? '').isNotEmpty ? settings.folders['torrents'] : settings.dir,
      'id': items.where((i) => i.id == hex(s.hash)).firstOrNull?.id,
    };
    try {
      if (torrent != null) return ofTorrent(Source.file(torrent), raw: torrent);
      if (text.toLowerCase().startsWith('magnet:')) return ofTorrent(Source.magnet(text));
    } on FormatException catch (e) {
      throw Refused(e.message);
    }
    final to = checkLink(text);
    if (to.path.toLowerCase().endsWith('.torrent')) {
      try {
        final b = await _fetch(text, headers: headers);
        return ofTorrent(Source.file(b), raw: b);
      } catch (_) {
        // a file like any other
      }
    }
    final probe = Item._('');
    final env = DownloadEnv(networks: () => _networksFor(probe), config: _env(() => probe).config, save: (_) {});
    final Probed p;
    try {
      p = await Download.probe(env, text, headers: headers);
    } catch (e) {
      throw Refused(_words(e));
    }
    final media = await _inspectMedia(to, p, headers);
    if (media != null) return media;
    return {
      'kind': 'file',
      'page': looksLikePage(p.type),
      'tools': {'yt-dlp': program('yt-dlp') != null},
      'name': p.name,
      'size': p.size,
      'resumable': p.resumable,
      'type': p.type,
      'what': kindOf(p.name),
      'host': p.at.host,
      'dir': _folder(p.name),
      'id': items.where((i) => i.file != null && i.file!.url == to && i.status != 'done').firstOrNull?.id,
    };
  }

  static String _words(Object e) {
    if (e is SocketException) return e.osError?.message ?? e.message;
    if (e is HandshakeException) return 'The secure connection could not be made';
    if (e is TimeoutException) return 'No answer';
    final s = '$e';
    return s.startsWith('Exception: ') ? s.substring(11) : s;
  }

  Future<void> want(String id, bool run) async {
    final it = item(id);
    it.want = run;
    it._retryAt = it._still = 0;
    it._tryWarp = false;
    if (run) {
      final f = it.file;
      if (f != null && f.status == DownloadStatus.failed) {
        // asking again is what the user means by start
        f
          ..status = DownloadStatus.paused
          ..fault = null;
      }
      final m = it.media;
      if (m != null && m.status == DownloadStatus.failed) {
        m
          ..status = DownloadStatus.paused
          ..fault = null;
      }
      final t = it.torrent;
      if (t != null && (t.failure != null || t.reachedLimit)) {
        t
          ..failure = null
          ..reachedLimit = false;
      }
    } else {
      await (it.file?.pause() ?? it.media?.pause() ?? it.torrent!.pause());
      it.waiting = '';
    }
    await _saveQueue();
    _wake();
  }

  Future<void> wantAll(bool run) async {
    for (final it in items.toList()) {
      if (it.status == 'done' || it.want == run && run) continue;
      await want(it.id, run);
    }
  }

  Future<void> restart(String id) async {
    final it = item(id);
    final f = _file(id);
    await f.pause();
    it.want = true;
    await _saveQueue();
    await f.restart();
    _wake();
  }

  Future<Relinked> relink(String id, String link, {bool force = false}) async {
    checkLink(link);
    try {
      return await _file(id).relink(link, force: force);
    } on StateError catch (e) {
      throw Refused(e.message);
    } on FormatException catch (e) {
      throw Refused(e.message);
    } finally {
      _wake();
    }
  }

  Future<void> remove(String id, {bool files = false}) async {
    final gone = items.where((i) => i.id == id).firstOrNull;
    if (gone != null) journal.note('${_label(gone)} was removed${files ? ', with its files' : ''}');
    final it = item(id);
    it
      ..want = false
      .._gone = true;
    items.remove(it);
    await _saveQueue();
    if (it.file != null || it.media != null) {
      await (it.file?.delete(file: files) ?? it.media!.delete(file: files));
      await it._saving;
      try {
        File(_itemPath(id)).deleteSync();
      } on FileSystemException {
        // never saved
      }
    } else {
      await _client?.remove(it.torrent!, files: files);
    }
    _wake();
  }

  Future<void> move(String id, int to) async {
    final it = item(id);
    items
      ..remove(it)
      ..insert(to.clamp(0, items.length), it);
    await _saveQueue();
    _wake();
  }

  void setLimit(String id, {int? down, int? up}) {
    final it = item(id);
    if (it.file != null) {
      if (down != null) it.file!.setLimit(max(0, down));
    } else if (it.media != null) {
      if (down != null) it.media!.setLimit(max(0, down));
    } else {
      it.torrent!.setLimits(down: down == null ? null : max(0, down), up: up == null ? null : max(0, up));
    }
  }

  void setConnections(String id, int n) => _file(id).setConnections(n.clamp(0, 64));

  void setChecksum(String id, String sum) {
    final f = _file(id);
    f.checksum = sum.trim().isEmpty ? null : sum.trim();
    _write(item(id), f.toJson());
  }

  /// Ties a download to one network, or lets it use all of them again.
  void setNetwork(String id, String? network) {
    final f = _file(id);
    f.network = network;
    _write(item(id), f.toJson());
  }

  Future<void> addMirror(String id, String link) async {
    final f = _file(id), to = checkLink(link);
    if (!f.mirrors.contains(to)) f.mirrors.add(to);
    _write(item(id), f.toJson());
  }

  void chooseFiles(String id, List<int> want) {
    final t = _torrent(id);
    if (t.info == null) throw const Refused('The list of files is not here yet');
    if (want.length != t.info!.files.length || want.any((w) => w < Want.skip || w > Want.high)) {
      throw const Refused('This choice does not fit the files');
    }
    t.choose(want);
    _wake();
  }

  void setOrdered(String id, bool on) => _torrent(id).setOrdered(on);
  Future<void> recheck(String id) => _torrent(id).recheck();
  void setSeeding(String id, {double? ratio, int? minutes}) {
    final t = _torrent(id);
    t
      ..ratioLimit = ratio == null || ratio <= 0 ? null : ratio
      ..seedFor = minutes == null || minutes <= 0 ? null : Duration(minutes: minutes);
    unawaited(t.save());
  }

  /// A peer the user knows of, as address:port.
  void addPeer(String id, String address) {
    final a = PeerAddress.parse(address.trim());
    if (a == null) throw const Refused('A peer looks like 203.0.113.5:6881');
    final t = _torrent(id);
    if (!t.peers.contains('$a')) t.peers.add('$a');
    t.swarm?.addPeers([a], 'added by hand');
  }

  void addTracker(String id, String url) {
    final u = Uri.tryParse(url.trim());
    if (u == null || !const {'http', 'https', 'udp'}.contains(u.scheme) || u.host.isEmpty) {
      throw const Refused('This is not a tracker address');
    }
    _torrent(id).addTracker(url.trim());
  }

  create.Making? making;

  /// Makes a torrent file from a file or a folder. With [seed] it joins the list and is offered
  /// to others from where it lies.
  Future<Map<String, Object?>> makeTorrent(
    String path, {
    List<String> trackers = const [],
    List<String> webSeeds = const [],
    bool private = false,
    int pieceSize = 0,
    String comment = '',
    bool seed = false,
  }) async {
    if (making != null) throw const Refused('One torrent is being made already');
    if (!File(path).isAbsolute) throw const Refused('Choose a file or a folder');
    final m = making = create.Making();
    try {
      final b = await create.makeTorrent(
        path,
        trackers: trackers,
        webSeeds: webSeeds,
        private: private,
        pieceSize: pieceSize,
        comment: comment,
        making: m,
      );
      String? id;
      if (seed) {
        final clean = path.replaceFirst(RegExp(r'[/\\]+$'), '');
        try {
          id = await add(AddRequest(torrent: b, dir: File(clean).parent.path));
        } on Twice catch (e) {
          id = e.id;
        }
      }
      return {'torrent': b, 'id': id};
    } on FormatException catch (e) {
      throw Refused(e.message);
    } on StateError {
      throw const Refused('Stopped');
    } finally {
      making = null;
      onChange?.call();
    }
  }

  String magnet(String id) {
    final t = _torrent(id);
    return 'magnet:?xt=urn:btih:${hex(t.hash)}${t.name == null ? '' : '&dn=${Uri.encodeQueryComponent(t.name!)}'}'
        '${t.trackerUrls.map((u) => '&tr=${Uri.encodeQueryComponent(u)}').join()}';
  }

  /// Another folder, another name, or both. A torrent keeps its name.
  Future<void> relocate(String id, {String? dir, String? name}) async {
    final it = item(id);
    if (dir != null && !File(dir).isAbsolute) throw const Refused('The folder needs a full path');
    if (name != null && cleanName(name.trim()).isEmpty || name?.trim() == '') throw const Refused('A name is needed');
    String? as(String old) {
      if (name == null) return null;
      final fresh = cleanName(name.trim());
      return splitName(fresh).$2.isEmpty ? '$fresh${splitName(old).$2}' : fresh;
    }

    try {
      if (it.torrent != null) {
        if (name != null) throw const Refused('A torrent keeps the name it came with');
        if (dir != null) await it.torrent!.moveTo(dir);
      } else if (it.file != null) {
        await it.file!.moveTo(to: dir, as: as(it.file!.name));
      } else {
        await it.media!.moveTo(to: dir, as: as(it.media!.name));
      }
    } on FileSystemException catch (e) {
      throw Refused('This could not be moved: ${e.osError?.message ?? e.message}');
    }
    _wake();
  }

  /// The settings, the feeds and the list as one thing to keep somewhere. Finished entries and
  /// what is on the disk are not part of it.
  Map<String, Object?> backup() => {
    'openfetch': 1,
    'made': clock().millisecondsSinceEpoch,
    'settings': settings.toJson(),
    'feeds': [for (final f in feeds) f.toJson()],
    'list': [
      for (final it in items)
        if (it.status != 'done')
          if (it.torrent != null)
            {'url': magnet(it.id), 'dir': it.torrent!.dir, 'want': it.want}
          else if (it.file != null)
            {
              'url': it.file!.url.toString(),
              'name': it.file!.asName.isNotEmpty ? it.file!.asName : it.file!.name,
              'dir': it.file!.dir,
              'headers': it.file!.headers,
              'mirrors': [for (final m in it.file!.mirrors) '$m'],
              'checksum': it.file!.checksum,
              'want': it.want,
            }
          else
            {
              'url': it.media!.page.toString(),
              'name': it.media!.name,
              'dir': it.media!.dir,
              'headers': it.media!.headers,
              'want': it.want,
              'media': {
                'how': it.media!.how,
                'choice': it.media!.choice,
                'sound': it.media!.sound,
                'title': it.media!.title,
                'site': it.media!.site,
                'picture': it.media!.picture,
                'audioOnly': kindOf(it.media!.name) == 'music',
              },
            },
    ],
  };

  /// Takes a backup in. Entries come back paused; what is in the list already is left alone.
  Future<Map<String, Object?>> restore(Map<String, Object?> b, {bool settings = true, bool list = true}) async {
    if (b['openfetch'] != 1) throw const Refused('This is not a backup made by OpenFetch');
    var added = 0, skipped = 0;
    String? note;
    if (settings && b['settings'] is Map) {
      final s = Settings.fromJson((b['settings'] as Map).cast(), this.settings.dir);
      // folders of another machine mean nothing here
      bool usable(String d) => d.isNotEmpty && File(d).isAbsolute && Directory(d).existsSync();
      if (!usable(s.dir)) s.dir = this.settings.dir;
      s.folders.removeWhere((_, d) => !usable(d));
      if (!usable(s.watchDir)) s.watchDir = '';
      final problem = s.check();
      if (problem == null) {
        await setSettings(s);
      } else {
        note = 'The settings were left alone: $problem';
      }
      if (b['feeds'] is List) {
        try {
          final known = {for (final f in feeds) f.url};
          await setFeeds([
            ...feeds,
            for (final f in b['feeds'] as List)
              if (f is Map && !known.contains(f['url'])) Feed.fromJson(f.cast()),
          ]);
        } on Refused catch (e) {
          note ??= 'The feeds were left alone: ${e.text}';
        }
      }
    }
    for (final x in list && b['list'] is List ? b['list'] as List : const []) {
      if (x is! Map) continue;
      try {
        final a = AddRequest.fromJson(x.cast())..later = true;
        if (a.dir.isNotEmpty && !Directory(a.dir).existsSync()) a.dir = '';
        await add(a);
        added++;
      } catch (_) {
        skipped++;
      }
    }
    return {'added': added, 'skipped': skipped, 'note': note};
  }

  /// Torrent files that turn up in the watched folder are added, then marked so they are not
  /// taken twice.
  Future<void> _watchFolder() async {
    final d = settings.watchDir;
    if (d.isEmpty || _watching || _closed) return;
    _watching = true;
    try {
      final now = DateTime.now();
      await for (final f in Directory(d).list()) {
        if (f is! File || !f.path.toLowerCase().endsWith('.torrent')) continue;
        // one that is still being written is looked at next time
        if (now.difference(f.lastModifiedSync()).inSeconds < 2) continue;
        var mark = 'added';
        try {
          await add(AddRequest(torrent: await f.readAsBytes()));
        } on Twice {
          // then it is here already
        } catch (_) {
          mark = 'bad';
        }
        await renameFile(f.path, '${f.path}.$mark');
      }
    } on FileSystemException {
      // the folder is gone or locked: the next look may work
    } finally {
      _watching = false;
    }
  }

  /// A torrent's file for a player, also while it is coming in.
  Stream<Uint8List> read(String id, int file, {int start = 0, int? end}) =>
      _torrent(id).read(file, start: start, end: end);

  Future<void> setSettings(Settings s) async {
    final problem = s.check();
    if (problem != null) throw Refused(problem);
    final old = settings;
    settings = s;
    await writeJson(_path('settings.json'), s.toJson());
    _applyTorrentSettings();
    if (old.port != s.port ||
        old.encryption != s.encryption ||
        old.dht != s.dht ||
        old.utp != s.utp ||
        old.maxPeers != s.maxPeers ||
        old.exchange != s.exchange) {
      await _reopenTorrents();
    }
    await _lookAtNetworks(force: true);
    _wake();
  }

  // --- feeds ---

  Future<void> setFeeds(List<Feed> fresh) async {
    for (var i = 0; i < fresh.length; i++) {
      final f = fresh[i];
      checkLink(f.url);
      if (fresh.take(i).any((o) => o.url == f.url)) throw const Refused('This feed is in the list twice');
      for (final r in f.rules) {
        final problem = r.check();
        if (problem != null) throw Refused(problem);
      }
    }
    for (final f in fresh) {
      f
        ..minutes = max(5, f.minutes)
        ..checked = 0
        ..error = ''
        ..seen = []
        ..items = null;
      final o = feeds.where((o) => o.url == f.url).firstOrNull;
      if (o == null) continue;
      f
        ..seen = o.seen
        ..items = o.items;
      if (o.rules.length == f.rules.length &&
          [for (var i = 0; i < f.rules.length; i++) f.rules[i].sameAs(o.rules[i])].every((x) => x)) {
        f
          ..checked = o.checked
          ..error = o.error;
      }
    }
    feeds = fresh;
    await writeJson(_path('feeds.json'), [for (final f in feeds) f.toJson()]);
  }

  Future<void> _watchFeeds() async {
    if (_feeding || _closed) return;
    _feeding = true;
    try {
      final now = clock().millisecondsSinceEpoch;
      for (final f in feeds.toList()) {
        if (f.on && now - f.checked >= f.minutes * 60000) await checkFeed(f.url);
      }
    } catch (_) {
      // the feed keeps its own error
    } finally {
      _feeding = false;
    }
  }

  /// Fetches a feed and adds what its rules ask for. The first look only remembers what is there:
  /// a new feed must not bring its whole past with it.
  Future<String?> checkFeed(String url) async {
    Object? problem;
    ({String title, List<FeedItem> items})? got;
    try {
      got = parseFeed(await _fetch(url));
    } catch (e) {
      problem = e;
    }
    final f = feeds.where((f) => f.url == url).firstOrNull;
    if (f == null) throw const Refused('This feed is not in the list any more');
    f
      ..checked = clock().millisecondsSinceEpoch
      ..error = '';
    final wanted = <AddRequest>[];
    if (got == null) {
      f.error = problem is FormatException ? problem.message : _words(problem!);
    } else {
      final first = f.items == null;
      if (f.name.isEmpty) f.name = got.title;
      final seen = [...f.seen];
      for (final it in got.items) {
        if (seen.contains(it.id)) {
          it.added = f.items?.any((o) => o.id == it.id && o.added) ?? false;
          continue;
        }
        seen.add(it.id);
        if (first) continue;
        final r = f.rules.where((r) => r.matches(it.title)).firstOrNull;
        if (r == null) continue;
        wanted.add(AddRequest(url: it.link, dir: r.dir));
        it.added = true;
      }
      f
        ..items = got.items
        ..seen = seen.sublist(max(0, seen.length - 2000));
    }
    await writeJson(_path('feeds.json'), [for (final f in feeds) f.toJson()]);
    for (final a in wanted) {
      try {
        await add(a);
      } catch (_) {
        // in the list already, or nothing that can be fetched
      }
    }
    onChange?.call();
    return f.error.isEmpty ? null : f.error;
  }

  // --- what the app shows ---

  Map<String, Object?> state() => {
    'rows': [for (final it in items) row(it)],
    'down': items.fold<int>(0, (n, it) => n + _speed(it)),
    'up': items.fold<int>(0, (n, it) => n + (it.torrent?.swarm?.up.rate ?? 0)),
    'slow': rule.slow,
    'busy': busy,
    'free': _freeNow(),
    'proxy': proxyProblem.isEmpty ? null : proxyProblem,
    'making': making == null ? null : {'done': making!.done, 'total': making!.total},
    'forward': _mapped == 0 ? '' : _map?.state ?? '',
    'outside': _mapped == 0 ? null : _map?.outside?.address,
    'limitDown': rule.down,
    'limitUp': rule.up,
    'rule': rule.rule,
    'held': rule.paused,
    'networks': [
      for (final n in all)
        {
          'id': n.id,
          'name': n.name,
          'kind': n.kind.name,
          'metered': n.metered,
          'default': n.isDefault,
          'addresses': [for (final a in n.addresses) a.address],
          'used': usable.any((u) => u.id == n.id) || n.isDefault && usable.any((u) => u.id == 'system'),
          'error': offline[n.id],
        },
    ],
    'vpn': vpn,
    'warp': warpUp,
    'speedTest': measure?.toJson(),
    'port': _client?.port,
    'nodes': _client?.dht?.size ?? 0,
    'problem': torrentProblem.isEmpty ? null : torrentProblem,
    'tools': {
      for (final n in const ['yt-dlp', 'ffmpeg', 'deno']) n: program(n),
    },
    'fetchable': [
      if (!Platform.isAndroid && !Platform.isIOS) ...[
        'yt-dlp',
        if (ffmpegPackage(toolSystem, arm: false) != null) 'ffmpeg',
      ],
    ],
    'tool': toolState,
    'keepsBoth': keepsBoth,
  };

  int? _freeNow() {
    if (_free.$1 > ticks()) return _free.$2;
    _free = (ticks() + 5000, freeSpace(settings.dir));
    return _free.$2;
  }

  int _speed(Item it) {
    final f = it.file;
    if (f != null) return f.status == DownloadStatus.running ? f.speed.rate : 0;
    final m = it.media;
    if (m != null) return m.status == DownloadStatus.running ? m.speed.rate : 0;
    return it.torrent!.swarm?.down.rate ?? 0;
  }

  Map<String, Object?> row(Item it) {
    final f = it.file, speed = _speed(it);
    if (f != null) {
      final left = f.size < 0 ? -1 : f.size - f.got;
      return {
        'id': it.id,
        'kind': 'file',
        'type': kindOf(f.name),
        'name': f.name.isNotEmpty ? f.name : (f.asName.isNotEmpty ? f.asName : f.url.toString()),
        'status': it.status,
        'want': it.want,
        'waiting': it.waiting,
        'fault': f.fault?.toJson(),
        'size': f.size,
        'got': f.got,
        'speed': speed,
        'up': 0,
        'eta': left < 0 || speed <= 0 ? -1 : left ~/ speed,
        'conns': f.connections.length,
        'step': f.step,
        'resumable': f.resumable || !f.known,
        'host': (f.finalUrl ?? f.url).host,
        'dir': f.dir,
        'path': f.path,
        'added': f.added,
        'finished': f.finished,
      };
    }
    final m = it.media;
    if (m != null) {
      final left = m.size < 0 ? -1 : m.size - m.got;
      return {
        'id': it.id,
        'kind': 'media',
        'type': kindOf(m.name),
        'name': m.title.isNotEmpty && m.status != DownloadStatus.done ? m.title : m.name,
        'status': it.status,
        'want': it.want,
        'waiting': it.waiting,
        'fault': m.fault?.toJson(),
        'size': m.size,
        'got': m.got,
        'speed': speed,
        'up': 0,
        'eta': left < 0 || speed <= 0 ? -1 : left ~/ speed,
        'conns': m.workers.length,
        'resumable': true,
        'host': m.site.isNotEmpty ? m.site : m.page.host,
        'dir': m.dir,
        'path': m.path ?? '${m.dir}${Platform.pathSeparator}${m.name}',
        'added': m.added,
        'finished': m.finished,
        'step': m.step,
      };
    }
    final t = it.torrent!;
    final wanted = _wantedSize(t), left = wanted - min(wanted, t.got);
    return {
      'id': it.id,
      'kind': 'torrent',
      'type': t.info != null && t.info!.files.length == 1 ? kindOf(t.info!.name) : 'folder',
      'name': t.name ?? it.id,
      'status': it.status,
      'want': it.want,
      'waiting': it.waiting,
      'fault': t.failure == null ? null : {'code': 'torrent', 'text': t.failure},
      'size': t.info == null ? -1 : t.size,
      'got': t.got,
      'speed': speed,
      'up': t.swarm?.up.rate ?? 0,
      'eta': t.info == null || speed <= 0 || left <= 0 ? -1 : left ~/ speed,
      'conns': t.swarm?.peers.length ?? 0,
      'resumable': true,
      'host': '',
      'dir': t.dir,
      'path': t.info == null ? t.dir : '${t.dir}${Platform.pathSeparator}${t.info!.name}',
      'added': t.added,
      'finished': t.finishedAt,
      'ratio': t.ratio,
      'uploaded': t.uploaded,
      'ordered': t.ordered,
    };
  }

  int _wantedSize(Torrent t) {
    final i = t.info, w = t.want;
    if (i == null) return 0;
    if (w == null) return i.size;
    var n = 0;
    for (var f = 0; f < i.files.length; f++) {
      if (f < w.length && w[f] != Want.skip && !i.files[f].padding) n += i.files[f].size;
    }
    return n;
  }

  /// How much of each file is here, counted in whole pieces.
  static List<int> fileProgress(TorrentInfo i, Bits? have) {
    final out = <int>[];
    for (final f in i.files) {
      if (have == null || f.size == 0) {
        out.add(0);
        continue;
      }
      var n = 0;
      final first = f.offset ~/ i.pieceSize, last = (f.offset + f.size - 1) ~/ i.pieceSize;
      for (var p = first; p <= last; p++) {
        if (!have[p]) continue;
        final from = max(f.offset, p * i.pieceSize), to = min(f.offset + f.size, p * i.pieceSize + i.sizeOf(p));
        n += to - from;
      }
      out.add(n);
    }
    return out;
  }

  /// Everything there is to know about one entry.
  Map<String, Object?> detail(String id) {
    final it = item(id), f = it.file, m = it.media;
    if (m != null) {
      return {
        ...row(it),
        'url': m.page.toString(),
        'how': m.how,
        'choice': m.choice,
        'title': m.title,
        'file': m.name,
        'picture': m.picture,
        'pieces': m.pieces,
        'piecesDone': m.piecesDone,
        'limit': m.own.rate,
        'activeMs': m.activeMs,
        'workers': [
          for (final w in m.workers) {...w},
        ],
        'log': [for (final e in m.log) e.toJson()],
      };
    }
    if (f != null) {
      return {
        ...row(it),
        'url': f.url.toString(),
        'finalUrl': f.finalUrl?.toString(),
        'mirrors': [for (final m in f.mirrors) '$m'],
        'etag': f.etag,
        'modified': f.modified,
        'contentType': f.type,
        'checksum': f.checksum,
        'limit': f.own.rate,
        'connsWanted': f.conns,
        'network': f.network,
        'activeMs': f.toJson()['active'],
        'parts': [
          for (final (a, b) in f.done.list) [a, b],
        ],
        'connections': [
          for (final c in f.connections)
            {
              'n': c.number,
              'network': c.network.name,
              'host': c.host,
              'state': c.state,
              'from': c.from,
              'at': c.at,
              'to': c.to,
              'speed': c.speed.rate,
              'lookup': c.journey?.lookup,
              'connect': c.journey?.connect,
              'tls': c.journey?.tls,
              'answer': c.journey?.answer,
              'local': c.journey?.local,
              'remote': c.journey?.remote,
              'protocol': c.journey?.protocol,
              'certificate': c.journey?.certificate,
            },
        ],
        'networks': [for (final n in _networksFor(it)) n.name],
        'log': [for (final e in f.log) e.toJson()],
      };
    }
    final t = it.torrent!, i = t.info, s = t.swarm;
    final progress = i == null ? const <int>[] : fileProgress(i, t.have);
    return {
      ...row(it),
      'hash': it.id,
      'pieces': i?.pieces ?? 0,
      'pieceSize': i?.pieceSize ?? 0,
      'have': t.have == null ? null : base64.encode(t.have!.bytes),
      'private': i?.private ?? false,
      'downloaded': t.downloaded,
      'wasted': t.wasted,
      'limitDown': t.downLimit,
      'limitUp': t.upLimit,
      'ratioLimit': t.ratioLimit,
      'seedMinutes': t.seedFor?.inMinutes,
      'seededMs': t.seededMs,
      'route': _torrentRoute().name,
      'files': [
        if (i != null)
          for (var n = 0; n < i.files.length; n++)
            {
              'index': n,
              'path': i.files[n].path.join('/'),
              'size': i.files[n].size,
              'got': progress[n],
              'want': t.want == null || n >= t.want!.length ? Want.normal : t.want![n],
              'padding': i.files[n].padding,
            },
      ],
      'peers': [
        if (s != null)
          for (final p in s.peers)
            {
              'address': p.name,
              'client': p.client,
              'kind': p.link.kind,
              'incoming': p.incoming,
              'state': p.state,
              'down': p.down.rate,
              'up': p.up.rate,
              'gotFrom': p.down.total,
              'gaveTo': p.up.total,
              'has': p.has == null || i == null ? null : p.has!.count / max(1, i.pieces),
            },
      ],
      'known': s?.known.length ?? 0,
      'trackers': [
        if (t.trackers != null)
          for (final k in t.trackers!.all)
            {
              'url': k.url.toString(),
              'state': k.state,
              'seeds': k.seeds,
              'leeches': k.leeches,
              'peers': k.peers,
              'next': k.next,
            }
        else
          for (final u in t.trackerUrls) {'url': u, 'state': 'waiting'},
      ],
      'webSeeds': [
        if (s != null)
          for (final w in s.webSeeds) {'url': w.url.toString(), 'state': w.state}
        else
          for (final u in t.webSeeds) {'url': u, 'state': 'waiting'},
      ],
      'log': [
        for (final e in t.log) {'at': e.at, 'level': e.level, 'text': e.text},
      ],
    };
  }
}
