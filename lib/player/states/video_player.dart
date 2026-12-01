import 'dart:async';

import 'package:clipious/player/models/dash_audio_track.dart';
import 'package:clipious/player/models/track_labels.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/extensions.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:logging/logging.dart';
import 'package:river_player/river_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../globals.dart';
import '../../main.dart';
import '../../utils/pretty_bytes.dart';
import '../../videos/models/video.dart';
import '../views/components/player_controls.dart';
import '../views/tv/components/player_controls.dart';
import 'interfaces/media_player.dart';
import 'player.dart';

part 'video_player.freezed.dart';

final log = Logger('VideoPlayer');

final _googleCdnRegex = RegExp(r'https://(.+)googlevideo.com/');
final _webVttInlineTimestamp = RegExp(
  r'<(?:[0-9]{2,}:)?[0-5][0-9]:[0-5][0-9]\.[0-9]{3}>',
);

class _SubtitleConfiguration extends BetterPlayerSubtitlesConfiguration {
  final SettingsCubit settings;

  const _SubtitleConfiguration(
    this.settings, {
    required super.backgroundColor,
    required super.outlineSize,
  });

  @override
  double get fontSize => settings.state.subtitleSize;
}

class VideoPlayerCubit extends MediaPlayerCubit<VideoPlayerState> {
  Map<String, String> _dashAudioLabels = {};
  int _audioLabelsRequest = 0;
  BetterPlayerController? videoController;
  final SettingsCubit settings;

  VideoPlayerCubit(super.initialState, super.player, this.settings) {
    onInit();
  }

  void onInit() {
    log.fine("Ready, playing video");
    playVideo(state.offlineVideo != null, startAt: state.startAt);
  }

  @override
  close() async {
    disposeControllers();
    super.close();
  }

  @override
  disposeControllers() {
    _audioLabelsRequest++;
    WakelockPlus.disable();
    log.fine("Disposing video controller");
    var state = this.state.copyWith();
    videoController?.exitFullScreen();
    videoController?.removeEventsListener(onVideoListener);
    videoController?.dispose();
    videoController = null;
    if (!isClosed) {
      emit(state);
    }
  }

  forwardEvent(BetterPlayerEvent event) {
    MediaEventType? type;
    MediaState mediaState = MediaState.playing;

    switch (event.betterPlayerEventType) {
      case BetterPlayerEventType.setSpeed:
        type = MediaEventType.speedChanged;
        break;
      case BetterPlayerEventType.pause:
        type = MediaEventType.pause;
        break;
      case BetterPlayerEventType.setVolume:
        break;
      case BetterPlayerEventType.play:
        type = MediaEventType.play;
        break;

      case BetterPlayerEventType.progress:
        EasyThrottle.throttle(
          'video-player-progress',
          const Duration(seconds: 1),
          () {
            player.setEvent(
              MediaEvent(
                state: MediaState.playing,
                type: MediaEventType.progress,
                value:
                    videoController?.videoPlayerController?.value.position ??
                    Duration.zero,
              ),
            );
          },
        );
      case BetterPlayerEventType.seekTo:
        // we bypass the rest so we can send the current progress
        player.setEvent(
          MediaEvent(
            state: MediaState.playing,
            type: MediaEventType.progress,
            value:
                videoController?.videoPlayerController?.value.position ??
                Duration.zero,
          ),
        );
        return;
      case BetterPlayerEventType.bufferingEnd:
        type = MediaEventType.bufferingEnd;
        break;
      case BetterPlayerEventType.bufferingStart:
        mediaState = MediaState.buffering;
        break;
      case BetterPlayerEventType.changedPlayerVisibility:
        break;
      case BetterPlayerEventType.changedPlaylistItem:
        break;
      case BetterPlayerEventType.setupDataSource:
        mediaState = MediaState.loading;
        break;
      case BetterPlayerEventType.controlsVisible:
        break;
      case BetterPlayerEventType.openFullscreen:
        break;
      case BetterPlayerEventType.initialized:
        player.setEvent(
          MediaEvent<double>(
            state: MediaState.ready,
            type: MediaEventType.aspectRatioChanged,
            value: getAspectRatio(),
          ),
        );
        mediaState = MediaState.ready;
        break;
      case BetterPlayerEventType.hideFullscreen:
        break;
      case BetterPlayerEventType.finished:
        mediaState = MediaState.completed;
        break;
      case BetterPlayerEventType.exception:
        mediaState = MediaState.error;
        break;
      case BetterPlayerEventType.controlsHiddenStart:
        break;
      case BetterPlayerEventType.controlsHiddenEnd:
        break;
      case BetterPlayerEventType.changedTrack:
        break;
      case BetterPlayerEventType.changedSubtitles:
        break;
      case BetterPlayerEventType.changedResolution:
        break;
      default:
        return;
    }

    player.setEvent(MediaEvent(state: mediaState, type: type));
  }

