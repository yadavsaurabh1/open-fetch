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

import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app.dart';
import 'format.dart';
import 'list.dart';
import 'parts.dart';
import 'theme.dart';

/// Everything about one entry: what it is, how it is going, and each connection or peer.
class Detail extends StatelessWidget {
  final App app;
  final VoidCallback? onBack, onClose;
  const Detail({super.key, required this.app, this.onBack, this.onClose});

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context), id = app.selected;
    final r = id == null ? null : app.row(id), d = app.detail;
    if (id == null || r == null) {
      return Center(
        child: Text('Choose an entry to see every detail', style: TextStyle(color: t.muted)),
      );
    }
    final torrent = r['kind'] == 'torrent', media = r['kind'] == 'media';
    final tabs = torrent
        ? const ['Overview', 'Files', 'Peers', 'Trackers', 'Log']
        : media
        ? const ['Overview', 'Log']
        : const ['Overview', 'Connections', 'Log'];
    final total = r['size'] as int? ?? -1, got = r['got'] as int? ?? 0;
    final color = stateColor(t, r);
    final running = isActive(r) && !isWaiting(r);
    return DefaultTabController(
      key: ValueKey('$id${r['kind']}'),
      length: tabs.length,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(onBack != null ? 4 : 18, 14, 8, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (onBack != null)
                  IconButton(icon: const Icon(Icons.arrow_back), onPressed: onBack)
                else ...[
                  KindTile(iconOf(r), t.kind(torrent && r['type'] == 'other' ? 'torrents' : '${r['type']}'), size: 40),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(top: onBack != null ? 8 : 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${r['name']}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, height: 1.25),
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                statusText(r),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: r['status'] == 'failed' ? t.bad : t.muted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                if (onClose != null)
                  IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded, size: 20), onPressed: onClose),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      total > 0 ? percent(got, total) : size(got),
                      style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.5,
                        height: 1,
                        fontFeatures: figures,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          [
                            if (total > 0) '${size(got)} of ${size(total)}',
                            if (running) speed(r['speed'] as num?),
                            if (running && (r['eta'] as int? ?? -1) >= 0) '${span(r['eta'] as num?)} left',
                          ].join('  ·  '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: t.muted, fontFeatures: figures),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Bar(progressOf(r), color: isDone(r) ? t.good : color, height: 6, busy: isPreparing(r)),
              ],
            ),
          ),
          _Actions(app: app, r: r, d: d),
          TabBar(isScrollable: true, tabs: [for (final n in tabs) Tab(text: n, height: 38)]),
          Expanded(
            child: d == null
                ? const SizedBox()
                : TabBarView(
                    children: torrent
                        ? [
                            _TorrentOverview(r: r, d: d),
                            _Files(app: app, d: d),
                            _Peers(d: d),
                            _Trackers(app: app, d: d),
                            LogLines(d['log'] as List? ?? const []),
                          ]
                        : media
                        ? [_MediaOverview(r: r, d: d), LogLines(d['log'] as List? ?? const [])]
                        : [_FileOverview(r: r, d: d), _Connections(d: d), LogLines(d['log'] as List? ?? const [])],
                  ),
          ),
        ],
      ),
    );
  }
}

