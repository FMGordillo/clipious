import 'dart:async';
import 'dart:convert';

import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/player/models/dash_audio_track.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/track_labels.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/linux_stream_url.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart' show VideoController;
import 'package:wakelock_plus/wakelock_plus.dart';

import 'native_player_command_stub.dart'
    if (dart.library.io) 'native_player_command.dart';
import 'web_adaptive_player_stub.dart'
    if (dart.library.js_interop) 'web_adaptive_player.dart';

final _log = Logger('LinuxVideoPlayer');

class LinuxVideoPlayerCubit extends MediaPlayerCubit<VideoPlayerState> {
  final SettingsCubit settings;
  final Player mkPlayer;
  late final Future<void> Function(List<String>)? _command;
  late final VideoController videoController = VideoController(mkPlayer);

  StreamSubscription? _playingSub;
  StreamSubscription? _completedSub;
  StreamSubscription? _positionSub;
  StreamSubscription? _durationSub;
  StreamSubscription? _bufferingSub;
  StreamSubscription? _bufferSub;
  StreamSubscription? _errorSub;
  StreamSubscription? _widthSub;
  StreamSubscription? _heightSub;

  Duration _position = Duration.zero;
  Duration _duration = const Duration(milliseconds: 1);
  Duration _buffered = Duration.zero;
  bool _playing = false;
  Future<void> _wakelock = Future.value();
  bool _wakelockOn = false;
  double _rate = 1;
  double _aspectRatio = 16 / 9;
  List<Caption> _captions = [];
  int _selectedSubtitle = -1;
  int _subtitleRequest = 0;
  int? _resumeSubtitle;
  LinuxVideoSources? _sources;
  WebAdaptivePlayer? _webAdaptivePlayer;
  Map<String, String> _dashAudioLabels = {};
  bool _changingQuality = false;
  bool _manualManifestQuality = false;
  bool _externalVideoSelected = false;
  String? _initialDashCodec;
  int? _qualitySwitchHeight;
  Timer? _qualitySwitchTimeout;
  bool _qualitySwitchDecodeError = false;

  LinuxVideoPlayerCubit(
    super.initialState,
    super.player,
    this.settings, {
    Player? mkPlayer,
    Future<void> Function(List<String>)? command,
  }) : mkPlayer = mkPlayer ?? Player() {
    _command = command ?? nativePlayerCommand(this.mkPlayer.platform);
    _bindStreams();
    playVideo(state.offlineVideo != null, startAt: state.startAt);
  }

  void _bindStreams() {
    _playingSub = mkPlayer.stream.playing.listen((playing) {
      _playing = playing;
      player.setEvent(
        MediaEvent(
          state: MediaState.playing,
          type: playing ? MediaEventType.play : MediaEventType.pause,
        ),
      );
      _setWakelock(playing);
    });
    _completedSub = mkPlayer.stream.completed.listen((done) {
      if (done) {
        player.setEvent(const MediaEvent(state: MediaState.completed));
      }
    });
    _positionSub = mkPlayer.stream.position.listen((pos) {
      if (_qualitySwitchHeight != null &&
          pos > _position &&
          _qualitySwitchHeight == mkPlayer.state.videoParams.h) {
        _clearQualitySwitch();
      }
      _position = pos;
      EasyThrottle.throttle(
        'linux-video-progress',
        const Duration(seconds: 1),
        () {
          player.setEvent(
            MediaEvent(
              state: MediaState.playing,
              type: MediaEventType.progress,
              value: pos,
            ),
          );
        },
      );
    });
    _durationSub = mkPlayer.stream.duration.listen((d) {
      if (d > Duration.zero) {
        _duration = d;
        player.setEvent(
          MediaEvent(
            state: MediaState.ready,
            type: MediaEventType.durationChanged,
            value: d,
          ),
        );
      }
    });
    _bufferingSub = mkPlayer.stream.buffering.listen((buffering) {
      player.setEvent(
        MediaEvent(
          state: buffering ? MediaState.buffering : MediaState.playing,
          type: buffering ? null : MediaEventType.bufferingEnd,
        ),
      );
    });
    _bufferSub = mkPlayer.stream.buffer.listen((buf) {
      _buffered = buf;
      emit(state.copyWith(bufferPosition: buf));
    });
    _errorSub = mkPlayer.stream.error.listen((err) {
      _log.severe('media_kit error: $err');
      if (_qualitySwitchHeight != null && err == 'Could not open codec.') {
        _qualitySwitchDecodeError = true;
        return;
      }
      player.setEvent(const MediaEvent(state: MediaState.error));
    });
    _widthSub = mkPlayer.stream.width.listen((_) => _updateAspect());
    _heightSub = mkPlayer.stream.height.listen((_) => _updateAspect());
  }