  onVideoListener(BetterPlayerEvent event) {
    forwardEvent(event);

    switch (event.betterPlayerEventType) {
      case BetterPlayerEventType.bufferingUpdate:
        EasyThrottle.throttle(
          'video-buffering',
          const Duration(seconds: 1),
          () {
            List<DurationRange> durations = event.parameters?['buffered'] ?? [];
            emit(
              state.copyWith(
                bufferPosition: durations
                    .sortBy((e) => e.end)
                    .map((e) => e.end)
                    .last,
              ),
            );
            player.setEvent(
              MediaEvent(
                state: MediaState.playing,
                type: MediaEventType.bufferChanged,
                value: state.bufferPosition,
              ),
            );
          },
        );
        break;
      case BetterPlayerEventType.pause:
      case BetterPlayerEventType.finished:
        WakelockPlus.disable();
        break;
      case BetterPlayerEventType.play:
        WakelockPlus.enable();
        double speed = 1.0;
        if (settings.state.rememberPlayBackSpeed) {
          log.fine("Setting playback speed to $speed");
          videoController?.setSpeed(settings.state.lastSpeed);
        }
        break;
      case BetterPlayerEventType.changedSubtitles:
        final controller = videoController;
        final source = controller?.betterPlayerSubtitlesSource;
        if (controller != null &&
            controller.betterPlayerDataSource?.subtitles?.contains(source) ==
                true) {
          // River Player passes WebVTT cue text to an HTML renderer.
          for (final cue in controller.subtitlesLines) {
            final lines = cue.texts;
            if (lines == null) continue;
            for (var i = 0; i < lines.length; i++) {
              lines[i] = lines[i].replaceAll(_webVttInlineTimestamp, '');
            }
          }
        }
        settings.setLastSubtitle(
          source == null ? '' : _subtitleToString(source),
        );
        break;
      case BetterPlayerEventType.setSpeed:
        if (event.parameters?.containsKey("speed") ?? false) {
          settings.setLastSpeed(event.parameters?["speed"]);
        }
        break;
      default:
        break;
    }
  }

  @override
  toggleDash() async {
    log.fine('toggle dash');
    var state = this.state.copyWith();
    // saving progress before we reload new video format
    // saveProgress(videoController?.videoPlayerController?.value.position.inSeconds ?? 0);
    await player.saveProgress(position().inSeconds);

    // disposeControllers();

    await settings.toggleDash(!isUsingDash());

    emit(state);
    playVideo(false);
  }

  @override
  switchVideo(Video video, {Duration? startAt}) {
    emit(state.copyWith(startAt: startAt, video: video));
    playVideo(false, startAt: startAt);
  }

  @override
  togglePlaying() {
    if (videoController != null) {
      (videoController?.isPlaying() ?? false)
          ? videoController?.pause()
          : videoController?.play();
      emit(state.copyWith());
    }
  }

