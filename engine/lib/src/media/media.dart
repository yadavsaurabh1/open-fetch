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
import 'dart:typed_data';

import '../download/naming.dart';
import '../download/task.dart';
import '../files/disk.dart';
import '../files/names.dart';
import '../net/http.dart';
import '../net/network.dart';
import '../net/rate.dart';
import 'aes.dart';
import 'dash.dart';
import 'hls.dart';
import 'tool.dart';

class _Stop implements Exception {
  const _Stop();
}

class _Halt implements Exception {
  final Fault fault;
  const _Halt(this.fault);
}

class _Bad implements Exception {
  final int code;
  const _Bad(this.code);
  @override
  String toString() => 'The server answered $code';
}

/// A film or a piece of sound from a web page: either a stream that is fetched piece by piece
/// here, or something yt-dlp is asked to get.
class Media {
  static const hls = 'hls', dash = 'dash', tool = 'tool';

  final DownloadEnv env;

  /// Where a helper program is, by its name, or null when it is not on this machine.
  final String? Function(String name) program;

  /// The link the user gave.
  final Uri page;
  final String how;

  /// For a stream the address of its list, for yt-dlp the quality that was chosen.
  final String choice;

  /// A separate list for the sound of a stream.
  final String? sound;
  final Map<String, String> headers;

  /// More words for yt-dlp, made here from what the user switched on: subtitles and the like.
  final List<String> extras;
  String dir;
  String name, title, site;
  String? path, picture;

  DownloadStatus status = DownloadStatus.paused;
  Fault? fault;
  int size = -1, got = 0, added = DateTime.now().millisecondsSinceEpoch, finished = 0;
  int pieces = 0, piecesDone = 0;
  String step = '';
  bool wasRunning = false;
  final speed = Meter();
  final own = Limiter();
  final log = <Event>[];
  final workers = <Map<String, Object?>>[];

  int _activeMs = 0, _startedAt = 0;
  bool _stop = false;
  Future<void>? _running;
  Process? _process;
  final _lines = <HttpLine>{};

  Media(
    this.env,
    this.program, {
    required this.page,
    required this.how,
    required this.choice,
    required this.dir,
    required this.name,
    this.sound,
    this.title = '',
    this.site = '',
    this.picture,
    Map<String, String>? headers,
    this.extras = const [],
  }) : headers = headers ?? {};

  factory Media.fromJson(DownloadEnv env, String? Function(String) program, Map<String, Object?> m) {
    final d =
        Media(
            env,
            program,
            page: Uri.parse('${m['page']}'),
            how: '${m['how']}',
            choice: '${m['choice']}',
            sound: m['sound'] as String?,
            dir: '${m['dir']}',
            name: '${m['name']}',
            title: '${m['title'] ?? ''}',
            site: '${m['site'] ?? ''}',
            picture: m['picture'] as String?,
            headers: (m['headers'] as Map?)?.map((k, v) => MapEntry('$k', '$v')),
            extras: [for (final x in m['extras'] as List? ?? const []) '$x'],
          )
          ..path = m['path'] as String?
          ..size = m['size'] as int? ?? -1
          ..got = m['got'] as int? ?? 0
          ..added = m['added'] as int? ?? 0
          ..finished = m['finished'] as int? ?? 0
          .._activeMs = m['active'] as int? ?? 0
          ..own.rate = m['limit'] as int? ?? 0;
    final st = '${m['status']}';
    d.wasRunning = st == 'running' || st == 'checking';
    d.status = st == 'done'
        ? DownloadStatus.done
        : st == 'failed'
        ? DownloadStatus.failed
        : DownloadStatus.paused;
    final f = m['fault'];
    if (f is Map) d.fault = Fault('${f['code']}', '${f['text']}');
    return d;
  }

  Map<String, Object?> toJson() => {
    'page': page.toString(),
    'how': how,
    'choice': choice,
    'sound': sound,
    'headers': headers,
    'extras': extras,
    'dir': dir,
    'name': name,
    'title': title,
    'site': site,
    'picture': picture,
    'path': path,
    'size': size,
    'got': got,
    'added': added,
    'finished': finished,
    'active': activeMs,
    'limit': own.rate,
    'status': status.name,
    'fault': fault?.toJson(),
  };

