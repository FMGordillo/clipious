String resolveInvidiousWebUrl(String url, String serverUrl) {
  final server = Uri.parse(serverUrl);
  final target = server.resolve(url);
  if (!const {'http', 'https'}.contains(target.scheme)) {
    return target.toString();
  }

  final path = target.path;
  if (path.startsWith('/vi/') ||
      path.startsWith('/ggpht/') ||
      path.startsWith('/api/manifest/') ||
      path.startsWith('/companion/') ||
      path == '/videoplayback' &&
          target.host != 'googlevideo.com' &&
          !target.host.endsWith('.googlevideo.com') ||
      path == '/latest_version') {
    return target
        .replace(
          scheme: server.scheme,
          userInfo: '',
          host: server.host,
          port: server.port,
        )
        .toString();
  }
  return target.toString();
}
