@TestOn('browser')
library;

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/settings/states/server_settings.dart';
import 'package:clipious/utils/invidious_web_url.dart';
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
  test('add server starts with the editable browser origin', () {
    final settings = AddServerCubit(const AddServerState());
    addTearDown(settings.close);
    expect(settings.urlController.text, Uri.base.origin);
    expect(settings.state.valid, isTrue);
    settings.urlController.text = 'https://';
    expect(settings.state.valid, isFalse);
  });

  test('same-origin Invidious assets stay on the app host', () {
    final origin = Uri.base.origin;
    const other = 'https://invidious.example';
    for (final path in [
      '/vi/video/mqdefault.jpg',
      '/videoplayback?signature=a%2Fb%3D&x=1&x=2',
      '/api/manifest/hls_variant/video/index.m3u8',
      '/companion/videoplayback',
    ]) {
      expect(resolveInvidiousWebUrl('$other$path', origin), '$origin$path');
      expect(resolveInvidiousWebUrl(path, origin), '$origin$path');
      expect(resolveInvidiousWebUrl('$other$path', other), '$other$path');
    }
    for (final url in [
      'https://rr1.googlevideo.com/videoplayback?sig=a%2Fb',
      'https://yt3.ggpht.com/avatar',
      '$other/unrelated',
    ]) {
      expect(resolveInvidiousWebUrl(url, origin), url);
    }
  });

  test('Invidious assets use the configured server on a separate origin', () {
    const server = 'https://invidious.example:8443';
    const emitted = 'https://canonical.example';
    for (final path in [
      '/vi/video/2.jpg',
      '/ggpht/avatar',
      '/api/manifest/hls_variant/index.m3u8',
      '/companion/videoplayback',
      '/videoplayback?sig=a%2Fb',
      '/latest_version?id=video',
    ]) {
      expect(resolveInvidiousWebUrl('$emitted$path', server), '$server$path');
      expect(resolveInvidiousWebUrl(path, server), '$server$path');
    }
    for (final url in [
      'https://rr1.googlevideo.com/videoplayback?sig=a%2Fb',
      'https://googlevideo.com/videoplayback?sig=a%2Fb',
      'https://yt3.ggpht.com/avatar',
      '$emitted/unrelated',
    ]) {
      expect(resolveInvidiousWebUrl(url, server), url);
    }
  });

  test('same-origin thumbnails try the image proxy before the CDN', () {
    final origin = Uri.base.origin;
    const banner = 'https://yt3.googleusercontent.com/banner=w2560?key=a%2Fb';
    const other = 'https://example.com/banner';
    expect(resolveInvidiousWebThumbnailUrls([banner, banner, other], origin), [
      '$origin/ggpht/banner=w2560?key=a%2Fb',
      banner,
      other,
    ]);
    expect(
      resolveInvidiousWebThumbnailUrls([banner], 'https://invidious.example'),
      [banner],
    );
  });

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

  test('web DASH asks Invidious to proxy manifest segments', () {
    final origin = Uri.base.origin;
    const path = '/api/manifest/dash/id/video';
    const query = 'token=a%2Fb%3D&tag=1&tag=2';
    expect(
      resolveInvidiousWebDashUrl(
        'https://invidious.example$path?$query&local=false',
        origin,
      ),
      '$origin$path?$query&local=true',
    );
    expect(resolveInvidiousWebDashUrl(path, origin), '$origin$path?local=true');
    expect(resolveInvidiousWebDashUrl(null, origin), isNull);
    expect(
      resolveInvidiousWebDashUrl(path, 'https://invidious.example'),
      isNull,
    );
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