  int get activeMs => _activeMs + (_startedAt > 0 ? ticks() - _startedAt : 0);
  String get _parts => '$dir${Platform.pathSeparator}$name.parts';

  void _say(String level, String text) {
    log.add(Event(DateTime.now().millisecondsSinceEpoch, level, text));
    if (log.length > 400) log.removeRange(0, 100);
  }

  void _save() => env.save(toJson());

  Future<void> start() async {
    if (_running != null || status == DownloadStatus.done) return;
    _stop = false;
    fault = null;
    status = DownloadStatus.running;
    _startedAt = ticks();
    _running = _run();
  }

  Future<void> _run() async {
    try {
      if (how == hls || how == dash) {
        await _stream();
      } else {
        await _ask();
      }
      status = DownloadStatus.done;
      finished = DateTime.now().millisecondsSinceEpoch;
      step = '';
      _say('info', 'Finished');
    } on _Stop {
      status = DownloadStatus.paused;
    } on _Halt catch (e) {
      status = _stop ? DownloadStatus.paused : DownloadStatus.failed;
      if (!_stop) {
        fault = e.fault;
        _say('error', e.fault.text);
      }
    } catch (e) {
      status = _stop ? DownloadStatus.paused : DownloadStatus.failed;
      if (!_stop) {
        fault = Fault(_isDisk(e) ? Fault.disk : Fault.network, _words(e));
        _say('error', fault!.text);
      }
    } finally {
      _activeMs += ticks() - _startedAt;
      _startedAt = 0;
      workers.clear();
      _running = null;
      _save();
    }
  }

  static bool _isDisk(Object e) => e is FileSystemException;

  static String _words(Object e) {
    if (e is FileSystemException) {
      return e.osError?.errorCode == 28
          ? 'The disk is full'
          : 'The file could not be written: ${e.osError?.message ?? e.message}';
    }
    if (e is SocketException) return e.message.isEmpty ? 'No connection' : e.message;
    if (e is TimeoutException) return 'No answer in time';
    return '$e';
  }

  Future<void> pause() async {
    _stop = true;
    for (final l in _lines.toList()) {
      l.close();
    }
    _process?.kill();
    await _running;
    if (status == DownloadStatus.running || status == DownloadStatus.checking) status = DownloadStatus.paused;
  }

  /// Takes it off the disk. A finished file stays unless [file] is set.
  Future<void> delete({bool file = false}) async {
    await pause();
    try {
      final parts = Directory(_parts);
      if (parts.existsSync()) parts.deleteSync(recursive: true);
      final p = path;
      if (p != null && (file || status != DownloadStatus.done) && File(p).existsSync()) File(p).deleteSync();
      if (status != DownloadStatus.done) {
        // what yt-dlp leaves behind when it is stopped half way
        final base = splitName(name).$1;
        final d = Directory(dir);
        if (d.existsSync()) {
          for (final f in d.listSync().whereType<File>()) {
            final n = f.uri.pathSegments.last;
            if (_leftover(n, base)) f.deleteSync();
          }
        }
      }
    } on FileSystemException {
      // what cannot be removed stays where it is
    }
  }

  void setLimit(int rate) => own.rate = rate;

  bool _leftover(String file, String base) =>
      file.startsWith('$base.') && (file.endsWith('.part') || file.endsWith('.ytdl') || file.contains('.part-Frag'));

