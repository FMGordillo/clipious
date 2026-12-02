import 'package:cached_network_image/cached_network_image.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/videos/views/components/video_thumbnail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _ThumbnailDb extends Fake implements IDbClient {
  @override
  Future<Server> getCurrentlySelectedServer() async =>
      const Server(url: 'https://example.test');

  @override
  Future<void> upsertServer(Server server) => throw UnimplementedError();

  @override
  Future<void> insertLogs(AppLog log) => throw UnimplementedError();
}

void main() {
  testWidgets('video thumbnail updates when the player switches videos', (
    tester,
  ) async {
    db = _ThumbnailDb();

    Future<void> showVideo(String id) async {
      await tester.pumpWidget(
        MaterialApp(
          home: VideoThumbnailView(videoId: id, thumbnails: ['/$id.jpg']),
        ),
      );
      await tester.pump();
    }

    String imageUrl() => tester
        .widget<CachedNetworkImage>(find.byType(CachedNetworkImage))
        .imageUrl;

    await showVideo('first');
    expect(imageUrl(), 'https://example.test/first.jpg');

    await showVideo('second');
    expect(imageUrl(), 'https://example.test/second.jpg');
  });
}
