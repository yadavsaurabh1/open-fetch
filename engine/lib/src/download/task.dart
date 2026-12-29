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
import '../files/hash.dart';
import '../files/names.dart';
import '../net/http.dart';
import '../net/network.dart';
import '../net/rate.dart';
import '../net/socks.dart';
import 'naming.dart';
import 'ranges.dart';

enum DownloadStatus { paused, running, checking, done, failed }

/// Why a download stopped. The code tells the app what to offer: a new link, starting over, and
/// so on.
class Fault {
  static const link = 'link', changed = 'changed', noResume = 'no_resume', network = 'network', cert = 'cert';
  static const diskFull = 'disk_full', disk = 'disk', missing = 'file_missing', checksum = 'checksum';
  final String code, text;
  const Fault(this.code, this.text);
  Map<String, String> toJson() => {'code': code, 'text': text};
  @override
  String toString() => '$code: $text';
}

class _Halt implements Exception {
  final Fault fault;
  const _Halt(this.fault);
}

class _Stopped implements Exception {
  const _Stopped();
}

class _Busy implements Exception {
  final int code;
  const _Busy(this.code);
  @override
  String toString() => 'The server answered $code';
}

class DownloadConfig {
  int conns = 8, minPart = 512 << 10;
  Duration stallAfter = const Duration(seconds: 20), giveUp = const Duration(minutes: 5);
  Duration backoff = const Duration(milliseconds: 500), saveEvery = const Duration(seconds: 5);
  String userAgent = 'OpenFetch/0.1';
  bool partEnding = true, keepTime = true;
}

class DownloadEnv {
  final List<Network> Function() networks;
  final Limiter limiter;
  final DownloadConfig Function() config;

  /// Called with what is needed to carry on after a restart, each time it is safe on the disk.
  final void Function(Map<String, Object?> state) save;
  DownloadEnv({required this.networks, required this.config, required this.save, Limiter? limiter})
    : limiter = limiter ?? Limiter();
}

class Event {
  final int at;
  final String level, text;
  const Event(this.at, this.level, this.text);
  Map<String, Object?> toJson() => {'at': at, 'level': level, 'text': text};
}

class _Source {
  final Uri url;
  Uri? last;
  final bool main;
  int size = -1;
  _Source(this.url, {this.main = false});
}

class _Part {
  int at, to;
  Connection? owner;
  _Part(this.at, this.to);
  int get left => to - at;
}

/// One connection of a download, for the user to look at.
class Connection {
  final int number;
  final Network network;
  final _Source _source;
  HttpLine? _line;
  _Part? _part;
  final speed = Meter();
  String state = 'connecting';
  int from = 0, lastData = ticks();
  bool _good = false, _stop = false, _fresh = true, _held = false;
  Connection._(this.number, this.network, this._source);

  Journey? get journey => _line?.journey;
  int get at => _part?.at ?? from;
  int get to => _part?.to ?? from;
  String get host => (_source.last ?? _source.url).host;
}

class Relinked {
  final int samples, matched;
  const Relinked(this.samples, this.matched);
}

class Probed {
  final String name;
  final int size;
  final bool resumable;
  final String? type;
  final Uri at;
  const Probed(this.name, this.size, this.resumable, this.type, this.at);
}

class _Run {
  RandomAccessFile? file;
  Future<void> writing = Future.value();
  final parts = <_Part>[];
  final connections = <Connection>[];
  final bad = <String, int>{}, netFails = <String, int>{};
  final over = Completer<Fault?>();
  Timer? timer;
  int cap = 1 << 30,
      numbers = 0,
      lastProgress = ticks(),
      lastSave = ticks(),
      startedAt = ticks(),
      retryAt = 0,
      fails = 0;
  bool stopped = false, settled = false, probing = false;
  String lastError = '';
  Future<void>? settling;
}

/// One file from the web, fetched over many connections and, when there are several, over many
/// networks. The file is made at its full size first and then filled.
class Download {
  static const _sample = 64 << 10;

  final DownloadEnv env;
  final String id;
  Uri url;
  Uri? finalUrl;
  final mirrors = <Uri>[];
  Map<String, String> headers;
  String dir, name = '';

  /// The name the user asked for. Empty leaves it to the server and the link.
  String asName = '';
  bool known = false, resumable = false;
  int size = -1, conns = 0, added = 0, finished = 0, activeMs = 0;
  String? etag, modified, type, checksum, network;
  Ranges done = Ranges();
  Ranges _safe = Ranges();
  DownloadStatus status = DownloadStatus.paused;
  Fault? fault;
  final log = <Event>[];
  final own = Limiter();
  final speed = Meter();
  String _ending = '.part';
  bool _fresh = false, _making = false;
  _Run? _run;
  Future<void> _ops = Future.value();
  void Function()? onChange;

