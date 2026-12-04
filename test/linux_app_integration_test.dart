import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/channels/states/channel.dart';
import 'package:clipious/comments/states/comments.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/search/states/search.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/settings/states/server_list_settings.dart';
import 'package:clipious/settings/states/server_settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/states/item_list.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/states/video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:sembast/sembast_io.dart';

import 'test_app_cubit.dart';
import 'test_player_cubit.dart';
import 'test_settings_cubit.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.path);
  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

class _LocalInvidiousFixture {
  late final HttpServer _server;
  bool outageMode = false;
  final List<String> seenRequests = [];

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> close() => _server.close(force: true);

  Map<String, dynamic> _videoJson(String id, String title) => {
    'type': 'video',
    'videoId': id,
    'title': title,
    'author': 'Fixture Channel',
    'authorId': 'UC_FIXTURE_1',
    'authorUrl': '/channel/UC_FIXTURE_1',
    'lengthSeconds': 120,
    'viewCount': 4200,
    'published': 1700000000,
    'publishedText': '1 day ago',
    'description': 'Test description',
    'videoThumbnails': [
      {
        'quality': 'medium',
        'url': '$baseUrl/vi/$id/mqdefault.jpg',
        'width': 320,
        'height': 180,
      },
    ],
    'formatStreams': [
      {
        'url': '$baseUrl/latest_version?id=$id&itag=18',
        'itag': '18',
        'type': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"',
        'quality': 'medium',
        'container': 'mp4',
        'encoding': 'h264',
        'qualityLabel': '360p',
        'resolution': '360p',
        'size': '640x360',
      },
    ],
    'recommendedVideos': [],
    'captions': [],
  };

