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

import 'dart:convert';
import 'dart:io';

/// One thing the user can choose to fetch from a media page.
class Choice {
  /// What is handed back when it is chosen.
  final String id;
  final String label, note;
  final int height, size;
  final bool audioOnly;
  const Choice(this.id, this.label, {this.note = '', this.height = 0, this.size = -1, this.audioOnly = false});
  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'note': note,
    'height': height,
    'size': size,
    'audioOnly': audioOnly,
  };
}

/// What yt-dlp found out about a link.
class Told {
  final String title, site, uploader;
  final String? picture;
  final double seconds;
  final bool live;
  final List<Choice> choices;

  /// The items of a playlist, when the link is one: title and address of each.
  final List<({String title, String url, double seconds})> entries;
  const Told({
    required this.title,
    this.site = '',
    this.uploader = '',
    this.picture,
    this.seconds = 0,
    this.live = false,
    this.choices = const [],
    this.entries = const [],
  });
}

num? _num(Object? v) => v is num ? v : null;

/// Reads what `yt-dlp -J` printed. [canJoin] says whether ffmpeg is there to put separate picture
/// and sound together; without it only formats that carry both are offered.
Told readTold(String json, {required bool canJoin}) {
  final m = jsonDecode(json) as Map<String, Object?>;
  if (m['_type'] == 'playlist') {
    return Told(
      title: '${m['title'] ?? ''}',
      site: '${m['extractor_key'] ?? m['extractor'] ?? ''}',
      uploader: '${m['uploader'] ?? m['channel'] ?? ''}',
      entries: [
        for (final e in (m['entries'] as List? ?? const []).whereType<Map>())
          if ((e['url'] ?? e['webpage_url']) != null)
            (
              title: '${e['title'] ?? e['id'] ?? ''}',
              url: '${e['webpage_url'] ?? e['url']}',
              seconds: (_num(e['duration']) ?? 0).toDouble(),
            ),
      ],
    );
  }
  final formats = [
    for (final f in (m['formats'] as List? ?? const []).whereType<Map>())
      if (f['has_drm'] != true && f['ext'] != 'mhtml') f,
  ];
  bool has(Map f, String key) => f[key] != null && f[key] != 'none';
  final length = _num(m['duration']) ?? 0;
  int sizeOf(Map f) {
    final said = _num(f['filesize']) ?? _num(f['filesize_approx']);
    if (said != null) return said.toInt();
    final rate = _num(f['tbr']) ?? _num(f['vbr']) ?? _num(f['abr']);
    return rate == null || length <= 0 ? -1 : (rate * 125 * length).round();
  }

  final sound = formats.where((f) => has(f, 'acodec') && !has(f, 'vcodec')).toList();
  final bestSound = sound.isEmpty
      ? null
      : sound.reduce(
          (a, b) => (_num(a['abr']) ?? _num(a['tbr']) ?? 0) >= (_num(b['abr']) ?? _num(b['tbr']) ?? 0) ? a : b,
        );
  final heights = <int, Map>{};
  for (final f in formats) {
    if (!has(f, 'vcodec')) continue;
    if (!canJoin && !has(f, 'acodec')) continue;
    final h = (_num(f['height']) ?? 0).toInt();
    final old = heights[h];
    if (old == null || (_num(f['tbr']) ?? 0) > (_num(old['tbr']) ?? 0)) heights[h] = f;
  }
  final choices = <Choice>[];
  for (final h in heights.keys.toList()..sort((a, b) => b.compareTo(a))) {
    final f = heights[h]!;
    final both = has(f, 'acodec');
    var size = sizeOf(f);
    if (!both && bestSound != null && size >= 0 && sizeOf(bestSound) >= 0) size += sizeOf(bestSound);
    final fps = (_num(f['fps']) ?? 0).round();
    choices.add(
      Choice(
        h == 0 ? 'best' : 'h$h',
        h == 0 ? 'Best there is' : '${h}p${fps > 30 ? ' $fps' : ''}',
        note: [
          if (f['dynamic_range'] != null && f['dynamic_range'] != 'SDR') '${f['dynamic_range']}',
          if (has(f, 'vcodec')) _codec('${f['vcodec']}'),
        ].join(', '),
        height: h,
        size: size,
      ),
    );
  }
  if (choices.isEmpty && formats.isNotEmpty && sound.length != formats.length) {
    choices.add(const Choice('best', 'Best there is'));
  }
  if (formats.isEmpty && m['url'] != null) choices.add(const Choice('best', 'The file'));
  if (sound.isNotEmpty || choices.isNotEmpty) {
    choices.add(
      Choice(
        'audio',
        'Sound only',
        note: bestSound == null ? '' : _codec('${bestSound['acodec']}'),
        size: bestSound == null ? -1 : sizeOf(bestSound),
        audioOnly: true,
      ),
    );
  }
  String? picture = m['thumbnail'] as String?;
  return Told(
    title: '${m['title'] ?? m['id'] ?? ''}',
    site: '${m['extractor_key'] ?? m['extractor'] ?? ''}',
    uploader: '${m['uploader'] ?? m['channel'] ?? ''}',
    picture: picture,
    seconds: (_num(m['duration']) ?? 0).toDouble(),
    live: m['is_live'] == true,
    choices: choices,
  );
}

