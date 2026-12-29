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

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/updates.dart';
import 'format.dart';
import 'theme.dart';

/// Asks about an update. Small ones that install by themselves never come here.
class UpdatePrompt extends StatefulWidget {
  final App app;
  final String version;
  const UpdatePrompt(this.app, this.version, {super.key});
  @override
  State<UpdatePrompt> createState() => _UpdatePromptState();
}

class _UpdatePromptState extends State<UpdatePrompt> {
  bool _gone = false;
  App get app => widget.app;

  @override
  void initState() {
    super.initState();
    app.addListener(_changed);
  }

  @override
  void dispose() {
    app.removeListener(_changed);
    super.dispose();
  }

  // answered, or the install fell through: either way the window goes, once
  void _changed() {
    if (!mounted) return;
    if (!_gone && !app.installing && app.updatePrompt == null) {
      _gone = true;
      Navigator.of(context).pop();
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context), big = app.updateSize;
    return AlertDialog(
      title: Text('OpenFetch ${widget.version} is out'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: app.installing
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(app.installLine),
                  const SizedBox(height: 14),
                  LinearProgressIndicator(minHeight: 2, color: t.accent),
                ],
              )
            : Text(
                'You have $appVersion. '
                '${Platform.isAndroid ? 'Update fetches the new version and hands it to Android to install.' : 'Update fetches the new version and starts OpenFetch again.'} '
                'What is downloading goes on afterwards, and your list and settings stay as they are.'
                '${big == null ? '' : ' It is ${size(big)}.'}',
                style: TextStyle(color: t.muted, height: 1.5),
              ),
      ),
      actions: app.installing
          ? null
          : [
              TextButton(onPressed: () => app.dismissUpdate(skip: true), child: const Text('Skip this version')),
              TextButton(onPressed: () => app.dismissUpdate(skip: false), child: const Text('Later')),
              FilledButton(onPressed: app.installUpdate, child: const Text('Update')),
            ],
    );
  }
}
