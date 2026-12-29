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

import 'package:openfetch_engine/src/media/dash.dart';
import 'package:openfetch_engine/src/media/hls.dart';
import 'package:test/test.dart';

final at = Uri.parse('https://site.test/film/list.mpd?token=1');

String mpd(String inside, {String head = 'type="static" mediaPresentationDuration="PT20S"'}) =>
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" xmlns:cenc="urn:mpeg:cenc:2013" $head>$inside</MPD>';

List<String> urls(Rep r) => [for (final p in r.pieces) '${p.url}'];

Matcher problem(String words) => throwsA(isA<StreamProblem>().having((p) => p.text, 'text', contains(words)));

void main() {
  test('a manifest is known by its type or its name', () {
    expect(looksLikeDash('application/dash+xml', Uri.parse('https://a.test/x')), isTrue);
    expect(looksLikeDash('Application/DASH+XML; charset=utf-8', Uri.parse('https://a.test/x')), isTrue);
    expect(looksLikeDash(null, Uri.parse('https://a.test/x/Film.MPD?a=1')), isTrue);
    expect(looksLikeDash('text/html', Uri.parse('https://a.test/mpd')), isFalse);
    expect(looksLikeDash('application/vnd.apple.mpegurl', Uri.parse('https://a.test/a.m3u8')), isFalse);
  });

  test('a template with a fixed length counts its pieces from the length of the period', () {
    final m = readMpd(
      mpd('''
<Period>
  <AdaptationSet contentType="video" mimeType="video/mp4" frameRate="30000/1001">
    <SegmentTemplate timescale="1000" duration="4000" initialization="\$RepresentationID\$/init.mp4"
        media="\$RepresentationID\$/\$Number%05d\$-\$Bandwidth\$.m4s"/>
    <Representation id="v1" codecs="avc1.64001f" width="1280" height="720" bandwidth="2000000"/>
    <Representation id="v2" codecs="avc1.640028" width="1920" height="1080" bandwidth="5000000">
      <SegmentTemplate startNumber="7" media="big/\$Number\$.m4s"/>
    </Representation>
    <Representation id="v0" codecs="avc1.64001f" width="1280" height="720" bandwidth="3000000"/>
  </AdaptationSet>
  <AdaptationSet mimeType="audio/mp4" lang="hi">
    <Representation id="a1" codecs="mp4a.40.2" bandwidth="64000">
      <SegmentTemplate timescale="48000" duration="240000" media="a/\$Number\$.m4s"/>
    </Representation>
    <Representation id="a2" codecs="mp4a.40.2" bandwidth="128000" lang="en">
      <SegmentTemplate timescale="48000" duration="288000" media="b/\$Number\$.m4s" initialization="b/i.mp4"/>
    </Representation>
  </AdaptationSet>
</Period>'''),
      at,
    );
    expect(m.live, isFalse);
    expect(m.seconds, 20);
    expect([for (final r in m.video) r.id], ['v2', 'v0', 'v1']);
    expect([for (final r in m.audio) r.id], ['a2', 'a1']);

    final v1 = m.video[2];
    expect(urls(v1), [
      'https://site.test/film/v1/init.mp4',
      for (var i = 1; i <= 5; i++) 'https://site.test/film/v1/0000$i-2000000.m4s',
    ]);
    expect(v1.pieces.first.from, isNull);
    expect(v1.pieces.first.to, isNull);
    expect((v1.width, v1.height, v1.bandwidth), (1280, 720, 2000000));
    expect(v1.codecs, 'avc1.64001f');
    expect(v1.mime, 'video/mp4');
    expect(v1.frames, closeTo(29.97, 0.001));
    expect(v1.protected, isFalse);

    // The inner template changes the start number and the name, and keeps the rest.
    expect(urls(m.video[0]), [
      'https://site.test/film/v2/init.mp4',
      for (var i = 7; i <= 11; i++) 'https://site.test/film/big/$i.m4s',
    ]);

    expect(m.audio[1].lang, 'hi');
    expect(m.audio[0].lang, 'en');
    expect(urls(m.audio[1]), [for (var i = 1; i <= 4; i++) 'https://site.test/film/a/$i.m4s']);
    // 20 s in pieces of 6 s: the last one is short and still counts.
    expect(urls(m.audio[0]).length, 1 + 4);
  });

  test('a template with a timeline names each piece by its time', () {
    final m = readMpd(
      mpd('''
<Period duration="PT10S">
  <AdaptationSet contentType="video">
    <SegmentTemplate timescale="10" media="\$RepresentationID\$_\$Time\$_\$Number%03d\$_\$\$.m4s" initialization="i_\$Bandwidth%08d\$.mp4">
      <SegmentTimeline>
        <S t="100" d="20" r="2"/>
        <S d="0" r="50"/>
        <S d="15"/>
        <S t="200" d="30"/>
      </SegmentTimeline>
    </SegmentTemplate>
    <Representation id="v" bandwidth="900"/>
  </AdaptationSet>
</Period>'''),
      at,
    );
    expect(urls(m.video.single), [
      'https://site.test/film/i_00000900.mp4',
      'https://site.test/film/v_100_001_\$.m4s',
      'https://site.test/film/v_120_002_\$.m4s',
      'https://site.test/film/v_140_003_\$.m4s',
      'https://site.test/film/v_160_004_\$.m4s',
      'https://site.test/film/v_200_005_\$.m4s',
    ]);
  });

  test('a repeat of -1 runs to the end of the period, or to the next entry', () {
    String list(String timeline, [String more = '']) => mpd('''
<Period duration="PT1M">
  <AdaptationSet mimeType="audio/mp4">
    <Representation id="a" bandwidth="1">
      <SegmentTemplate timescale="1000" media="\$Time\$.m4s" $more><SegmentTimeline>$timeline</SegmentTimeline></SegmentTemplate>
    </Representation>
  </AdaptationSet>
</Period>''');
    String name(Uri u) => u.pathSegments.last;

    var a = readMpd(list('<S t="0" d="8000" r="-1"/>'), at).audio.single;
    expect([for (final p in a.pieces) name(p.url)], [for (var t = 0; t < 60000; t += 8000) '$t.m4s']);

    a = readMpd(list('<S t="0" d="8000" r="-1"/><S t="20000" d="5000"/>'), at).audio.single;
    expect([for (final p in a.pieces) name(p.url)], ['0.m4s', '8000.m4s', '16000.m4s', '20000.m4s']);

    a = readMpd(list('<S t="5000" d="10000" r="-1"/>', 'presentationTimeOffset="5000"'), at).audio.single;
    expect(a.pieces.length, 6);
    expect(name(a.pieces.last.url), '55000.m4s');
  });

  test('each BaseURL is read against the one above it', () {
    final m = readMpd(
      mpd('''
<BaseURL>https://cdn.test/root/</BaseURL>
<Period>
  <BaseURL>p1/</BaseURL>
  <AdaptationSet mimeType="video/mp4">
    <BaseURL> set/ </BaseURL>
    <Representation id="v" height="480" bandwidth="1">
      <BaseURL>rep/</BaseURL>
      <SegmentTemplate duration="10" media="\$Number\$.m4s"/>
    </Representation>
    <Representation id="w" height="360" bandwidth="1">
      <BaseURL>/top/</BaseURL>
      <SegmentTemplate duration="10" media="\$Number\$.m4s"/>
    </Representation>
    <Representation id="x" height="240" bandwidth="1">
      <BaseURL>https://other.test/x/</BaseURL>
      <SegmentTemplate duration="20" media="../\$Number\$.m4s?k=1&amp;j=2"/>
    </Representation>
  </AdaptationSet>
</Period>'''),
      at,
    );
    expect(urls(m.video[0]), ['https://cdn.test/root/p1/set/rep/1.m4s', 'https://cdn.test/root/p1/set/rep/2.m4s']);
    expect(urls(m.video[1]), ['https://cdn.test/top/1.m4s', 'https://cdn.test/top/2.m4s']);
    expect(urls(m.video[2]), ['https://other.test/1.m4s?k=1&j=2']);
  });

  test('a BaseURL without a host is read against the address of the manifest', () {
    final m = readMpd(
      mpd('''
<Period><BaseURL>media/</BaseURL>
  <AdaptationSet contentType="audio"><Representation id="a"><BaseURL>a.mp4</BaseURL></Representation></AdaptationSet>
</Period>'''),
      at,
    );
    expect(urls(m.audio.single), ['https://site.test/film/media/a.mp4']);
  });

  test('a list of pieces with byte ranges', () {
    final m = readMpd(
      mpd('''
<Period>
  <AdaptationSet mimeType="video/mp4">
    <SegmentList><Initialization sourceURL="outer-init.mp4"/></SegmentList>
    <Representation id="v" height="720" bandwidth="1">
      <BaseURL>v/all.mp4</BaseURL>
      <SegmentList duration="10">
        <Initialization range="0-862"/>
        <SegmentURL mediaRange="863-7112"/>
        <SegmentURL mediaRange="7113-9999"/>
      </SegmentList>
    </Representation>
    <Representation id="w" height="360" bandwidth="1">
      <SegmentList>
        <SegmentURL media="w/1.m4s"/>
        <SegmentURL media="w/2.m4s" mediaRange="5-nonsense"/>
      </SegmentList>
    </Representation>
    <Representation id="x" height="240" bandwidth="1">
      <SegmentList>
        <Initialization sourceURL="x/i.mp4" range="10-19"/>
        <SegmentURL media="x/1.m4s" mediaRange="0-99"/>
      </SegmentList>
    </Representation>
  </AdaptationSet>
</Period>'''),
      at,
    );
    final v = m.video[0];
    expect(urls(v).toSet(), {'https://site.test/film/v/all.mp4'});
    expect([for (final p in v.pieces) (p.from, p.to)], [(0, 862), (863, 7112), (7113, 9999)]);

    final w = m.video[1];
    expect(urls(w), [
      'https://site.test/film/outer-init.mp4',
      'https://site.test/film/w/1.m4s',
      'https://site.test/film/w/2.m4s',
    ]);
    expect(w.pieces.every((p) => p.from == null && p.to == null), isTrue);

    final x = m.video[2];
    expect(urls(x), ['https://site.test/film/x/i.mp4', 'https://site.test/film/x/1.m4s']);
    expect([for (final p in x.pieces) (p.from, p.to)], [(10, 19), (0, 99)]);
  });

  test('one file per quality is one piece', () {
    final m = readMpd(
      mpd('''
<Period>
  <AdaptationSet mimeType="video/mp4">
    <Representation id="v" height="1080" bandwidth="1">
      <BaseURL>video_1080.mp4</BaseURL>
      <SegmentBase indexRange="837-1000"><Initialization range="0-836"/></SegmentBase>
    </Representation>
  </AdaptationSet>
  <AdaptationSet mimeType="audio/webm">
    <Representation id="a" bandwidth="1"><BaseURL>audio.webm</BaseURL></Representation>
    <Representation id="nowhere" bandwidth="2"/>
  </AdaptationSet>
</Period>'''),
      at,
    );
    final v = m.video.single.pieces.single;
    expect('${v.url}', 'https://site.test/film/video_1080.mp4');
    expect((v.from, v.to), (null, null));
    expect(urls(m.audio.single), ['https://site.test/film/audio.webm']);
  });

  test('the pieces of several periods follow each other', () {
    String period(String attributes, String folder, [String init = 'init.mp4']) =>
        '''
<Period $attributes>
  <BaseURL>$folder/</BaseURL>
  <AdaptationSet mimeType="video/mp4">
    <Representation id="v" height="720" bandwidth="1">
      <SegmentTemplate duration="10" media="v\$Number\$.m4s" initialization="$init"/>
    </Representation>
  </AdaptationSet>
  <AdaptationSet mimeType="audio/mp4">
    <Representation id="a" bandwidth="1"><BaseURL>sound.mp4</BaseURL></Representation>
  </AdaptationSet>
</Period>''';
    final m = readMpd(
      mpd(
        period('duration="PT20S"', 'one') +
            period('start="PT20S"', 'two') +
            period('start="PT30S"', 'one', '/film/one/init.mp4'),
        head: 'mediaPresentationDuration="PT45S"',
      ),
      at,
    );
    expect(m.seconds, 45);
    expect(urls(m.video.single), [
      'https://site.test/film/one/init.mp4',
      'https://site.test/film/one/v1.m4s',
      'https://site.test/film/one/v2.m4s',
      'https://site.test/film/two/init.mp4',
      'https://site.test/film/two/v1.m4s',
      // The third period starts with the piece the first one started with.
      'https://site.test/film/one/v1.m4s',
      'https://site.test/film/one/v2.m4s',
    ]);
    expect(urls(m.audio.single), ['https://site.test/film/one/sound.mp4', 'https://site.test/film/two/sound.mp4']);
  });

  test('periods that do not name the same qualities: only the first counts', () {
    String period(String id, String length) =>
        '''
<Period duration="$length">
  <AdaptationSet mimeType="video/mp4">
    <Representation id="$id" height="720" bandwidth="1">
      <SegmentTemplate duration="5" media="$id-\$Number\$.m4s"/>
    </Representation>
  </AdaptationSet>
</Period>''';
    final m = readMpd(mpd(period('film', 'PT10S') + period('advert', 'PT1H'), head: ''), at);
    expect(m.video.single.id, 'film');
    expect(m.video.single.pieces.length, 2);
    expect(m.seconds, 10);

    // An empty period in front is passed over.
    final late = readMpd(mpd('<Period duration="PT5S"/>${period('film', 'PT0H0M10.5S')}', head: ''), at);
    expect(late.video.single.pieces.length, 3);
    expect(late.seconds, 15.5);
  });

  test('lengths of time', () {
    double length(String s) => readMpd(
      mpd(
        '<Period><AdaptationSet contentType="audio"><Representation id="a"><BaseURL>a.mp4</BaseURL></Representation>'
        '</AdaptationSet></Period>',
        head: 'mediaPresentationDuration="$s"',
      ),
      at,
    ).seconds;
    expect(length('PT1H2M3.5S'), 3723.5);
    expect(length('PT0.25S'), 0.25);
    expect(length('P1DT1M'), 86460);
    expect(length('PT90M'), 5400);
    expect(length('an hour'), 0);
    expect(length(''), 0);
    expect(length('PT${'9' * 400}S'), 0);
  });

  test('protection anywhere above a quality marks it', () {
    const protection = '<ContentProtection schemeIdUri="urn:mpeg:dash:mp4protection:2011" cenc:default_KID="1"/>';
    String list({String top = '', String period = '', String set = '', String rep = ''}) => mpd('''
$top
<Period>$period
  <AdaptationSet mimeType="video/mp4">$set
    <Representation id="v" height="720"><BaseURL>v.mp4</BaseURL>$rep</Representation>
  </AdaptationSet>
  <AdaptationSet mimeType="audio/mp4">
    <Representation id="a"><BaseURL>a.mp4</BaseURL></Representation>
  </AdaptationSet>
</Period>''');
    (bool, bool) marks(String text) {
      final m = readMpd(text, at);
      return (m.video.single.protected, m.audio.single.protected);
    }

    expect(marks(list()), (false, false));
    expect(marks(list(rep: protection)), (true, false));
    expect(marks(list(set: protection)), (true, false));
    expect(marks(list(period: protection)), (true, true));
    expect(marks(list(top: protection)), (true, true));
  });

  test('text, pictures and fast forward tracks are left out', () {
    final m = readMpd(
      mpd('''
<Period>
  <AdaptationSet contentType="text" mimeType="application/mp4">
    <Representation id="t" codecs="stpp"><BaseURL>t.mp4</BaseURL></Representation>
  </AdaptationSet>
  <AdaptationSet mimeType="text/vtt"><Representation id="t2"><BaseURL>t.vtt</BaseURL></Representation></AdaptationSet>
  <AdaptationSet mimeType="image/jpeg" contentType="image">
    <Representation id="thumbs" width="100" height="50"><BaseURL>t.jpg</BaseURL></Representation>
  </AdaptationSet>
  <AdaptationSet mimeType="application/mp4">
    <Representation id="t3" codecs="wvtt"><BaseURL>t3.mp4</BaseURL></Representation>
  </AdaptationSet>
  <AdaptationSet mimeType="video/mp4">
    <EssentialProperty schemeIdUri="http://dashif.org/guidelines/trickmode" value="1"/>
    <Representation id="fast" height="720"><BaseURL>fast.mp4</BaseURL></Representation>
  </AdaptationSet>
  <AdaptationSet>
    <ContentComponent contentType="audio"/>
    <Representation id="a"><BaseURL>a.mp4</BaseURL></Representation>
  </AdaptationSet>
  <AdaptationSet>
    <Representation id="v" mimeType="video/webm" codecs="vp09.00.40.08"><BaseURL>v.webm</BaseURL></Representation>
    <Representation id="guess" codecs="avc1.4d401f" height="360"><BaseURL>g.mp4</BaseURL></Representation>
    <Representation id="sound" codecs="opus"><BaseURL>s.webm</BaseURL></Representation>
  </AdaptationSet>
</Period>'''),
      at,
    );
    expect([for (final r in m.video) r.id], ['guess', 'v']);
    expect({for (final r in m.audio) r.id}, {'a', 'sound'});
  });

  test('a live stream gives the pieces it can know', () {
    const head = 'type="dynamic" availabilityStartTime="2026-12-29T00:00:00Z" minimumUpdatePeriod="PT2S"';
    final m = readMpd(
      mpd('''
<Period start="PT0S">
  <AdaptationSet mimeType="video/mp4">
    <Representation id="v" height="720" bandwidth="1">
      <SegmentTemplate timescale="1" media="v\$Time\$.m4s" initialization="vi.mp4" startNumber="40">
        <SegmentTimeline><S t="400" d="2" r="1"/><S d="2" r="-1"/></SegmentTimeline>
      </SegmentTemplate>
    </Representation>
  </AdaptationSet>
  <AdaptationSet mimeType="audio/mp4">
    <Representation id="a" bandwidth="1">
      <SegmentTemplate duration="2" media="a\$Number\$.m4s" initialization="ai.mp4"/>
    </Representation>
  </AdaptationSet>
</Period>''', head: head),
      at,
    );
    expect(m.live, isTrue);
    expect(m.seconds, 0);
    expect(
      [for (final p in m.video.single.pieces) p.url.pathSegments.last],
      ['vi.mp4', 'v400.m4s', 'v402.m4s', 'v404.m4s'],
    );
    expect(urls(m.audio.single), ['https://site.test/film/ai.mp4']);
  });

  group('broken input', () {
    const rep = '<Representation id="v" height="720" bandwidth="1">';
    String one(String inside, {String length = 'PT1H', String head = ''}) => mpd(
      '<Period duration="$length"><AdaptationSet mimeType="video/mp4">$rep$inside</Representation>'
      '</AdaptationSet></Period>',
      head: head,
    );

    test('not a manifest', () {
      for (final text in [
        '',
        'hello',
        '#EXTM3U\n#EXT-X-ENDLIST',
        '<html><body>Not found</body></html>',
        '{"error": 404}',
        '<MPD',
        '<<<>>>',
        '<a>' * 500,
      ]) {
        expect(() => readMpd(text, at), problem('not a stream list'), reason: text);
      }
    });

    test('no periods', () {
      expect(() => readMpd(mpd(''), at), problem('empty'));
      expect(() => readMpd('<MPD/>', at), problem('empty'));
    });

    test('no qualities', () {
      expect(() => readMpd(mpd('<Period/>'), at), problem('no quality'));
      expect(() => readMpd(mpd('<Period><AdaptationSet mimeType="video/mp4"/></Period>'), at), problem('no quality'));
      // A quality with no address at all cannot be fetched.
      expect(() => readMpd(one(''), at), problem('no quality'));
      expect(
        () => readMpd(
          mpd(
            '<Period><AdaptationSet contentType="text"><Representation id="t"><BaseURL>t.vtt</BaseURL>'
            '</Representation></AdaptationSet></Period>',
          ),
          at,
        ),
        problem('no quality'),
      );
    });

    test('a manifest cut off in the middle still gives what it had', () {
      final text = one('<SegmentTemplate duration="10" media="\$Number\$.m4s"/>', length: 'PT20S');
      final m = readMpd(text.substring(0, text.indexOf('</Representation>')), at);
      expect(m.video.single.pieces.length, 2);
    });

    test('too many pieces', () {
      expect(() => readMpd(one('<SegmentTemplate timescale="1000" duration="1" media="a"/>'), at), problem('more'));
      expect(
        () => readMpd(one('<SegmentTemplate timescale="${'9' * 30}" duration="0.0001" media="a"/>'), at),
        problem('more'),
      );
      expect(
        () => readMpd(
          one(
            '<SegmentTemplate media="a"><SegmentTimeline><S d="1" r="99999999999"/></SegmentTimeline></SegmentTemplate>',
          ),
          at,
        ),
        problem('more'),
      );
      expect(
        () => readMpd(
          one(
            '<SegmentTemplate media="a"><SegmentTimeline><S d="1" r="9223372036854775807"/></SegmentTimeline>'
            '</SegmentTemplate>',
            length: 'P300D',
          ),
          at,
        ),
        problem('more'),
      );
      expect(
        () => readMpd(
          one(
            '<SegmentTemplate timescale="1000" media="a"><SegmentTimeline><S d="1" r="-1"/></SegmentTimeline>'
            '</SegmentTemplate>',
          ),
          at,
        ),
        problem('more'),
      );
      expect(
        () => readMpd(one('<SegmentList>${'<SegmentURL media="a"/>' * 100001}</SegmentList>'), at),
        problem('more'),
      );
    });

    test('just under the limit is taken', () {
      final m = readMpd(one('<SegmentTemplate timescale="100000" duration="3600" media="a"/>', length: 'PT1S'), at);
      // 27.8 pieces: 28.
      expect(m.video.single.pieces.length, 28);
      final most = readMpd(
        one('<SegmentTemplate media="a"><SegmentTimeline><S d="1" r="99999"/></SegmentTimeline></SegmentTemplate>'),
        at,
      );
      expect(most.video.single.pieces.length, 100000);
    });

    test('lengths of zero neither loop nor divide', () {
      for (final template in [
        '<SegmentTemplate duration="0" media="a" initialization="i"/>',
        '<SegmentTemplate duration="-5" media="a" initialization="i"/>',
        '<SegmentTemplate duration="x" timescale="0" media="a" initialization="i"/>',
        '<SegmentTemplate media="a" initialization="i"><SegmentTimeline><S d="0" r="-1"/><S d="-3" r="9"/><S/>'
            '</SegmentTimeline></SegmentTemplate>',
        '<SegmentTemplate timescale="0" media="a" initialization="i"><SegmentTimeline/></SegmentTemplate>',
      ]) {
        final m = readMpd(one(template), at);
        expect(urls(m.video.single), ['https://site.test/film/i'], reason: template);
      }
      final m = readMpd(one('<SegmentTemplate timescale="-4" duration="30" media="a"/>', length: 'PT1M'), at);
      expect(m.video.single.pieces.length, 2);
    });

    test('a finished stream that does not say how long it is', () {
      final text = one('<SegmentTemplate duration="4" media="\$Number\$.m4s"/>', length: '');
      expect(() => readMpd(text, at), problem('how long'));
      expect(() => readMpd(text.replaceFirst('PT20S', 'PT0S'), at), problem('how long'));
    });

    test('an address that cannot be read', () {
      expect(() => readMpd(one('<BaseURL>http://[bad/</BaseURL>'), at), problem('address'));
      expect(
        () => readMpd(one('<SegmentTemplate duration="600" media="http://[\$Number\$"/>'), at),
        problem('address'),
      );
      expect(
        () => readMpd(one('<SegmentList><SegmentURL media="http://a.test:port/x"/></SegmentList>'), at),
        problem('address'),
      );
    });

    test('odd values are read as if they were missing', () {
      final m = readMpd(
        mpd(
          '<Period duration="PT10S"><AdaptationSet mimeType="video/mp4" frameRate="25/0">'
          '<Representation height="tall" width="" bandwidth="1e9">'
          '<SegmentTemplate duration="5" startNumber="first" media="\$Number%0999999999d\$-\$Other\$-\$Time%05x\$"/>'
          '</Representation></AdaptationSet></Period>',
        ),
        at,
      );
      final v = m.video.single;
      expect((v.id, v.width, v.height, v.bandwidth, v.frames), ('', 0, 0, 0, 0));
      expect(v.pieces.length, 2);
      expect(v.pieces.first.url.path, '/film/${'1'.padLeft(20, '0')}-\$Other\$-\$Time%05x\$');
    });
  });
}