  Download(this.env, {required this.id, required this.url, required this.dir, Map<String, String>? headers})
    : headers = headers ?? {} {
    added = DateTime.now().millisecondsSinceEpoch;
  }

  factory Download.fromJson(DownloadEnv env, Map<String, dynamic> m) {
    final d =
        Download(
            env,
            id: m['id'] as String,
            url: Uri.parse(m['url'] as String),
            dir: m['dir'] as String,
            headers: (m['headers'] as Map?)?.cast<String, String>(),
          )
          ..finalUrl = m['final'] == null ? null : Uri.tryParse(m['final'] as String)
          ..name = m['name'] as String? ?? ''
          ..asName = m['asName'] as String? ?? ''
          ..known = m['known'] == true
          ..resumable = m['resumable'] == true
          ..size = m['size'] as int? ?? -1
          ..conns = m['conns'] as int? ?? 0
          ..added = m['added'] as int? ?? 0
          ..finished = m['finished'] as int? ?? 0
          ..activeMs = m['active'] as int? ?? 0
          ..etag = m['etag'] as String?
          ..modified = m['modified'] as String?
          ..type = m['type'] as String?
          ..checksum = m['checksum'] as String?
          ..network = m['network'] as String?
          .._ending = m['ending'] as String? ?? '.part'
          ..done = Ranges.fromJson(m['done']);
    d.mirrors.addAll([for (final u in (m['mirrors'] as List? ?? const [])) ?Uri.tryParse('$u')]);
    d.own.rate = m['limit'] as int? ?? 0;
    d._safe = d.done.copy();
    final f = m['fault'];
    if (f is Map) d.fault = Fault('${f['code']}', '${f['text']}');
    d.status = switch (m['status']) {
      'done' => DownloadStatus.done,
      'failed' => DownloadStatus.failed,
      _ => DownloadStatus.paused,
    };
    d.wasRunning = m['status'] == 'running' || m['status'] == 'checking';
    for (final e in (m['log'] as List? ?? const [])) {
      if (e is Map) d.log.add(Event(e['at'] as int? ?? 0, '${e['level']}', '${e['text']}'));
    }
    return d;
  }

  /// It was running when the program ended, so it should run again.
  bool wasRunning = false;

  Map<String, Object?> toJson() => {
    'id': id,
    'url': '$url',
    'final': finalUrl?.toString(),
    'mirrors': [for (final m in mirrors) '$m'],
    'headers': headers,
    'dir': dir,
    'name': name,
    'asName': asName,
    'ending': _ending,
    'known': known,
    'resumable': resumable,
    'size': size,
    'etag': etag,
    'modified': modified,
    'type': type,
    'done': _safe.toJson(),
    'conns': conns,
    'limit': own.rate,
    'checksum': checksum,
    'network': network,
    'status': status.name,
    'fault': fault?.toJson(),
    'added': added,
    'finished': finished,
    'active': activeMs + (_run == null ? 0 : ticks() - _run!.startedAt),
    'log': [for (final e in log) e.toJson()],
  };

  int get got => done.total;

  /// What it is busy with before the first bytes arrive.
  String get step => status != DownloadStatus.running
      ? ''
      : _making
      ? 'Making room for the file'
      : _fresh
      ? 'Connecting'
      : '';
  List<Connection> get connections => List.unmodifiable(_run?.connections ?? const []);

  /// Where the file is right now, with its ending while it is unfinished.
  String get path =>
      name.isEmpty ? '' : '$dir${Platform.pathSeparator}$name${status == DownloadStatus.done ? '' : _ending}';

  void _say(String level, String text) {
    if (log.isNotEmpty && log.last.text == text) return;
    log.add(Event(DateTime.now().millisecondsSinceEpoch, level, text));
    if (log.length > 200) log.removeAt(0);
  }

  void _save() => env.save(toJson());

  Future<T> _after<T>(Future<T> Function() what) {
    final r = _ops.then((_) => what(), onError: (_) => what());
    _ops = r.then((_) {}, onError: (_) {});
    return r;
  }

  // --- what the user does ---

  Future<void> start() => _after(() async {
    if (_run != null || status == DownloadStatus.done) return;
    fault = null;
    status = DownloadStatus.running;
    _fresh = true;
    final r = _run = _Run();
    _save();
    onChange?.call();
    unawaited(_go(r));
  });