  void _setWakelock(bool on) {
    _wakelock = _wakelock
        .then((_) async {
          if (_wakelockOn == on) return;
          await WakelockPlus.toggle(enable: on);
          _wakelockOn = on;
        })
        .catchError((Object error, StackTrace stackTrace) {
          _log.warning(
            'Could not set Linux wakelock to $on',
            error,
            stackTrace,
          );
        });
  }

  void _updateAspect() {
    final w = mkPlayer.state.width;
    final h = mkPlayer.state.height;
    if (w != null && h != null && w > 0 && h > 0) {
      if (!_playing && h == _qualitySwitchHeight) {
        _clearQualitySwitch();
      }
      _restoreSubtitle();
      _aspectRatio = w / h;
      player.setEvent(
        MediaEvent(
          state: MediaState.ready,
          type: MediaEventType.aspectRatioChanged,
          value: _aspectRatio,
        ),
      );
    }
  }

  void _clearQualitySwitch() {
    _qualitySwitchTimeout?.cancel();
    _qualitySwitchHeight = null;
    _qualitySwitchDecodeError = false;
  }

  @override
  Future<void> close() async {
    disposeControllers();
    await super.close();
  }

  @override
  void disposeControllers() {
    _clearQualitySwitch();
    _subtitleRequest++;
    _sources = null;
    _setWakelock(false);
    _playingSub?.cancel();
    _completedSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _bufferingSub?.cancel();
    _bufferSub?.cancel();
    _errorSub?.cancel();
    _widthSub?.cancel();
    _heightSub?.cancel();
    final webAdaptivePlayer = _webAdaptivePlayer;
    _webAdaptivePlayer = null;
    if (webAdaptivePlayer == null) {
      mkPlayer.dispose();
    } else {
      unawaited(webAdaptivePlayer.dispose().whenComplete(mkPlayer.dispose));
    }
  }

  @override
  Future<void> playVideo(bool offline, {Duration? startAt}) async {
    final subtitleRequest = ++_subtitleRequest;
    _captions = [];
    _selectedSubtitle = -1;
    _resumeSubtitle = null;
    _sources = null;
    _dashAudioLabels = {};
    _changingQuality = false;
    _externalVideoSelected = false;
    _initialDashCodec = null;
    _clearQualitySwitch();
    final previousAdaptivePlayer = _webAdaptivePlayer;
    if (previousAdaptivePlayer != null) {
      await previousAdaptivePlayer.dispose();
      if (isClosed || subtitleRequest != _subtitleRequest) return;
      _webAdaptivePlayer = null;
    }
    if (player.state.isAudio) {
      return;
    }
    if (offline) {
      _log.warning('Offline playback is not supported on Linux desktop');
      player.setEvent(const MediaEvent(state: MediaState.error));
      return;
    }
    final video = state.video;
    if (video == null) {
      return;
    }

    player.setEvent(const MediaEvent(state: MediaState.loading));

    if (startAt == null) {
      final progress = db.getVideoProgress(video.videoId);
      if (progress > 0 && progress < 0.90) {
        startAt = Duration(
          seconds: ((video.lengthSeconds ?? 0) * progress).floor(),
        );
      }
    }

    if (kIsWeb && await _openWebManifest(video, startAt, subtitleRequest)) {
      if (isClosed || subtitleRequest != _subtitleRequest) return;
      await _restorePlaybackSpeed();
      if (isClosed || subtitleRequest != _subtitleRequest) return;
      super.playVideo(offline);
      _captions = video.captions;
      _restoreSubtitle();
      return;
    }
    if (isClosed || subtitleRequest != _subtitleRequest) return;
    final useDash = !kIsWeb && settings.state.useDash;
    final sources = await resolveLinuxVideoSources(video, useDash: useDash);
    if (isClosed || subtitleRequest != _subtitleRequest) return;
    if (sources == null) {
      player.setEvent(const MediaEvent(state: MediaState.error));
      return;
    }
    final stream = sources.initial;
    final audioLabels = video.hlsUrl == null && useDash && video.dashUrl != null
        ? loadDashAudioLabels(
            service.httpClient,
            stream.url,
            headers: stream.headers,
          )
        : null;

    _log.info('Playing ${stream.url}');
    if (_manualManifestQuality) {
      _manualManifestQuality = false;
      await mkPlayer.setVideoTrack(VideoTrack.auto());
      if (isClosed || subtitleRequest != _subtitleRequest) return;
    }
    if (mkPlayer.state.track.audio != AudioTrack.auto()) {
      await mkPlayer.setAudioTrack(AudioTrack.auto());
      if (isClosed || subtitleRequest != _subtitleRequest) return;
    }
    await mkPlayer.open(
      Media(stream.url, httpHeaders: stream.headers),
      play: true,
    );
    if (startAt != null && startAt > Duration.zero) {
      await mkPlayer.seek(startAt);
    }
    await _restorePlaybackSpeed();
    super.playVideo(offline);
    if (isClosed || subtitleRequest != _subtitleRequest) return;
    _sources = sources;
    _captions = video.captions;
    _restoreSubtitle();
    if (audioLabels != null) {
      final labels = await audioLabels;
      if (identical(sources, _sources)) _dashAudioLabels = labels;
    }
  }

