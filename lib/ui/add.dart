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

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openfetch_engine/openfetch_engine.dart';

import '../core/app.dart';
import 'format.dart';
import 'list.dart';
import 'parts.dart';
import 'theme.dart';
import 'tools.dart';

/// The links in a piece of text, one per line or mixed into other words.
List<String> linksIn(String text) => [for (final l in App.linksOf(text)) ...expandNumbers(l)];

/// Lets the user pick a text file and gives back the links in it, one per line.
Future<String?> linksFromFile(BuildContext context) async {
  final f = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(label: 'Text', extensions: ['txt', 'list', 'csv', 'html', 'htm', 'md']),
      XTypeGroup(label: 'Any file'),
    ],
  );
  if (f == null) return null;
  if (await f.length() > 4 << 20) {
    if (context.mounted) say(context, 'This file is too big to be a list of links');
    return null;
  }
  final found = App.linksOf(utf8.decode(await f.readAsBytes(), allowMalformed: true)).toSet();
  if (found.isEmpty) {
    if (context.mounted) say(context, 'No links in this file');
    return null;
  }
  return found.join('\n');
}

/// Asks what to add, looks at it first, and shows what was found before anything starts.
Future<void> showAdd(BuildContext context, App app, {String text = '', Uint8List? torrent}) {
  if (MediaQuery.sizeOf(context).width < 640) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => _Add(app: app, text: text, torrent: torrent, page: true),
      ),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (_) => _Add(app: app, text: text, torrent: torrent, page: false),
  );
}

class _Add extends StatefulWidget {
  final App app;
  final String text;
  final Uint8List? torrent;
  final bool page;
  const _Add({required this.app, required this.text, required this.page, this.torrent});
  @override
  State<_Add> createState() => _AddState();
}

/// One link of several, with what was found out about it.
class _One {
  final String link;
  Json? found;
  String? problem;
  bool take = true;
  _One(this.link);
}

class _AddState extends State<_Add> {
  late final link = TextEditingController(text: widget.text);
  final name = TextEditingController(), dir = TextEditingController(), sum = TextEditingController();
  final mirrors = TextEditingController(), conns = TextEditingController();
  final referer = TextEditingController(), cookie = TextEditingController(), user = TextEditingController();
  final password = TextEditingController(), agent = TextEditingController(), extra = TextEditingController();
  bool subs = false, sponsor = false;
  Uint8List? torrent;
  Json? found;
  String? problem;
  bool looking = false, more = false, later = false, ordered = false, adding = false;
  List<int> want = [];
  List<_One> many = [];
  int pick = 0;
  bool getting = false, peeking = false;
  String? _peeked;
  Json peek = const {};
  int _peekSeconds = 0;
  String preset = 'best';
  List<bool> takeEntry = [];
  Timer? _soon;

  @override
  void initState() {
    super.initState();
    torrent = widget.torrent;
    _last = link.text;
    link.addListener(_typed);
    if (link.text.isEmpty && torrent == null) {
      Clipboard.getData('text/plain').then((d) {
        final t = d?.text?.trim() ?? '';
        if (mounted && link.text.isEmpty && linksIn(t).length == 1 && !t.contains('\n')) {
          link.text = t;
          _look();
        }
      });
    } else {
      _look();
    }
  }

  @override
  void dispose() {
    _soon?.cancel();
    _stopPeek();
    super.dispose();
  }

  String _peekWords() {
    final found = peek['found'] as int? ?? 0, connected = peek['connected'] as int? ?? 0;
    if (found == 0) {
      return _peekSeconds < 15
          ? 'Looking for peers who can say what is inside.'
          : 'No peers found yet. The trackers may be down, or this network may not let torrents through.';
    }
    final people = '$found ${found == 1 ? 'peer' : 'peers'} found, $connected connected.';
    return _peekSeconds < 40
        ? 'Asking what is inside: $people'
        : 'Still asking what is inside: $people Few of them answer, which happens with old or rare torrents.';
  }

