import 'package:clipious/player/models/sleep_timer.dart';
import 'package:river_player/river_player.dart';
import 'package:bloc/bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:logging/logging.dart';

import '../../settings/states/settings.dart';

part 'tv_player_settings.freezed.dart';

const List<String> tvAvailablePlaybackSpeeds = [
  '0.5x',
  '0.75x',
  '1x',
  '1.25x',
  '1.5x',
  '1.75x',
  '2x',
  '2.25x',
  '2.5x',
  '2.75x',
  '3x',
];
final Logger log = Logger('TvSettingsController');

enum Tabs { video, audio, captions, playbackSpeed, sleepTimer }

class TvPlayerSettingsCubit extends Cubit<TvPlayerSettingsState> {
  final VideoPlayerCubit player;
  final SettingsCubit settings;

  TvPlayerSettingsCubit(super.initialState, this.player, this.settings);

  List<String> get videoTrackNames =>
      settings.state.useDash || (player.state.video?.liveNow ?? false)
      ? player.videoController?.betterPlayerAsmsTracks
                .map((e) => '${e.height}p')
                .toSet()
                .toList() ??
            []
      : player.videoController?.betterPlayerDataSource?.resolutions?.keys
                .toList() ??
            [];

  List<String> get audioTrackNames =>
      settings.state.useDash ? player.getAudioTracks() : [];

  List<String> get availableCaptions => player.getSubtitles();

  BetterPlayerController? get videoController => player.videoController;

  videoButtonFocusChange(bool focus) {
    if (focus) {
      emit(state.copyWith(selected: Tabs.video));
    }
  }

  audioButtonFocusChange(bool focus) {
    if (focus) {
      emit(state.copyWith(selected: Tabs.audio));
    }
  }

  captionsButtonFocusChange(bool focus) {
    if (focus) {
      emit(state.copyWith(selected: Tabs.captions));
    }
  }

  sleepTimerButtonFocusChange(bool focus) {
    if (focus) {
      emit(state.copyWith(selected: Tabs.sleepTimer));
    }
  }

  playbackSpeedButtonFocusChange(bool focus) {
    if (focus) {
      emit(state.copyWith(selected: Tabs.playbackSpeed));
    }
  }

  changeVideoTrack(String selected) {
    log.fine('Video quality selected $selected');

    if (settings.state.useDash) {
      BetterPlayerAsmsTrack? track = videoController?.betterPlayerAsmsTracks
          .firstWhere((element) => '${element.height}p' == selected);

      if (track != null) {
        log.fine('Changing video track to $selected');
        videoController?.setTrack(track);
      }
    } else {
      String? url =
          videoController?.betterPlayerDataSource?.resolutions?[selected];
      if (url != null) {
        player.selectResolution(url);
      }
    }
  }

  void changeAudioTrack(int index) => player.selectAudioTrack(index);

  void changeSubtitles(int index) {
    final captions = availableCaptions;
    if (index < 0 || index >= captions.length) return;
    settings.setLastSubtitle(captions[index]);
    player.selectSubtitle(index, sourceInitialize: false);
  }

  changePlaybackSpeed(String selected) {
    String speed = selected.replaceAll('x', '');
    videoController?.setSpeed(double.parse(speed));
  }
}

@freezed
sealed class TvPlayerSettingsState with _$TvPlayerSettingsState {
  const factory TvPlayerSettingsState({
    @Default(Tabs.video) Tabs selected,
    @Default(SleepTimer()) SleepTimer sleepTimer,
  }) = _TvPlayerSettingsState;
}
