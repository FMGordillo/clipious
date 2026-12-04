import 'dart:io';

import 'package:clipious/globals.dart' as globals;
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/errors/server_already_exists.dart';
import 'package:clipious/settings/models/errors/unreacheable_server.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter_test/flutter_test.dart';

const stats = '{"software":{"name":"invidious"}}';

void main() {
  late Service service;

  Future<String> serve(void Function(HttpRequest) handler) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen(handler);
    return 'http://127.0.0.1:${server.port}';
  }

  Future<void> select(Server server) async {
    await globals.db.upsertServer(server);
    await globals.db.useServer(server);
  }

  Matcher serviceError(String message) =>
      isA<InvidiousServiceError>().having((e) => e.message, 'message', message);

  setUp(() async {
    globals.db = await SembastSqfDb.createInMemory();
    service = Service();
    addTearDown(() {
      service.httpClient.close();
      return globals.db.close();
    });
  });

  test('validates and saves an instance mounted under a path once', () async {
    final url = await serve((request) {
      expect(request.uri.path, '/invidious/api/v1/stats');
      request.response
        ..write(stats)
        ..close();
    });
    final cubit = AddServerCubit(const AddServerState(advancedTest: false));
    addTearDown(cubit.close);
    cubit.urlController.text = '  $url/invidious///  ';
    expect(cubit.state.valid, isTrue);
    final server = (await cubit.validateServer())!;
    expect(server.url, '$url/invidious');
    await select(server);
    await expectLater(
      cubit.validateServer(),
      throwsA(isA<ServerAlreadyExists>()),
    );
  });

  test('accepts HTTP(S) and rejects ambiguous instance URLs', () {
    expect(
      Server.parseInstanceUrl('HTTPS://example.org:8443/prefix/').toString(),
      'https://example.org:8443/prefix',
    );
    for (final url in [
      'example.org',
      'https://',
      'ftp://example.org',
      'http://example.org:65536',
      'http://example.org/a b',
      'https://user@example.org',
      'https://example.org/?query=1',
      'https://example.org/#fragment',
    ]) {
      expect(
        () => Server.parseInstanceUrl(url),
        throwsFormatException,
        reason: url,
      );
    }
  });

  test(
    'bounds a stalled response body and survives an unreachable instance',
    () async {
      final url = await serve((request) {
        request.response.bufferOutput = false;
        request.response.write('{"software":');
        request.response.flush();
      });
      final shortService = Service(
        requestTimeout: const Duration(milliseconds: 400),
      );
      addTearDown(shortService.httpClient.close);
      await expectLater(
        shortService.validateServer(url, null),
        throwsA(
          isA<UnreachableServerError>().having(
            (e) => e.error,
            'error',
            'Invidious request timed out',
          ),
        ),
      );
      final closed = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final unavailable = 'http://127.0.0.1:${closed.port}';
      await closed.close();
      expect(await shortService.pingServer(unavailable), isNull);
    },
  );

  test(
    'follows public redirects but never forwards custom headers or writes',
    () async {
      var redirectHits = 0;
      final target = await serve((request) {
        redirectHits++;
        request.response
          ..write(stats)
          ..close();
      });
      final url = await serve((request) {
        request.response
          ..statusCode = request.method == 'GET' ? 302 : 307
          ..headers.set('location', '$target/redirected')
          ..close();
      });
      await service.validateServer(url, null);
      await expectLater(
        service.validateServer(url, {'X-Proxy-Token': 'test'}),
        throwsA(isA<UnreachableServerError>()),
      );
      await select(Server(url: url, authToken: 'test'));
      await expectLater(
        service.clearUserHistory(),
        throwsA(serviceError("Couldn't make request, response code: 307")),
      );
      expect(redirectHits, 1);
    },
  );

  test('401/403/5xx, HTML and garbage surface as service errors', () async {
    var status = 401;
    var body = '[]';
    final url = await serve((request) {
      request.response
        ..statusCode = status
        ..write(body)
        ..close();
    });
    await select(Server(url: url, authToken: 'test'));
    for (final code in [401, 403, 503]) {
      status = code;
      await expectLater(
        service.getUserHistory(1, 10),
        throwsA(serviceError("Couldn't make request, response code: $code")),
      );
    }
    status = 403;
    body = '{"error":"Invalid scope"}';
    await expectLater(
      service.getUserHistory(1, 10),
      throwsA(serviceError('Invalid scope')),
    );
    status = 502;
    body = '<html>Bad gateway</html>';
    await expectLater(
      service.getUserHistory(1, 10),
      throwsA(serviceError("Couldn't make request, response code: 502")),
    );
    status = 200;
    for (final invalid in [body, 'not JSON']) {
      body = invalid;
      await expectLater(
        service.getUserHistory(1, 10),
        throwsA(serviceError('Invidious returned an invalid JSON response')),
      );
    }
  });

  test(
    'uses bearer auth or SID and sends the configured Invidious proxy flag',
    () async {
      var calls = 0;
      final url = await serve((request) {
        calls++;
        expect(request.uri.path, urlGetClearHistory);
        expect(request.uri.queryParameters['page'], '1');
        expect(
          request.uri.queryParameters['local'],
          calls == 1 ? 'true' : null,
        );
        expect(
          request.headers.value('authorization'),
          calls == 1 ? 'Bearer test' : null,
        );
        expect(
          request.headers.value('cookie'),
          calls == 1 ? null : 'SID=cookie',
        );
        request.response
          ..write('[]')
          ..close();
      });
      await select(
        Server(
          url: url,
          authToken: 'test',
          sidCookie: 'SID=cookie',
          customHeaders: const {'authorization': 'Basic test'},
        ),
      );
      await globals.db.saveSetting(SettingsValue(useProxySettingName, 'true'));
      const query = {'local': 'false'};
      final request = await service.buildRequest(urlStats, query: query);
      expect(request.uri.queryParameters['local'], 'true');
      expect(query['local'], 'false');
      expect(await service.getUserHistory(1, 10), isEmpty);
      await globals.db.saveSetting(SettingsValue(useProxySettingName, 'false'));
      await select(Server(url: url, sidCookie: 'SID=cookie'));
      expect(await service.getUserHistory(1, 10), isEmpty);
      expect(calls, 2);
    },
  );

  test(
    'cookie login reads SID from a redirect with multiple Set-Cookie headers',
    () async {
      final url = await serve((request) {
        expect(request.method, 'POST');
        expect(request.uri.path, '/prefix/login');
        expect(request.uri.queryParameters['type'], 'invidious');
        request.response
          ..statusCode = 303
          ..headers.set('location', '/feed')
          ..headers.add(
            'set-cookie',
            'PREFS=; Expires=Wed, 01 Jan 2025 00:00:00 GMT',
          )
          ..headers.add('set-cookie', 'SID=session; Path=/; HttpOnly')
          ..close();
      });
      expect(
        await service.loginWithCookies('$url/prefix/', 'test', 'test'),
        'SID=session',
      );
    },
  );

  test('proxy headers are scoped to the instance origin and mounted path', () {
    const server = Server(
      url: 'https://example.org/prefix/',
      customHeaders: {'X-Proxy-Token': 'test'},
    );
    expect(
      server.headersForUrl('https://example.org/prefix/video'),
      server.customHeaders,
    );
    expect(
      server.headersForUrl('https://example.org/prefix-other/video'),
      isNull,
    );
    expect(server.headersForUrl('http://example.org/prefix/video'), isNull);
    expect(
      server.headersForUrl('https://example.org:444/prefix/video'),
      isNull,
    );
    expect(
      const Server(
        url: 'https://example.org',
      ).headersForUrl('https://example.org.other.test/video'),
      isNull,
    );
  });
}