  Future<void> pause() => _after(() async {
    final r = _run;
    if (r == null) {
      if (status == DownloadStatus.running) status = DownloadStatus.paused;
      return;
    }
    await _halt(r);
    if (status == DownloadStatus.running) status = DownloadStatus.paused;
    _save();
    onChange?.call();
  });

  /// Another folder, another name, or both. It stops for the move; the queue starts it again.
  Future<void> moveTo({String? to, String? as}) => _after(() async {
    final r = _run;
    if (r != null) {
      await _halt(r);
      if (status == DownloadStatus.running) status = DownloadStatus.paused;
    }
    final wanted = as == null ? name : cleanName(as), there = to ?? dir;
    if (as != null) asName = wanted;
    if (name.isEmpty || !known && status != DownloadStatus.done) {
      dir = there;
    } else if (there != dir || wanted != name) {
      final ending = status == DownloadStatus.done ? '' : _ending, sep = Platform.pathSeparator;
      final fresh = claimName(there, wanted, ending: ending);
      File('$there$sep$fresh$ending').deleteSync();
      await moveFile(path, '$there$sep$fresh$ending');
      dir = there;
      name = fresh;
      _say('info', 'Moved to $there$sep$fresh');
    }
    _save();
    onChange?.call();
  });

  /// Throws away what is there and starts from nothing.
  Future<void> restart() async {
    await pause();
    await _after(() async {
      _remove();
      known = false;
      name = '';
      size = -1;
      finalUrl = null;
      etag = modified = null;
      done.clear();
      _safe.clear();
      fault = null;
      status = DownloadStatus.paused;
    });
    await start();
  }

  void _remove() {
    if (name.isEmpty || !known) return;
    for (final p in ['$dir${Platform.pathSeparator}$name$_ending']) {
      try {
        File(p).deleteSync();
      } on FileSystemException {
        // gone already
      }
    }
  }

  /// Stops it for good. The unfinished file goes, a finished one only when [file] says so.
  Future<void> delete({bool file = false}) async {
    await pause();
    await _after(() async {
      if (status != DownloadStatus.done) {
        _remove();
      } else if (file) {
        try {
          File(path).deleteSync();
        } on FileSystemException {
          // gone already
        }
      }
    });
  }

  void setLimit(int bytesPerSecond) {
    own.rate = bytesPerSecond;
    _save();
  }

  void setConnections(int n) {
    conns = n;
    _save();
  }

  /// Carries on from another address, for links that expire. The file there has to be the same
  /// one: the same size, and the same bytes in a few places that we have already. [force] skips
  /// the look at the bytes, never the size.
  Future<Relinked> relink(String link, {bool force = false}) async {
    final to = Uri.tryParse(link.trim());
    if (to == null || !to.hasScheme || to.host.isEmpty || !const {'http', 'https'}.contains(to.scheme)) {
      throw const FormatException('This is not a link');
    }
    final was = _run != null;
    await pause();
    final report = await _after(() async {
      if (status == DownloadStatus.done) throw StateError('It is finished already');
      final src = _Source(to, main: true);
      var samples = 0, matched = 0;
      if (known) {
        final net = _networks().firstOrNull ?? Network.system;
        final p = await _probe(net, src);
        if (size >= 0 && p.size != size) {
          throw StateError('The file behind this link has another size (${p.size} bytes, not $size)');
        }
        if (!force) {
          (samples, matched) = await _compare(net, src);
          if (matched != samples) throw StateError('The file behind this link has other contents');
        }
        etag = p.etag;
        modified = p.modified;
        resumable = p.resumable;
      }
      url = to;
      finalUrl = null;
      fault = null;
      if (status == DownloadStatus.failed) status = DownloadStatus.paused;
      _say('info', 'New link: ${to.host}');
      _save();
      return Relinked(samples, matched);
    });
    if (was) await start();
    return report;
  }

  /// Asks the server what is behind a link, without keeping anything.
  static Future<Probed> probe(DownloadEnv env, String link, {Map<String, String>? headers}) async {
    final d = Download(env, id: '', url: Uri.parse(link), dir: '', headers: headers);
    final p = await d._probe(d._networks().firstOrNull ?? Network.system, _Source(d.url, main: true));
    return Probed(p.name, p.size, p.resumable, p.type, p.at);
  }

  // --- asking the server ---

  List<Network> _networks() {
    final all = env.networks();
    return network == null ? all : all.where((n) => n.id == network).toList();
  }

  Map<String, String> _headersFor(Uri at, int? from, int? to) => {
    'User-Agent': env.config().userAgent,
    'Accept': '*/*',
    'Accept-Encoding': 'identity',
    // what the user gave for one site is not for the sites it sends us on to
    if (at.host == url.host) ...headers,
    if (from != null) 'Range': 'bytes=$from-${to == null ? '' : to - 1}',
  };