  @override
  toggleControls(bool visible) {
    videoController?.setControlsEnabled(visible);
  }

  @visibleForTesting
  BetterPlayerController createVideoController(
    BetterPlayerConfiguration configuration,
  ) => BetterPlayerController(configuration);

  Future<bool> _setupDataSource(BetterPlayerDataSource source) async {
    final controller = videoController;
    if (controller == null) return false;
    try {
      await controller.setupDataSource(source);
      return !isClosed && videoController == controller;
    } catch (e, st) {
      log.severe('Failed to set up video data source', e, st);
      if (!isClosed && videoController == controller) {
        player.setEvent(const MediaEvent(state: MediaState.error));
      }
      return false;
    }
  }

  Future<void> selectResolution(String url) async {
    final controller = videoController;
    final dataSource = controller?.betterPlayerDataSource;
    if (controller == null || dataSource == null) return;
    final currentPosition = position();
    final wasPlaying = isPlaying();
    controller.pause();
    final loaded = await _setupDataSource(dataSource.copyWith(url: url));
    if (!loaded) return;
    seek(currentPosition);
    if (wasPlaying) {
      controller.play();
    }
  }

  @override
  Future<void> playVideo(bool offline, {Duration? startAt}) async {
    if (player.state.isAudio) {
      return;
    }
    final audioLabelsRequest = ++_audioLabelsRequest;
    _dashAudioLabels = {};
    var newState = state.copyWith();

    // only used if the player is currently close because it is onReady that will actually play the video
    // need better way of handling this
    newState = newState.copyWith(startAt: startAt);
    if (newState.video != null || newState.offlineVideo != null) {
      IdedVideo idedVideo = offline ? newState.offlineVideo! : newState.video!;
      // videoController?.dispose();
      // videoController = null;
      newState = newState.copyWith(bufferPosition: Duration.zero);

      if (startAt == null && !offline) {
        double progress = db.getVideoProgress(idedVideo.videoId);
        if (progress > 0 && progress < 0.90) {
          startAt = Duration(
            seconds:
                (offline
                        ? newState.offlineVideo!.lengthSeconds
                        : (newState.video!.lengthSeconds ?? 0) * progress)
                    .floor(),
          );
        }
      }

      late BetterPlayerDataSource betterPlayerDataSource;

      // getting data sources
      if (offline) {
        String videoPath = await newState.offlineVideo!.effectivePath;

        betterPlayerDataSource = BetterPlayerDataSource(
          BetterPlayerDataSourceType.file,
          videoPath,
          videoFormat: BetterPlayerVideoFormat.other,
          liveStream: false,
        );
      } else {
        assert(newState.video!.formatStreams != null);
        assert(newState.video!.adaptiveFormats != null);

        var server = await db.getCurrentlySelectedServer();
        String baseUrl = (server).url;

        Map<String, String> resolutions = {};

        bool isHls = newState.video!.hlsUrl != null;

        var formatStream = isHls
            ? null
            : newState
                  .video!
                  .formatStreams![newState.video!.formatStreams!.length - 1];

        var useProxy = service.useProxy();

        String videoUrl = isHls
            ? '${newState.video!.hlsUrl!}${useProxy ? '?local=true' : ''}'
            : isUsingDash()
            ? '${newState.video!.dashUrl}${useProxy ? '?local=true' : ''}'
            : formatStream?.url ?? '';

        if (!videoUrl.startsWith('http')) {
          videoUrl = '${server.url}$videoUrl';
        }

        if (!isUsingDash() && formatStream != null) {
          newState = newState.copyWith(
            selectedNonDashTrack: formatStream.resolution,
          );
        }

        // somehow invidious is sending google url even when using local proxy when not using dash
        if (!isUsingDash() && useProxy) {
          // we replace google's cdn by invidious server url.
          videoUrl = videoUrl.replaceFirst(_googleCdnRegex, '${(server).url}/');
        }

        log.info(
          'Playing url (dash ${isUsingDash()},  hasHls ? ${newState.video!.hlsUrl != null})  $videoUrl',
        );

        BetterPlayerVideoFormat format = isHls
            ? BetterPlayerVideoFormat.hls
            : isUsingDash()
            ? BetterPlayerVideoFormat.dash
            : BetterPlayerVideoFormat.other;

        if (format == BetterPlayerVideoFormat.dash &&
            newState.video!.dashUrl != null) {
          unawaited(
            loadDashAudioLabels(
              service.httpClient,
              videoUrl,
              headers: server.headersForUrl(videoUrl),
            ).then((labels) {
              if (!isClosed && audioLabelsRequest == _audioLabelsRequest) {
                _dashAudioLabels = labels;
              }
            }),
          );
        }

        if (format == BetterPlayerVideoFormat.other) {
          for (var value in (newState.video!.formatStreams ?? [])) {
            resolutions[value.qualityLabel] = value.url;
          }
        }

        String lastSubtitle = '';
        if (settings.state.rememberSubtitles) {
          lastSubtitle = settings.state.lastSubtitles;
        }
        final captions = newState.video!.captions;
        final remembered =
            captions.firstWhereOrNull(
              (c) => captionTrackLabel(c.label, c.url) == lastSubtitle,
            ) ??
            captions.firstWhereOrNull((c) => c.label == lastSubtitle);

        betterPlayerDataSource = BetterPlayerDataSource(
          BetterPlayerDataSourceType.network,
          videoUrl,
          headers: !offline ? server.headersForUrl(videoUrl) : {},
          videoFormat: format,
          liveStream: newState.video!.liveNow,
          subtitles: newState.video!.captions
              .map(
                (s) => BetterPlayerSubtitlesSource(
                  type: BetterPlayerSubtitlesSourceType.network,
                  urls: ['$baseUrl${s.url}'],
                  headers: server.headersForUrl('$baseUrl${s.url}'),
                  name: s.label,
                  selectedByDefault: identical(s, remembered),
                ),
              )
              .toList(),
          resolutions: resolutions.isNotEmpty ? resolutions : null,
        );
      }

      bool fillVideo = settings.state.fillFullscreen;

      if (isClosed) return;

      final isInitialController = videoController == null;
      if (isInitialController) {
        videoController = createVideoController(
          BetterPlayerConfiguration(
            overlay: isTv
                ? const TvPlayerControls()
                : BlocSelector<PlayerCubit, PlayerState, bool>(
                    selector: (state) => state.isPip,
                    builder: (context, isPip) => Visibility(
                      visible: !isPip,
                      maintainState: true,
                      child: PlayerControls(mediaPlayerCubit: this),
                    ),
                  ),
            deviceOrientationsOnFullScreen: [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
              DeviceOrientation.portraitDown,
              DeviceOrientation.portraitUp,
            ],
            deviceOrientationsAfterFullScreen: [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
              DeviceOrientation.portraitDown,
              DeviceOrientation.portraitUp,
            ],
            handleLifecycle: false,
            startAt: startAt,
            autoPlay: true,
            allowedScreenSleep: false,
            fit: fillVideo ? BoxFit.cover : BoxFit.contain,
            subtitlesConfiguration: _SubtitleConfiguration(
              settings,
              backgroundColor: settings.state.subtitlesBackground
                  ? Colors.black.withValues(alpha: 0.8)
                  : Colors.transparent,
              outlineSize: 1,
            ),
            controlsConfiguration: const BetterPlayerControlsConfiguration(
              showControls: false,
              // customControlsBuilder: (controller, onPlayerVisibilityChanged) => PlayerControls(mediaPlayerCubit: this),
              // customControlsBuilder: (controller, onPlayerVisibilityChanged) => const PlayerControls(),
              // enablePlayPause: false,
              // overflowModalColor: colors.surface,
              // overflowModalTextColor: overFlowTextColor,
              // overflowMenuIconsColor: overFlowTextColor,
              // overflowMenuCustomItems: [BetterPlayerOverflowMenuItem(useDash ? Icons.check_box_outlined : Icons.check_box_outline_blank, locals.useDash, toggleDash)])
            ),
          ),
        );
        videoController!.addEventsListener(onVideoListener);
        videoController!.setBetterPlayerGlobalKey(newState.key);
        // isPipSupported = await videoController?.isPictureInPictureSupported() ?? false;
      }

      emit(newState);

      final loaded = await _setupDataSource(betterPlayerDataSource);
      if (!loaded) {
        return;
      }
      if (!isInitialController) {
        seek(startAt ?? Duration.zero);
      }
    }

    super.playVideo(offline);
  }

