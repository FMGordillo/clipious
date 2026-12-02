@TestOn('browser')
library;

import 'package:clipious/globals.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
