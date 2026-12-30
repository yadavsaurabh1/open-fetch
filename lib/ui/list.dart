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

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app.dart';
import 'format.dart';
import 'parts.dart';
import 'theme.dart';

/// The ways to narrow the list down by what an entry is doing.
const states = <(String, String, IconData)>[
  ('all', 'All', Icons.inbox_outlined),
  ('active', 'Downloading', Icons.south_rounded),
  ('waiting', 'Waiting', Icons.schedule_rounded),
  ('paused', 'Paused', Icons.pause_rounded),
  ('seeding', 'Seeding', Icons.north_rounded),
  ('done', 'Finished', Icons.check_rounded),
  ('failed', 'Failed', Icons.error_outline_rounded),
];

/// The ways to narrow it down by what an entry is.
const kinds = <(String, String, IconData)>[
  ('video', 'Video', Icons.movie_outlined),
  ('music', 'Music', Icons.music_note_outlined),
  ('pictures', 'Pictures', Icons.image_outlined),
  ('documents', 'Documents', Icons.description_outlined),
  ('archives', 'Archives', Icons.inventory_2_outlined),
  ('programs', 'Programs', Icons.terminal_rounded),
  ('torrent', 'Torrents', Icons.hub_outlined),
];

const sorts = <String, String>{
  'added': 'Date added',
  'name': 'Name',
  'size': 'Size',
  'progress': 'Progress',
  'speed': 'Speed',
  'status': 'State',
};

bool isWaiting(Json r) => r['want'] == true && '${r['waiting'] ?? ''}'.isNotEmpty && !isActive(r);
bool isDone(Json r) => r['status'] == 'done' || r['status'] == 'seeding';

bool passes(Json r, String filter) => switch (filter) {
  'all' => true,
  'active' => isActive(r) && !isWaiting(r),
  'waiting' => isWaiting(r),
  'paused' => r['status'] == 'paused' && !isWaiting(r),
  'seeding' => r['status'] == 'seeding',
  'done' => isDone(r),
  'failed' => r['status'] == 'failed',
  'torrent' => r['kind'] == 'torrent',
  final k => r['type'] == k,
};

IconData iconOf(Json r) => switch ('${r['type']}') {
  'video' => Icons.movie_outlined,
  'music' => Icons.music_note_outlined,
  'pictures' => Icons.image_outlined,
  'documents' => Icons.description_outlined,
  'archives' => Icons.inventory_2_outlined,
  'programs' => Icons.terminal_rounded,
  'folder' => Icons.folder_outlined,
  _ => r['kind'] == 'torrent' ? Icons.hub_outlined : Icons.insert_drive_file_outlined,
};

double progressOf(Json r) {
  final total = r['size'] as int? ?? -1, got = r['got'] as int? ?? 0;
  return total > 0 ? (got / total).clamp(0, 1).toDouble() : (isDone(r) ? 1 : 0);
}

List<Json> arrange(List<Json> rows, String by, bool down) {
  int cmp(Json a, Json b) => switch (by) {
    'name' => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()),
    'size' => (a['size'] as int? ?? 0).compareTo(b['size'] as int? ?? 0),
    'progress' => progressOf(a).compareTo(progressOf(b)),
    'speed' => (a['speed'] as int? ?? 0).compareTo(b['speed'] as int? ?? 0),
    'status' => statusText(a).compareTo(statusText(b)),
    _ => (a['added'] as int? ?? 0).compareTo(b['added'] as int? ?? 0),
  };
  final out = [...rows]..sort(cmp);
  return down ? out.reversed.toList() : out;
}

Color stateColor(Tone t, Json r) => r['status'] == 'failed'
    ? t.bad
    : isDone(r)
    ? t.good
    : isWaiting(r)
    ? t.warn
    : isActive(r)
    ? t.accent
    : t.faint;