  @override
  void switchToOfflineVideo(DownloadedVideo v) {
    // videoController?.exitFullScreen();
    // disposeControllers();
    emit(state.copyWith(offlineVideo: v));
    playVideo(true);
  }

  @override
  bool isPlaying() {
    return videoController?.isPlaying() ?? false;
  }

  @override
  void pause() {
    videoController?.pause();
  }

  @override
  void play() {
    videoController?.play();
  }

  @override
  void seek(Duration position) {
    if (videoController?.videoPlayerController?.value.duration == null) return;

    videoController?.seekTo(position);
  }

  @override
  Duration? bufferedPosition() {
    return state.bufferPosition;
  }

  @override
  Duration position() {
    return videoController?.videoPlayerController?.value.position ??
        Duration.zero;
  }

  @override
  double? speed() {
    return videoController?.videoPlayerController?.value.speed ?? 1;
  }

  String _videoTrackToString(BetterPlayerAsmsTrack? track) {
    return '${track?.height}p - ${prettyBytes((track?.bitrate ?? 0).toDouble(), bits: true)}/s';
  }

  String _audioTrackToString(BetterPlayerAsmsAudioTrack track) =>
      audioTrackLabel(
        track.label,
        track.language,
        manifestLabel: _dashAudioLabels[track.language?.toLowerCase()],
      );

