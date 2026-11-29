import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/player_controls.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:easy_debounce/easy_debounce.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

void main() {
  testWidgets('fullscreen changes preserve the buffer during buffering', (
    tester,
  ) async {
    db = await SembastSqfDb.createInMemory();
    final app = TestAppCubit(AppState(0, null, HomeLayout()));
    final settings = TestSettingsCubit(SettingsState.init(), app);
    final player = TestPlayerCubit(PlayerState.init(null), settings);
    final controls = PlayerControlsCubit(const PlayerControlsState(), player);
    final events = player.stream.listen(
      (state) => controls.onStreamEvent(state.mediaEvent),
    );
    addTearDown(app.close);
    addTearDown(settings.close);
    addTearDown(player.close);
    addTearDown(controls.close);
    addTearDown(events.cancel);
    EasyDebounce.cancel('player-controls-hide');

    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pump();
    expect(controls.state.fullScreenState, FullScreenState.fullScreen);

    const buffer = Duration(seconds: 10);
    player.setEvent(
      const MediaEvent(state: MediaState.buffering, value: buffer),
    );
    await tester.pump();
    expect(controls.state.buffer, buffer);

    player.setFullScreen(FullScreenState.notFullScreen);
    await tester.pump();
    expect(controls.state.fullScreenState, FullScreenState.notFullScreen);
    expect(controls.state.buffer, buffer);

    player.setEvent(const MediaEvent(state: MediaState.buffering));
    await tester.pump();
    expect(controls.state.buffer, Duration.zero);
  });

  testWidgets('playback stays buffering until the backend ends it', (
    tester,
  ) async {
    db = await SembastSqfDb.createInMemory();
    final app = TestAppCubit(AppState(0, null, HomeLayout()));
    final settings = TestSettingsCubit(SettingsState.init(), app);
    final player = TestPlayerCubit(PlayerState.init(null), settings);
    addTearDown(app.close);
    addTearDown(settings.close);
    addTearDown(player.close);

    expect(player.state.isBuffering, isFalse);
    const buffering = MediaEvent(state: MediaState.buffering);
    player.setEvent(buffering);
    expect(player.state.isBuffering, isTrue);

    for (final type in [
      MediaEventType.sponsorSkipped,
      MediaEventType.seek,
      MediaEventType.progress,
      MediaEventType.bufferChanged,
    ]) {
      player.setEvent(
        MediaEvent(
          state: MediaState.playing,
          type: type,
          value: const Duration(seconds: 10),
        ),
      );
      expect(player.state.isBuffering, isTrue);
    }

    player.setEvent(
      const MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.bufferingEnd,
      ),
    );
    expect(player.state.isBuffering, isFalse);

    player.setEvent(buffering);
    player.setEvent(const MediaEvent(state: MediaState.error));
    expect(player.state.isBuffering, isFalse);
    await tester.pump();
  });
}
