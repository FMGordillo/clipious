@TestOn('browser')
library;

import 'package:auto_route/auto_route.dart';
import 'package:clipious/main.dart';
import 'package:clipious/router.dart';
import 'package:clipious/videos/views/screens/video.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