  Future<bool> _openWebManifest(
    Video video,
    Duration? startAt,
    int request,
  ) async {
    final manifest = await resolveWebVideoManifest(video);
    if (manifest == null || isClosed || request != _subtitleRequest) {
      return false;
    }
    final adaptivePlayer = WebAdaptivePlayer.create(mkPlayer);
    if (adaptivePlayer == null) return false;
    _webAdaptivePlayer = adaptivePlayer;
    try {
      await adaptivePlayer.load(manifest, startAt, hls: video.hlsUrl != null);
      if (!isClosed && request == _subtitleRequest) await mkPlayer.play();
      return true;
    } catch (error) {
      if (isClosed || request != _subtitleRequest) return false;
      _log.warning('Could not open adaptive stream; trying fallback', error);
      await adaptivePlayer.dispose();
      if (request == _subtitleRequest) _webAdaptivePlayer = null;
      return false;
    }
  }

  Future<void> _restorePlaybackSpeed() async {
    if (settings.state.rememberPlayBackSpeed) {
      await mkPlayer.setRate(settings.state.lastSpeed);
      _rate = settings.state.lastSpeed;
    }
  }

  void _restoreSubtitle() {
    if (_captions.isEmpty ||
        _selectedSubtitle != -1 ||
        (mkPlayer.state.width ?? 0) <= 0 ||
        (mkPlayer.state.height ?? 0) <= 0) {
      return;
    }
    _selectedSubtitle = 0;
    final lastSubtitle = settings.state.lastSubtitles;
    final remembered = _captions.indexWhere(
      (c) => captionTrackLabel(c.label, c.url) == lastSubtitle,
    );
    final index =
        _resumeSubtitle ??
        (settings.state.rememberSubtitles
            ? (remembered >= 0
                      ? remembered
                      : _captions.indexWhere((c) => c.label == lastSubtitle)) +
                  1
            : 0);
    _resumeSubtitle = null;
    unawaited(_setSubtitle(index, remember: false));
  }

  @override
  void switchVideo(Video video, {Duration? startAt}) {
    emit(state.copyWith(video: video, offlineVideo: null, startAt: startAt));
    playVideo(false, startAt: startAt);
  }

  @override
  void switchToOfflineVideo(DownloadedVideo v) {
    emit(state.copyWith(offlineVideo: v, video: null));
    playVideo(true);
  }

  @override
  void togglePlaying() {
    if (_playing) {
      pause();
    } else {
      play();
    }
  }

  @override
  void toggleControls(bool visible) {
    emit(state.copyWith(disableControls: !visible));
  }

