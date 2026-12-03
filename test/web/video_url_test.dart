@TestOn('browser')
library;

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/main.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/views/screens/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_settings_cubit.dart';

class _ReadyPlayerCubit extends PlayerCubit {
  _ReadyPlayerCubit(super.initialState, super.settings);

  late final Future<void> ready;

  @override
  Future<void> onReady() => ready = super.onReady();
}

void main() {
  testWidgets('browser Back removes the opened video page', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const audio = MethodChannel('com.ryanheise.audio_session');
    messenger.setMockMethodCallHandler(audio, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(audio, null));

    const homeLabel = 'Home tab';
    const videoLabel = 'Video page';
    final router = RootStackRouter.build(
      routes: [
        AutoRoute(
          page: PageInfo(MainRoute.name, builder: (_) => const AutoRouter()),
          path: '/',
          children: [
            AutoRoute(
              page: PageInfo(
                MainContentRoute.name,
                builder: (_) => const AutoTabsRouter(routes: [HomeRoute()]),
              ),
              initial: true,
              children: [
                AutoRoute(
                  page: PageInfo(
                    HomeRoute.name,
                    builder: (_) => const Text(homeLabel),
                  ),
                  path: homePath,
                ),
              ],
            ),
            AutoRoute(
              page: PageInfo(
                VideoRoute.name,
                builder: (_) => const Text(videoLabel),
              ),
              path: videoPath,
              usesPathAsKey: true,
            ),
          ],
        ),
      ],
    );
    final config = router.config(includePrefixMatches: true);
    await tester.pumpWidget(MaterialApp.router(routerConfig: config));
    await tester.runAsync(() async {
      db = await SembastSqfDb.createInMemory().timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw StateError('Could not initialize test database'),
      );
      addTearDown(db.close);
      final app = TestAppCubit(AppState(0, null, HomeLayout()));
      final settings = TestSettingsCubit(SettingsState.init(), app);
      final player = _ReadyPlayerCubit(PlayerState.init(null), settings);
      addTearDown(app.close);
      addTearDown(settings.close);
      addTearDown(player.close);
      await player.ready.timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw StateError('Could not initialize test player'),
      );
    });

    Future<void> openBrowserPath(String path) async {
      final channel = SystemChannels.navigation;
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('pushRouteInformation', {'location': path}),
        ),
        null,
      );
      await tester.pumpAndSettle();
    }

    await tester.pumpAndSettle();
    expect(find.text(homeLabel), findsOneWidget);
    final mainRouter = router.innerRouterOf<StackRouter>(MainRoute.name)!;
    mainRouter.push(VideoRoute(videoId: 'a_B-c012345'));
    await tester.pumpAndSettle();
    expect(find.text(videoLabel), findsOneWidget);

    await openBrowserPath('/home');
    expect(find.text(homeLabel), findsOneWidget);
    expect(find.text(videoLabel), findsNothing);
  });

  test('in-app navigation and shared URLs resolve the same video', () {
    isTv = false;
    final router = AppRouter(hasServer: true);
    const id = 'a_B-c012345';
    final url = webVideoUrl(
      Uri.parse('https://flickloft.example/app/?discard=1#/home'),
      id,
    );
    expect(url.toString(), 'https://flickloft.example/app/#/video/$id');

    final opened = router.matcher.buildPathTo(VideoRoute(videoId: id))!;
    expect(opened.flattened.last.stringMatch, 'video/$id');

    final direct = router.matcher
        .match(url.fragment)!
        .last
        .flattened
        .firstWhere((route) => route.name == VideoRoute.name);
    final screen =
        VideoRoute.page.builder(
              RouteData(
                route: direct,
                router: router,
                stackKey: const ValueKey('test'),
                pendingChildren: direct.children ?? [],
                type: const RouteType.material(),
              ),
            )
            as VideoScreen;
    expect(screen.videoId, id);
  });
}
