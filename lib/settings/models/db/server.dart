import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:logging/logging.dart';

part 'server.freezed.dart';

part 'server.g.dart';

final _log = Logger('Server');

Map<String, String> serverHeadersFromJson(dynamic value) {
  if (value is Map) {
    return value.map((key, v) => MapEntry(key.toString(), v.toString()));
  }
  return const {};
}

@freezed
sealed class Server with _$Server {
  const factory Server({
    required String url,
    String? authToken,
    String? sidCookie,
    @JsonKey(includeFromJson: false, includeToJson: false) Duration? ping,
    @JsonKey(includeFromJson: false, includeToJson: false) String? flag,
    @JsonKey(includeFromJson: false, includeToJson: false) String? region,
    @JsonKey(fromJson: serverHeadersFromJson)
    @Default({})
    Map<String, String> customHeaders,
    @Default(false) bool inUse,
  }) = _Server;

  const Server._();

  static Uri parseInstanceUrl(String value) {
    final input = value.trim();
    final uri = Uri.tryParse(input);
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.authority.contains('@') ||
        uri.hasQuery ||
        uri.hasFragment ||
        RegExp(r'\s').hasMatch(input) ||
        uri.port < 1 ||
        uri.port > 65535) {
      throw const FormatException('Enter a valid HTTP or HTTPS instance URL');
    }
    return uri.replace(path: uri.path.replaceFirst(RegExp(r'/+$'), ''));
  }

  Map<String, String>? headersForUrl(String url) {
    final target = Uri.tryParse(url);
    final instance = Uri.tryParse(this.url);
    if (target == null ||
        instance == null ||
        target.scheme != instance.scheme ||
        target.host != instance.host ||
        target.port != instance.port) {
      return null;
    }
    final path = instance.path.replaceFirst(RegExp(r'/+$'), '');
    final useHeaders = target.path == path || target.path.startsWith('$path/');
    _log.fine('need custom headers: $useHeaders');
    return useHeaders ? customHeaders : null;
  }

  factory Server.fromJson(Map<String, Object?> json) => _$ServerFromJson(json);
}