class _Actions extends StatelessWidget {
  final App app;
  final Json r;
  final Json? d;
  const _Actions({required this.app, required this.r, required this.d});

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    final id = '${r['id']}', torrent = r['kind'] == 'torrent', want = r['want'] == true, done = r['status'] == 'done';
    final plain = r['kind'] == 'file';
    Widget b(String label, IconData icon, Future<void> Function() go, {Color? color}) => Tooltip(
      message: label,
      child: IconButton(
        style: IconButton.styleFrom(
          backgroundColor: t.dark ? t.raised : t.paper,
          foregroundColor: color ?? t.ink,
          minimumSize: const Size(38, 38),
        ),
        icon: Icon(icon, size: 19),
        onPressed: () => attempt(context, go),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (!done)
            FilledButton.icon(
              onPressed: () => attempt(context, () => app.ask<Object?>('want', {'id': id, 'run': !want})),
              icon: Icon(want ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 18),
              label: Text(want ? 'Pause' : 'Start'),
            ),
          if (done && !Platform.isAndroid && !torrent)
            FilledButton.icon(
              onPressed: () => attempt(context, () => launchUrl(Uri.file('${r['path']}'))),
              icon: const Icon(Icons.open_in_new_rounded, size: 17),
              label: const Text('Open'),
            ),
          if (!Platform.isAndroid)
            b('Show in folder', Icons.folder_open_outlined, () async {
              await launchUrl(Uri.directory('${r['dir']}'));
            }),
          if (plain && !done) b('Carry on from a new link', Icons.link_rounded, () => _relink(context, id)),
          if (plain && !done) b('Start over', Icons.restart_alt_rounded, () => app.ask<Object?>('restart', {'id': id})),
          if (torrent && !done) _sequential(context, t),
          if (torrent) b('Check files', Icons.fact_check_outlined, () => app.ask<Object?>('recheck', {'id': id})),
          b(torrent ? 'Copy magnet link' : 'Copy link', Icons.copy_rounded, () async {
            final text = torrent ? await app.ask<String>('magnet', {'id': id}) : '${d?['url'] ?? ''}';
            await app.copy(text);
            if (context.mounted) say(context, 'Copied');
          }),
          b('Speed limit', Icons.speed_rounded, () => _limit(context, id, torrent)),
          if (plain && !done)
            b('Connections', Icons.call_split_rounded, () async {
              final n = await askText(
                context,
                'Connections for this download',
                '${d?['connsWanted'] ?? 0}',
                hint: '0 uses the number from the settings',
                action: 'Set',
              );
              if (n == null) return;
              await app.ask<Object?>('setConnections', {'id': id, 'n': int.tryParse(n.trim()) ?? 0});
              await app.refreshDetail();
            }),
          if (!torrent)
            b('Rename', Icons.drive_file_rename_outline_rounded, () async {
              final name = await askText(context, 'Rename', '${r['path']}'.split(Platform.pathSeparator).last);
              if (name != null) await app.ask<Object?>('relocate', {'id': id, 'name': name});
            }),
          if (!Platform.isAndroid)
            b('Move to another folder', Icons.drive_file_move_outline, () async {
              final dir = await getDirectoryPath(initialDirectory: '${r['dir']}');
              if (dir != null) await app.ask<Object?>('relocate', {'id': id, 'dir': dir});
            }),
          b('Remove', Icons.delete_outline_rounded, () => removeEntries(context, app, [r]), color: t.bad),
        ],
      ),
    );
  }

  Widget _sequential(BuildContext context, Tone t) {
    final on = r['ordered'] == true;
    return Tooltip(
      message: on
          ? 'Pieces come from the start to the end, for watching while it downloads'
          : 'Fetch the pieces from the start to the end, for watching while it downloads',
      child: TextButton.icon(
        style: TextButton.styleFrom(
          backgroundColor: on ? t.soft : (t.dark ? t.raised : t.paper),
          foregroundColor: on ? t.accent : t.ink,
          minimumSize: const Size(0, 38),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        onPressed: () => attempt(context, () => setSequential(context, app, r, !on)),
        icon: Icon(on ? Icons.check_rounded : Icons.format_list_numbered_rounded, size: 17),
        label: const Text('Sequential'),
      ),
    );
  }

  Future<void> _relink(BuildContext context, String id) async {
    final c = TextEditingController();
    var force = false;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          title: const Text('Carry on from a new link'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'For links that ran out. The new one has to lead to the same file: the size is compared, and a few places that are here already.',
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: c,
                  autofocus: true,
                  decoration: const InputDecoration(hintText: 'https://'),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: force,
                  onChanged: (v) => set(() => force = v == true),
                  title: const Text('Only compare the size', style: TextStyle(fontSize: 13)),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Use this link')),
          ],
        ),
      ),
    );
    if (go != true) return;
    final report = await app.ask<Map>('relink', {'id': id, 'link': c.text, 'force': force});
    if (context.mounted) {
      say(
        context,
        force ? 'The link was changed' : 'Same file: ${report['matched']} of ${report['samples']} places match',
      );
    }
  }

  Future<void> _limit(BuildContext context, String id, bool torrent) async {
    final down = TextEditingController(text: '${((d?[torrent ? 'limitDown' : 'limit'] as int? ?? 0) / 1000).round()}');
    final up = TextEditingController(text: '${((d?['limitUp'] as int? ?? 0) / 1000).round()}');
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Speed limit for this entry'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: down,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Down, kB/s (0 for none)'),
            ),
            if (torrent) const SizedBox(height: 10),
            if (torrent)
              TextField(
                controller: up,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Up, kB/s (0 for none)'),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Set')),
        ],
      ),
    );
    if (go != true) return;
    await app.ask<Object?>('setLimit', {
      'id': id,
      'down': (int.tryParse(down.text) ?? 0) * 1000,
      if (torrent) 'up': (int.tryParse(up.text) ?? 0) * 1000,
    });
    await app.refreshDetail();
  }
}