  /// Sends one request and follows where it leads. Returns the answer and the address it came from.
  Future<(Answer, Uri, HttpLine)> _ask(
    Network net,
    _Source src,
    int? from,
    int? to, {
    HttpLine? reuse,
    void Function(HttpLine)? onLine,
  }) async {
    var at = src.last ?? src.url;
    for (var hop = 0; hop < 10; hop++) {
      var line = reuse;
      if (line == null || !line.usable || line.origin != at.origin) {
        line?.close();
        line = await HttpLine.open(net, at);
      }
      reuse = null;
      onLine?.call(line);
      final Answer a;
      try {
        a = await line.send('GET', at, _headersFor(at, from, to));
      } catch (_) {
        line.close();
        rethrow;
      }
      final next = a.headers['location'];
      if (const {301, 302, 303, 307, 308}.contains(a.code) && next != null) {
        line.close();
        at = at.resolve(next);
        if (at.scheme != 'http' && at.scheme != 'https') {
          throw _Halt(Fault(Fault.link, 'The link leads to something that is not a web address'));
        }
        continue;
      }
      if (a.code < 300) src.last = at;
      return (a, at, line);
    }
    throw const _Halt(Fault(Fault.link, 'The link leads from one address to the next without end'));
  }

  static (int, int)? _contentRange(Headers h) {
    final m = RegExp(r'bytes\s+(\d+)-(\d+)/(\d+|\*)').firstMatch(h['content-range'] ?? '');
    if (m == null) return null;
    return (int.parse(m[1]!), m[3] == '*' ? -1 : int.parse(m[3]!));
  }

  Future<({String name, int size, bool resumable, String? type, String? etag, String? modified, Uri at})> _probe(
    Network net,
    _Source src,
  ) async {
    final (a, at, line) = await _ask(net, src, 0, null);
    line.close();
    if (a.code != 200 && a.code != 206) throw _Halt(Fault(Fault.link, 'The server answered ${a.code}'));
    final range = a.code == 206 ? _contentRange(a.headers) : null;
    return (
      name: nameFor(a.headers, at),
      size: range?.$2 ?? a.length ?? -1,
      resumable: range != null,
      type: a.headers['content-type'],
      etag: a.headers['etag'],
      modified: a.headers['last-modified'],
      at: at,
    );
  }

  /// Compares a few places that we have with what a server has there. Returns how many were
  /// looked at and how many were the same.
  Future<(int, int)> _compare(Network net, _Source src) async {
    final spots = <int>[];
    final have = _safe.list.where((r) => r.$2 - r.$1 >= 1024).toList();
    if (have.isEmpty) return (0, 0);
    for (final r in {have.first, have[have.length ~/ 2], have.last}) {
      spots.add(r.$1 + max(0, (r.$2 - r.$1 - _sample) ~/ 2));
    }
    var same = 0;
    final file = await File(path).open();
    try {
      for (final at in spots) {
        final n = min(_sample, _safe.list.firstWhere((r) => r.$1 <= at && r.$2 > at).$2 - at);
        final (a, _, line) = await _ask(net, src, at, at + n);
        try {
          if (a.code != 206 || _contentRange(a.headers)?.$1 != at) continue;
          final theirs = BytesBuilder(copy: false);
          await for (final b in a.body) {
            theirs.add(b);
            if (theirs.length > n) break;
          }
          await file.setPosition(at);
          final ours = await file.read(n), got = theirs.takeBytes();
          var equal = got.length == ours.length;
          for (var i = 0; equal && i < n; i++) {
            equal = got[i] == ours[i];
          }
          if (equal) same++;
        } finally {
          line.close();
        }
      }
    } finally {
      await file.close();
    }
    return (spots.length, same);
  }

  // --- running ---

  Future<void> _halt(_Run r) async {
    if (r.stopped) return;
    r.stopped = true;
    r.timer?.cancel();
    for (final c in r.connections.toList()) {
      c._stop = true;
      c._line?.close();
    }
    if (!r.over.isCompleted) r.over.complete(null);
    try {
      await _flush(r);
      _safe = done.copy();
    } on FileSystemException {
      // what was safe before still is
    }
    try {
      await r.file?.close();
    } on FileSystemException {
      // nothing more to do with it
    }
    r.file = null;
    activeMs += ticks() - r.startedAt;
    if (identical(_run, r)) _run = null;
  }