/// What can be done with one entry, for the menu behind the three dots and the right mouse button.
List<PopupMenuEntry<String>> entryMenu(Json r) {
  final done = r['status'] == 'done', torrent = r['kind'] == 'torrent', want = r['want'] == true;
  PopupMenuItem<String> item(String v, String label, IconData icon, {bool on = false}) => PopupMenuItem(
    value: v,
    height: 38,
    child: Row(
      children: [
        Icon(icon, size: 17),
        const SizedBox(width: 10),
        Text(label),
        if (on) ...[const SizedBox(width: 14), const Spacer(), const Icon(Icons.check_rounded, size: 17)],
      ],
    ),
  );
  return [
    if (!done) item('want', want ? 'Pause' : 'Start', want ? Icons.pause_rounded : Icons.play_arrow_rounded),
    if (isDone(r) && !Platform.isAndroid) item('open', 'Open', Icons.open_in_new_rounded),
    if (!Platform.isAndroid) item('folder', 'Show in folder', Icons.folder_open_outlined),
    item('copy', torrent ? 'Copy magnet link' : 'Copy link', Icons.link_rounded),
    const PopupMenuDivider(),
    item('top', 'Move to the top', Icons.vertical_align_top_rounded),
    item('bottom', 'Move to the bottom', Icons.vertical_align_bottom_rounded),
    if (r['kind'] != 'torrent') item('rename', 'Rename', Icons.drive_file_rename_outline_rounded),
    if (!Platform.isAndroid) item('moveTo', 'Move to another folder', Icons.drive_file_move_outline),
    if (r['kind'] == 'file' && !done) item('restart', 'Start over', Icons.restart_alt_rounded),
    if (torrent && !done)
      item('ordered', 'Sequential download', Icons.format_list_numbered_rounded, on: r['ordered'] == true),
    if (torrent) item('recheck', 'Check files', Icons.fact_check_outlined),
    const PopupMenuDivider(),
    item('remove', 'Remove', Icons.delete_outline_rounded),
  ];
}

Future<void> runEntryAction(BuildContext context, App app, Json r, String action) async {
  final id = '${r['id']}';
  await attempt(context, () async {
    switch (action) {
      case 'want':
        await app.ask<Object?>('want', {'id': id, 'run': r['want'] != true});
      case 'open':
        await launchUrl(Uri.file('${r['path']}'));
      case 'folder':
        await launchUrl(Uri.directory('${r['dir']}'));
      case 'copy':
        final text = r['kind'] == 'torrent'
            ? await app.ask<String>('magnet', {'id': id})
            : '${(await app.ask<Map>('detail', {'id': id}))['url'] ?? ''}';
        await app.copy(text);
        if (context.mounted) say(context, 'Copied');
      case 'top':
        await app.ask<Object?>('move', {'id': id, 'to': 0});
      case 'bottom':
        await app.ask<Object?>('move', {'id': id, 'to': app.rows.length - 1});
      case 'rename':
        final name = await askText(context, 'Rename', '${r['path']}'.split(Platform.pathSeparator).last);
        if (name != null) await app.ask<Object?>('relocate', {'id': id, 'name': name});
      case 'moveTo':
        final dir = await getDirectoryPath(initialDirectory: '${r['dir']}');
        if (dir != null) await app.ask<Object?>('relocate', {'id': id, 'dir': dir});
      case 'restart':
        await app.ask<Object?>('restart', {'id': id});
      case 'ordered':
        await setSequential(context, app, r, r['ordered'] != true);
      case 'recheck':
        await app.ask<Object?>('recheck', {'id': id});
      case 'remove':
        await removeEntries(context, app, [r]);
    }
  });
}

Future<void> setSequential(BuildContext context, App app, Json r, bool on) async {
  await app.ask<Object?>('setOrdered', {'id': r['id'], 'on': on});
  await app.refreshDetail();
  if (context.mounted) {
    say(context, on ? 'Pieces now come from the start to the end' : 'Pieces come rarest first again');
  }
}

/// Asks once, then removes all of [rows].
Future<void> removeEntries(BuildContext context, App app, List<Json> rows) async {
  if (rows.isEmpty) return;
  var files = false;
  final one = rows.length == 1;
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, set) => AlertDialog(
        title: Text(one ? 'Remove this entry?' : 'Remove ${rows.length} entries?'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (one) Text('${rows.first['name']}', maxLines: 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 8),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => set(() => files = !files),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Checkbox(value: files, onChanged: (v) => set(() => files = v == true)),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Delete finished files too',
                              style: TextStyle(fontSize: 13.5, color: Tone.of(context).ink),
                            ),
                            const Text('Unfinished files are always deleted', style: TextStyle(fontSize: 12)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Tone.of(context).bad,
              foregroundColor: Tone.of(context).dark ? Tone.of(context).onAccent : Colors.white,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    ),
  );
  if (go != true || !context.mounted) return;
  final m = ScaffoldMessenger.maybeOf(context);
  await app.removeSoon(rows, files: files);
  m
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 6),
        content: Text(one ? 'Removed ${rows.first['name']}' : 'Removed ${rows.length} entries'),
        action: SnackBarAction(label: 'Undo', onPressed: app.undoRemove),
      ),
    );
}