  void _stopPeek() {
    final text = _peeked;
    _peeked = null;
    if (text != null) unawaited(widget.app.ask<Object?>('stopMagnetInfo', {'text': text}).catchError((_) => null));
  }

  /// A magnet says nothing about what is inside. Peers are asked for it while the window is open,
  /// so that files can be chosen before anything is downloaded.
  Future<void> _peek(String text, int mine) async {
    _peeked = text;
    setState(() {
      peeking = true;
      peek = const {};
      _peekSeconds = 0;
    });
    final watch = Timer.periodic(const Duration(seconds: 1), (_) async {
      try {
        final now = (await widget.app.ask<Map>('magnetState', {'text': text})).cast<String, Object?>();
        if (mounted && _peeked == text) {
          setState(() {
            peek = now;
            _peekSeconds++;
          });
        }
      } on EngineError {
        // the next second may tell
      }
    });
    try {
      final m = (await widget.app.ask<Map>('magnetInfo', {'text': text})).cast<String, Object?>();
      if (!mounted || mine != _looks || found == null) return;
      setState(() {
        found = {...found!, ...m};
        want = [for (final _ in m['files'] as List? ?? const []) 1];
        torrent = base64.decode('${m['torrent']}');
      });
    } on EngineError {
      // stopped, or torrents cannot run right now: it can still be added as it is
    } finally {
      watch.cancel();
      if (_peeked == text) _peeked = null;
      if (mounted && mine == _looks) setState(() => peeking = false);
    }
  }

  int _looks = 0;

  /// What goes along with every request for this download, from the fields under More options.
  Map<String, String> get _headers => {
    if (referer.text.trim().isNotEmpty) 'Referer': referer.text.trim(),
    if (cookie.text.trim().isNotEmpty) 'Cookie': cookie.text.trim(),
    if (agent.text.trim().isNotEmpty) 'User-Agent': agent.text.trim(),
    if (user.text.isNotEmpty) 'Authorization': 'Basic ${base64.encode(utf8.encode('${user.text}:${password.text}'))}',
    for (final l in extra.text.split('\n'))
      if (l.contains(':') && l.split(':').first.trim().isNotEmpty)
        l.split(':').first.trim(): l.substring(l.indexOf(':') + 1).trim(),
  };

  String _last = '';

  /// A changed link is looked at half a second after the last change, without a button.
  void _typed() {
    final v = link.text;
    if (v == _last) return;
    _last = v;
    if (v.isNotEmpty) torrent = null;
    _soon?.cancel();
    if (linksIn(v).isEmpty) {
      if (mounted) setState(() {});
      return;
    }
    _soon = Timer(const Duration(milliseconds: 500), _look);
  }

  /// Only the latest look counts: an answer to an earlier one must not replace it.
  Future<void> _look() async {
    _soon?.cancel();
    final text = link.text.trim();
    if (text.isEmpty && torrent == null) return;
    final mine = ++_looks;
    final links = torrent == null ? linksIn(text) : const <String>[];
    _stopPeek();
    setState(() {
      peeking = false;
      looking = true;
      problem = null;
      found = null;
      many = links.length > 1 ? [for (final l in links.toSet()) _One(l)] : [];
    });
    try {
      if (many.isNotEmpty) {
        String? folder;
        for (final one in many) {
          try {
            one.found = (await widget.app.ask<Map>('inspect', {
              'text': one.link,
              'headers': _headers,
            })).cast<String, Object?>();
            folder ??= '${one.found!['dir'] ?? ''}';
          } catch (e) {
            one.problem = '$e';
            one.take = false;
          }
          if (!mounted || mine != _looks) return;
          setState(() {});
        }
        return;
      }
      final f = (await widget.app.ask<Map>('inspect', {
        'text': text,
        'torrent': torrent,
        'headers': _headers,
      })).cast<String, Object?>();
      if (!mounted || mine != _looks) return;
      setState(() {
        found = f;
        dir.text = '${f['dir'] ?? ''}';
        if (f['kind'] != 'torrent') name.text = '${f['name'] ?? ''}';
        pick = 0;
        preset = 'best';
        takeEntry = [for (final _ in f['entries'] as List? ?? const []) true];
        want = [for (final _ in f['files'] as List? ?? const []) 1];
        final raw = f['torrent'];
        if (raw is String) torrent = base64.decode(raw);
      });
      if (f['kind'] == 'torrent' && f['id'] == null && (f['files'] as List? ?? const []).isEmpty) {
        unawaited(_peek(text, mine));
      }
    } catch (e) {
      if (mounted && mine == _looks) setState(() => problem = '$e');
    } finally {
      if (mounted && mine == _looks) setState(() => looking = false);
    }
  }