  Future<void> _go(_Run r) async {
    Fault? f;
    try {
      if (known) await _reopen(r);
      if (r.stopped) return;
      r.timer = Timer.periodic(const Duration(milliseconds: 200), (_) => _tick(r));
      _tick(r);
      f = await r.over.future;
      if (r.stopped) return;
      f ??= await _finish(r);
    } on _Halt catch (e) {
      f = e.fault;
    } on FileSystemException catch (e) {
      f = _diskFault(e);
    }
    if (r.stopped) return;
    await _halt(r);
    if (f != null) {
      fault = f;
      status = DownloadStatus.failed;
      _say('error', f.text);
    }
    _save();
    onChange?.call();
  }

  Fault _diskFault(FileSystemException e) => isDiskFull(e)
      ? const Fault(Fault.diskFull, 'The disk is full')
      : Fault(Fault.disk, 'Could not write the file: ${e.osError?.message ?? e.message}');

  Future<void> _reopen(_Run r) async {
    final f = File(path);
    if (!f.existsSync()) throw const _Halt(Fault(Fault.missing, 'The unfinished file is gone'));
    if (size >= 0 && f.lengthSync() != size && resumable) {
      throw const _Halt(Fault(Fault.missing, 'The unfinished file was changed by something else'));
    }
    if (!resumable && got > 0 || size < 0 && got > 0) {
      throw const _Halt(Fault(Fault.noResume, 'This server can only send the file from the start'));
    }
    final opened = await f.open(mode: FileMode.append);
    // paused while it was opening: a handle left open would keep the file from being renamed
    if (r.stopped) return opened.close();
    r.file = opened;
    _plan(r);
  }

  void _plan(_Run r) {
    r.parts
      ..clear()
      ..addAll([for (final (a, b) in done.missing(size < 0 ? 1 << 62 : size)) _Part(a, b)]);
  }

  int _target(_Run r) {
    if (!known || !resumable || size < 0) return 1;
    return min(conns > 0 ? conns : env.config().conns, r.cap).clamp(1, 64);
  }

  bool _complete(_Run r) => known && size >= 0 && r.parts.every((p) => p.left <= 0);

  void _tick(_Run r) {
    if (r.stopped || r.over.isCompleted) return;
    final now = ticks(), cfg = env.config();
    if (_complete(r)) return r.over.complete(null);
    final usable = {for (final n in _networks()) n.id: n};
    for (final c in r.connections.toList()) {
      final gone = !usable.containsKey(c.network.id);
      if (!gone && (c._held || now - c.lastData <= cfg.stallAfter.inMilliseconds)) continue;
      c.state = gone ? 'this network is gone' : 'went silent';
      c.lastData = now;
      if (c._line != null) {
        c._line!.close();
      } else {
        // still trying to connect: its work goes to others at once
        c._stop = true;
        _release(r, c);
        if (!gone) _trouble(r, c, const HttpProblem('No answer'));
      }
    }
    if (now - r.lastProgress > cfg.giveUp.inMilliseconds) {
      return r.over.complete(Fault(Fault.network, r.lastError.isEmpty ? 'No network has internet' : r.lastError));
    }
    if (now - r.lastSave > cfg.saveEvery.inMilliseconds) {
      r.lastSave = now;
      unawaited(_checkpoint(r));
    }
    if (now < r.retryAt) return;
    for (var room = _target(r) - r.connections.length; room > 0; room--) {
      if (!known && r.connections.isNotEmpty) break;
      final nets = [
        for (final n in usable.values)
          if ((r.bad[n.id] ?? 0) <= now) n,
      ];
      if (nets.isEmpty) break;
      Network? best;
      var bestLoad = double.infinity;
      for (final n in nets) {
        final mine = r.connections.where((c) => c.network.id == n.id).toList();
        final load = mine.length / max(1.0, _each(r, n).toDouble());
        if (load < bestLoad) (best, bestLoad) = (n, load);
      }
      if (known && _pick(r, best!) == null) break;
      final sources = [_Source(url, main: true)..last = finalUrl, for (final m in mirrors) _Source(m)];
      final src = sources[r.numbers % sources.length];
      final c = Connection._(++r.numbers, best!, src);
      r.connections.add(c);
      unawaited(_work(r, c));
    }
    onChange?.call();
  }

  /// What one connection over a network brings, going by those that run.
  int _each(_Run r, Network n) {
    final mine = [
      for (final c in r.connections)
        if (c.network.id == n.id && c._good) c.speed.rate,
    ];
    final all = mine.isNotEmpty
        ? mine
        : [
            for (final c in r.connections)
              if (c._good) c.speed.rate,
          ];
    return all.isEmpty ? 0 : all.reduce((a, b) => a + b) ~/ all.length;
  }