class _FileOverview extends StatelessWidget {
  final Json r, d;
  const _FileOverview({required this.r, required this.d});
  @override
  Widget build(BuildContext context) {
    final total = r['size'] as int? ?? -1, got = r['got'] as int? ?? 0;
    final conns = (d['connections'] as List? ?? const []).cast<Map>();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        const Heading('What is here'),
        RangeMap(
          size: total,
          have: [for (final p in (d['parts'] as List? ?? const [])) (p as List).cast<int>()],
          working: [for (final c in conns) (c['at'] as int? ?? 0, c['to'] as int? ?? 0)],
        ),
        const SizedBox(height: 10),
        Fact('State', statusText(r)),
        Fact('Size', total < 0 ? 'unknown' : '${size(total)} ($total bytes)'),
        Fact('Here', '${size(got)} ${percent(got, total)}'),
        Fact('Speed', speed(r['speed'] as num?)),
        Fact('Time left', span(r['eta'] as num?)),
        Fact('Time spent', span((d['activeMs'] as num? ?? 0) / 1000)),
        Fact(
          'Connections',
          '${conns.length}${(d['connsWanted'] as int? ?? 0) > 0 ? ' of ${d['connsWanted']} asked for' : ''}',
        ),
        Fact('Can resume', r['resumable'] == true ? 'yes' : 'no, this server only sends from the start'),
        Fact('Speed limit', (d['limit'] as int? ?? 0) > 0 ? speed(d['limit'] as num?) : 'none'),
        Fact('Networks', (d['networks'] as List? ?? const []).join(', ')),
        const Heading('Where it comes from'),
        Fact('Link', '${d['url'] ?? ''}', code: true),
        if (d['finalUrl'] != null) Fact('Leads to', '${d['finalUrl']}', code: true),
        for (final m in d['mirrors'] as List? ?? const []) Fact('Mirror', '$m', code: true),
        Fact('Kind', '${d['contentType'] ?? ''}'),
        Fact('Changed', '${d['modified'] ?? ''}'),
        Fact('ETag', '${d['etag'] ?? ''}', code: true),
        Fact('Checksum', '${d['checksum'] ?? ''}', code: true),
        const Heading('Where it goes'),
        Fact('File', '${r['path']}', code: true),
        Fact('Added', when(r['added'] as num?)),
        if ((r['finished'] as int? ?? 0) > 0) Fact('Finished', when(r['finished'] as num?)),
      ],
    );
  }
}