  @override
  double getAspectRatio() => _aspectRatio;

  @override
  bool isPlaying() => _playing;

  @override
  void play() => mkPlayer.play();

  @override
  void pause() => mkPlayer.pause();

  @override
  void seek(Duration position) => mkPlayer.seek(position);

  @override
  Duration position() => _position;

  @override
  Duration? bufferedPosition() => _buffered;

  @override
  double? speed() => _rate;

  @override
  List<String> getVideoTracks() {
    final adaptivePlayer = _webAdaptivePlayer;
    if (adaptivePlayer != null) return adaptivePlayer.qualities;
    final sources = _sources;
    if (sources == null || _changingQuality) return [];
    final manifest = _manifestVideoTracks;
    final tracks = sources.progressive.isNotEmpty
        ? sources.progressive.keys.toList()
        : {
            if (manifest.isNotEmpty && _command != null)
              ...sources.directDashVideoUrls.keys,
            ...manifest.keys,
          }.toList();
    return tracks.length > 1 ? tracks : [];
  }

  Map<String, VideoTrack> get _manifestVideoTracks => {
    for (final track in mkPlayer.state.tracks.video)
      if ((track.h ?? 0) > 0 && track.image != true) '${track.h}p': track,
  };

  List<({String label, AudioTrack track})> get _audioTracks {
    if (_sources == null || _changingQuality) return [];
    final byLanguage = <String, ({String label, AudioTrack track})>{};
    for (final track in mkPlayer.state.tracks.audio) {
      if (track == AudioTrack.auto() || track == AudioTrack.no()) continue;
      final language = audioTrackName(track.language)?.toLowerCase();
      final key = language ?? audioTrackName(track.title)?.toLowerCase();
      if (key == null) continue;
      byLanguage.putIfAbsent(
        key,
        () => (
          label: audioTrackLabel(
            track.title,
            track.language,
            manifestLabel: _dashAudioLabels[language],
          ),
          track: track,
        ),
      );
    }
    return byLanguage.length > 1 ? byLanguage.values.toList() : [];
  }

  @override
  List<String> getAudioTracks() =>
      _webAdaptivePlayer?.audioTracks ??
      _audioTracks.map((entry) => entry.label).toList();

  @override
  List<String> getSubtitles() => _selectedSubtitle == -1
      ? []
      : ['Off', ..._captions.map((c) => captionTrackLabel(c.label, c.url))];

  @override
  int selectedVideoTrack() {
    final adaptivePlayer = _webAdaptivePlayer;
    if (adaptivePlayer != null) return adaptivePlayer.selectedQuality;
    final sources = _sources;
    if (sources == null) return -1;
    if (sources.progressive.isNotEmpty) {
      final url = mkPlayer.state.playlist.medias.firstOrNull?.uri;
      return sources.progressive.values.toList().indexWhere(
        (stream) => stream.url == url,
      );
    }
    final height = _externalVideoSelected ? null : mkPlayer.state.track.video.h;
    return getVideoTracks().indexOf(
      '${height ?? mkPlayer.state.videoParams.h}p',
    );
  }

  @override
  int selectedAudioTrack() =>
      _webAdaptivePlayer?.selectedAudioTrack ??
      _audioTracks.indexWhere(
        (entry) => entry.track == mkPlayer.state.track.audio,
      );

  @override
  int selectedSubtitle() => _selectedSubtitle;