  /// The part a new connection over [net] would work on: one nobody has, else the one that
  /// would take longest and is worth sharing.
  _Part? _pick(_Run r, Network net) {
    for (final p in r.parts) {
      if (p.owner == null && p.left > 0) return p;
    }
    final mine = _each(r, net), cfg = env.config();
    _Part? slowest;
    var longest = 0.0;
    for (final p in r.parts) {
      final o = p.owner;
      if (o == null || p.left <= 0) continue;
      final rate = o.speed.rate;
      // a crawling end may be taken over even when it is small
      final crawling = mine > 0 && rate * 4 < mine;
      if (p.left < (crawling ? 128 << 10 : cfg.minPart * 2)) continue;
      final time = p.left / max(rate, 1);
      if (time > longest) (slowest, longest) = (p, time);
    }
    return slowest;
  }

  _Part? _take(_Run r, Connection c) {
    final p = _pick(r, c.network);
    if (p == null) return null;
    if (p.owner == null) return p..owner = c;
    final rate = p.owner!.speed.rate, mine = _each(r, c.network);
    final share = rate + mine == 0 ? 0.5 : rate / (rate + mine);
    final edge = min(64 << 10, p.left ~/ 2);
    final cut = p.at + (p.left * share).round().clamp(edge, p.left - edge).toInt();
    final rest = _Part(cut, p.to)..owner = c;
    p.to = cut;
    r.parts.insert(r.parts.indexOf(p) + 1, rest);
    return rest;
  }

  bool _release(_Run r, Connection c) {
    if (!r.connections.remove(c)) return false;
    if (identical(c._part?.owner, c)) c._part!.owner = null;
    if (!known) r.probing = false;
    return true;
  }

  Future<void> _write(_Run r, int at, Uint8List data) {
    final w = r.writing.then((_) async {
      final f = r.file;
      if (f == null) throw const _Stopped();
      await f.setPosition(at);
      await f.writeFrom(data);
    });
    r.writing = w.then((_) {}, onError: (_) {});
    return w;
  }

  Future<void> _flush(_Run r) {
    final w = r.writing.then((_) async => await r.file?.flush());
    r.writing = w.then((_) {}, onError: (_) {});
    return w;
  }

  Future<void> _checkpoint(_Run r) async {
    final snapshot = done.copy();
    try {
      await _flush(r);
    } on FileSystemException {
      return;
    }
    if (r.stopped) return;
    _safe = snapshot;
    _save();
  }

  Future<void> _work(_Run r, Connection c) async {
    final cfg = env.config();
    try {
      while (!r.stopped && !c._stop) {
        _Part? part;
        if (known) {
          part = _take(r, c);
          if (part == null) break;
        } else if (r.probing) {
          break;
        } else {
          r.probing = true;
        }
        c
          .._part = part
          ..from = part?.at ?? 0
          ..state = 'asking';
        final asked = part?.at ?? 0;
        c._fresh = c._source.last == null;
        final (a, at, line) = await _ask(
          c.network,
          c._source,
          asked,
          known && resumable && size >= 0 ? part!.to : null,
          reuse: c._line,
          onLine: (l) => c._line = l,
        );
        c._line = line;
        if (r.stopped || c._stop) throw const _Stopped();
        part = await _accept(r, c, part, a, at, asked);
        c
          .._part = part
          .._good = true
          ..state = 'receiving';
        r.netFails.remove(c.network.id);
        await for (final b in a.body) {
          if (r.stopped || c._stop) throw const _Stopped();
          c.lastData = ticks();
          // under a speed limit the data waits in small pieces, so that the part can be shared meanwhile
          final step = env.limiter.limited || own.limited ? 16384 : b.length;
          for (var i = 0; i < b.length && part.left > 0; i += step) {
            var n = min(step, b.length - i);
            c._held = true;
            await env.limiter.take(n);
            await own.take(n);
            c._held = false;
            c.lastData = ticks();
            if (r.stopped || c._stop) throw const _Stopped();
            if (n > part.left) n = part.left;
            if (n <= 0) break;
            final pos = part.at;
            part.at += n;
            await _write(r, pos, Uint8List.sublistView(b, i, i + n));
            if (r.stopped) throw const _Stopped();
            done.add(pos, pos + n);
            c.speed.add(n);
            speed.add(n);
            _fresh = false;
            r.lastProgress = ticks();
            r.fails = 0;
          }
          if (part.left <= 0) break;
        }
        if (size < 0) {
          // no size was given, so the end of the answer is the end of the file
          size = part.at;
          part.to = part.at;
        } else if (part.left > 0) {
          throw const HttpProblem('The server hung up in the middle');
        }
        if (!line.usable) {
          line.close();
          c._line = null;
        }
        part.owner = null;
        if (_complete(r) && !r.over.isCompleted) r.over.complete(null);
      }
    } on _Stopped {
      // asked to
    } on _Halt catch (e) {
      if (!r.over.isCompleted) r.over.complete(e.fault);
    } on FileSystemException catch (e) {
      if (!r.over.isCompleted && !r.stopped) r.over.complete(_diskFault(e));
    } on _Busy catch (e) {
      // more connections than this server gives to one visitor
      final good = r.connections.where((o) => o._good && o != c).length;
      r.cap = max(1, good);
      r.lastError = '$e';
      if (good == 0) r.retryAt = ticks() + min(30000, cfg.backoff.inMilliseconds << min(++r.fails, 6));
      _say('info', 'The server allows ${r.cap} connection${r.cap == 1 ? '' : 's'} at a time');
    } catch (e) {
      if (!r.stopped && !c._stop) _trouble(r, c, e);
    } finally {
      c._line?.close();
      final mine = _release(r, c);
      if (mine && !r.stopped && !resumable && known && size >= 0 && !_complete(r) && !r.over.isCompleted) {
        // a server without parts starts over each time
        done.clear();
        _safe.clear();
        _plan(r);
      }
    }
  }