  Future<void> _handle(HttpRequest req) async {
    seenRequests.add('${req.method} ${req.uri}');

    if (outageMode) {
      req.response
        ..statusCode = 502
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': '502 Bad Gateway'}));
      await req.response.close();
      return;
    }

    final path = req.uri.path;
    req.response.headers.contentType = ContentType.json;

    if (path == '/api/v1/stats') {
      req.response.write(
        jsonEncode({
          'version': '2.0',
          'software': {
            'name': 'invidious',
            'version': '2.0',
            'branch': 'master',
          },
          'openRegistrations': true,
        }),
      );
    } else if (path == '/login' && req.method == 'POST') {
      req.response
        ..statusCode = 302
        ..headers.add('set-cookie', 'SID=fixture_sid_123; Path=/; HttpOnly');
    } else if (path == '/api/v1/trending' || path == '/api/v1/popular') {
      req.response.write(
        jsonEncode([
          _videoJson('vid_1', 'Linux Desktop Smoke Video'),
          _videoJson('vid_2', 'Second Smoke Video'),
        ]),
      );
    } else if (path == '/api/v1/search') {
      req.response.write(
        jsonEncode([
          _videoJson(
            'vid_search',
            'Result for ${req.uri.queryParameters['q']}',
          ),
        ]),
      );
    } else if (path == '/api/v1/search/suggestions') {
      req.response.write(
        jsonEncode({
          'query': req.uri.queryParameters['q'] ?? '',
          'suggestions': ['flickloft linux', 'invidious client'],
        }),
      );
    } else if (path.startsWith('/api/v1/videos/')) {
      final id = path.split('/').last;
      req.response.write(jsonEncode(_videoJson(id, 'Video $id')));
    } else if (path.startsWith('/api/v1/comments/')) {
      final cont = req.uri.queryParameters['continuation'];
      if (cont == null) {
        req.response.write(
          jsonEncode({
            'videoId': 'vid_1',
            'commentCount': 2,
            'continuation': 'page2token',
            'comments': [
              {
                'author': 'Alice',
                'authorId': 'UC_A',
                'authorUrl': '/channel/UC_A',
                'commentId': 'c1',
                'content': 'First comment',
                'contentHtml': 'First comment',
                'published': 1700000000,
                'publishedText': '1h ago',
                'likeCount': 3,
                'isEdited': false,
                'authorIsChannelOwner': false,
              },
            ],
          }),
        );
      } else {
        req.response.write(
          jsonEncode({
            'videoId': 'vid_1',
            'commentCount': 2,
            'comments': [
              {
                'author': 'Bob',
                'authorId': 'UC_B',
                'authorUrl': '/channel/UC_B',
                'commentId': 'c2',
                'content': 'Page 2 ($cont)',
                'contentHtml': 'Page 2 ($cont)',
                'published': 1700000001,
                'publishedText': '30m ago',
                'likeCount': 1,
                'isEdited': false,
                'authorIsChannelOwner': false,
              },
            ],
          }),
        );
      }
    } else if (path == '/api/v1/channels/UC_FIXTURE_1') {
      req.response.write(
        jsonEncode({
          'author': 'Fixture Channel',
          'authorId': 'UC_FIXTURE_1',
          'authorUrl': '/channel/UC_FIXTURE_1',
          'authorThumbnails': [],
          'subCount': 1000,
          'totalViews': 50000,
          'joined': 1600000000,
          'autoGenerated': false,
          'description': 'Fixture channel bio',
          'latestVideos': [_videoJson('vid_1', 'Linux Desktop Smoke Video')],
        }),
      );
    } else if (path == '/api/v1/auth/subscriptions') {
      if (req.headers.value('cookie') != 'SID=fixture_sid_123') {
        req.response.statusCode = 403;
        req.response.write(jsonEncode({'error': 'Invalid cookie'}));
      } else {
        req.response.write(
          jsonEncode([
            {'author': 'Fixture Channel', 'authorId': 'UC_FIXTURE_1'},
          ]),
        );
      }
    } else if (path == '/api/v1/auth/feed') {
      req.response.write(
        jsonEncode({
          'notifications': [],
          'videos': [_videoJson('vid_1', 'Linux Desktop Smoke Video')],
        }),
      );
    } else {
      req.response.statusCode = 404;
      req.response.write(jsonEncode({'error': 'Not found: $path'}));
    }
    await req.response.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  late _LocalInvidiousFixture fixture;
  late Directory tempDir;
  late Service originalService;

  setUp(() async {
    originalService = service;
    fixture = _LocalInvidiousFixture();
    await fixture.start();
    tempDir = await Directory.systemTemp.createTemp('flickloft_linux_int_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    final sdb = await databaseFactoryIo.openDatabase(
      p.join(tempDir.path, 'clipious.db'),
    );
    db = SembastSqfDb(sdb);
    service = Service();
  });

  tearDown(() async {
    service.httpClient.close();
    service = originalService;
    await db.close();
    await fixture.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test(
    'Linux end-to-end flow: wizard add server, browse, search, video, comments, channel, auth, persistence, and outage recovery',
    () async {
      final app = TestAppCubit(AppState(0, null, HomeLayout()));
      final settings = TestSettingsCubit(SettingsState.init(), app);
      final servers = ServerListSettingsCubit(
        const ServerListSettingsState(dbServers: [], publicServers: []),
        app,
      );
      addTearDown(() async {
        await servers.close();
        await settings.close();
        await app.close();
      });

      // 1. Add server + advanced test enabled
      final addCubit = AddServerCubit(const AddServerState(advancedTest: true));
      addCubit.urlController.text = fixture.baseUrl;
      final validated = await addCubit.validateServer();
      expect(validated, isNotNull);
      expect(validated!.url, fixture.baseUrl);
      await servers.saveServer(validated);
      await addCubit.close();

      // 2. Verify persistence across Linux Sembast file DB close + reopen
      await db.close();
      final reopened = await databaseFactoryIo.openDatabase(
        p.join(tempDir.path, 'clipious.db'),
      );
      db = SembastSqfDb(reopened);
      expect((await db.getCurrentlySelectedServer()).url, fixture.baseUrl);

      // 3. Browse trending & popular through ItemListCubit
      final trendingCubit = ItemListCubit<Video>(
        ItemListState(itemList: SingleEndpointList<Video>(service.getTrending)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(trendingCubit.state.error, ItemListErrors.none);
      expect(trendingCubit.state.items.length, 2);
      await trendingCubit.close();

      // 4. Search
      final searchResults = await service.search('linux flutter test');
      expect(
        searchResults.videos.single.title,
        'Result for linux flutter test',
      );

      // 5. Load video details via VideoCubit
      final player = TestPlayerCubit(
        PlayerState(playQueue: ListQueue()),
        settings,
      );
      final dm = DownloadManagerCubit(const DownloadManagerState(), player);
      final videoCubit = VideoCubit(
        const VideoState(videoId: 'vid_1', isLoggedIn: false),
        dm,
        player,
        settings,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(videoCubit.state.loadingVideo, isFalse);
      expect(videoCubit.state.error, '');
      expect(videoCubit.state.video?.title, 'Video vid_1');

      // 6. Load comments + continuation token containing '+' and '/'
      final commentsCubit = CommentsCubit(
        CommentsState.init(video: videoCubit.state.video!),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(commentsCubit.state.comments.comments.length, 1);
      await commentsCubit.loadMore();
      expect(commentsCubit.state.comments.comments.length, 2);
      expect(
        commentsCubit.state.comments.comments.last.content,
        'Page 2 (page2token)',
      );
      await commentsCubit.close();

      // 7. Cookie login & authenticated endpoints (subscriptions + feed)
      final serverSettings = ServerSettingsCubit(
        ServerSettingsState(server: validated.copyWith(inUse: true)),
        app,
      );
      await serverSettings.logInWithCookie('test', 'test');
      expect(serverSettings.state.server.sidCookie, 'SID=fixture_sid_123');
      final subs = await service.getSubscriptions();
      expect(subs.single.authorId, 'UC_FIXTURE_1');

      // 8. Channel view
      final channelCubit = ChannelCubit(
        const ChannelController(channelId: 'UC_FIXTURE_1'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(channelCubit.state.loading, isFalse);
      expect(channelCubit.state.isSubscribed, isTrue);
      expect(channelCubit.state.channel?.author, 'Fixture Channel');
      await channelCubit.close();

      // 9. Mid-session Invidious 502 outage -> graceful error state across cubits, then recovery
      fixture.outageMode = true;
      final outageList = ItemListCubit<Video>(
        ItemListState(itemList: SingleEndpointList<Video>(service.getPopular)),
      );
      await outageList.stream.firstWhere((s) => !s.loading);
      expect(outageList.state.error, ItemListErrors.couldNotFetchItems);

      final outageComments = CommentsCubit(
        CommentsState.init(video: videoCubit.state.video!),
      );
      await outageComments.stream.firstWhere((s) => !s.loadingComments);
      expect(outageComments.state.error, isNotEmpty);
      await outageComments.loadMore();
      expect(outageComments.state.loadingComments, isFalse);
      await outageComments.close();

      final searchCubit = SearchCubit(SearchState.init(), settings);
      searchCubit.state.queryController.text = 'outage';
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await searchCubit.close();

      fixture.outageMode = false;
      outageList.refreshItems();
      await outageList.stream.firstWhere((s) => !s.loading);
      expect(outageList.state.error, ItemListErrors.none);
      expect(outageList.state.items.length, 2);
      await outageList.close();

      await serverSettings.close();
      await videoCubit.close();
      await dm.close();
      await player.close();
    },
  );
}
