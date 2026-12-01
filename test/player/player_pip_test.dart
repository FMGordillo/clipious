import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class AndroidPlayerCubit extends TestPlayerCubit {
  AndroidPlayerCubit(super.initialState, super.settings);

  @override
  bool get supportsPipPlatform => true;
}

const pipChannel = MethodChannel('puntito.simple_pip_mode');

void main() {
  late AndroidPlayerCubit player;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
  });

  void createPlayer() {
    final app = TestAppCubit(AppState(0, null, HomeLayout()));
    final settings = TestSettingsCubit(SettingsState.init(), app);
    player = AndroidPlayerCubit(
      PlayerState.init(
        null,
      ).copyWith(currentlyPlaying: const Video(videoId: 'test')),
      settings,
    );
    addTearDown(app.close);
    addTearDown(settings.close);
    addTearDown(player.close);
  }

  testWidgets('automatic PiP follows active video playback only', (
    tester,
  ) async {
    final autoEnter = <bool>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(pipChannel, (
      call,
    ) async {
      if (call.method == 'setAutoPipMode') {
        autoEnter.add(call.arguments['autoEnter'] as bool);
      }
      return true;
    });
    createPlayer();
    expect(await player.isPipAvailable, isTrue);

    const play = MediaEvent(
      state: MediaState.playing,
      type: MediaEventType.play,
    );
    player.setEvent(play);
    player.setEvent(play);
    player.setAudio(true);
    player.setAudio(false);
    player.setEvent(
      const MediaEvent(state: MediaState.playing, type: MediaEventType.pause),
    );
    await tester.pump();
    expect(autoEnter, [false, true, false, true, false]);
  });

  testWidgets('manual PiP uses the platform callbacks to change layout', (
    tester,
  ) async {
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pipChannel, (call) async {
      calls.add(call.method);
      return call.method == 'isPipAvailable';
    });
    createPlayer();
    expect(await player.isPipAvailable, isTrue);

    await player.enterPip();
    expect(calls, ['isPipAvailable', 'isAutoPipAvailable', 'enterPipMode']);
    expect(player.state.isPip, isFalse);

    for (final (method, active) in [
      ('onPipEntered', true),
      ('onPipExited', false),
    ]) {
      await messenger.handlePlatformMessage(
        pipChannel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(method)),
        (_) {},
      );
      expect(player.state.isPip, active);
      expect(player.state.isMini, isTrue);
      expect(player.state.fullScreenState, FullScreenState.notFullScreen);
    }
  });

  for (final (pictureInPicture, audioOnly) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
      'background playback: PiP=$pictureInPicture, audio-only=$audioOnly',
      (tester) async {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pipChannel,
          (call) async => false,
        );
        createPlayer();
        await player.isPipAvailable;
        player.setAudio(audioOnly);
        if (pictureInPicture) {
          player.setEvent(
            const MediaEvent(
              state: MediaState.playing,
              type: MediaEventType.enteredPip,
            ),
          );
        }
        const play = MediaEvent(
          state: MediaState.playing,
          type: MediaEventType.play,
        );
        player.setEvent(play);

        player.didChangeAppLifecycleState(AppLifecycleState.inactive);
        expect(player.state.mediaCommand, isNull);

        player.didChangeAppLifecycleState(AppLifecycleState.paused);
        if (pictureInPicture || audioOnly) {
          expect(player.state.mediaCommand, isNull);
        } else {
          final pause = player.state.mediaCommand;
          expect(pause?.type, MediaCommandType.pause);

          player.setEvent(play);
          expect(player.state.mediaCommand?.type, MediaCommandType.pause);
          expect(player.state.mediaCommand, isNot(same(pause)));
        }

        if (pictureInPicture) {
          player.setEvent(
            const MediaEvent(
              state: MediaState.playing,
              type: MediaEventType.exitedPip,
            ),
          );
          expect(player.state.mediaCommand?.type, MediaCommandType.pause);
        }
      },
    );
  }
}