  /// Another folder, another name, or both. What is fetched already comes along.
  Future<void> moveTo({String? to, String? as}) async {
    await pause();
    final there = to ?? dir, sep = Platform.pathSeparator;
    final wanted = as == null ? name : cleanName(as);
    if (there == dir && wanted == name) return;
    if (status == DownloadStatus.done) {
      final p = path;
      if (p != null && File(p).existsSync()) {
        final fresh = claimName(there, wanted, ending: '');
        File('$there$sep$fresh').deleteSync();
        await moveFile(p, '$there$sep$fresh');
        path = '$there$sep$fresh';
        name = fresh;
      }
    } else {
      final parts = Directory(_parts), goal = '$there$sep$wanted.parts';
      if (parts.existsSync()) {
        if (Directory(goal).existsSync()) throw FileSystemException('There is something of that name already', goal);
        Directory(there).createSync(recursive: true);
        try {
          parts.renameSync(goal);
        } on FileSystemException {
          throw const FileSystemException('An unfinished stream can only move within its disk');
        }
      }
      final base = splitName(name).$1, fresh = splitName(wanted).$1, old = Directory(dir);
      if (old.existsSync()) {
        for (final f in old.listSync().whereType<File>()) {
          final n = f.uri.pathSegments.last;
          if (_leftover(n, base)) await moveFile(f.path, '$there$sep$fresh${n.substring(base.length)}');
        }
      }
      name = wanted;
    }
    dir = there;
    _say('info', 'Moved to $there$sep$name');
    _save();
  }

  // --- a stream, piece by piece ---

  Map<String, String> _headersFor(Uri to) => {
    'User-Agent': env.config().userAgent,
    'Accept': '*/*',
    for (final e in headers.entries)
      if (to.host == page.host || const {'referer', 'origin'}.contains(e.key.toLowerCase())) e.key: e.value,
  };

  Future<Uint8List> _get(Network net, Uri url, {int from = -1, int length = -1}) async {
    final wait = env.config().stallAfter;
    for (var hop = 0; hop < 8; hop++) {
      if (_stop) throw const _Stop();
      final line = await HttpLine.open(net, url, timeout: wait);
      _lines.add(line);
      try {
        final a = await line.send('GET', url, {
          ..._headersFor(url),
          'Connection': 'close',
          if (length >= 0) 'Range': 'bytes=$from-${from + length - 1}',
        }, timeout: wait);
        final to = a.headers['location'];
        if (const {301, 302, 303, 307, 308}.contains(a.code) && to != null) {
          url = url.resolve(to);
          continue;
        }
        if (a.code != 200 && a.code != 206) throw _Bad(a.code);
        final b = BytesBuilder(copy: false);
        await for (final d in a.body.timeout(wait)) {
          b.add(d);
          speed.add(d.length);
          if (b.length > 1 << 30) throw const HttpProblem('A piece of the stream is far too long');
        }
        var body = b.takeBytes();
        if (length >= 0 && a.code == 200 && body.length >= from + length) {
          body = Uint8List.sublistView(body, from, from + length);
        }
        return body;
      } finally {
        _lines.remove(line);
        line.close();
      }
    }
    throw const HttpProblem('Sent from one address to the next without end');
  }

  Future<String> _text(Network net, Uri url) async => utf8.decode(await _get(net, url), allowMalformed: true);

  Future<Playlist> _list(Network net, Uri url) async {
    final text = await _text(net, url);
    if (isMaster(text)) {
      final m = readMaster(text, url);
      final best = m.variants.reduce((a, b) => a.bandwidth >= b.bandwidth ? a : b);
      return readPlaylist(await _text(net, best.url), best.url);
    }
    return readPlaylist(text, url);
  }

  /// One quality out of a DASH list, as the same kind of list a stream of the other sort gives.
  /// The quality is named after the # of [link].
  Future<(Playlist, String)> _dashList(Network net, String link) async {
    final at = Uri.parse(link), list = at.removeFragment();
    final mpd = readMpd(await _text(net, list), list);
    final id = Uri.decodeComponent(at.fragment);
    final rep = [...mpd.video, ...mpd.audio].where((r) => r.id == id).firstOrNull;
    final voice = rep != null && !mpd.video.contains(rep);
    if (rep == null) throw const StreamProblem('This quality is not in the stream list any more');
    if (rep.protected) throw const StreamProblem('This stream is protected and cannot be fetched');
    final webm = rep.mime.contains('webm');
    return (
      Playlist(
        [
          for (final (i, p) in rep.pieces.indexed)
            Segment(p.url, 0, i, from: p.from ?? -1, length: p.from == null || p.to == null ? -1 : p.to! - p.from! + 1),
        ],
        null,
        !mpd.live,
      ),
      webm ? 'webm' : (voice ? 'm4a' : 'mp4'),
    );
  }

