import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/linux_stream_url.dart';
import 'package:clipious/player/states/linux_video_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/player_controls.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:easy_debounce/easy_debounce.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:media_kit/media_kit.dart' hide PlayerState;
import 'package:wakelock_plus/wakelock_plus.dart';

import '../test_app_cubit.dart';
import '../test_settings_cubit.dart';
import 'video_player_test.dart' show FakeWakelock, SilentPlayerCubit;

class _CaptionService extends Service {
  final Client _client;

  @override
  Client get httpClient => _client;

  _CaptionService(this._client);
}

class _DelayedWakelock extends FakeWakelock {
  final enableGate = Completer<void>();
  final toggles = <bool>[];
  bool failNextDisable = false;

  @override
  Future<void> toggle({required bool enable}) async {
    toggles.add(enable);
    if (enable) {
      await enableGate.future;
    } else if (failNextDisable) {
      failNextDisable = false;
      throw StateError('Portal did not release the wakelock');
    }
    await super.toggle(enable: enable);
  }
}

class _PlatformPlayer extends PlatformPlayer {
  _PlatformPlayer() : super(configuration: const PlayerConfiguration());

  static const hd = VideoTrack('1', null, null, h: 720, codec: 'av1');
  static const sd = VideoTrack('2', null, null, h: 360);
  bool openedPlaying = false;
  List<VideoTrack> manifestTracks = [hd, sd];
  List<AudioTrack> manifestAudio = [];
  List<String>? lastCommand;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final media = playable as Media;
    final path = Uri.parse(media.uri).path;
    final manifest = path.endsWith('.m3u8') || path.endsWith('.mpd');
    openedPlaying = play;
    state = state.copyWith(
      width: 640,
      height: 360,
      playlist: Playlist([media]),
      tracks: Tracks(
        video: [
          VideoTrack.auto(),
          VideoTrack.no(),
          if (manifest) ...manifestTracks,
        ],
        audio: [
          AudioTrack.auto(),
          AudioTrack.no(),
          if (manifest) ...manifestAudio,
        ],
      ),
      videoParams: manifest ? const VideoParams(h: 720) : null,
    );
  }

  void updatePosition(Duration position) => positionController.add(position);

  void updatePlaying(bool playing) => playingController.add(playing);

  void updateVideoHeight(int height) {
    state = state.copyWith(videoParams: VideoParams(h: height));
  }

  void reportError(String message) => errorController.add(message);

  Future<void> command(List<String> command) async {
    lastCommand = command;
  }

  @override
  Future<void> setVideoTrack(VideoTrack track) async {
    state = state.copyWith(track: state.track.copyWith(video: track));
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    state = state.copyWith(track: state.track.copyWith(audio: track));
  }

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    state = state.copyWith(track: state.track.copyWith(subtitle: track));
    trackController.add(state.track);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Linux serializes wakelock changes during rapid play and pause',
    () async {
      db = await SembastSqfDb.createInMemory();
      addTearDown(() => db.close());
      final app = TestAppCubit(AppState(0, null, HomeLayout()));
      addTearDown(app.close);
      await app.initState();
      final settings = TestSettingsCubit(SettingsState.init(), app);
      addTearDown(settings.close);
      final player = SilentPlayerCubit(
        PlayerState(playQueue: ListQueue()),
        settings,
      );
      addTearDown(player.close);

      final originalWakelock = wakelockPlusPlatformInstance;
      final wakelock = _DelayedWakelock();
      wakelockPlusPlatformInstance = wakelock;
      addTearDown(() => wakelockPlusPlatformInstance = originalWakelock);
      final platform = _PlatformPlayer();
      final cubit = LinuxVideoPlayerCubit(
        VideoPlayerState(
          colors: const ColorScheme.light(),
          overFlowTextColor: Colors.white,
          key: GlobalKey(),
        ),
        player,
        settings,
        mkPlayer: Player(platformPlayer: platform),
      );
      addTearDown(() async {
        if (!wakelock.enableGate.isCompleted) wakelock.enableGate.complete();
        if (!cubit.isClosed) await cubit.close();
      });

      platform.updatePlaying(false);
      await Future<void>.delayed(Duration.zero);
      expect(wakelock.toggles, isEmpty);

      platform
        ..updatePlaying(true)
        ..updatePlaying(true)
        ..updatePlaying(false)
        ..updatePlaying(true)
        ..updatePlaying(false);
      await Future<void>.delayed(Duration.zero);
      expect(wakelock.toggles, [true]);

      wakelock.enableGate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(wakelock.toggles, [true, false, true, false]);
      expect(await wakelock.enabled, isFalse);

      wakelock.failNextDisable = true;
      platform
        ..updatePlaying(true)
        ..updatePlaying(false);
      await Future<void>.delayed(Duration.zero);
      expect(await wakelock.enabled, isTrue);
      await cubit.close();
      await Future<void>.delayed(Duration.zero);
      expect(wakelock.toggles, [true, false, true, false, true, false, false]);
      expect(await wakelock.enabled, isFalse);
    },
  );

  test(
    'Linux ignores brightness drags without calling the plugin',
    () async {
      db = await SembastSqfDb.createInMemory();
      addTearDown(() async => await db.close());
      final app = TestAppCubit(AppState(0, null, HomeLayout()));
      addTearDown(app.close);
      await app.initState();
      final settings = TestSettingsCubit(SettingsState.init(), app);
      addTearDown(settings.close);
      final player = SilentPlayerCubit(
        PlayerState(playQueue: ListQueue()),
        settings,
      );
      addTearDown(player.close);
      final cubit = PlayerControlsCubit(const PlayerControlsState(), player);
      addTearDown(cubit.close);
      addTearDown(() => EasyDebounce.cancel('player-controls-hide'));
      final initialState = cubit.state;

      await cubit.startBrightnessAdjustments(
        DragStartDetails(globalPosition: const Offset(0, 50)),
      );
      await cubit.updateBrightness(
        DragUpdateDetails(globalPosition: const Offset(0, 25)),
        const BoxConstraints(maxHeight: 100),
      );

      expect(cubit.state, initialState);
    },
    skip: !isLinuxDesktop,
  );

  test('Linux restores and disables Invidious subtitles', () async {
    const route = '/api/v1/captions/video?label=Fran%C3%A7ais';
    const cues = 'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nÇa va ?';
    final requests = <Request>[];
    final originalService = service;
    final client = MockClient((request) async {
      requests.add(request);
      return Response.bytes(utf8.encode(cues), 200);
    });
    service = _CaptionService(client);
    addTearDown(() {
      client.close();
      service = originalService;
    });

    db = await SembastSqfDb.createInMemory();
    addTearDown(() async => await db.close());
    await db.upsertServer(
      const Server(
        url: 'https://invidious.example',
        customHeaders: {'Authorization': 'Basic test'},
      ),
    );
    final originalWakelock = wakelockPlusPlatformInstance;
    wakelockPlusPlatformInstance = FakeWakelock();
    addTearDown(() => wakelockPlusPlatformInstance = originalWakelock);
    final app = TestAppCubit(AppState(0, null, HomeLayout()));
    addTearDown(app.close);
    await app.initState();
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    await settings.setRememberSubtitles(true);
    await settings.setLastSubtitle('Français');
    final player = SilentPlayerCubit(
      PlayerState(playQueue: ListQueue()),
      settings,
    );
    addTearDown(player.close);
    final mkPlayer = Player(platformPlayer: _PlatformPlayer());
    final cubit = LinuxVideoPlayerCubit(
      VideoPlayerState(
        colors: const ColorScheme.light(),
        overFlowTextColor: Colors.white,
        key: GlobalKey(),
      ),
      player,
      settings,
      mkPlayer: mkPlayer,
    );
    addTearDown(cubit.close);

    expect(cubit.getSubtitles(), isEmpty);
    final video = Video(
      videoId: 'video',
      hlsUrl: 'https://cdn.example/video.m3u8',
      captions: [
        Caption('Français', 'fr', route),
        Caption('Français', 'fr', '$route&kind=asr'),
        Caption('Français', 'fr', '$route&tlang=fr'),
      ],
    );
    final restored = mkPlayer.stream.track.firstWhere((t) => t.subtitle.data);
    cubit.switchVideo(video);
    expect((await restored).subtitle.id, cues);
    await Future<void>.delayed(Duration.zero);
    expect(requests.single.url.toString(), 'https://invidious.example$route');
    expect(requests.single.headers['authorization'], 'Basic test');
    expect(cubit.getSubtitles(), [
      'Off',
      'Français',
      'Français (auto-generated)',
      'Français (translated)',
    ]);
    expect(cubit.selectedSubtitle(), 1);

    await cubit.selectSubtitle(0);
    expect(mkPlayer.state.track.subtitle, SubtitleTrack.no());
    expect(cubit.selectedSubtitle(), 0);
    expect(settings.state.lastSubtitles, isEmpty);

    await cubit.selectSubtitle(1);
    expect(cubit.selectedSubtitle(), 1);
    expect(settings.state.lastSubtitles, 'Français');
  });

  test('Linux switches DASH audio languages without reopening video', () async {
    final originalService = service;
    final client = MockClient(
      (request) async => Response('''
<MPD><Period><AdaptationSet mimeType="audio/mp4" lang="en">
<Label>English original</Label><BaseURL>english.mp4</BaseURL>
</AdaptationSet></Period></MPD>
''', 200),
    );
    service = _CaptionService(client);
    addTearDown(() {
      client.close();
      service = originalService;
    });
    db = await SembastSqfDb.createInMemory();
    addTearDown(() async => await db.close());
    await db.upsertServer(const Server(url: 'https://invidious.example'));
    final originalWakelock = wakelockPlusPlatformInstance;
    wakelockPlusPlatformInstance = FakeWakelock();
    addTearDown(() => wakelockPlusPlatformInstance = originalWakelock);
    final app = TestAppCubit(AppState(0, null, HomeLayout()));
    addTearDown(app.close);
    await app.initState();
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    final player = SilentPlayerCubit(
      PlayerState(playQueue: ListQueue()),
      settings,
    );
    addTearDown(player.close);
    const english = AudioTrack('4', 'English [128k]', 'en');
    const spanish = AudioTrack('9', null, 'es');
    final platform = _PlatformPlayer()
      ..manifestAudio = [english, const AudioTrack('7', null, 'en'), spanish];
    final mkPlayer = Player(platformPlayer: platform);
    final cubit = LinuxVideoPlayerCubit(
      VideoPlayerState(
        colors: const ColorScheme.light(),
        overFlowTextColor: Colors.white,
        key: GlobalKey(),
      ),
      player,
      settings,
      mkPlayer: mkPlayer,
    );
    addTearDown(cubit.close);

    const video = Video(videoId: 'video', dashUrl: '/index.mpd');
    cubit.switchVideo(video);
    await Future<void>.delayed(Duration.zero);
    expect(cubit.getAudioTracks(), ['English (original)', 'es']);
    final media = mkPlayer.state.playlist.medias.single;

    await cubit.selectAudioTrack(2);
    expect(mkPlayer.state.track.audio, AudioTrack.auto());
    await cubit.selectAudioTrack(1);
    expect(mkPlayer.state.track.audio, spanish);
    expect(cubit.selectedAudioTrack(), 1);
    expect(mkPlayer.state.playlist.medias.single, same(media));

    platform.manifestAudio = [english];
    cubit.switchVideo(video.copyWith(videoId: 'next'));
    await Future<void>.delayed(Duration.zero);
    expect(mkPlayer.state.track.audio, AudioTrack.auto());
    expect(cubit.getAudioTracks(), isEmpty);
    expect(cubit.selectedAudioTrack(), -1);
  });

  test('Linux switches progressive and manifest video quality', () async {
    db = await SembastSqfDb.createInMemory();
    addTearDown(() async => await db.close());
    await db.upsertServer(
      const Server(
        url: 'https://invidious.example',
        customHeaders: {'Authorization': 'Basic test'},
      ),
    );
    final originalWakelock = wakelockPlusPlatformInstance;
    wakelockPlusPlatformInstance = FakeWakelock();
    addTearDown(() => wakelockPlusPlatformInstance = originalWakelock);
    final app = TestAppCubit(AppState(0, null, HomeLayout()));
    addTearDown(app.close);
    await app.initState();
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    final player = SilentPlayerCubit(
      PlayerState(playQueue: ListQueue()),
      settings,
    );
    addTearDown(player.close);
    final platform = _PlatformPlayer();
    final mkPlayer = Player(platformPlayer: platform);
    final cubit = LinuxVideoPlayerCubit(
      VideoPlayerState(
        colors: const ColorScheme.light(),
        overFlowTextColor: Colors.white,
        key: GlobalKey(),
      ),
      player,
      settings,
      mkPlayer: mkPlayer,
      command: platform.command,
    );
    addTearDown(cubit.close);

    const position = Duration(seconds: 23);
    cubit.switchVideo(
      Video(
        videoId: 'progressive',
        formatStreams: [
          FormatStream(
            '/360.mp4',
            '18',
            'video/mp4',
            '',
            '',
            '',
            '360p',
            '',
            '',
          ),
          FormatStream(
            'https://cdn.example/720.mp4',
            '22',
            'video/mp4',
            '',
            '',
            '',
            '720p',
            '',
            '',
          ),
        ],
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(cubit.getVideoTracks(), ['360p', '720p']);
    expect(cubit.selectedVideoTrack(), 1);
    platform.updatePosition(position);
    await Future<void>.delayed(Duration.zero);

    await cubit.selectVideoTrack(0);
    final media = mkPlayer.state.playlist.medias.single;
    expect(media.uri, 'https://invidious.example/360.mp4');
    expect(media.httpHeaders, {'Authorization': 'Basic test'});
    expect(media.start, position);
    expect(platform.openedPlaying, isFalse);
    expect(cubit.selectedVideoTrack(), 0);

    cubit.switchVideo(
      Video(
        videoId: 'hls',
        liveNow: true,
        hlsUrl: 'https://cdn.example/index.m3u8',
        dashUrl: '/index.mpd',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(cubit.getVideoTracks(), ['720p', '360p']);
    expect(cubit.selectedVideoTrack(), 0);
    final hls = mkPlayer.state.playlist.medias.single;
    expect(hls.uri, 'https://cdn.example/index.m3u8');

    await cubit.selectVideoTrack(1);
    expect(mkPlayer.state.track.video, _PlatformPlayer.sd);
    expect(cubit.selectedVideoTrack(), 1);
    expect(mkPlayer.state.playlist.medias.single, same(hls));

    cubit.switchVideo(
      Video(videoId: 'next', hlsUrl: 'https://cdn.example/next.m3u8'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(mkPlayer.state.track.video, VideoTrack.auto());
    expect(cubit.selectedVideoTrack(), 0);

    await settings.setUseProxy(true);
    final vod = Video(
      videoId: 'vod',
      dashUrl: '/index.mpd?source=youtube',
      formatStreams: [
        FormatStream('/360.mp4', '18', 'video/mp4', '', '', '', '360p', '', ''),
      ],
    );
    cubit.switchVideo(vod);
    await Future<void>.delayed(Duration.zero);
    final dash = mkPlayer.state.playlist.medias.single;
    expect(
      dash.uri,
      'https://invidious.example/index.mpd?source=youtube&local=true',
    );
    expect(dash.httpHeaders, {'Authorization': 'Basic test'});
    expect(cubit.getVideoTracks(), ['720p', '360p']);
    await cubit.selectVideoTrack(1);
    expect(mkPlayer.state.track.video, _PlatformPlayer.sd);
    expect(mkPlayer.state.playlist.medias.single, same(dash));
    expect(
      (await resolveLinuxAudioUrl(vod))?.url,
      'https://invidious.example/360.mp4',
    );

    await settings.setUseDash(false);
    cubit.switchVideo(vod);
    await Future<void>.delayed(Duration.zero);
    expect(
      mkPlayer.state.playlist.medias.single.uri,
      'https://invidious.example/360.mp4',
    );
    expect(cubit.getVideoTracks(), isEmpty);

    await settings.setUseProxy(false);
    await settings.setUseDash(true);
    await db.upsertServer(const Server(url: 'https://invidious.example'));
    platform.manifestTracks = [_PlatformPlayer.hd];
    const sdUrl = 'https://cdn.example/videoplayback?id=sd';
    const sdAv1Url = 'https://cdn.example/videoplayback?id=sd-av1';
    cubit.switchVideo(
      vod.copyWith(
        adaptiveFormats: [
          AdaptiveFormat.fromJson({
            'url': sdUrl,
            'itag': '134',
            'type': 'video/mp4; codecs="avc1.4D401E"',
            'clen': '',
            'lmt': '',
            'projectionType': 'RECTANGULAR',
            'resolution': '360p',
          }),
          AdaptiveFormat.fromJson({
            'url': sdAv1Url,
            'itag': '396',
            'type': 'video/mp4; codecs="av01.0.01M.08"',
            'clen': '',
            'lmt': '',
            'projectionType': 'RECTANGULAR',
            'resolution': '360p',
          }),
        ],
      ),
    );
    await Future<void>.delayed(Duration.zero);
    final directDash = mkPlayer.state.playlist.medias.single;
    expect(
      directDash.uri,
      'https://invidious.example/index.mpd?source=youtube',
    );
    expect(directDash.httpHeaders, isEmpty);
    expect(cubit.getVideoTracks(), ['360p', '720p']);
    expect(cubit.selectedVideoTrack(), 1);
    await cubit.selectVideoTrack(0);
    expect(platform.lastCommand, ['video-add', sdAv1Url, 'select', '360p']);
    expect(mkPlayer.state.playlist.medias.single, same(directDash));

    platform.reportError('Could not open codec.');
    await Future<void>.delayed(Duration.zero);
    expect(player.events.where((e) => e.state == MediaState.error), isEmpty);
    platform.updateVideoHeight(360);
    platform.updatePosition(position + const Duration(seconds: 1));
    await Future<void>.delayed(Duration.zero);
    platform.reportError('Could not open codec.');
    await Future<void>.delayed(Duration.zero);
    expect(
      player.events.where((e) => e.state == MediaState.error),
      hasLength(1),
    );
  });
}