  /// Invidious emits one AdaptationSet per bitrate (fake quality menu). Collapse
  /// to one entry per language so the Audio picker is usable.
  List<BetterPlayerAsmsAudioTrack> _uniqueAudioTracks() {
    final raw = videoController?.betterPlayerAsmsAudioTracks ?? [];
    final byKey = <String, BetterPlayerAsmsAudioTrack>{};
    for (final track in raw) {
      final key =
          audioTrackName(track.language)?.toLowerCase() ??
          audioTrackName(track.label)?.toLowerCase();
      if (key == null) continue;
      byKey.putIfAbsent(key, () => track);
    }
    return byKey.length > 1 ? byKey.values.toList() : [];
  }

  String _subtitleToString(BetterPlayerSubtitlesSource? source) {
    return captionTrackLabel('${source?.name}', source?.urls?.firstOrNull);
  }

  @override
  List<String> getVideoTracks() {
    if (state.video != null) {
      if (videoController?.betterPlayerAsmsTracks.isNotEmpty ?? false) {
        return videoController?.betterPlayerAsmsTracks
                .map(_videoTrackToString)
                .toList() ??
            [];
      } else {
        return (state.video?.formatStreams ?? [])
            .map((e) => e.resolution)
            .toList();
      }
    }
    // for offline video we don't offer video track selection
    return [];
  }

  @override
  int selectedVideoTrack() {
    if (state.video != null) {
      if (isUsingDash()) {
        var tracks = getVideoTracks();
        var track = _videoTrackToString(videoController?.betterPlayerAsmsTrack);
        log.fine("Current track: $track");
        return tracks.indexOf(track);
      } else {
        var tracks = getVideoTracks();

        return tracks.indexOf(state.selectedNonDashTrack);
      }
    }
    // for offline video we don't offer video track selection
    return -1;
  }