String _codec(String c) {
  final s = c.toLowerCase();
  if (s.startsWith('avc')) return 'H.264';
  if (s.startsWith('hev') || s.startsWith('hvc')) return 'H.265';
  if (s.startsWith('vp09') || s.startsWith('vp9')) return 'VP9';
  if (s.startsWith('av01')) return 'AV1';
  if (s.startsWith('mp4a')) return 'AAC';
  if (s.startsWith('opus')) return 'Opus';
  return c.split('.').first;
}

/// What to ask yt-dlp for, for a choice made from [readTold]'s list.
List<String> formatArgs(String choice, {required bool canJoin}) {
  if (choice == 'audio') {
    return canJoin ? ['-f', 'ba/b', '-x', '--audio-format', 'm4a'] : ['-f', 'ba/b'];
  }
  final h = choice.startsWith('h') ? int.tryParse(choice.substring(1)) : null;
  if (!canJoin) return ['-f', h == null ? 'b' : 'b[height<=$h]/b'];
  return [
    '-f',
    'bv*+ba/b',
    '-S',
    '${h == null ? '' : 'res:$h,'}vcodec:h264,acodec:m4a',
    '--merge-output-format',
    'mp4',
  ];
}

const progressTemplate =
    'download:OF|%(progress.status)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|'
    '%(progress.total_bytes_estimate)s|%(progress.speed)s';

/// One line of yt-dlp's progress, as asked for with [progressTemplate].
({String status, int got, int total, int speed})? readProgress(String line) {
  if (!line.startsWith('OF|')) return null;
  final p = line.split('|');
  if (p.length < 6) return null;
  int n(String s) => (double.tryParse(s) ?? -1).round();
  final total = n(p[3]) >= 0 ? n(p[3]) : n(p[4]);
  return (status: p[1], got: n(p[2]) < 0 ? 0 : n(p[2]), total: total, speed: n(p[5]) < 0 ? 0 : n(p[5]));
}

/// Looks for a program by name: in [extra] first, then where the system looks.
String? findProgram(String name, {List<String> extra = const [], Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  final sep = Platform.isWindows ? ';' : ':';
  final dirs = [
    ...extra,
    ...(env['PATH'] ?? '').split(sep),
    if (!Platform.isWindows) ...['/opt/homebrew/bin', '/usr/local/bin', '/usr/bin'],
  ];
  final names = Platform.isWindows ? ['$name.exe', name] : [name];
  for (final d in dirs) {
    if (d.isEmpty) continue;
    for (final n in names) {
      final f = File('$d${Platform.pathSeparator}$n');
      if (f.existsSync()) return f.path;
    }
  }
  return null;
}
