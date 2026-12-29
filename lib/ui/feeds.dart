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

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import 'format.dart';
import 'parts.dart';
import 'theme.dart';

/// Feeds that are watched, and the rules that pick what to download from them.
class FeedsPage extends StatelessWidget {
  final App app;
  const FeedsPage({super.key, required this.app});

  Future<void> _edit(BuildContext context, [Json? old]) async {
    final feed = await showDialog<Json>(
      context: context,
      builder: (_) => _FeedDialog(old: old),
    );
    if (feed == null || !context.mounted) return;
    final list = [
      for (final f in app.feeds)
        if (f['url'] != old?['url']) f,
      feed,
    ];
    await attempt(context, () => app.saveFeeds(list));
  }

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    if (app.feeds.isEmpty) {
      return Empty(
        icon: Icons.rss_feed_rounded,
        title: 'No feeds yet',
        text: 'A feed is a list a site keeps of what it publishes. Give one a rule, and new entries that match are downloaded by themselves.',
        action: FilledButton.icon(
          onPressed: () => _edit(context),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Add a feed'),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(28, 4, 28, 28),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () => _edit(context),
            icon: const Icon(Icons.add_rounded, size: 17),
            label: const Text('Add a feed'),
          ),
        ),
        for (final f in app.feeds)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 6, 10),
                    child: Row(
                      children: [
                        KindTile(Icons.rss_feed_rounded, f['on'] == true ? t.accent : t.faint, size: 36),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${f['name']}'.isEmpty ? '${f['url']}' : '${f['name']}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  f['on'] == true ? 'Every ${f['minutes']} min' : 'Off',
                                  'looked at ${when(f['checked'] as num?)}',
                                  '${(f['rules'] as List).length} rules',
                                ].join('  ·  '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
                              ),
                              if ('${f['error'] ?? ''}'.isNotEmpty)
                                Text('${f['error']}', style: TextStyle(fontSize: 12, color: t.bad)),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Look now',
                          icon: const Icon(Icons.refresh_rounded, size: 19),
                          onPressed: () => attempt(context, () async {
                            await app.ask<Object?>('checkFeed', {'url': f['url']});
                            await app.loadFeeds();
                          }),
                        ),
                        IconButton(
                          tooltip: 'Change',
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          onPressed: () => _edit(context, f),
                        ),
                        IconButton(
                          tooltip: 'Remove',
                          icon: const Icon(Icons.delete_outline_rounded, size: 19),
                          onPressed: () => attempt(
                            context,
                            () => app.saveFeeds([
                              for (final o in app.feeds)
                                if (o['url'] != f['url']) o,
                            ]),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(color: t.line),
                  for (final it in ((f['items'] as List?) ?? const []).cast<Map>().take(30))
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 3, 6, 3),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${it['title']}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                          if (it['added'] == true)
                            Padding(padding: const EdgeInsets.only(left: 8), child: Chip2('Added', t.good)),
                          if ((it['size'] as int? ?? 0) > 0)
                            Padding(
                              padding: const EdgeInsets.only(left: 10),
                              child: Text(
                                size(it['size'] as num?),
                                style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
                              ),
                            ),
                          IconButton(
                            tooltip: 'Download this one',
                            icon: const Icon(Icons.south_rounded, size: 18),
                            onPressed: () => attempt(context, () async {
                              await app.ask<String>('add', {'url': it['link']});
                              if (context.mounted) say(context, 'Added');
                            }),
                          ),
                        ],
                      ),
                    ),
                  if (f['items'] == null)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text('Not looked at yet', style: TextStyle(fontSize: 12.5, color: t.muted)),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _FeedDialog extends StatefulWidget {
  final Json? old;
  const _FeedDialog({this.old});
  @override
  State<_FeedDialog> createState() => _FeedDialogState();
}

class _FeedDialogState extends State<_FeedDialog> {
  late final url = TextEditingController(text: '${widget.old?['url'] ?? ''}');
  late final name = TextEditingController(text: '${widget.old?['name'] ?? ''}');
  late final minutes = TextEditingController(text: '${widget.old?['minutes'] ?? 30}');
  late bool on = widget.old?['on'] != false;
  late final rules = [
    for (final r in (widget.old?['rules'] as List? ?? const [])) {...(r as Map).cast<String, Object?>()},
  ];

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    Widget field(Map<String, Object?> r, String key, String label) => Expanded(
      child: TextFormField(
        initialValue: '${r[key] ?? ''}',
        decoration: InputDecoration(labelText: label),
        style: const TextStyle(fontSize: 13),
        onChanged: (v) => r[key] = v,
      ),
    );
    return AlertDialog(
      title: Text(widget.old == null ? 'Add a feed' : 'Change the feed'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: url,
                enabled: widget.old == null,
                decoration: const InputDecoration(labelText: 'Address of the feed'),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: name,
                      decoration: const InputDecoration(labelText: 'Name (empty takes the feed\'s own)'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 120,
                    child: TextField(
                      controller: minutes,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Every, min'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Toggle(value: on, onChanged: (v) => setState(() => on = v)),
                ],
              ),
              Heading(
                'Rules',
                trailing: TextButton(
                  onPressed: () => setState(() => rules.add({'name': '', 'include': '', 'exclude': '', 'dir': ''})),
                  child: const Text('Add a rule'),
                ),
              ),
              Text(
                'All words of "has" must be in the title, none of "has not". A pattern goes between slashes: /s\\d+e\\d+.*1080p/',
                style: TextStyle(fontSize: 12, color: t.muted),
              ),
              for (final r in rules)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          field(r, 'include', 'Title has'),
                          const SizedBox(width: 8),
                          field(r, 'exclude', 'Title has not'),
                          IconButton(
                            icon: const Icon(Icons.close, size: 16),
                            onPressed: () => setState(() => rules.remove(r)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(children: [field(r, 'dir', 'Folder (empty for the usual one)'), const SizedBox(width: 40)]),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(context, <String, Object?>{
            ...?widget.old,
            'url': url.text.trim(),
            'name': name.text.trim(),
            'minutes': int.tryParse(minutes.text) ?? 30,
            'on': on,
            'rules': rules,
          }),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