class _MediaOverview extends StatelessWidget {
  final Json r, d;
  const _MediaOverview({required this.r, required this.d});
  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    final total = r['size'] as int? ?? -1, got = r['got'] as int? ?? 0;
    final pieces = d['pieces'] as int? ?? 0, have = d['piecesDone'] as int? ?? 0;
    final own = d['how'] == 'hls', done = r['status'] == 'done';
    final workers = (d['workers'] as List? ?? const []).cast<Map>();
    final choice = '${d['choice'] ?? ''}';
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        const Heading('What is here'),
        Fact('State', statusText(r)),
        Fact('Size', total < 0 ? 'not known yet' : '${done ? '' : 'about '}${size(total)}'),
        Fact('Here', size(got)),
        if (own && pieces > 0) Fact('Pieces', '$have of $pieces'),
        Fact('Speed', speed(r['speed'] as num?)),
        Fact('Time left', span(r['eta'] as num?)),
        Fact('Time spent', span((d['activeMs'] as num? ?? 0) / 1000)),
        Fact('Speed limit', (d['limit'] as int? ?? 0) > 0 ? speed(d['limit'] as num?) : 'none'),
        if (workers.isNotEmpty) ...[
          const Heading('Connections'),
          for (final w in workers)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  SizedBox(
                    width: 26,
                    child: Text(
                      '${w['n']}',
                      style: TextStyle(fontSize: 12.5, color: t.muted, fontFeatures: figures),
                    ),
                  ),
                  Expanded(child: Text('Piece ${w['piece']}, ${w['state']}', style: const TextStyle(fontSize: 12.5))),
                  Text('${w['network']}', style: TextStyle(fontSize: 12, color: t.muted)),
                ],
              ),
            ),
        ],
        const Heading('Where it comes from'),
        Fact('Page', '${d['url'] ?? ''}', code: true),
        Fact('Site', '${r['host'] ?? ''}'),
        Fact('Fetched by', own ? 'OpenFetch, piece by piece' : 'yt-dlp'),
        Fact(
          'Quality',
          own
              ? 'as chosen'
              : switch (choice) {
                  'best' => 'the best there is',
                  'audio' => 'sound only',
                  _ when choice.startsWith('h') => '${choice.substring(1)}p',
                  _ => choice,
                },
        ),
        if (own) Fact('Stream', choice, code: true),
        const Heading('Where it goes'),
        Fact('File', '${r['path']}', code: true),
        Fact('Added', when(r['added'] as num?)),
        if ((r['finished'] as int? ?? 0) > 0) Fact('Finished', when(r['finished'] as num?)),
      ],
    );
  }
}

class _Connections extends StatelessWidget {
  final Json d;
  const _Connections({required this.d});
  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    final conns = (d['connections'] as List? ?? const []).cast<Map>();
    if (conns.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text('No connection is open', style: TextStyle(color: t.muted)),
      );
    }
    String ms(Object? v) => v == null ? '' : '$v ms';
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: conns.length,
      separatorBuilder: (_, _) => const Divider(),
      itemBuilder: (_, i) {
        final c = conns[i];
        final from = c['from'] as int? ?? 0, at = c['at'] as int? ?? 0, to = c['to'] as int? ?? 0;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('#${c['n']}', style: mono.copyWith(color: t.muted)),
                  const SizedBox(width: 10),
                  Expanded(child: Text('${c['network']}  ·  ${c['state']}', style: const TextStyle(fontSize: 13))),
                  Text(speed(c['speed'] as num?), style: const TextStyle(fontSize: 13, fontFeatures: figures)),
                ],
              ),
              const SizedBox(height: 6),
              Bar(to > from ? (at - from) / (to - from) : 0),
              const SizedBox(height: 6),
              Text('bytes $from to $to, now at $at', style: mono.copyWith(color: t.muted)),
              Text(
                [
                  '${c['host']}',
                  if (c['remote'] != null) '${c['remote']}',
                  if (c['local'] != null) 'from ${c['local']}',
                  if (c['protocol'] != null) '${c['protocol']}',
                ].join('  ·  '),
                style: mono.copyWith(color: t.muted),
              ),
              Text(
                [
                  if (c['lookup'] != null) 'lookup ${ms(c['lookup'])}',
                  if (c['connect'] != null) 'connect ${ms(c['connect'])}',
                  if (c['tls'] != null) 'secure ${ms(c['tls'])}',
                  if (c['answer'] != null) 'answer ${ms(c['answer'])}',
                ].join('  ·  '),
                style: mono.copyWith(color: t.muted),
              ),
              if (c['certificate'] != null) Text('${c['certificate']}', style: mono.copyWith(color: t.muted)),
            ],
          ),
        );
      },
    );
  }
}

