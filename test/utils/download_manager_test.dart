import 'dart:io';

import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _VideoService extends Service {
  late Video video;

  @override
  Future<Video> getVideo(String videoId, {Server? serverOverride}) async =>
      video;
}

class _Player extends Fake implements PlayerCubit {}

void main() {
  const videoId = 'progressive';
  const deviceInfo = MethodChannel('dev.fluttercommunity.plus/device_info');
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final client = HttpClient();
  final originalService = service;
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory directory;
  late HttpServer server;
  late _VideoService videoService;
  late DownloadManagerCubit manager;
  late List<String> requests;
  late String serverUrl;
  FormatStream stream(String resolution, {String? path}) => FormatStream(
    '$serverUrl/${path ?? resolution}',
    '',
    'video/mp4',
    '',
    'mp4',
    'avc1',
    resolution,
    resolution,
    '',
  );

  setUp(() async {
    requests = [];
    directory = await Directory.systemTemp.createTemp('clipious-download-test');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    serverUrl = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      requests.add(request.uri.path);
      if (request.uri.path == '/missing') {
        request.response.statusCode = HttpStatus.notFound;
      } else {
        request.response.write('progressive video');
      }
      await request.response.close();
    });
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(Server(url: serverUrl));
    service = videoService = _VideoService();
    manager = DownloadManagerCubit(const DownloadManagerState(), _Player());

    messenger.setMockMethodCallHandler(
      pathProvider,
      (_) async => directory.path,
    );
    messenger.setMockMethodCallHandler(
      deviceInfo,
      (_) async => {
        'version': {
          'sdkInt': 28,
          'codename': '',
          'incremental': '',
          'previewSdkInt': 0,
          'release': '',
        },
        for (final key in [
          'board',
          'bootloader',
          'brand',
          'device',
          'display',
          'fingerprint',
          'hardware',
          'host',
          'id',
          'manufacturer',
          'model',
          'product',
          'tags',
          'type',
        ])
          key: '',
        'time': 0,
        'isPhysicalDevice': false,
        'freeDiskSize': 0,
        'totalDiskSize': 0,
        'isLowRamDevice': false,
        'physicalRamSize': 0,
        'availableRamSize': 0,
      },
    );
  });

  tearDown(() async {
    EasyThrottle.cancelAll();
    await manager.close();
    await db.close();
    await server.close(force: true);
    await directory.delete(recursive: true);
    messenger.setMockMethodCallHandler(pathProvider, null);
    messenger.setMockMethodCallHandler(deviceInfo, null);
    service = originalService;
  });

  tearDownAll(() => client.close(force: true));

  Future<bool> download(List<FormatStream> streams) {
    videoService.video = Video(videoId: videoId, formatStreams: streams);
    return HttpOverrides.runZoned(
      () => manager.addDownload(videoId),
      createHttpClient: (_) => client,
    );
  }

  test('downloads the highest progressive resolution without muxing', () async {
    expect(
      await download([stream('360p'), stream('1080p'), stream('720p')]),
      isTrue,
    );
    expect(requests, ['/1080p']);
    final video = db.getAllDownloads().single;
    expect(video.downloadComplete, isTrue);
    expect(video.quality, '1080p');
    expect(
      await File(await video.effectivePath).readAsString(),
      'progressive video',
    );
  });

  test('marks missing progressive streams as failed', () async {
    expect(await download([]), isFalse);
    expect(requests, isEmpty);
    expect(db.getAllDownloads().single.downloadFailed, isTrue);
  });

  test('marks a failed progressive download as failed', () async {
    expect(await download([stream('1080p', path: 'missing')]), isFalse);
    expect(requests, ['/missing']);
    final video = db.getAllDownloads().single;
    expect(video.downloadFailed, isTrue);
    expect(await File(await video.downloadPath).exists(), isFalse);
  });
}
