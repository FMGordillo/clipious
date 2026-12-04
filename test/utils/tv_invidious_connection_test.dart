import 'dart:async';

import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/tv/screens/video_grid_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _ValidationService extends Service {
  final result = Completer<void>();

  @override
  Future<void> validateServer(String serverUrl, Map<String, String>? headers) {
    return result.future;
  }
}

void main() {
  const first = Server(url: 'https://first.example.test');
  const second = Server(url: 'https://second.example.test');

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    await db.upsertServer(first);
  });

  test(
    'leaving add-server during validation does not emit after close',
    () async {
      final previousService = service;
      final validationService = _ValidationService();
      service = validationService;
      final cubit = AddServerCubit(const AddServerState(advancedTest: false));
      addTearDown(() async {
        if (!cubit.isClosed) await cubit.close();
        validationService.httpClient.close();
        service = previousService;
      });
      cubit.urlController.text = second.url;
      final validation = cubit.validateServer();
      expect(cubit.state.loading, isTrue);
      await cubit.close();
      validationService.result.complete();

      expect((await validation)?.url, second.url);
    },
  );

  for (final (failure, response) in [
    ('HTTP 500', http.Response('{"error":"Companion is unavailable"}', 500)),
    ('malformed JSON', http.Response('{not json', 200)),
    ('an empty response', http.Response('', 200)),
    ('an offline server', null),
  ]) {
    testWidgets('TV trending retries $failure with the remote', (tester) async {
      var requests = 0;
      final client = http.runWithClient(Service.new, () {
        return MockClient((request) async {
          if (++requests > 1) return http.Response('[]', 200);
          return response ??
              (throw http.ClientException('Offline', request.url));
        });
      });
      addTearDown(client.httpClient.close);
      final list = SingleEndpointList<Video>(client.getTrending);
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
    });
  }

  test(
    'TV trending requests use the newly selected Invidious server',
    () async {
      final requests = <Uri>[];
      final client = http.runWithClient(Service.new, () {
        return MockClient((request) async {
          requests.add(request.url);
          return http.Response('[]', 200);
        });
      });
      addTearDown(client.httpClient.close);
      await db.upsertServer(second);

      await client.getTrending();
      await db.useServer(second);
      await client.getTrending();

      expect(requests.map((url) => (url.origin, url.path)), [
        (first.url, urlGetTrending),
        (second.url, urlGetTrending),
      ]);
    },
  );
}