  void _trouble(_Run r, Connection c, Object e) {
    final cfg = env.config();
    if (e is HandshakeException && '$e'.contains('CERTIFICATE')) {
      if (!r.over.isCompleted) r.over.complete(Fault(Fault.cert, 'The certificate of ${c.host} cannot be trusted'));
      return;
    }
    final text = e is SocketException
        ? (e.osError?.message.isNotEmpty ?? false ? e.osError!.message : e.message)
        : '$e';
    r.lastError = c.state == 'went silent' ? 'The server stopped sending' : text;
    final n = (r.netFails[c.network.id] ?? 0) + 1;
    r.netFails[c.network.id] = n;
    final wait = min(30000, cfg.backoff.inMilliseconds << min(n, 6));
    // a network on which nothing else works is left alone for a while
    if (!r.connections.any((o) => o != c && o.network.id == c.network.id && o._good) || e is ProxyDown) {
      r.bad[c.network.id] = ticks() + wait;
      if (n == 3) _say('warn', '${c.network.name}: ${r.lastError}');
    }
  }

  /// Looks at an answer before its body is used. Returns the part that it is for.
  Future<_Part> _accept(_Run r, Connection c, _Part? part, Answer a, Uri at, int asked) async {
    final src = c._source;
    // some servers answer a request for the first byte of an empty file like this
    final empty = a.code == 416 && !known && RegExp(r'\*/0\s*$').hasMatch(a.headers['content-range'] ?? '');
    if (a.code == 416 && !empty) throw const _Halt(Fault(Fault.changed, 'The file on the server is smaller now'));
    if (a.code != 200 && a.code != 206 && !empty) {
      c._line?.close();
      if (const {401, 403, 404, 410}.contains(a.code) && src.main && !c._fresh && at != url) {
        // an address that was only good for a while: back to where it came from
        if (finalUrl == at) finalUrl = null;
        src.last = null;
        _say('info', 'The address behind the link ran out, asking for a new one');
        throw const HttpProblem('The address ran out');
      }
      final others = r.connections.any((o) => o != c && o._good);
      if (const {429, 503}.contains(a.code) || a.code == 403 && others) throw _Busy(a.code);
      if (!src.main) {
        mirrors.remove(src.url);
        _say('warn', 'Mirror ${src.url.host} is left out: it answered ${a.code}');
        throw HttpProblem('The mirror answered ${a.code}');
      }
      if (a.code >= 500 || a.code == 408) throw HttpProblem('The server answered ${a.code}');
      throw _Halt(Fault(Fault.link, 'The server answered ${a.code}'));
    }
    final range = a.code == 206 ? _contentRange(a.headers) : null;
    if (a.code == 206 && range == null) throw const HttpProblem('The server sent a part without saying which');
    final total = empty ? 0 : range?.$2 ?? (a.code == 200 ? a.length ?? -1 : -1);
    if (!known) {
      if (src.main) finalUrl = at == url ? null : at;
      size = total;
      resumable = range != null && total >= 0;
      etag = a.headers['etag'];
      modified = a.headers['last-modified'];
      type = a.headers['content-type'];
      final cfg = env.config();
      _ending = cfg.partEnding ? '.part' : '';
      Directory(dir).createSync(recursive: true);
      if (size > 0) {
        final free = freeSpace(dir);
        if (free != null && free < size) {
          throw const _Halt(Fault(Fault.diskFull, 'The file is bigger than the room that is left on the disk'));
        }
      }
      name = claimName(dir, asName.isEmpty ? nameFor(a.headers, at) : cleanName(asName), ending: _ending);
      if (_ending.isEmpty) File(path).deleteSync();
      if (size > 0) {
        if (_ending.isNotEmpty) File(path).deleteSync();
        // on disks that cannot set room aside this writes the whole file, which takes its time
        final at = path, n = size;
        _making = true;
        onChange?.call();
        try {
          n < 64 << 20 ? createFull(at, n) : await createFullAside(at, n);
        } finally {
          _making = false;
        }
        if (r.stopped) {
          File(at).deleteSync();
          name = '';
          throw const _Stopped();
        }
      } else if (_ending.isEmpty) {
        File(path).createSync();
      }
      final opened = await File(path).open(mode: FileMode.append);
      if (r.stopped) {
        await opened.close();
      } else {
        r.file = opened;
      }
      known = true;
      _say('info', '$name, ${size < 0 ? 'size unknown' : '$size bytes'}${resumable ? '' : ', cannot be resumed'}');
      _plan(r);
      _safe = Ranges();
      _save();
      return (r.parts.firstOrNull ?? _Part(0, 0))..owner = c;
    }
    if (!src.main && total >= 0 && size >= 0 && total != size) {
      mirrors.remove(src.url);
      _say('warn', 'Mirror ${src.url.host} is left out: its file has another size');
      throw const HttpProblem('The mirror has another file');
    }
    if (size >= 0 && total >= 0 && total != size) {
      throw const _Halt(Fault(Fault.changed, 'The file on the server has another size now'));
    }
    if (a.code == 200 && (asked > 0 || resumable)) {
      // it said that it sends parts and now sends everything: take it from the start, alone
      if (resumable) _say('warn', 'The server does not send parts after all');
      resumable = false;
      for (final o in r.connections) {
        if (o != c) {
          o._stop = true;
          o._line?.close();
        }
      }
      done.clear();
      _safe.clear();
      _plan(r);
      return r.parts.first..owner = c;
    }
    if (range != null && range.$1 != asked) throw const HttpProblem('The server sent another part than was asked for');
    final theirs = a.headers['etag'], date = a.headers['last-modified'];
    final differs =
        src.main &&
        (etag != null && theirs != null && theirs != etag ||
            etag == null && modified != null && date != null && date != modified);
    if (differs && !r.settled) {
      // the server names the file differently now: only its bytes can say whether it is the same
      final verdict = r.settling ??= () async {
        final (n, same) = await _compare(c.network, _Source(url, main: true)..last = finalUrl);
        if (n > 0 && same != n) throw const _Halt(Fault(Fault.changed, 'The file on the server is another one now'));
        if (n == 0 && got > 0) throw const _Halt(Fault(Fault.changed, 'The file on the server is another one now'));
        etag = theirs;
        modified = date;
        r.settled = true;
      }();
      await verdict;
    }
    if (src.main) finalUrl = at == url ? null : at;
    return part!;
  }

