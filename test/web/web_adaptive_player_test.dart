@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:clipious/player/states/web_adaptive_player.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

@JS('eval')
external void _eval(String code);

void main() {
  test('adaptive audio and quality can be selected independently', () async {
    _eval(r'''
      globalThis.shaka = {
        polyfill: {installAll() {}},
        Player: class {
          static isBrowserSupported() { return true; }
          tracks = [
            {height: 360, active: true},
            {height: 720, active: false},
            {height: 360, active: false},
          ];
          audios = [
            {language: 'en', label: 'English original', active: true},
            {language: 'en', label: 'English original', active: false},
            {language: 'en', label: 'English (Stable Volume)', active: false},
            {language: 'es', label: null, active: false},
          ];
          async attach() {}
          async load(url, start, mimeType) {
            if (url !== '/video.mpd' || start !== 10 || mimeType !== 'application/dash+xml') {
              throw Error('Invalid DASH source');
            }
          }
          getVideoTracks() { return this.tracks; }
          getAudioTracks() { return this.audios; }
          configure(key, value) {
            if (key !== 'abr.enabled') throw Error(key);
            this.abr = value;
          }
          selectVideoTrack(track, clearBuffer) {
            if (this.abr || !clearBuffer) throw Error('Invalid manual switch');
            this.tracks.forEach(candidate => candidate.active = candidate === track);
          }
          selectAudioTrack(track) {
            this.audios.forEach(candidate => candidate.active = candidate === track);
            this.tracks.forEach(candidate => candidate.active = candidate === this.tracks[0]);
          }
          async destroy() {}
        },
      };
    ''');
    addTearDown(() => _eval('delete globalThis.shaka'));
    final player = Player();
    addTearDown(player.dispose);
    final adaptivePlayer = WebAdaptivePlayer.create(player)!;
    addTearDown(adaptivePlayer.dispose);
    await adaptivePlayer.load(
      '/video.mpd',
      const Duration(seconds: 10),
      hls: false,
    );

    expect(adaptivePlayer.qualities, ['Auto', '720p', '360p']);
    expect(adaptivePlayer.selectedQuality, 0);
    expect(adaptivePlayer.audioTracks, [
      'English (original)',
      'English (Stable Volume)',
      'es',
    ]);
    expect(adaptivePlayer.selectedAudioTrack, 0);
    adaptivePlayer.selectAudioTrack(-1);
    adaptivePlayer.selectAudioTrack(3);
    expect(adaptivePlayer.selectedAudioTrack, 0);
    adaptivePlayer.selectQuality(1);
    expect(adaptivePlayer.selectedQuality, 1);
    adaptivePlayer.selectAudioTrack(2);
    expect(adaptivePlayer.selectedAudioTrack, 2);
    expect(adaptivePlayer.selectedQuality, 1);
    adaptivePlayer.selectQuality(2);
    expect(adaptivePlayer.selectedQuality, 2);
    expect(adaptivePlayer.selectedAudioTrack, 2);
    adaptivePlayer.selectQuality(0);
    expect(adaptivePlayer.selectedQuality, 0);
    adaptivePlayer.selectAudioTrack(1);
    expect(adaptivePlayer.selectedAudioTrack, 1);
    expect(adaptivePlayer.selectedQuality, 0);
  });
}
