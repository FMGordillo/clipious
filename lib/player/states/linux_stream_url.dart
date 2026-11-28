import 'package:clipious/globals.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/video.dart';

final _googleCdnRegex = RegExp(r'https://(.+)googlevideo.com/');

typedef LinuxStream = ({String url, Map<String, String>? headers});
typedef LinuxVideoSources = ({
  LinuxStream initial,
  Map<String, LinuxStream> progressive,
  Map<String, String> directDashVideoUrls,
});

Future<LinuxVideoSources?> resolveLinuxVideoSources(
  Video video, {
  required bool useDash,
}) async {
  final server = await db.getCurrentlySelectedServer();
  return _resolveVideoSources(
    video,
    server,
    service.useProxy(),
    useDash: useDash,
  );
}

LinuxVideoSources? _resolveVideoSources(
  Video video,
  Server server,
  bool useProxy, {
  required bool useDash,
}) {
  final manifest = video.hlsUrl ?? (useDash ? video.dashUrl : null);
  if (manifest != null) {
    final initial = _absolute(
      manifest,
      server,
      useProxy: useProxy,
      appendLocal: true,
    );
    final directDashVideoUrls = <String, String>{};
    // Older FFmpeg can omit renditions from DASH with absolute BaseURLs.
    if (!useProxy &&
        video.hlsUrl == null &&
        initial.headers?.isNotEmpty != true) {
      for (final format in video.adaptiveFormats ?? const <AdaptiveFormat>[]) {
        final quality = format.resolution;
        final url = Uri.tryParse(format.url);
        if (quality != null &&
            quality.isNotEmpty &&
            format.type.startsWith('video/') &&
            url != null &&
            (url.scheme == 'https' || url.scheme == 'http') &&
            url.host.isNotEmpty &&
            server.headersForUrl(format.url)?.isNotEmpty != true) {
          directDashVideoUrls.putIfAbsent(quality, () => format.url);
        }
      }
    }
    return (
      initial: initial,
      progressive: const <String, LinuxStream>{},
      directDashVideoUrls: directDashVideoUrls,
    );
  }

  final streams = video.formatStreams;
  if (streams != null && streams.isNotEmpty) {
    final progressive = {
      for (final stream in streams)
        stream.qualityLabel: _resolveFormat(stream.url, server, useProxy),
    };
    return (
      initial: progressive[streams.last.qualityLabel]!,
      progressive: progressive,
      directDashVideoUrls: const <String, String>{},
    );
  }

  return null;
}

Future<LinuxStream?> resolveLinuxAudioUrl(Video video) async {
  final server = await db.getCurrentlySelectedServer();
  final useProxy = service.useProxy();

  final audio = video.adaptiveFormats
      ?.where((e) => e.type.contains('audio'))
      .firstOrNull;
  if (audio != null) {
    return _resolveFormat(audio.url, server, useProxy);
  }

  // Preserve the HLS, progressive, then DASH fallback for audio.
  return _resolveVideoSources(
    video,
    server,
    useProxy,
    useDash: video.formatStreams?.isNotEmpty != true,
  )?.initial;
}

LinuxStream _resolveFormat(String url, Server server, bool useProxy) {
  if (useProxy) {
    url = url.replaceFirst(_googleCdnRegex, '${server.url}/');
  }
  return _absolute(url, server, useProxy: useProxy);
}

LinuxStream _absolute(
  String raw,
  Server server, {
  required bool useProxy,
  bool appendLocal = false,
}) {
  var url = raw;
  if (appendLocal && useProxy) {
    url += url.contains('?') ? '&local=true' : '?local=true';
  }
  if (!url.startsWith('http')) {
    url = '${server.url}$url';
  }
  return (url: url, headers: server.headersForUrl(url));
}
