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

/// What a web page says about the film or sound on it.
class PageFinds {
  final String title;
  final String? picture;

  /// Addresses of stream lists and of plain media files, the likeliest first.
  final List<Uri> streams, files;
  const PageFinds(this.title, this.picture, this.streams, this.files);

  bool get isEmpty => streams.isEmpty && files.isEmpty;
}

const _fileEndings = {'mp4', 'm4v', 'webm', 'mov', 'mkv', 'mp3', 'm4a', 'ogg', 'opus', 'flac', 'wav'};

String _plain(String s) => s
    .replaceAll(r'\/', '/')
    .replaceAll(r'\u0026', '&')
    .replaceAll(r'\u002F', '/')
    .replaceAll(r'\u003d', '=')
    .replaceAll('&amp;', '&')
    .replaceAll('&#38;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>');

String? _ending(Uri u) {
  final last = u.pathSegments.lastOrNull ?? '';
  final dot = last.lastIndexOf('.');
  return dot < 0 ? null : last.substring(dot + 1).toLowerCase();
}

/// Looks through a page for media that can be fetched without knowing the site: what the page
/// names for sharing, its own player tags, and any stream list or media file it mentions.
PageFinds lookThrough(String html, Uri at) {
  final streams = <Uri>[], files = <Uri>[];
  void take(String? raw) {
    if (raw == null) return;
    final text = _plain(raw.trim());
    if (text.isEmpty || text.startsWith('blob:') || text.startsWith('data:')) return;
    final Uri u;
    try {
      u = at.resolve(text);
    } on FormatException {
      return;
    }
    if (u.scheme != 'http' && u.scheme != 'https') return;
    final end = _ending(u);
    if (end == 'm3u8' || end == 'mpd') {
      if (!streams.contains(u)) streams.add(u);
    } else if (_fileEndings.contains(end)) {
      if (!files.contains(u)) files.add(u);
    }
  }

  String? meta(String name) {
    for (final m in RegExp('<meta[^>]+>', caseSensitive: false).allMatches(html)) {
      final tag = m[0]!;
      final key = RegExp('''(?:property|name)\\s*=\\s*["']([^"']+)["']''', caseSensitive: false).firstMatch(tag)?[1];
      if (key?.toLowerCase() != name) continue;
      final v = RegExp(
        '''content\\s*=\\s*"([^"]*)"|content\\s*=\\s*'([^']*)\'''',
        caseSensitive: false,
      ).firstMatch(tag);
      final got = v?[1] ?? v?[2];
      if (got != null && got.isNotEmpty) return _plain(got);
    }
    return null;
  }

  for (final name in const [
    'og:video:secure_url',
    'og:video:url',
    'og:video',
    'twitter:player:stream',
    'og:audio:secure_url',
    'og:audio',
  ]) {
    take(meta(name));
  }
  for (final m in RegExp(
    '''<(?:video|audio|source)\\b[^>]*?\\ssrc\\s*=\\s*["']([^"']+)["']''',
    caseSensitive: false,
  ).allMatches(html)) {
    take(m[1]);
  }
  for (final m in RegExp('''"(?:contentUrl|embedUrl|file|src|hls|hlsUrl|dash|dashUrl|manifestUrl|url)"\\s*:\\s*"([^"]+)"''').allMatches(html)) {
    take(m[1]);
  }
  for (final m in RegExp(
    r'''https?:(?:\\?/){2}[^\s"'<>\\]+(?:\\/[^\s"'<>\\]*)*\.(?:m3u8|mpd|mp4|webm|m4a|mp3)(?:\?[^\s"'<>]*)?''',
    caseSensitive: false,
  ).allMatches(html)) {
    take(m[0]);
  }

  // stream lists are often named without the site in front, inside a script
  for (final m in RegExp(
    r'''["']([^"'\s<>]+\.(?:m3u8|mpd)(?:\?[^"'\s<>]*)?)["']''',
    caseSensitive: false,
  ).allMatches(html)) {
    take(m[1]!.replaceAll(r'\/', '/'));
  }

  var title = meta('og:title') ?? meta('twitter:title') ?? '';
  if (title.isEmpty) {
    final t = RegExp('<title[^>]*>([^<]*)</title>', caseSensitive: false).firstMatch(html)?[1];
    title = _plain((t ?? '').trim());
  }
  final picture = meta('og:image') ?? meta('twitter:image');
  return PageFinds(title.replaceAll(RegExp(r'\s+'), ' ').trim(), picture, streams, files);
}

/// True when [text] is a web page and not a file that only looks like text.
bool looksLikePage(String? contentType) {
  final t = (contentType ?? '').toLowerCase();
  return t.startsWith('text/html') || t.startsWith('application/xhtml');
}

bool looksLikeStream(String? contentType, Uri at) {
  final t = (contentType ?? '').toLowerCase();
  return t.contains('mpegurl') || _ending(at) == 'm3u8';
}