class _TorrentOverview extends StatelessWidget {
  final Json r, d;
  const _TorrentOverview({required this.r, required this.d});
  @override
  Widget build(BuildContext context) {
    final total = r['size'] as int? ?? -1, got = r['got'] as int? ?? 0;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        const Heading('Pieces'),
        PieceMap(pieces: d['pieces'] as int? ?? 0, have: d['have'] as String?),
        const SizedBox(height: 10),
        Fact('State', statusText(r)),
        Fact(
          'Size',
          total < 0 ? 'not known yet' : '${size(total)}, ${d['pieces']} pieces of ${size(d['pieceSize'] as num?)}',
        ),
        Fact('Here', '${size(got)} ${percent(got, total)}'),
        Fact('Speed', '${speed(r['speed'] as num?)} down, ${speed(r['up'] as num?)} up'),
        Fact('Time left', span(r['eta'] as num?)),
        Fact('Peers', '${r['conns']} connected, ${d['known']} known'),
        Fact('Downloaded', size(d['downloaded'] as num?)),
        Fact('Uploaded', '${size(r['uploaded'] as num?)}, ratio ${(r['ratio'] as num? ?? 0).toStringAsFixed(2)}'),
        Fact('Thrown away', size(d['wasted'] as num?)),
        Fact(
          'Seeding',
          [
            if (d['ratioLimit'] != null) 'until ratio ${d['ratioLimit']}',
            if (d['seedMinutes'] != null) 'for ${d['seedMinutes']} min',
            if (d['ratioLimit'] == null && d['seedMinutes'] == null) 'until paused',
            'so far ${span((d['seededMs'] as num? ?? 0) / 1000)}',
          ].join(', '),
        ),
        Fact(
          'Speed limit',
          '${(d['limitDown'] as int? ?? 0) > 0 ? speed(d['limitDown'] as num?) : 'none'} down, ${(d['limitUp'] as int? ?? 0) > 0 ? speed(d['limitUp'] as num?) : 'none'} up',
        ),
        Fact('Goes through', '${d['route'] ?? ''}'),
        Fact('Sequential', d['ordered'] == true ? 'yes, from the start to the end' : 'no, rarest pieces first'),
        Fact('Private', d['private'] == true ? 'yes, only its trackers hand out peers' : 'no'),
        const Heading('Identity'),
        Fact('Hash', '${d['hash']}', code: true),
        Fact('Folder', '${r['path']}', code: true),
        Fact('Added', when(r['added'] as num?)),
        if ((r['finished'] as int? ?? 0) > 0) Fact('Finished', when(r['finished'] as num?)),
        for (final w in d['webSeeds'] as List? ?? const [])
          Fact('Web seed', '${(w as Map)['url']}  (${w['state']})', code: true),
      ],
    );
  }
}