  Future<void> _stream() async {
    final nets = env.networks();
    if (nets.isEmpty) throw const _Halt(Fault(Fault.network, 'No network to use'));
    step = 'Reading the list';
    final tracks = <(String, Playlist)>[];
    final endings = <String, String>{};
    try {
      if (how == dash) {
        final (picture, end) = await _dashList(nets.first, choice);
        tracks.add(('v', picture));
        endings['v'] = end;
        if (sound != null) {
          final (voice, end) = await _dashList(nets.first, sound!);
          tracks.add(('a', voice));
          endings['a'] = end;
        }
      } else {
        tracks.add(('v', await _list(nets.first, Uri.parse(choice))));
        if (sound != null) tracks.add(('a', await _list(nets.first, Uri.parse(sound!))));
      }
    } on StreamProblem catch (e) {
      throw _Halt(Fault(Fault.link, e.text));
    } on _Bad catch (e) {
      throw _Halt(Fault(Fault.link, 'The stream is not there any more: the server answered ${e.code}'));
    }
    if (tracks.any((t) => !t.$2.ended)) {
      throw const _Halt(
        Fault(Fault.link, 'This is a live stream that is still running. It can be fetched once it has ended.'),
      );
    }

    final parts = _parts;
    Directory(parts).createSync(recursive: true);
    String at(String track, int i) => '$parts${Platform.pathSeparator}$track${i.toString().padLeft(6, '0')}';
    final todo = <(String, int, Segment)>[];
    var have = 0, count = 0;
    for (final (track, list) in tracks) {
      final all = [?list.start, ...list.segments];
      for (var i = 0; i < all.length; i++) {
        count++;
        final f = File(at(track, i));
        if (f.existsSync()) {
          have += f.lengthSync();
          piecesDone++;
        } else {
          todo.add((track, i, all[i]));
        }
      }
    }
    pieces = count;
    piecesDone = count - todo.length;
    got = have;
    void guess() => size = piecesDone == 0 ? -1 : (got / piecesDone * pieces).round();
    guess();
    _say('info', '$count pieces, ${todo.length} still to fetch');

    final keys = <Uri, Future<Uint8List>>{};
    var next = 0;
    Object? broke;
    step = 'Fetching';
    Future<void> work(int n) async {
      final me = <String, Object?>{'n': n + 1, 'network': '', 'state': 'starting', 'piece': 0};
      workers.add(me);
      while (broke == null && !_stop) {
        if (next >= todo.length) break;
        final (track, i, seg) = todo[next++];
        me['piece'] = i + 1;
        Object? last;
        var ok = false;
        for (var attempt = 0; attempt < 6 && !_stop && broke == null; attempt++) {
          final live = env.networks();
          if (live.isEmpty) {
            last = const SocketException('No network to use');
            break;
          }
          final net = live[(n + attempt) % live.length];
          me['network'] = net.name;
          me['state'] = attempt == 0 ? 'fetching' : 'trying again';
          try {
            var data = await _get(net, seg.url, from: seg.from, length: seg.length);
            final key = seg.key;
            if (key != null) {
              final k = await (keys[key.url] ??= _get(net, key.url));
              if (k.length != 16) throw const _Halt(Fault(Fault.link, 'The key of this stream is not a key'));
              try {
                data = Aes128(k).open(data, ivOf(seg));
              } on FormatException catch (e) {
                keys.remove(key.url);
                throw HttpProblem(e.message);
              }
            }
            await env.limiter.take(data.length);
            await own.take(data.length);
            final tmp = File('${at(track, i)}.tmp');
            await tmp.writeAsBytes(data, flush: true);
            await tmp.rename(at(track, i));
            got += data.length;
            piecesDone++;
            guess();
            ok = true;
            break;
          } on _Stop {
            return;
          } on _Halt catch (e) {
            broke ??= e;
            return;
          } on FileSystemException catch (e) {
            broke ??= e;
            return;
          } catch (e) {
            last = e;
            if (_stop) return;
            if (e is _Bad && const {401, 403, 404, 410}.contains(e.code) && attempt >= 1) break;
            await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
          }
        }
        if (!ok && !_stop) {
          broke ??= last is _Bad && const {401, 403, 404, 410}.contains(last.code)
              ? _Halt(
                  Fault(
                    Fault.link,
                    'The addresses of this stream ran out: the server answered ${last.code}. Add the page again.',
                  ),
                )
              : _Halt(
                  Fault(Fault.network, 'A piece of the stream could not be fetched: ${_words(last ?? 'no answer')}'),
                );
        }
      }
      me['state'] = 'done';
    }

    final n = env.config().conns.clamp(1, 16);
    await Future.wait([for (var i = 0; i < n && i < todo.length; i++) work(i)]);
    workers.clear();
    if (_stop) throw const _Stop();
    if (broke != null) {
      _save();
      throw broke!;
    }

    // every piece is here: put them together in order
    status = DownloadStatus.checking;
    step = 'Putting it together';
    final joined = <String>[];
    for (final (track, list) in tracks) {
      final first = list.segments.first.url.path.toLowerCase();
      final ts = list.start == null && !first.endsWith('.m4s') && !first.endsWith('.mp4') && !first.endsWith('.aac');
      final out =
          '$parts${Platform.pathSeparator}$track.${endings[track] ?? (ts ? 'ts' : (track == 'a' ? 'm4a' : 'mp4'))}';
      final sink = File(out).openWrite();
      try {
        final total = (list.start == null ? 0 : 1) + list.segments.length;
        for (var i = 0; i < total; i++) {
          if (_stop) throw const _Stop();
          await sink.addStream(File(at(track, i)).openRead());
        }
      } finally {
        await sink.close();
      }
      joined.add(out);
    }
    final ffmpeg = program('ffmpeg');
    final base = splitName(name).$1;
    String claim(String wanted) => '$dir${Platform.pathSeparator}${claimName(dir, wanted, ending: '')}';
    if (ffmpeg != null && (joined.length > 1 || joined.first.endsWith('.ts'))) {
      step = 'Joining picture and sound';
      final target = claim('$base.${joined.every((j) => j.endsWith('.webm')) ? 'webm' : 'mp4'}');
      final r = await Process.run(ffmpeg, [
        '-y',
        '-loglevel',
        'error',
        for (final j in joined) ...['-i', j],
        '-c',
        'copy',
        if (joined.any((j) => j.endsWith('.ts'))) ...['-bsf:a', 'aac_adtstoasc'],
        if (!target.endsWith('.webm')) ...['-movflags', '+faststart'],
        target,
      ]);
      if (r.exitCode == 0 && File(target).existsSync() && File(target).lengthSync() > 0) {
        path = target;
      } else {
        _say('warn', 'ffmpeg could not join it: ${'${r.stderr}'.trim().split('\n').last}');
        if (File(target).existsSync()) File(target).deleteSync();
      }
    }
    if (path == null) {
      if (joined.length == 1) {
        final end = joined.first.substring(joined.first.lastIndexOf('.'));
        path = claim('$base$end');
        await File(joined.first).rename(path!);
        if (end == '.ts') {
          _say('info', 'Saved as a .ts file. With ffmpeg on this machine it would be turned into .mp4.');
        }
      } else {
        path = claim('$base.video${joined[0].substring(joined[0].lastIndexOf('.'))}');
        await File(joined[0]).rename(path!);
        await File(joined[1]).rename(claim('$base.sound${joined[1].substring(joined[1].lastIndexOf('.'))}'));
        _say('warn', 'Picture and sound are two files. Joining them needs ffmpeg, which was not found.');
      }
    }
    name = path!.substring(path!.lastIndexOf(Platform.pathSeparator) + 1);
    size = got = File(path!).lengthSync();
    Directory(parts).deleteSync(recursive: true);
  }

