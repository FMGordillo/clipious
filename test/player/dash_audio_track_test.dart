import 'package:flutter_test/flutter_test.dart';
import 'package:clipious/player/models/dash_audio_track.dart';

const _manifest = '''
<?xml version="1.0" encoding="UTF-8"?>
<MPD>
 <Period>
  <AdaptationSet id="0" mimeType="audio/mp4" label="Hindi [64k]" lang="hi">
   <Role schemeIdUri="urn:mpeg:dash:role:2011" value="alternate"/>
   <Representation id="139" bandwidth="64000">
    <BaseURL>https://example.com/hi-low</BaseURL>
   </Representation>
  </AdaptationSet>
  <AdaptationSet id="1" mimeType="audio/mp4" label="Hindi [128k]" lang="hi">
   <Role schemeIdUri="urn:mpeg:dash:role:2011" value="alternate"/>
   <Representation id="140" bandwidth="128000">
    <BaseURL>https://example.com/hi-high</BaseURL>
   </Representation>
  </AdaptationSet>
  <AdaptationSet id="2" mimeType="audio/mp4" label="English original [129k]" lang="en">
   <Role schemeIdUri="urn:mpeg:dash:role:2011" value="main"/>
   <Representation id="141" bandwidth="129000">
    <BaseURL>https://example.com/en</BaseURL>
   </Representation>
  </AdaptationSet>
  <AdaptationSet id="3" mimeType="video/mp4" label="ignore">
   <Representation id="137" bandwidth="5000000">
    <BaseURL>https://example.com/video</BaseURL>
   </Representation>
  </AdaptationSet>
 </Period>
</MPD>
''';

const _unknownOnly = '''
<?xml version="1.0" encoding="UTF-8"?>
<MPD>
 <Period>
  <AdaptationSet id="0" mimeType="audio/mp4" label="Unknown [50197k]" lang="und">
   <Role schemeIdUri="urn:mpeg:dash:role:2011" value="main"/>
   <Representation id="139" bandwidth="50197">
    <BaseURL>https://example.com/low</BaseURL>
   </Representation>
  </AdaptationSet>
  <AdaptationSet id="1" mimeType="audio/mp4" label="Unknown [129533k]" lang="und">
   <Role schemeIdUri="urn:mpeg:dash:role:2011" value="alternate"/>
   <Representation id="140" bandwidth="129533">
    <BaseURL>https://example.com/high</BaseURL>
   </Representation>
  </AdaptationSet>
 </Period>
</MPD>
''';

void main() {
  test('parseDashAudioTracks keeps best bitrate per lang, default first', () {
    final tracks = parseDashAudioTracks(_manifest);

    expect(tracks.length, 2);
    expect(tracks[0].lang, 'en');
    expect(tracks[0].isDefault, true);
    expect(tracks[0].label, 'English original');
    expect(tracks[0].itag, '141');
    expect(tracks[0].url, 'https://example.com/en');

    expect(tracks[1].lang, 'hi');
    expect(tracks[1].isDefault, false);
    expect(tracks[1].label, 'Hindi');
    expect(tracks[1].itag, '140');
    expect(tracks[1].url, 'https://example.com/hi-high');
    expect(hasSelectableAudioLanguages(tracks), true);
  });

  test(
    'reads companion Label elements without calling a default dub original',
    () {
      final tracks = parseDashAudioTracks('''
<MPD><Period>
 <AdaptationSet mimeType="audio/mp4" lang="en-US">
  <Label id="0">English (US) original</Label>
  <Role value="main"/>
  <Representation id="140" bandwidth="64000"><BaseURL>en</BaseURL></Representation>
 </AdaptationSet>
 <AdaptationSet mimeType="audio/mp4" lang="en-US" label="English (US)">
  <Representation id="249" bandwidth="128000"><BaseURL>en-high</BaseURL></Representation>
 </AdaptationSet>
 <AdaptationSet mimeType="audio/mp4" lang="es">
  <Label id="1">Spanish</Label>
  <Role value="main"/><Role value="dub"/>
  <Representation id="140" bandwidth="128000"><BaseURL>es</BaseURL></Representation>
 </AdaptationSet>
</Period></MPD>
''');

      expect(tracks.map((track) => track.label), [
        'English (US) original',
        'Spanish',
      ]);
      expect(tracks.first.itag, '249');
    },
  );

  test('Unknown bitrate stubs collapse and are not selectable', () {
    final tracks = parseDashAudioTracks(_unknownOnly);

    expect(tracks.length, 1);
    expect(tracks[0].label, 'Unknown');
    expect(tracks[0].isDefault, true);
    expect(tracks[0].itag, '140');
    expect(tracks[0].url, 'https://example.com/high');
    expect(hasSelectableAudioLanguages(tracks), false);
  });
}
