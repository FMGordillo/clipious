@TestOn('browser')
library;

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/server_settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';

class _TokenLoginService extends Service {
  @override
  Future<String> logIn(String serverUrl) async {
    const token = 'test-token';
    await db.upsertServer(db.getServer(serverUrl)!.copyWith(authToken: token));
    return token;
  }
}

void main() {
  test('selected server survives reopening the browser database', () async {
    const server = Server(url: 'https://invidious.example');
    final database = await SembastSqfDb.create();
    await database.upsertServer(server);
    await database.close();

    final reopened = await SembastSqfDb.create();
    addTearDown(() async {
      await reopened.deleteServerById(server);
      await reopened.close();
    });
    expect((await reopened.getCurrentlySelectedServer()).url, server.url);
  });

  test('video GET avoids a CORS preflight on web', () async {
    db = await SembastSqfDb.createInMemory();
    addTearDown(() async => await db.close());
    final request = await Service().buildRequest(
      urlGetVideo,
      pathParams: {':id': 'video'},
      serverOverride: const Server(url: 'https://invidious.example'),
      utf16: true,
    );
    expect(request.headers, isNot(contains('Content-Type')));
  });

  test('token login refreshes server settings and the active server', () async {
    const server = Server(url: 'https://invidious.example', inUse: true);
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(server);
    final app = TestAppCubit(AppState(0, server, HomeLayout()));
    final settings = ServerSettingsCubit(
      const ServerSettingsState(server: server),
      app,
    );
    final originalService = service;
    final loginService = _TokenLoginService();
    service = loginService;
    addTearDown(() async {
      service = originalService;
      loginService.httpClient.close();
      await settings.close();
      await app.close();
      await db.close();
    });

    await settings.logInWithToken();

    expect(settings.state.server.authToken, 'test-token');
    expect(app.state.server?.authToken, 'test-token');
  });
}
