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

import 'package:openfetch_engine/src/media/page.dart';
import 'package:openfetch_engine/src/media/tool.dart';
import 'package:test/test.dart';

void main() {
  group('a web page', () {
    final at = Uri.parse('https://films.example.org/watch/42');
    test('what it names for sharing, its player and what it mentions', () {
      final f = lookThrough(r'''
<html><head><title> A walk &amp; a talk  </title>
<meta property="og:title" content="A walk &amp; a talk">
<meta content="https://img.example.org/p.jpg" property="og:image">
<meta property="og:video" content="https://cdn.example.org/v/42.mp4?sig=a&amp;x=1">
</head><body>
<video poster="p.jpg"><source src="/media/42-low.webm" type="video/webm"></video>
<script>var player = {"file":"https:\/\/cdn.example.org\/hls\/42\/master.m3u8?t=9\u0026u=2", "other": "blob:https://x"};
load("https://cdn.example.org/hls/42/master.m3u8?t=9&u=2"); fetch("https://api.example.org/data.json")</script>
<a href="https://elsewhere.example.com/page.html">more</a>
</body></html>''', at);
      expect(f.title, 'A walk & a talk');
      expect(f.picture, 'https://img.example.org/p.jpg');
      expect([for (final u in f.streams) '$u'], ['https://cdn.example.org/hls/42/master.m3u8?t=9&u=2']);
      expect(
        [for (final u in f.files) '$u'],
        ['https://cdn.example.org/v/42.mp4?sig=a&x=1', 'https://films.example.org/media/42-low.webm'],
      );
    });

    test('a page with nothing on it', () {
      final f = lookThrough('<html><title>Hello</title><img src="a.png"><a href="b.zip">b</a></html>', at);
      expect(f.isEmpty, true);
      expect(f.title, 'Hello');
      expect(lookThrough('', at).isEmpty, true);
      expect(lookThrough('<video src="javascript:alert(1)"></video><video src="blob:x">', at).isEmpty, true);
    });

    test('telling pages and stream lists from files', () {
      expect(looksLikePage('text/html; charset=utf-8'), true);
      expect(looksLikePage('application/octet-stream'), false);
      expect(looksLikePage(null), false);
      expect(looksLikeStream('application/vnd.apple.mpegurl', at), true);
      expect(looksLikeStream('text/plain', Uri.parse('https://x.org/a/index.m3u8?x=1')), true);
      expect(looksLikeStream('video/mp4', at), false);
    });
  });

  group('what yt-dlp says', () {
    const one = '''
{"id":"abc","title":"Big Buck Bunny","extractor_key":"Example","uploader":"Blender","duration":596.5,
"thumbnail":"https://i.example.org/t.jpg","formats":[
{"format_id":"sb0","ext":"mhtml","vcodec":"none","acodec":"none"},
{"format_id":"140","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","abr":129,"filesize":9000000},
{"format_id":"251","ext":"webm","vcodec":"none","acodec":"opus","abr":140,"filesize_approx":9500000},
{"format_id":"18","ext":"mp4","vcodec":"avc1.42001E","acodec":"mp4a.40.2","height":360,"tbr":500,"filesize":30000000},
{"format_id":"136","ext":"mp4","vcodec":"avc1.4d401f","acodec":"none","height":720,"tbr":1500,"fps":30,"filesize":80000000},
{"format_id":"299","ext":"mp4","vcodec":"avc1.64002a","acodec":"none","height":1080,"tbr":4000,"fps":60,"filesize":200000000},
{"format_id":"303","ext":"webm","vcodec":"vp09.00.41.08","acodec":"none","height":1080,"tbr":4500,"fps":60,"dynamic_range":"HDR10","filesize":210000000},
{"format_id":"drm","ext":"mp4","vcodec":"avc1","acodec":"none","height":2160,"has_drm":true}
]}''';
    test('qualities when picture and sound can be joined', () {
      final t = readTold(one, canJoin: true);
      expect(t.title, 'Big Buck Bunny');
      expect(t.site, 'Example');
      expect(t.seconds, 596.5);
      expect([for (final c in t.choices) c.id], ['h1080', 'h720', 'h360', 'audio']);
      expect(t.choices[0].label, '1080p 60');
      expect(t.choices[0].note, 'HDR10, VP9');
      expect(t.choices[0].size, 210000000 + 9500000, reason: 'the best sound is counted in');
      expect(t.choices[2].size, 30000000, reason: 'this one has its sound already');
      expect(t.choices.last.audioOnly, true);
      expect(t.choices.last.note, 'Opus');
    });

    test('without ffmpeg only what is one file already', () {
      final t = readTold(one, canJoin: false);
      expect([for (final c in t.choices) c.id], ['h360', 'audio']);
      expect(formatArgs('h360', canJoin: false), ['-f', 'b[height<=360]/b']);
      expect(formatArgs('audio', canJoin: false), ['-f', 'ba/b']);
    });

    test('what is asked for', () {
      expect(formatArgs('h720', canJoin: true), [
        '-f',
        'bv*+ba/b',
        '-S',
        'res:720,vcodec:h264,acodec:m4a',
        '--merge-output-format',
        'mp4',
      ]);
      expect(formatArgs('best', canJoin: true)[3], 'vcodec:h264,acodec:m4a');
      expect(formatArgs('audio', canJoin: true), ['-f', 'ba/b', '-x', '--audio-format', 'm4a']);
    });

    test('a playlist, a bare file and nonsense', () {
      final p = readTold(
        '{"_type":"playlist","title":"Lectures","entries":[{"title":"One","url":"https://x.org/1","duration":60},'
        '{"id":"two","webpage_url":"https://x.org/2"},{"title":"no address"}]}',
        canJoin: true,
      );
      expect(p.entries.length, 2);
      expect(p.entries[1].title, 'two');
      expect(p.choices, isEmpty);
      final bare = readTold('{"id":"x","title":"clip","url":"https://x.org/clip.mp4"}', canJoin: true);
      expect([for (final c in bare.choices) c.id], ['best', 'audio']);
      expect(() => readTold('not json', canJoin: true), throwsFormatException);
    });

    test('progress lines', () {
      expect(readProgress('OF|downloading|1048576|10485760|NA|524288.5'), (
        status: 'downloading',
        got: 1048576,
        total: 10485760,
        speed: 524289,
      ));
      expect(readProgress('OF|downloading|100|NA|2000.0|NA')!.total, 2000);
      expect(readProgress('OF|finished|100|NA|NA|NA')!.total, -1);
      expect(readProgress('[download] 5%'), null);
      expect(readProgress('OF|x'), null);
    });
  });
}