  Future<void> _paste() async {
    final t = (await Clipboard.getData('text/plain'))?.text?.trim() ?? '';
    if (t.isEmpty) return;
    link.text = t;
    await _look();
  }

  Future<void> _pickTorrent() async {
    final f = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Torrent files', extensions: ['torrent']),
      ],
    );
    if (f == null) return;
    torrent = await f.readAsBytes();
    link.text = '';
    await _look();
  }

  Future<void> _pickDir() async {
    final d = await getDirectoryPath(initialDirectory: dir.text.isEmpty ? null : dir.text);
    if (d != null) setState(() => dir.text = d);
  }

  Future<void> _addMany() async {
    setState(() => adding = true);
    var failed = 0;
    for (final one in many.where((o) => o.take && o.found != null)) {
      try {
        await widget.app.ask<String>('add', {
          'url': one.link,
          'torrent': one.found!['torrent'],
          'dir': dir.text.trim(),
          'headers': _headers,
          'later': later,
        });
      } on EngineError catch (e) {
        if (e.code != 'twice') failed++;
      }
    }
    if (!mounted) return;
    Navigator.pop(context);
    if (failed > 0) say(context, '$failed of them could not be added');
  }

  Future<void> _add({bool again = false}) async {
    if (many.isNotEmpty) return _addMany();
    final f = found;
    if (f?['kind'] == 'media') return _addMedia(f!, again: again);
    try {
      await widget.app.ask<String>('add', {
        'url': link.text.trim(),
        'torrent': torrent,
        'name': f?['kind'] == 'file' && name.text.trim() != '${f?['name']}' ? name.text.trim() : '',
        'dir': dir.text.trim() == '${f?['dir'] ?? ''}' ? '' : dir.text.trim(),
        'checksum': sum.text.trim(),
        'headers': _headers,
        'mirrors': [
          for (final m in mirrors.text.split('\n'))
            if (m.trim().isNotEmpty) m.trim(),
        ],
        'conns': int.tryParse(conns.text) ?? 0,
        'later': later,
        'ordered': ordered,
        'again': again,
        if (f?['kind'] == 'torrent' && want.isNotEmpty && want.contains(0)) 'files': want,
      });
      if (mounted) Navigator.pop(context);
    } on EngineError catch (e) {
      if (!mounted) return;
      if (e.code == 'twice' && !again && f?['kind'] == 'file') {
        final yes = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('This link is in the list already'),
            content: const Text('Download it a second time?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Download again')),
            ],
          ),
        );
        if (yes == true) await _add(again: true);
      } else {
        setState(() => problem = e.text);
      }
    }
  }

  Future<void> _addMedia(Json f, {bool again = false}) async {
    final choices = (f['choices'] as List? ?? const []).cast<Map>();
    final entries = (f['entries'] as List? ?? const []).cast<Map>();
    final folder = dir.text.trim() == '${f['dir'] ?? ''}' ? '' : dir.text.trim();
    setState(() => adding = true);
    try {
      if (choices.isEmpty) {
        var failed = 0;
        for (var i = 0; i < entries.length; i++) {
          if (!takeEntry[i]) continue;
          try {
            await widget.app.ask<String>('add', {
              'url': entries[i]['url'],
              'dir': folder,
              'later': later,
              'headers': _headers,
              'media': {
                'how': 'tool',
                'subs': subs,
                'sponsor': sponsor,
                'choice': preset,
                'title': entries[i]['title'],
                'site': f['site'],
                'audioOnly': preset == 'audio',
              },
            });
          } on EngineError catch (e) {
            if (e.code != 'twice') failed++;
          }
        }
        if (!mounted) return;
        Navigator.pop(context);
        if (failed > 0) say(context, '$failed of them could not be added');
        return;
      }
      final c = choices[pick.clamp(0, choices.length - 1)];
      final typed = name.text.trim() != '${f['name']}' ? name.text.trim() : '';
      if (c['how'] == 'file') {
        await widget.app.ask<String>('add', {
          'url': c['id'],
          'name': typed,
          'dir': folder,
          'later': later,
          'again': again,
          'headers': {'Referer': link.text.trim(), ..._headers},
        });
      } else {
        await widget.app.ask<String>('add', {
          'url': link.text.trim(),
          'name': typed,
          'dir': folder,
          'later': later,
          'again': again,
          'headers': _headers,
          'media': {
            'subs': subs,
            'sponsor': sponsor,
            'how': c['how'],
            'choice': c['id'],
            'sound': c['sound'],
            'title': f['title'],
            'site': f['site'],
            'picture': f['picture'],
            'audioOnly': c['audioOnly'] == true,
          },
        });
      }
      if (mounted) Navigator.pop(context);
    } on EngineError catch (e) {
      if (mounted) setState(() => problem = e.code == 'twice' ? 'This is in the list already' : e.text);
    } finally {
      if (mounted) setState(() => adding = false);
    }
  }

  /// A web page in which no video was found: yt-dlp knows many more sites than we do.
  Widget _pageHint(BuildContext context) {
    final t = Tone.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Panel(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        child: Row(
          children: [
            Icon(Icons.movie_outlined, size: 18, color: t.muted),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                Platform.isAndroid
                    ? 'This is a web page. If you are after a video on it: sites that need yt-dlp do not work on Android yet.'
                    : 'This is a web page. If you are after a video on it: many sites need yt-dlp, a free program. '
                          'It is fetched from its makers into the folder of OpenFetch, nothing else is touched.',
                style: TextStyle(fontSize: 12.5, color: t.muted, height: 1.35),
              ),
            ),
            if (!Platform.isAndroid) ...[
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: getting
                    ? null
                    : () async {
                        setState(() => getting = true);
                        try {
                          await widget.app.ask<String>('getTool', {'name': 'yt-dlp'});
                          if (mounted) await _look();
                        } on EngineError catch (e) {
                          if (mounted) setState(() => problem = e.text);
                        } finally {
                          if (mounted) setState(() => getting = false);
                        }
                      },
                child: Text(getting ? 'Fetching...' : 'Get yt-dlp'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  static const _presets = [
    ('best', 'Best'),
    ('h1080', '1080p'),
    ('h720', '720p'),
    ('h480', '480p'),
    ('audio', 'Sound only'),
  ];

  List<Widget> _media(BuildContext context, Json f) {
    final t = Tone.of(context);
    final choices = (f['choices'] as List? ?? const []).cast<Map>();
    final entries = (f['entries'] as List? ?? const []).cast<Map>();
    final tools = (f['tools'] as Map?) ?? const {};
    final seconds = (f['seconds'] as num? ?? 0).round();
    final list = choices.isEmpty && entries.isNotEmpty;
    final chosen = choices.isEmpty ? null : choices[pick.clamp(0, choices.length - 1)];
    final sound = list ? preset == 'audio' : chosen?['audioOnly'] == true;
    Widget option(String label, String note, bool on, VoidCallback tap) => InkWell(
      borderRadius: BorderRadius.circular(9),
      onTap: tap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: on ? t.soft : null,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: on ? t.accent : t.line),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: on ? t.accent : t.ink,
                fontFeatures: figures,
              ),
            ),
            if (note.isNotEmpty)
              Text(
                note,
                style: TextStyle(fontSize: 11.5, color: t.muted, fontFeatures: figures),
              ),
          ],
        ),
      ),
    );
    return [
      const SizedBox(height: 16),
      Panel(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            KindTile(
              list ? Icons.playlist_play_rounded : (sound ? Icons.music_note_rounded : Icons.movie_outlined),
              t.kind(sound ? 'music' : 'video'),
              size: 42,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${f['title'] ?? f['name']}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        [
                          '${f['site'] ?? ''}',
                          if ('${f['uploader'] ?? ''}'.isNotEmpty) '${f['uploader']}',
                          if (seconds > 0) span(seconds),
                          if (list) '${entries.length} videos',
                        ].where((s) => s.isNotEmpty).join('  ·  '),
                        style: TextStyle(fontSize: 12.5, color: t.muted, fontFeatures: figures),
                      ),
                      if (f['via'] == 'yt-dlp') Chip2('through yt-dlp', t.muted),
                      if (f['live'] == true) Chip2('live', t.warn),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      _label(list ? 'Quality for all of them' : 'Quality'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: list
            ? [
                for (final (id, label) in _presets)
                  if (tools['ffmpeg'] == true || const {'best', 'audio'}.contains(id))
                    option(label, '', preset == id, () => setState(() => preset = id)),
              ]
            : [
                for (var i = 0; i < choices.length; i++)
                  option(
                    '${choices[i]['label']}',
                    [
                      if ((choices[i]['size'] as int? ?? -1) > 0) size(choices[i]['size'] as num?),
                      if ('${choices[i]['note'] ?? ''}'.isNotEmpty) '${choices[i]['note']}',
                    ].join(', '),
                    pick == i,
                    () => setState(() => pick = i),
                  ),
              ],
      ),
      if (f['via'] == 'yt-dlp' && tools['ffmpeg'] != true)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: ListenableBuilder(
            listenable: widget.app,
            builder: (context, _) {
              final button = ffmpegButton(context, widget.app, found: false, then: _look);
              return Row(
                children: [
                  Expanded(
                    child: Text(
                      ffmpegProgress(widget.app) != null
                          ? 'Fetching ffmpeg: ${ffmpegProgress(widget.app)}'
                          : 'Higher qualities come as picture and sound apart. Joining them needs ffmpeg, a free program'
                                '${canFetchFfmpeg(widget.app) ? '. It comes from the makers of yt-dlp, $ffmpegSize.' : '. Homebrew has it: $brewFfmpeg'}',
                      style: TextStyle(fontSize: 12, color: t.muted, height: 1.35),
                    ),
                  ),
                  if (button != null) ...[const SizedBox(width: 10), button],
                ],
              );
            },
          ),
        ),
      if (f['via'] == 'yt-dlp' && !sound) ...[
        const SizedBox(height: 6),
        _switch(
          'Subtitles',
          subs,
          (v) => subs = v,
          help: tools['ffmpeg'] == true ? 'English, put into the file' : 'English, as a file next to the video',
        ),
        if (tools['ffmpeg'] == true)
          _switch('Cut out sponsor parts', sponsor, (v) => sponsor = v, help: 'Where SponsorBlock knows them'),
      ],
      if (list) ...[
        Row(
          children: [
            Expanded(child: _label('Videos')),
            TextButton(
              onPressed: () => setState(() {
                final all = takeEntry.every((w) => w);
                takeEntry = [for (final _ in takeEntry) !all];
              }),
              child: Text(takeEntry.every((w) => w) ? 'None' : 'All'),
            ),
          ],
        ),
        Panel(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 220),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: entries.length,
              itemBuilder: (_, i) => InkWell(
                onTap: () => setState(() => takeEntry[i] = !takeEntry[i]),
                child: Padding(
                  padding: const EdgeInsets.only(right: 14),
                  child: Row(
                    children: [
                      Checkbox(value: takeEntry[i], onChanged: (v) => setState(() => takeEntry[i] = v == true)),
                      Expanded(
                        child: Text(
                          '${entries[i]['title']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      if ((entries[i]['seconds'] as num? ?? 0) > 0) ...[
                        const SizedBox(width: 10),
                        Text(
                          span(entries[i]['seconds'] as num?),
                          style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ] else ...[
        _label('Name'),
        TextField(controller: name, style: const TextStyle(fontSize: 13)),
      ],
      _label('Save to'),
      _folder(),
      const SizedBox(height: 6),
      _switch('Add without starting', later, (v) => later = v),
    ];
  }

  /// What kind of thing was typed, said before the engine has even answered.
  (String, IconData)? get _kind {
    final text = link.text.trim();
    if (link.text.trim().toLowerCase().startsWith('magnet:')) return ('Magnet link', Icons.hub_outlined);
    if (torrent != null) return ('Torrent file', Icons.hub_outlined);
    final links = linksIn(text);
    if (links.length > 1) return ('${links.length} links', Icons.format_list_bulleted_rounded);
    if (links.isEmpty) return null;
    final l = links.first.toLowerCase();
    if (l.startsWith('magnet:')) return ('Magnet link', Icons.hub_outlined);
    final path = l.split('?').first.split('#').first;
    if (path.endsWith('.torrent')) return ('Torrent link', Icons.hub_outlined);
    final f = found;
    if (f?['kind'] == 'media') {
      return (
        f!['via'] == 'yt-dlp'
            ? 'Video site'
            : (path.endsWith('.m3u8') || path.endsWith('.mpd') ? 'Stream' : 'Video page'),
        Icons.movie_outlined,
      );
    }
    if (f?['kind'] == 'file') return (f!['page'] == true ? 'Web page' : 'File', Icons.insert_drive_file_outlined);
    if (path.endsWith('.m3u8') || path.endsWith('.mpd')) return ('Stream', Icons.movie_outlined);
    return ('Web link', Icons.link_rounded);
  }

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context), f = found;
    final ready = many.isNotEmpty ? many.any((o) => o.take && o.found != null) && !looking : f != null && !looking;
    final count = many.where((o) => o.take && o.found != null).length;
    final actions = [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      const SizedBox(width: 8),
      FilledButton(
        onPressed: ready && !adding ? _add : null,
        child: Text(
          many.isNotEmpty
              ? (later ? 'Add $count' : 'Download $count')
              : later
              ? 'Add'
              : 'Download',
        ),
      ),
    ];
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('link'),
          controller: link,
          autofocus: true,
          minLines: 1,
          maxLines: 4,
          textInputAction: TextInputAction.done,
          style: const TextStyle(fontSize: 13.5),
          decoration: InputDecoration(
            hintText: torrent != null && link.text.isEmpty
                ? 'A torrent file was chosen'
                : 'Paste a link or a magnet. Several links, one per line, work too.',
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          ),
          onSubmitted: (_) => _look(),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _paste,
                    icon: const Icon(Icons.content_paste_rounded, size: 16),
                    label: const Text('Paste'),
                  ),
                  if (!Platform.isAndroid) ...[
                    OutlinedButton.icon(
                      onPressed: _pickTorrent,
                      icon: const Icon(Icons.upload_file_rounded, size: 16),
                      label: const Text('Torrent file'),
                    ),
                    Tooltip(
                      message: 'Take the links from a text file',
                      child: OutlinedButton(
                        onPressed: () async {
                          final t = await linksFromFile(context);
                          if (t == null) return;
                          link.text = t;
                          await _look();
                        },
                        child: const Icon(Icons.playlist_add_rounded, size: 18),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (_kind != null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(_kind!.$2, size: 15, color: t.muted),
                  const SizedBox(width: 6),
                  Text(
                    _kind!.$1,
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.muted),
                  ),
                ],
              ),
          ],
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (looking)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Row(
                    children: [
                      const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                      const SizedBox(width: 10),
                      Text('Looking at it', style: TextStyle(fontSize: 13, color: t.muted)),
                    ],
                  ),
                ),
              if (problem != null)
                Container(
                  margin: const EdgeInsets.only(top: 14),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: t.bad.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline_rounded, size: 18, color: t.bad),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(problem!, style: TextStyle(fontSize: 13, color: t.bad)),
                      ),
                    ],
                  ),
                ),
              if (many.isNotEmpty) ..._several(context),
              if (f != null) ..._single(context, f),
            ],
          ),
        ),
      ],
    );
    if (widget.page) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Add a download'),
          leading: IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
        ),
        body: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), child: body),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(mainAxisAlignment: MainAxisAlignment.end, children: actions),
          ),
        ),
      );
    }
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 12, 12),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('Add a download', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(24, 0, 24, 8), child: body),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: actions),
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 6),
    child: Text(
      text,
      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: Tone.of(context).muted),
    ),
  );

  Widget _folder() => Row(
    children: [
      Expanded(
        child: TextField(controller: dir, style: const TextStyle(fontSize: 13)),
      ),
      if (!Platform.isAndroid) ...[
        const SizedBox(width: 8),
        OutlinedButton(onPressed: _pickDir, child: const Text('Choose')),
      ],
    ],
  );

  Widget _switch(String title, bool value, void Function(bool) set, {String? help}) => InkWell(
    borderRadius: BorderRadius.circular(8),
    onTap: () => setState(() => set(!value)),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                if (help != null) Text(help, style: TextStyle(fontSize: 12, color: Tone.of(context).muted)),
              ],
            ),
          ),
          Toggle(value: value, onChanged: (v) => setState(() => set(v))),
        ],
      ),
    ),
  );

  List<Widget> _several(BuildContext context) {
    final t = Tone.of(context);
    final total = many.fold<int>(0, (a, o) => a + (o.take ? (o.found?['size'] as int? ?? 0).clamp(0, 1 << 62) : 0));
    return [
      const SizedBox(height: 16),
      Panel(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 260),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: many.length,
            separatorBuilder: (_, _) => Divider(indent: 48, color: t.line),
            itemBuilder: (_, i) {
              final o = many[i], f = o.found;
              return InkWell(
                onTap: f == null ? null : () => setState(() => o.take = !o.take),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 38,
                        child: f == null && o.problem == null
                            ? const Center(
                                child: SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                ),
                              )
                            : Checkbox(
                                value: o.take && f != null,
                                onChanged: f == null ? null : (v) => setState(() => o.take = v == true),
                              ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${f?['name'] ?? o.link}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                            ),
                            if (o.problem != null)
                              Text(
                                o.problem!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: t.bad),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      if (f != null)
                        Text(
                          (f['size'] as int? ?? -1) >= 0 ? size(f['size'] as num?) : 'unknown',
                          style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          '${many.where((o) => o.take && o.found != null).length} of ${many.length} chosen, ${size(total)} together',
          style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
        ),
      ),
      _label('Save to'),
      _folder(),
      const SizedBox(height: 6),
      _switch('Add without starting', later, (v) => later = v),
    ];
  }

  List<Widget> _single(BuildContext context, Json f) {
    if (f['kind'] == 'media') return _media(context, f);
    final t = Tone.of(context);
    final isTorrent = f['kind'] == 'torrent';
    final files = (f['files'] as List? ?? const []).cast<Map>();
    final what = isTorrent ? (files.length > 1 ? 'folder' : 'other') : '${f['what'] ?? 'other'}';
    final row = <String, Object?>{'type': what, 'kind': f['kind']};
    final kindName = isTorrent ? 'torrents' : what;
    return [
      const SizedBox(height: 16),
      Panel(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            KindTile(iconOf(row), t.kind(kindName), size: 42),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${f['name']}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        (f['size'] as int? ?? -1) >= 0 ? size(f['size'] as num?) : 'Size not known yet',
                        style: TextStyle(fontSize: 12.5, color: t.muted, fontFeatures: figures),
                      ),
                      if (!isTorrent)
                        f['resumable'] == true ? Chip2('Can be resumed', t.good) : Chip2('Cannot be resumed', t.warn),
                      if (isTorrent && files.isNotEmpty) Chip2('${files.length} files', t.muted),
                      if (!isTorrent && f['host'] != null)
                        Text('${f['host']}', style: TextStyle(fontSize: 12.5, color: t.muted)),
                    ],
                  ),
                  if (f['id'] != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('This is in the list already', style: TextStyle(fontSize: 12, color: t.warn)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      if (f['page'] == true && (f['tools'] as Map?)?['yt-dlp'] != true) _pageHint(context),
      if (isTorrent && peeking) ...[
        const SizedBox(height: 14),
        Bar(0, color: t.accent, height: 4, busy: true),
        const SizedBox(height: 8),
        Text(
          '${_peekWords()} You can also add it now and choose the files later.',
          style: TextStyle(fontSize: 12.5, color: t.muted, height: 1.35),
        ),
      ],
      if (!isTorrent) ...[_label('Name'), TextField(controller: name, style: const TextStyle(fontSize: 13))],
      _label('Save to'),
      _folder(),
      if (isTorrent && files.length > 1) ...[
        Row(
          children: [
            Expanded(child: _label('Files')),
            TextButton(
              onPressed: () => setState(() {
                final all = want.every((w) => w != 0);
                want = [for (final _ in want) all ? 0 : 1];
              }),
              child: Text(want.every((w) => w != 0) ? 'None' : 'All'),
            ),
          ],
        ),
        Panel(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 200),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: files.length,
              itemBuilder: (_, i) => InkWell(
                onTap: () => setState(() => want[i] = want[i] == 0 ? 1 : 0),
                child: Padding(
                  padding: const EdgeInsets.only(right: 14),
                  child: Row(
                    children: [
                      Checkbox(value: want[i] != 0, onChanged: (v) => setState(() => want[i] = v == true ? 1 : 0)),
                      Expanded(
                        child: Text(
                          '${files[i]['path']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        size(files[i]['size'] as num?),
                        style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
      if (isTorrent) ...[
        const SizedBox(height: 6),
        _switch(
          'Sequential download',
          ordered,
          (v) => ordered = v,
          help: 'From the start to the end, for watching while it downloads',
        ),
      ],
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => setState(() => more = !more),
          icon: Icon(more ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
          label: Text(more ? 'Fewer options' : 'More options'),
        ),
      ),
      if (more) ...[
        if (!isTorrent) ...[
          _label('Connections'),
          TextField(
            controller: conns,
            keyboardType: TextInputType.number,
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(hintText: 'Empty for the usual number'),
          ),
          _label('Checksum to compare with'),
          TextField(
            controller: sum,
            style: mono,
            decoration: const InputDecoration(hintText: 'sha256:ab12...'),
          ),
          _label('Other links to the same file'),
          TextField(
            controller: mirrors,
            minLines: 1,
            maxLines: 3,
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(hintText: 'One per line. They are used together.'),
          ),
          const SizedBox(height: 6),
        ],
        if (!isTorrent) ...[
          _label('What the server is told'),
          Panel(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: user,
                        style: const TextStyle(fontSize: 13),
                        decoration: const InputDecoration(labelText: 'Login name'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: password,
                        obscureText: true,
                        style: const TextStyle(fontSize: 13),
                        decoration: const InputDecoration(labelText: 'Password'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: referer,
                  style: const TextStyle(fontSize: 13),
                  decoration: const InputDecoration(labelText: 'Page the link came from (referer)'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: cookie,
                  style: mono,
                  decoration: const InputDecoration(labelText: 'Cookies', hintText: 'name=value; other=value'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: agent,
                  style: const TextStyle(fontSize: 13),
                  decoration: const InputDecoration(labelText: 'Browser name (user agent)'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: extra,
                  minLines: 1,
                  maxLines: 3,
                  style: mono,
                  decoration: const InputDecoration(labelText: 'Other headers', hintText: 'Name: value, one per line'),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton(onPressed: _look, child: const Text('Look again with these')),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
        ],
        _switch('Add without starting', later, (v) => later = v),
      ],
    ];
  }
}
