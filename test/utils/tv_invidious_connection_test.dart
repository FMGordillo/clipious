import 'dart:async';

import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/cannot_add_server_error.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/errors/server_already_exists.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/tv/screens/video_grid_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _ValidationService extends Service {
  final result = Completer<void>();
  final requests = <String>[];

  @override
  Future<void> validateServer(String serverUrl, Map<String, String>? headers) {
    requests.add(serverUrl);
    return result.future;
  }
}

void main() {
  group('TV add-server validation', () {
    late _ValidationService validationService;
    late AddServerCubit cubit;

    setUp(() async {
      final previousService = service;
      service = validationService = _ValidationService();
      db = await SembastSqfDb.createInMemory();
      cubit = AddServerCubit(const AddServerState(advancedTest: false));
      addTearDown(() async {
        if (!cubit.isClosed) await cubit.close();
        await db.close();
        validationService.httpClient.close();
        service = previousService;
      });
    });

    test('rejects an existing server even with a trailing slash', () async {
      const server = Server(url: 'http://example.test');
      await db.upsertServer(server);
      cubit.urlController.text = '${server.url}/';
      validationService.result.complete();

      await expectLater(
        cubit.validateServer(),
        throwsA(isA<ServerAlreadyExists>()),
      );
      expect(validationService.requests, isEmpty);
    });

    test(
      'leaving add-server during validation does not emit after close',
      () async {
        cubit.urlController.text = 'https://example.test';
        final validation = cubit.validateServer();
        expect(cubit.state.loading, isTrue);
        await cubit.close();
        validationService.result.complete();

        expect((await validation)?.url, 'https://example.test');
      },
    );

    testWidgets('a stalled server unlocks Test and Add Server', (tester) async {
      cubit.urlController.text = 'http://example.test/';
      final validation = cubit.validateServer();
      final expectation = expectLater(
        validation,
        throwsA(
          isA<CannotAddServerError>().having(
            (error) => error.error,
            'error',
            contains('TimeoutException'),
          ),
        ),
      );
      expect(cubit.state.loading, isTrue);

      await tester.pump(const Duration(seconds: 15));
      await expectation;

      expect(validationService.requests, ['http://example.test']);
      expect(cubit.state.loading, isFalse);
    });
  });

  testWidgets(
    'TV trending grid can retry an Invidious failure with the remote',
    (tester) async {
      var requests = 0;
      final list = SingleEndpointList<Video>(() async {
        if (++requests == 1) {
          throw InvidiousServiceError('Invidious companion is not available');
        }
        return [];
      });
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: TvGridScreen(paginatedVideoList: list, title: 'Trending'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Could not fetch videos. Tap to try again.'),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      expect(requests, 2);
      expect(
        find.text('Could not fetch videos. Tap to try again.'),
        findsNothing,
      );
    },
  );
}
