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

/// Which ways out there are, which of them are used, and why the others are not.
class NetworksPage extends StatelessWidget {
  final App app;
  const NetworksPage({super.key, required this.app});

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context), s = app.state, set = app.settings;
    final off = (set['offNetworks'] as List? ?? const []).cast<String>();
    String why(Json n) {
      if (n['used'] == true) return 'In use';
      if (n['error'] != null) return '${n['error']}';
      if (off.contains(n['id'])) return 'Switched off in the settings';
      if (n['kind'] == 'vpn') return 'A VPN is not one of several ways: it carries all of them';
      if (n['metered'] == true && set['metered'] != true) return 'Metered, and those are not allowed in the settings';
      if (s['vpn'] != null && set['aroundVpn'] != true) return 'Left alone so that nothing goes around the VPN';
      if (set['combine'] == false) return 'Only the main network is used: combining is off';
      return 'Not in use';
    }

    Widget tile(String label, String value, IconData icon, {Color? color, String? note}) => Panel(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: color ?? t.muted),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.muted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, fontFeatures: figures),
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                note,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: t.muted, height: 1.3),
              ),
            ),
        ],
      ),
    );
    final limitDown = s['limitDown'] as int? ?? 0, limitUp = s['limitUp'] as int? ?? 0;
    final tiles = [
      tile(
        'Down',
        speed(s['down'] as num?),
        Icons.south_rounded,
        color: t.accent,
        note: limitDown > 0 ? 'Limited to ${speed(limitDown)}' : 'No limit',
      ),
      tile(
        'Up',
        speed(s['up'] as num?),
        Icons.north_rounded,
        note: limitUp > 0 ? 'Limited to ${speed(limitUp)}' : 'No limit',
      ),
      tile(
        'Schedule',
        s['held'] == true
            ? 'Holding'
            : (s['rule'] as int? ?? -1) >= 0
            ? 'Entry ${(s['rule'] as int) + 1}'
            : 'Free',
        Icons.schedule_rounded,
        color: s['held'] == true ? t.warn : null,
        note: s['held'] == true
            ? 'Everything is held by entry ${(s['rule'] as int) + 1}'
            : (s['rule'] as int? ?? -1) >= 0
            ? 'It sets the speed right now'
            : 'No entry covers this hour',
      ),
      tile(
        'VPN',
        s['vpn'] == null ? 'None' : '${s['vpn']}',
        Icons.vpn_lock_outlined,
        color: s['vpn'] == null ? null : t.good,
        note: s['vpn'] == null
            ? 'Nothing to stay inside of'
            : set['aroundVpn'] == true
            ? 'The settings allow going around it'
            : 'Everything stays inside it',
      ),
      tile(
        'OpenAir WARP',
        s['warp'] == true ? 'Answers' : 'Silent',
        Icons.shield_outlined,
        color: s['warp'] == true ? t.good : null,
        note: 'at ${set['warpAddress']}',
      ),
      tile('Torrents', 'Port ${s['port'] ?? 'closed'}', Icons.hub_outlined, note: '${s['nodes'] ?? 0} DHT nodes known'),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final cols = box.maxWidth >= 900
            ? 3
            : box.maxWidth >= 520
            ? 2
            : 1;
        final pad = box.maxWidth >= 600 ? 28.0 : 16.0;
        final w = (box.maxWidth - pad * 2 - (cols - 1) * 12) / cols;
        return ListView(
          padding: EdgeInsets.fromLTRB(pad, 4, pad, 28),
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [for (final x in tiles) SizedBox(width: w, child: x)],
            ),
            if (s['problem'] != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text('${s['problem']}', style: TextStyle(fontSize: 13, color: t.bad)),
              ),
            const Heading('Ways out'),
            if (app.networks.isEmpty)
              Panel(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'The system chooses the way. No separate networks were found.',
                  style: TextStyle(color: t.muted, fontSize: 13),
                ),
              ),
            for (final n in app.networks)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Panel(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      KindTile(switch ('${n['kind']}') {
                        'wifi' => Icons.wifi_rounded,
                        'ethernet' => Icons.settings_ethernet_rounded,
                        'mobile' => Icons.signal_cellular_alt_rounded,
                        'vpn' => Icons.vpn_lock_outlined,
                        _ => Icons.lan_outlined,
                      }, n['used'] == true ? t.good : t.faint),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text('${n['name']}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                                if (n['used'] == true) Chip2('In use', t.good),
                                if (n['default'] == true) Chip2('Main', t.muted),
                                if (n['metered'] == true) Chip2('Metered', t.warn),
                              ],
                            ),
                            if (n['used'] != true)
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Text(
                                  why(n),
                                  style: TextStyle(fontSize: 12.5, color: n['error'] != null ? t.warn : t.muted),
                                ),
                              ),
                            const SizedBox(height: 6),
                            SelectableText(
                              ['${n['id']}', ...(n['addresses'] as List? ?? const []).map((a) => '$a')].join('\n'),
                              style: mono.copyWith(color: t.muted),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