  @override
  List<String> getAudioTracks() {
    if (state.video == null) return [];
    return _uniqueAudioTracks().map(_audioTrackToString).toList();
  }

  @override
  int selectedAudioTrack() {
    final selected = videoController?.betterPlayerAsmsAudioTrack;
    return selected == null || state.video == null || !settings.state.useDash
        ? -1
        : getAudioTracks().indexOf(_audioTrackToString(selected));
  }

  @override
  List<String> getSubtitles() {
    return state.video != null
        ? videoController?.betterPlayerSubtitlesSourceList
                  .map(_subtitleToString)
                  .toList() ??
              []
        : [];
  }

  @override
  int selectedSubtitle() {
    final controller = videoController;
    final selected = controller?.betterPlayerSubtitlesSource;
    return selected == null || state.video == null
        ? -1
        : controller!.betterPlayerSubtitlesSourceList.indexOf(selected);
  }

  @override
  selectAudioTrack(int index) {
    final unique = _uniqueAudioTracks();
    if (index < 0 || index >= unique.length) return;
    final track = unique[index];
    log.fine("Selected audio track, ${track.label}");
    // Keep the manifest id: native setAudioTrack matches it to ExoPlayer's audio group index.
    videoController?.setAudioTrack(track);
  }

  @override
  selectSubtitle(int index, {bool sourceInitialize = true}) {
    final controller = videoController;
    final sources = controller?.betterPlayerSubtitlesSourceList ?? [];
    if (index < 0 || index >= sources.length) return;
    controller?.setupSubtitleSource(
      sources[index],
      sourceInitialize: sourceInitialize,
    );
  }

  @override
  selectVideoTrack(int index) {
    if (isUsingDash()) {
      var betterPlayerAsmsTrack =
          videoController?.betterPlayerAsmsTracks[index];
      if (betterPlayerAsmsTrack != null) {
        videoController?.setTrack(betterPlayerAsmsTrack);
      }
    } else {
      var track = getVideoTracks()[index];
      var url = videoController?.betterPlayerDataSource?.resolutions?[track];
      if (url != null) {
        selectResolution(url);
        emit(state.copyWith(selectedNonDashTrack: track));
      }
    }
  }

  @override
  bool isMuted() {
    return videoController?.videoPlayerController?.value.volume == 0;
  }

  @override
  void toggleVolume(bool soundOn) {
    videoController?.setVolume(soundOn ? 1 : 0);
  }

  @override
  void setSpeed(double d) {
    videoController?.setSpeed(d);
  }

  @override
  double getSpeed() {
    return videoController?.videoPlayerController?.value.speed ?? 1;
  }

  @override
  bool hasDashToggle() {
    return state.video != null;
  }

  @override
  bool isUsingDash() {
    return settings.state.useDash;
  }

  @override
  Duration duration() {
    return videoController?.videoPlayerController?.value.duration ??
        const Duration(milliseconds: 1);
  }

  @override
  double getAspectRatio() {
    double width =
        videoController?.videoPlayerController?.value.size?.width ?? 16;
    double height =
        videoController?.videoPlayerController?.value.size?.height ?? 9;
    return width / height;
  }

  @override
  void onEnterFullScreen() {
    videoController?.setOverriddenAspectRatio(getAspectRatio());
  }

  @override
  void onExitFullScreen() {
    videoController?.setOverriddenAspectRatio(16 / 9);
  }
}

@freezed
sealed class VideoPlayerState extends MediaPlayerState with _$VideoPlayerState {
  const factory VideoPlayerState({
    required ColorScheme colors,
    required Color overFlowTextColor,
    required GlobalKey key,
    Duration? startAt,
    @Default("") String selectedNonDashTrack,
    @Default(Duration.zero) Duration? bufferPosition,
    Video? video,
    DownloadedVideo? offlineVideo,
    bool? playNow,
    bool? disableControls,
  }) = _VideoPlayerState;

  const VideoPlayerState._();
}
