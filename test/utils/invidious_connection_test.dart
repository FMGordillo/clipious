import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/cannot_add_server_error.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/errors/unreacheable_server.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer fixture;
  late Service client;
  late Server server;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    client = Service();
    fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server = Server(url: 'http://127.0.0.1:${fixture.port}');
    addTearDown(() async {
      client.httpClient.close();
      await fixture.close(force: true);
      await db.close();
    });
  });

  for (final (status, body, expected) in [
    (
      500,
      '{"error":"Invidious companion is not available"}',
      isA<UnreachableServerError>().having(
        (error) => error.error,
        'error',
        'Invidious companion is not available',
      ),
    ),
    (200, '{not json', isA<CannotAddServerError>()),
    (200, '', isA<CannotAddServerError>()),
  ]) {
    test('server validation rejects HTTP $status with body "$body"', () async {
      fixture.listen((request) {
        expect(request.uri.path, urlStats);
        request.response
          ..statusCode = status
          ..write(body)
          ..close();
      });

      await expectLater(
        client.validateServer(server.url, null),
        throwsA(expected),
      );
    });
  }

  test('server validation reports a closed endpoint', () async {
    await fixture.close(force: true);
    await expectLater(
      client.validateServer(server.url, null),
      throwsA(isA<CannotAddServerError>()),
    );
  });

  test('a working HTTP server rejects an HTTPS scheme mismatch', () async {
    fixture.listen((request) {
      request.response
        ..write('{"software":{"name":"invidious"}}')
        ..close();
    });
    await client.validateServer(server.url, null);

    final httpsUrl = Uri.parse(server.url).replace(scheme: 'https');
    await expectLater(
      client.validateServer(httpsUrl.toString(), null),
      throwsA(isA<CannotAddServerError>()),
    );
  });

  test('advanced validation fails when stats work without Companion', () async {
    final previousService = service;
    service = client;
    final cubit = AddServerCubit(const AddServerState());
    addTearDown(() async {
      await cubit.close();
      service = previousService;
    });
    final paths = <String>[];
    fixture.listen((request) {
      final path = request.uri.path;
      paths.add(path);
      final response = request.response;
      if (path == urlStats) {
        response.write('{"software":{"name":"invidious"}}');
      } else {
        response
          ..statusCode = 500
          ..write('{"error":"Invidious companion is not available"}');
      }
      response.close();
    });
    cubit.urlController.text = '${server.url}/';

    await expectLater(
      cubit.validateServer(),
      throwsA(
        isA<InvidiousServiceError>().having(
          (error) => error.message,
          'message',
          'Invidious companion is not available',
        ),
      ),
    );
    expect(paths, [urlStats, '/api/v1/videos/dQw4w9WgXcQ']);
    expect(cubit.state.loading, isFalse);
  });

  test(
    'TV trending requests use the newly selected Invidious server',
    () async {
      fixture.listen((request) {
        final response = request.response;
        switch (request.uri.path) {
          case '/offline/api/v1/trending':
            response
              ..statusCode = 500
              ..write('{"error":"Invidious companion is not available"}');
          case '/api/v1/trending':
            response.write('[{"videoId":"from-second-server"}]');
          default:
            response.statusCode = 404;
        }
        response.close();
      });
      final offline = Server(url: '${server.url}/offline');
      await db.upsertServer(offline);
      await db.upsertServer(server);

      await expectLater(
        client.getTrending(),
        throwsA(isA<InvidiousServiceError>()),
      );
      await db.useServer(server);
      expect((await client.getTrending()).single.videoId, 'from-second-server');
    },
  );
}
