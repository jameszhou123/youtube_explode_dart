// Offline checks of the two XML parsers (DASH manifests and srv3 closed
// captions), so an `xml` package upgrade is caught here and not in the app.
import 'package:test/test.dart';
import 'package:youtube_explode_dart/src/reverse_engineering/clients/closed_caption_client.dart';
import 'package:youtube_explode_dart/src/reverse_engineering/dash_manifest.dart';

const _mpd = '''<?xml version="1.0" encoding="UTF-8"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT10S">
  <Period>
    <AdaptationSet mimeType="audio/mp4">
      <Representation id="140" codecs="mp4a.40.2" bandwidth="130000">
        <BaseURL>https://rr1---sn.googlevideo.com/videoplayback/itag/140/</BaseURL>
      </Representation>
    </AdaptationSet>
    <AdaptationSet mimeType="video/mp4">
      <ContentProtection schemeIdUri="urn:example:drm"/>
      <Representation id="137" width="1920" height="1080">
        <BaseURL>https://rr1---sn.googlevideo.com/videoplayback/itag/137/</BaseURL>
      </Representation>
    </AdaptationSet>
    <AdaptationSet mimeType="video/webm">
      <Representation id="248" width="1920" height="1080" frameRate="30">
        <BaseURL>https://rr1---sn.googlevideo.com/videoplayback/itag/248/</BaseURL>
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>''';

const _srv3 = '''<?xml version="1.0" encoding="utf-8" ?>
<timedtext format="3">
<body>
<p t="1000" d="2500">Hello there</p>
<p t="4000" d="1000"><s t="0">soft</s><s t="300"> whispers</s></p>
</body>
</timedtext>''';

void main() {
  group('DASH manifest', () {
    final streams = DashManifest.parse(_mpd).streams.toList();

    test('reads every unprotected representation in a default namespace', () {
      expect(streams.map((s) => s.tag), [140, 248]);
    });

    test('takes the base URL, codec and size of each', () {
      final audio = streams.first;
      expect(audio.url, contains('/itag/140/'));
      expect(audio.codec.type, 'audio');
      final video = streams.last;
      expect(video.codec.subtype, 'webm');
      expect(video.videoWidth, 1920);
      expect(video.videoHeight, 1080);
      expect(video.framerate, 30);
    });

    test('a live (dynamic) manifest has no streams', () {
      final live = _mpd.replaceFirst('type="static"', 'type="dynamic"');
      expect(DashManifest.parse(live).streams, isEmpty);
    });
  });

  group('closed captions (srv3)', () {
    final captions = ClosedCaptionClient.parse(_srv3).closedCaptions.toList();

    test('each <p> is a caption with its timing and text', () {
      expect(captions, hasLength(2));
      expect(captions.first.text, 'Hello there');
      expect(captions.first.offset, const Duration(milliseconds: 1000));
      expect(captions.first.end, const Duration(milliseconds: 3500));
    });

    test('each <s> is a part with its own offset', () {
      final parts = captions.last.parts;
      expect(parts.map((p) => p.text), ['soft', ' whispers']);
      expect(parts.last.offset, const Duration(milliseconds: 300));
      expect(captions.last.text, 'soft whispers');
    });
  });
}