class _Files extends StatelessWidget {
  final App app;
  final Json d;
  const _Files({required this.app, required this.d});
  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    final files = [
      for (final f in (d['files'] as List? ?? const []).cast<Map>())
        if (f['padding'] != true) f,
    ];
    final all = (d['files'] as List? ?? const []).cast<Map>();
    Future<void> set(int index, int want) => app
        .ask<Object?>('chooseFiles', {
          'id': d['id'],
          'want': [for (final f in all) f['index'] == index ? want : f['want'] as int],
        })
        .then((_) => app.refreshDetail());
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: max(files.length, 1) + 1,
      separatorBuilder: (_, _) => const Divider(),
      itemBuilder: (context, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Sequential download', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(
                        'From the start to the end, for watching while it downloads. Slower for the swarm.',
                        style: TextStyle(fontSize: 12, color: t.muted, height: 1.3),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Toggle(
                  value: d['ordered'] == true,
                  onChanged: (v) => attempt(context, () => setSequential(context, app, d, v)),
                ),
              ],
            ),
          );
        }
        if (files.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Text('The list of files is not here yet', style: TextStyle(color: t.muted)),
          );
        }
        final f = files[i - 1];
        final total = f['size'] as int, got = f['got'] as int, want = f['want'] as int;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${f['path']}', style: TextStyle(fontSize: 13, color: want == 0 ? t.muted : t.ink)),
                    const SizedBox(height: 6),
                    Bar(total > 0 ? got / total : 1, color: want == 0 ? t.muted : null),
                    const SizedBox(height: 4),
                    Text(
                      '${size(got)} of ${size(total)}  ${percent(got, total)}',
                      style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
                    ),
                  ],
                ),
              ),
              if (!Platform.isAndroid || true)
                IconButton(
                  tooltip: 'Play while it downloads',
                  icon: const Icon(Icons.play_circle_outline, size: 20),
                  onPressed: () => attempt(context, () async {
                    final url = await app.ask<String>('playUrl', {'id': d['id'], 'file': f['index']});
                    if (!await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)) {
                      await app.copy(url);
                      if (context.mounted) {
                        say(context, 'No player took it. The address is copied: open it in a player.');
                      }
                    }
                  }),
                ),
              PopupMenuButton<int>(
                tooltip: 'How much this file is wanted',
                initialValue: want,
                onSelected: (v) => attempt(context, () => set(f['index'] as int, v)),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 0, child: Text('Skip')),
                  PopupMenuItem(value: 1, child: Text('Normal')),
                  PopupMenuItem(value: 2, child: Text('First')),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: Text(
                    const ['Skip', 'Normal', 'First'][want.clamp(0, 2)],
                    style: TextStyle(fontSize: 13, color: t.accent),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Peers extends StatelessWidget {
  final Json d;
  const _Peers({required this.d});
  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    final peers = (d['peers'] as List? ?? const []).cast<Map>().toList()
      ..sort((a, b) => (b['down'] as int).compareTo(a['down'] as int));
    if (peers.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text('No peer is connected. ${d['known']} are known.', style: TextStyle(color: t.muted)),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: peers.length,
      separatorBuilder: (_, _) => const Divider(),
      itemBuilder: (_, i) {
        final p = peers[i];
        final has = p['has'] as num?;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('${p['address']}', style: mono.copyWith(color: t.ink)),
                  ),
                  Text(
                    '${speed(p['down'] as num?)} down  ·  ${speed(p['up'] as num?)} up',
                    style: const TextStyle(fontSize: 12, fontFeatures: figures),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                [
                  if ('${p['client']}'.isNotEmpty) '${p['client']}',
                  '${p['kind']}',
                  p['incoming'] == true ? 'came to us' : 'we went to it',
                  if (has != null) 'has ${(has * 100).toStringAsFixed(0)}%',
                ].join('  ·  '),
                style: TextStyle(fontSize: 12, color: t.muted),
              ),
              Text(
                '${p['state']}  ·  got ${size(p['gotFrom'] as num?)}, gave ${size(p['gaveTo'] as num?)}',
                style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Trackers extends StatelessWidget {
  final App app;
  final Json d;
  const _Trackers({required this.app, required this.d});
  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    final list = (d['trackers'] as List? ?? const []).cast<Map>();
    Future<void> add(String title, String hint, String method, String key) async {
      final c = TextEditingController();
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 420,
            child: TextField(
              controller: c,
              autofocus: true,
              decoration: InputDecoration(hintText: hint),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Add')),
          ],
        ),
      );
      if (go == true && context.mounted) {
        await attempt(
          context,
          () => app.ask<Object?>(method, {'id': d['id'], key: c.text}).then((_) => app.refreshDetail()),
        );
      }
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          children: [
            OutlinedButton(
              onPressed: () => add('Add a tracker', 'udp://tracker.example.org:1337/announce', 'addTracker', 'url'),
              child: const Text('Add a tracker'),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: () => add('Add a peer', '203.0.113.5:6881', 'addPeer', 'address'),
              child: const Text('Add a peer'),
            ),
          ],
        ),
        if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              'This torrent has no tracker. Peers come from the DHT and from other peers.',
              style: TextStyle(color: t.muted),
            ),
          ),
        for (final k in list)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText('${k['url']}', style: mono.copyWith(color: t.ink)),
                Text(
                  [
                    '${k['state']}',
                    if (k['seeds'] != null) '${k['seeds']} seeds',
                    if (k['leeches'] != null) '${k['leeches']} downloading',
                    if ((k['peers'] as int? ?? 0) > 0) 'gave ${k['peers']} peers',
                  ].join('  ·  '),
                  style: TextStyle(fontSize: 12, color: t.muted),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
