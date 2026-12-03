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

String? resolveInvidiousWebDashUrl(String? url, String serverUrl) {
  if (url == null || Uri.parse(serverUrl).origin != Uri.base.origin) {
    return null;
  }
  final target = Uri.parse(resolveInvidiousWebUrl(url, serverUrl));
  if (target.origin != Uri.base.origin) return null;
  final query = target.query
      .split('&')
      .where(
        (parameter) =>
            parameter.isNotEmpty && parameter.split('=').first != 'local',
      );
  return target.replace(query: [...query, 'local=true'].join('&')).toString();
}