  Future<Fault?> _finish(_Run r) async {
    r.timer?.cancel();
    for (final c in r.connections.toList()) {
      c._stop = true;
      c._line?.close();
    }
    await _flush(r);
    await r.file?.close();
    r.file = null;
    _safe = done.copy();
    final want = checksum;
    if (want != null && want.contains(':')) {
      status = DownloadStatus.checking;
      onChange?.call();
      final kind = want.substring(0, want.indexOf(':')),
          value = want.substring(want.indexOf(':') + 1).trim().toLowerCase();
      final got = await hashFile(path, kind);
      if (got == null) {
        _say('warn', 'The checksum is of a kind that is not known: $kind');
      } else if (got != value) {
        return Fault(Fault.checksum, 'The finished file does not match its checksum');
      }
    }
    if (r.stopped) return null;
    final from = path;
    if (_ending.isNotEmpty) {
      final sep = Platform.pathSeparator;
      if (File('$dir$sep$name').existsSync()) {
        // someone put a file of that name there in the meantime
        final fresh = claimName(dir, name, ending: '');
        File('$dir$sep$fresh').deleteSync();
        name = fresh;
      }
      await renameFile(from, '$dir$sep$name');
    }
    status = DownloadStatus.done;
    finished = DateTime.now().millisecondsSinceEpoch;
    if (env.config().keepTime && modified != null) {
      try {
        File(path).setLastModifiedSync(HttpDate.parse(modified!));
      } catch (_) {
        // the date is a nicety
      }
    }
    _say('info', 'Finished');
    return null;
  }
}