  // --- through yt-dlp ---

  Future<void> _ask() async {
    final exe = program('yt-dlp');
    if (exe == null) {
      throw const _Halt(Fault('tool', 'This site needs yt-dlp, which was not found on this machine'));
    }
    final ffmpeg = program('ffmpeg'), deno = program('deno');
    final nets = env.networks();
    if (nets.isEmpty) throw const _Halt(Fault(Fault.network, 'No network to use'));
    final net = nets.first, proxy = net.proxy;
    final base = splitName(cleanName(name)).$1;
    Directory(dir).createSync(recursive: true);
    final limit = [own.rate, env.limiter.rate].where((r) => r > 0).fold<int>(0, (a, b) => a == 0 || b < a ? b : a);
    final args = [
      '--ignore-config',
      '--no-update',
      '--no-warnings',
      '--color',
      'never',
      '--newline',
      '--progress',
      '--progress-template',
      progressTemplate,
      '--print',
      'after_move:OFPATH|%(filepath)s',
      '--no-playlist',
      '--continue',
      '--retries',
      '10',
      '--fragment-retries',
      '10',
      '-N',
      '${env.config().conns.clamp(1, 8)}',
      ...formatArgs(choice, canJoin: ffmpeg != null),
      '-P',
      dir,
      '-o',
      '$base.%(ext)s',
      if (ffmpeg != null) ...['--ffmpeg-location', ffmpeg],
      if (deno != null) ...['--js-runtimes', 'deno:$deno'],
      if (proxy != null) ...[
        '--proxy',
        proxy.url,
      ] else if (!net.isDefault && net.addresses.isNotEmpty) ...[
        '--source-address',
        net.addresses.first.address,
      ],
      if (limit > 0) ...['-r', '$limit'],
      ...extras,
      for (final e in headers.entries) ...['--add-headers', '${e.key}:${e.value}'],
      page.toString(),
    ];
    step = 'Asking yt-dlp';
    _say('info', 'yt-dlp, quality $choice${proxy != null ? ', through ${net.name}' : ''}');
    final p = _process = await Process.start(exe, args);
    var before = 0, now = 0, passTotal = 0, totals = 0;
    String? lastError;
    final out = p.stdout.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).forEach((
      line,
    ) {
      if (line.startsWith('OFPATH|')) {
        path = line.substring(7);
        return;
      }
      final r = readProgress(line);
      if (r == null) return;
      step = 'Fetching';
      if (r.got < now) {
        // the next of several files has begun, such as the sound after the picture
        before += now;
        totals += passTotal;
      }
      if (r.got > now) speed.add(r.got - now);
      now = r.got;
      passTotal = r.total > 0 ? r.total : now;
      got = before + now;
      size = totals + passTotal;
      if (r.status == 'finished') step = 'Putting it together';
    });
    final err = p.stderr.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).forEach((
      line,
    ) {
      if (line.trim().isEmpty) return;
      if (line.startsWith('ERROR:')) {
        lastError = line.substring(6).trim();
        _say('error', lastError!);
      } else {
        _say('warn', line.trim());
      }
    });
    final code = await p.exitCode;
    await out.catchError((_) {});
    await err.catchError((_) {});
    _process = null;
    if (_stop) throw const _Stop();
    if (code != 0) {
      final text = lastError ?? 'yt-dlp stopped with code $code';
      final net = RegExp(
        'timed out|temporary failure|connection (reset|refused|aborted)|unable to download|network is unreachable|getaddrinfo',
        caseSensitive: false,
      ).hasMatch(text);
      throw _Halt(Fault(net ? Fault.network : Fault.link, text));
    }
    final f = path == null ? null : File(path!);
    if (f == null || !f.existsSync()) {
      throw const _Halt(Fault(Fault.missing, 'yt-dlp said it was done, but the file is not there'));
    }
    name = f.uri.pathSegments.last;
    size = got = f.lengthSync();
  }
}
