import 'package:audio_session/audio_session.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/tablet/expanded_player.dart';
import 'package:clipious/player/views/tablet/expanded_side_bar.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/subscription_management/states/subscribe_button.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/info.dart';
import 'package:easy_debounce/easy_debounce.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _MetadataDb extends Fake implements IDbClient {
  @override
  Future<void> upsertServer(Server server) => throw UnimplementedError();

  @override
  Future<void> insertLogs(AppLog log) => throw UnimplementedError();

  @override
  Future<Server> getCurrentlySelectedServer() async =>
      const Server(url: 'https://example.test');

  @override
  Future<bool> isOfflineSubscribed(String channelId) async => false;

  @override
  Future<bool> isLoggedInToCurrentServer() async => false;

  @override
  SettingsValue? getSettings(String name) => null;

  @override
  List<SettingsValue> getAllSettings() => const [];

  @override
  HomeLayout getHomeLayout() => HomeLayout();
}

void main() {
  testWidgets('selecting a queue item refreshes expanded tablet metadata', (
    tester,
  ) async {
    db = _MetadataDb();
    final app = TestAppCubit(AppState(0, null, HomeLayout()));
    final settings = TestSettingsCubit(SettingsState.init(), app);
    const first = Video(
      videoId: 'first',
      authorId: 'first-channel',
      title: 'First video',
      lengthSeconds: 65,
      formatStreams: [],
      adaptiveFormats: [],
    );
    const second = Video(
      videoId: 'second',
      authorId: 'second-channel',
      title: 'Second video',
      lengthSeconds: 130,
      formatStreams: [],
      adaptiveFormats: [],
    );
    final player =
        TestPlayerCubit(
            PlayerState.init([first, second]).copyWith(
              currentlyPlaying: first,
              isMini: false,
              isAudio: true,
              selectedFullScreenIndex: 3,
            ),
            settings,
          )
          ..audioSession = (await tester.runAsync(() async {
            final session = await AudioSession.instance;
            await session.configure(const AudioSessionConfiguration.music());
            return session;
          }))!;
    addTearDown(app.close);
    addTearDown(settings.close);
    addTearDown(player.close);
    addTearDown(() => EasyDebounce.cancel('player-controls-hide'));

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<PlayerCubit>.value(value: player),
          BlocProvider<SettingsCubit>.value(value: settings),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Row(
              children: [
                Expanded(child: TabletExpandedPlayer()),
                Expanded(child: ExpandedSideBar()),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Finder metadata(String text) => find.descendant(
      of: find.byType(TabletExpandedPlayer),
      matching: find.text(text),
    );
    expect(metadata('First video'), findsOneWidget);
    expect(metadata('01:05'), findsOneWidget);

    await tester.tap(find.text('Second video'));
    await tester.pumpAndSettle();

    expect(player.state.currentlyPlaying?.videoId, second.videoId);
    expect(metadata('Second video'), findsOneWidget);
    expect(metadata('02:10'), findsOneWidget);
    expect(metadata('First video'), findsNothing);
    expect(metadata('01:05'), findsNothing);
    expect(
      tester
          .element(find.byType(FilledButton))
          .read<SubscribeButtonCubit>()
          .state
          .channelId,
      second.authorId,
    );

    await tester.tap(find.byIcon(Icons.info));
    await tester.pumpAndSettle();
    final sidebarInfo = find.descendant(
      of: find.byType(ExpandedSideBar),
      matching: find.byType(VideoInfo),
    );
    expect(tester.widget<VideoInfo>(sidebarInfo).video, second);
  });
}