class EntryRow extends StatefulWidget {
  final App app;
  final Json r;
  final bool selected, picking, picked;
  final VoidCallback onTap, onPick;
  const EntryRow({
    super.key,
    required this.app,
    required this.r,
    required this.selected,
    required this.onTap,
    required this.onPick,
    this.picking = false,
    this.picked = false,
  });
  @override
  State<EntryRow> createState() => _EntryRowState();
}

class _EntryRowState extends State<EntryRow> {
  bool hover = false;

  Future<void> _menu(Offset at) async {
    final box = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(at & Size.zero, Offset.zero & box.size),
      items: entryMenu(widget.r),
    );
    if (v != null && mounted) await runEntryAction(context, widget.app, widget.r, v);
  }

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context), r = widget.r, app = widget.app;
    final total = r['size'] as int? ?? -1, got = r['got'] as int? ?? 0;
    final failed = r['status'] == 'failed', done = isDone(r), active = isActive(r) && !isWaiting(r);
    final want = r['want'] == true;
    final color = stateColor(t, r);
    final rate = r['speed'] as int? ?? 0, up = r['up'] as int? ?? 0, eta = r['eta'] as int? ?? -1;
    final conns = r['conns'] as int? ?? 0;
    final compact = MediaQuery.sizeOf(context).width < 600;
    final facts = compact
        ? [
            if (active && rate > 0) speed(rate),
            if (active && eta >= 0) '${span(eta)} left' else if (total >= 0) size(total),
          ]
        : [
            if (total >= 0) done ? size(total) : '${size(got)} of ${size(total)}' else if (got > 0) size(got),
            if (active && eta >= 0) '${span(eta)} left',
            if (conns > 0) r['kind'] == 'torrent' ? '$conns peers' : '$conns connections',
            if (up > 0) '↑ ${speed(up)}',
          ];
    final kindColor = t.kind(r['kind'] == 'torrent' && r['type'] == 'other' ? 'torrents' : '${r['type']}');
    if (app.look['compact'] == true) {
      // one line for each entry, for long lists
      return MouseRegion(
        onEnter: (_) => setState(() => hover = true),
        onExit: (_) => setState(() => hover = false),
        child: GestureDetector(
          onSecondaryTapUp: (d) => _menu(d.globalPosition),
          onLongPress: widget.onPick,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            margin: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: widget.selected || widget.picked
                  ? t.soft
                  : hover
                  ? t.ink.withValues(alpha: 0.04)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: widget.picking ? widget.onPick : widget.onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 0, 0),
                child: Row(
                  children: [
                    if (widget.picking)
                      SizedBox(
                        width: 24,
                        height: 24,
                        child: Checkbox(value: widget.picked, onChanged: (_) => widget.onPick()),
                      )
                    else
                      Icon(iconOf(r), size: 17, color: kindColor),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 5,
                      child: Text(
                        '${r['name']}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: compact ? 54 : 90,
                      child: Bar(
                        progressOf(r),
                        color: done ? t.good.withValues(alpha: 0.55) : color,
                        busy: isPreparing(r),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: compact ? 3 : 4,
                      child: Text(
                        [
                          if (failed || !active || rate == 0) statusText(r) else speed(rate),
                          if (!compact && total > 0 && !done) percent(got, total),
                          if (!compact && total >= 0) size(total),
                          if (!compact && active && eta >= 0) '${span(eta)} left',
                        ].join('  ·  '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: failed ? t.bad : t.muted, fontFeatures: figures),
                      ),
                    ),
                    if (r['status'] != 'done')
                      IconButton(
                        tooltip: want ? 'Pause' : 'Start',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(want ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 19),
                        onPressed: () =>
                            attempt(context, () => app.ask<Object?>('want', {'id': r['id'], 'run': !want})),
                      )
                    else
                      const SizedBox(width: 36),
                    PopupMenuButton<String>(
                      tooltip: 'More',
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.more_vert_rounded, size: 18),
                      itemBuilder: (_) => entryMenu(r),
                      onSelected: (v) => runEntryAction(context, app, r, v),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    return MouseRegion(
      onEnter: (_) => setState(() => hover = true),
      onExit: (_) => setState(() => hover = false),
      child: GestureDetector(
        onSecondaryTapUp: (d) => _menu(d.globalPosition),
        onLongPress: widget.onPick,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
          decoration: BoxDecoration(
            color: widget.selected || widget.picked
                ? t.soft
                : hover
                ? t.ink.withValues(alpha: 0.04)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: widget.picking ? widget.onPick : widget.onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
              child: Row(
                children: [
                  if (widget.picking)
                    SizedBox(
                      width: 38,
                      height: 38,
                      child: Checkbox(value: widget.picked, onChanged: (_) => widget.onPick()),
                    )
                  else
                    KindTile(iconOf(r), kindColor),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${r['name']}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                              ),
                            ),
                            if (active && rate > 0 && !compact)
                              Padding(
                                padding: const EdgeInsets.only(left: 10),
                                child: Text(
                                  speed(rate),
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: t.ink,
                                    fontFeatures: figures,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 7),
                        Bar(progressOf(r), color: done ? t.good.withValues(alpha: 0.55) : color, busy: isPreparing(r)),
                        const SizedBox(height: 7),
                        Row(
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              flex: 0,
                              child: Text(
                                statusText(r),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: failed ? t.bad : t.muted,
                                ),
                              ),
                            ),
                            if (total > 0 && !done)
                              Text(
                                '  ${percent(got, total)}',
                                style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
                              ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                facts.join('  ·  '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.end,
                                style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (r['status'] != 'done')
                    IconButton(
                      tooltip: want ? 'Pause' : 'Start',
                      icon: Icon(want ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 22),
                      onPressed: () => attempt(context, () => app.ask<Object?>('want', {'id': r['id'], 'run': !want})),
                    )
                  else if (!Platform.isAndroid)
                    IconButton(
                      tooltip: 'Show in folder',
                      icon: const Icon(Icons.folder_open_outlined, size: 20),
                      onPressed: () => runEntryAction(context, app, r, 'folder'),
                    ),
                  PopupMenuButton<String>(
                    tooltip: 'More',
                    icon: const Icon(Icons.more_vert_rounded, size: 20),
                    itemBuilder: (_) => entryMenu(r),
                    onSelected: (v) => runEntryAction(context, app, r, v),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The list with what is chosen in the sidebar or the chips applied.
class EntryList extends StatelessWidget {
  final App app;
  final String filter, search;
  final Set<String> picked;
  final void Function(String id) onOpen, onPick;
  final VoidCallback onAdd;
  const EntryList({
    super.key,
    required this.app,
    required this.filter,
    required this.search,
    required this.picked,
    required this.onOpen,
    required this.onPick,
    required this.onAdd,
  });

  @override
  Widget build(BuildContext context) {
    final rows = arrange(
      [
        for (final r in app.rows)
          if (passes(r, filter) && (search.isEmpty || '${r['name']}'.toLowerCase().contains(search))) r,
      ],
      '${app.look['sort']}',
      app.look['newestFirst'] != false,
    );
    if (rows.isEmpty) {
      if (app.rows.isEmpty) {
        return Empty(
          icon: Icons.south_rounded,
          title: 'Nothing here yet',
          text: 'Add a link, a magnet or a torrent file. A link that is copied already is picked up by itself.',
          action: FilledButton.icon(
            onPressed: onAdd,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Add a download'),
          ),
        );
      }
      return Empty(
        icon: Icons.filter_list_off_rounded,
        title: 'Nothing matches',
        text: search.isEmpty ? 'No entry is in this group right now.' : 'No name contains "$search".',
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(top: 4, bottom: 96),
      itemCount: rows.length,
      itemBuilder: (_, i) {
        final id = '${rows[i]['id']}';
        return EntryRow(
          key: ValueKey(id),
          app: app,
          r: rows[i],
          selected: id == app.selected,
          picking: picked.isNotEmpty,
          picked: picked.contains(id),
          onTap: () => onOpen(id),
          onPick: () => onPick(id),
        );
      },
    );
  }
}