  @override
  Future<void> selectVideoTrack(int index) async {
    final tracks = getVideoTracks();
    if (index < 0 || index >= tracks.length || index == selectedVideoTrack()) {
      return;
    }
    final adaptivePlayer = _webAdaptivePlayer;
    if (adaptivePlayer != null) {
      adaptivePlayer.selectQuality(index);
      return;
    }
    final sources = _sources!;
    final quality = tracks[index];
    final stream = sources.progressive[quality];
    if (stream == null) {
      final track = _manifestVideoTracks[quality];
      final variants = sources.directDashVideoUrls[quality];
      if (sources.directDashVideoUrls.isNotEmpty && _initialDashCodec == null) {
        final initialHeight = mkPlayer.state.videoParams.h;
        _initialDashCodec = mkPlayer.state.tracks.video
            .where((track) => track.h == initialHeight && track.image != true)
            .firstOrNull
            ?.codec;
      }
      final codec = _initialDashCodec;
      final url =
          (codec == null ? null : variants?[codec]) ??
          variants?.values.firstOrNull;
      if (track == null && url == null) return;
      _clearQualitySwitch();
      _qualitySwitchHeight =
          track?.h ?? int.tryParse(quality.replaceFirst(RegExp(r'p$'), ''));
      if (_qualitySwitchHeight != null) {
        // mpv can log a failed decoder attempt before falling back successfully.
        _qualitySwitchTimeout = Timer(const Duration(seconds: 5), () {
          final failed = _qualitySwitchDecodeError;
          _clearQualitySwitch();
          if (failed) {
            player.setEvent(const MediaEvent(state: MediaState.error));
          }
        });
      }
      _manualManifestQuality = true;
      _externalVideoSelected = track == null;
      if (track != null) {
        await mkPlayer.setVideoTrack(track);
      } else if (url != null) {
        await _command?.call(['video-add', url, 'select', quality]);
      }
      return;
    }

    _changingQuality = true;
    final subtitle = _selectedSubtitle;
    try {
      await mkPlayer.open(
        Media(stream.url, httpHeaders: stream.headers, start: position()),
        play: isPlaying(),
      );
      if (!identical(sources, _sources) || isClosed) return;
      if (subtitle >= 0) {
        _resumeSubtitle = subtitle;
        _selectedSubtitle = -1;
        _restoreSubtitle();
      }
    } finally {
      if (identical(sources, _sources)) _changingQuality = false;
    }
  }

  @override
  Future<void> selectAudioTrack(int index) async {
    final adaptivePlayer = _webAdaptivePlayer;
    if (adaptivePlayer != null) {
      adaptivePlayer.selectAudioTrack(index);
      return;
    }
    final tracks = _audioTracks;
    if (index < 0 || index >= tracks.length) return;
    final entry = tracks[index];
    await mkPlayer.setAudioTrack(entry.track);
    _log.fine('Selected audio track: ${entry.label}');
  }

  @override
  Future<void> selectSubtitle(int index) => _setSubtitle(index, remember: true);

  Future<void> _setSubtitle(int index, {required bool remember}) async {
    if (_captions.isEmpty || index < 0 || index > _captions.length) return;
    final request = ++_subtitleRequest;
    final caption = index == 0 ? null : _captions[index - 1];
    try {
      var track = SubtitleTrack.no();
      if (caption != null) {
        final server = await db.getCurrentlySelectedServer();
        final path = Uri.parse(caption.url);
        if (path.hasAuthority || path.hasScheme || !path.path.startsWith('/')) {
          _log.warning('Invalid caption URL');
          return;
        }
        final url = '${server.url}${caption.url}';
        final response = await service.httpClient.get(
          Uri.parse(url),
          headers: server.headersForUrl(url),
        );
        if (response.statusCode != 200) {
          _log.warning('Caption request failed: HTTP ${response.statusCode}');
          return;
        }
        track = SubtitleTrack.data(
          utf8.decode(response.bodyBytes),
          title: caption.label,
          language: caption.languageCode,
        );
      }
      if (request != _subtitleRequest) return;
      await mkPlayer.setSubtitleTrack(track);
      if (request != _subtitleRequest) return;
      _selectedSubtitle = index;
      if (remember) {
        await settings.setLastSubtitle(
          caption == null ? '' : captionTrackLabel(caption.label, caption.url),
        );
      }
    } on Exception {
      _log.warning('Could not load subtitle track');
    }
  }

  @override
  bool isMuted() => mkPlayer.state.volume == 0;

  @override
  void toggleVolume(bool soundOn) {
    mkPlayer.setVolume(soundOn ? 100 : 0);
  }

  @override
  void setSpeed(double d) {
    _rate = d;
    mkPlayer.setRate(d);
    settings.setLastSpeed(d);
  }

  @override
  double getSpeed() => _rate;

  @override
  bool hasDashToggle() => false;

  @override
  bool isUsingDash() => false;

  @override
  void toggleDash() {}

  @override
  Duration duration() =>
      _duration > Duration.zero ? _duration : const Duration(milliseconds: 1);
}
