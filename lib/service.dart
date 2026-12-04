import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;
import 'package:http/http.dart';
import 'package:clipious/channels/models/channel_sort_by.dart';
import 'package:clipious/extensions.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/search/models/search_date.dart';
import 'package:clipious/search/models/search_duration.dart';
import 'package:clipious/search/models/search_results.dart';
import 'package:clipious/search/models/search_sort_by.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/cannot_add_server_error.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/errors/missing_software_key.dart';
import 'package:clipious/settings/models/errors/unreacheable_server.dart';
import 'package:clipious/utils/video_post_processing.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/dearrow.dart';
import 'package:clipious/videos/models/dislike.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/user_feed.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:logging/logging.dart';

import 'channels/models/channel.dart';
import 'channels/models/channel_playlists.dart';
import 'channels/models/channel_videos.dart';
import 'comments/models/video_comments.dart';
import 'notifications/models/db/subscription_notifications.dart';
import 'search/models/search_suggestion.dart';
import 'settings/models/db/server.dart';
import 'settings/models/invidious_public_server.dart';
import 'subscription_management/models/subscription.dart';
import 'videos/models/sponsor_segment_types.dart';

const urlGetInvidiousPublicServers = 'https://api.invidious.io/instances.json';
const urlGetVideo = '/api/v1/videos/:id';
const urlGetTrending = '/api/v1/trending';
const urlGetPopular = '/api/v1/popular';
const urlGetUserFeed = '/api/v1/auth/feed';
const urlSearchSuggestions = '/api/v1/search/suggestions';
const urlSearch = '/api/v1/search';
const urlStats = '/api/v1/stats';
const urlGetSubscriptions = '/api/v1/auth/subscriptions';
const urlAddDeleteSubscriptions = '/api/v1/auth/subscriptions/:ucid';
const urlGetComments = '/api/v1/comments/:id';
const urlGetChannel = '/api/v1/channels/:id';
const urlGetChannelVideos = '/api/v1/channels/:id/videos';
const urlGetChannelStreams = '/api/v1/channels/:id/streams';
const urlGetChannelShorts = '/api/v1/channels/:id/shorts';
const urlGetSponsorSegments =
    'https://sponsor.ajay.app/api/skipSegments?videoID=:id';
const urlGetDeArrow = 'https://sponsor.ajay.app/api/branding?videoID=:id';
const urlGetUserPlaylists = '/api/v1/auth/playlists';
const urlGetUserPlaylist = '/api/v1/auth/playlists/:id';
const urlPostUserPlaylists = '/api/v1/auth/playlists';
const urlGetChannelPlaylists = '/api/v1/channels/:id/playlists';
const urlPostUserPlaylistVideo = '/api/v1/auth/playlists/:id/videos';
const urlDeleteUserPlaylist = '/api/v1/auth/playlists/:id';
const urlDeleteUserPlaylistVideo = '/api/v1/auth/playlists/:id/videos/:index';
const urlGetPublicPlaylist = '/api/v1/playlists/:id';
const urlGetDislikes = 'https://returnyoutubedislikeapi.com/votes?videoId=';
const urlGetClearHistory = '/api/v1/auth/history';
const urlAddDeleteHistory = '/api/v1/auth/history/:id';

const maxPing = 9007199254740991;

class Service {
  final log = Logger('Service');
  final Client httpClient;
  final Duration requestTimeout;
  final _watchedVideosController = StreamController<String>.broadcast();

  Stream<String> get watchedVideos => _watchedVideosController.stream;

  void notifyVideoWatched(String videoId) {
    _watchedVideosController.add(videoId);
  }

  Service({this.requestTimeout = const Duration(seconds: 15)})
    : httpClient = http.Client();

  String urlFormatForLog(Uri? uri) {
    return kDebugMode ? uri.toString() : '${uri?.replace(host: 'xxxxxxxxxx')}';
  }

  Future<Response> _send(
    Uri uri, {
    Map<String, String>? headers,
    String method = 'GET',
    Object? body,
  }) async {
    final abort = Completer<void>();
    final request = AbortableRequest(method, uri, abortTrigger: abort.future)
      ..headers.addAll(headers ?? const {});
    // A redirect must not replay a write or forward instance credentials.
    request.followRedirects =
        method == 'GET' &&
        request.headers.keys.every(
          (name) => name.toLowerCase() == 'content-type',
        );
    if (body is Map<String, String>) {
      request.bodyFields = body;
    } else if (body is String) {
      request.body = body;
    }
    try {
      return await httpClient
          .send(request)
          .then(Response.fromStream)
          .timeout(
            requestTimeout,
            onTimeout: () {
              abort.complete();
              throw InvidiousServiceError('Invidious request timed out');
            },
          );
    } on ClientException {
      throw InvidiousServiceError(
        kIsWeb
            ? 'Could not connect to Invidious. Check the server URL and whether it allows requests from this site (CORS).'
            : 'Could not connect to Invidious',
      );
    }
  }

  Uri _instanceEndpoint(String url, String path) {
    final instance = Server.parseInstanceUrl(url);
    return instance.replace(path: '${instance.path}$path');
  }

  handleResponse(Response response) {
    log.info(
      "Response from ${response.request?.method} ${urlFormatForLog(response.request?.url)}, status: ${response.statusCode}",
    );

    final status = response.statusCode;
    final success = status >= 200 && status < 300;
    dynamic decoded;
    if (response.bodyBytes.isNotEmpty) {
      try {
        decoded = jsonDecode(utf8.decode(response.bodyBytes));
      } on FormatException {
        if (success) {
          throw InvidiousServiceError(
            'Invidious returned an invalid JSON response',
          );
        }
      }
    }
    if (decoded is Map && decoded['error'] is String) {
      throw InvidiousServiceError(decoded['error'] as String);
    }
    if (!success) {
      throw InvidiousServiceError(
        'Couldn\'t make request, response code: $status',
      );
    }
    return decoded;
  }

  bool useProxy() {
    return db.getSettings(useProxySettingName)?.value == 'true';
  }

  Future<ServerRequest> buildRequest(
    String baseUrl, {
    Map<String, String>? pathParams,
    Map<String, String?>? query,
    bool authenticated = false,
    bool utf16 = false,
    bool forceJson = false,
    Server? serverOverride,
  }) async {
    try {
      final server = serverOverride ?? (await db.getCurrentlySelectedServer());
      var path = baseUrl;

      pathParams?.forEach((key, value) {
        path = path.replaceAll(key, Uri.encodeComponent(value));
      });

      final parameters = {...?query, if (useProxy()) 'local': 'true'};

      List<String> queryStr = [];
      parameters.forEach((key, value) {
        if (value != null) {
          queryStr.add('$key=$value');
        }
      });

      var uri = _instanceEndpoint(server.url, path);
      if (queryStr.isNotEmpty) uri = uri.replace(query: queryStr.join('&'));
      log.info('calling ${urlFormatForLog(uri)}');

      final headers = <String, String>{
        for (final entry in server.customHeaders.entries)
          entry.key.toLowerCase(): entry.value,
      };

      if (authenticated) {
        for (final entry in getAuthenticationHeaders(server).entries) {
          headers[entry.key.toLowerCase()] = entry.value;
        }
      }

      if (utf16 && !kIsWeb) {
        headers['Content-Type'] = 'application/json; charset=utf-16';
      }

      if (forceJson) {
        headers['Content-Type'] = 'application/json';
      }

      return ServerRequest(uri: uri, headers: headers);
    } catch (err) {
      log.severe('Couldn\'t build url', err);
      rethrow;
    }
  }

  handleErrors(Response response) {}

  Future<Video> getVideo(String videoId, {Server? serverOverride}) async {
    var req = await buildRequest(
      urlGetVideo,
      pathParams: {':id': videoId},
      utf16: true,
      serverOverride: serverOverride,
    );
    final response = await _send(req.uri, headers: req.headers);

    var video = Video.fromJson(handleResponse(response));
    video = (await DeArrow.processVideos([video]))[0];
    video = video.copyWith(
      recommendedVideos: (await postProcessVideos(
        video.recommendedVideos,
      )).cast(),
    );
    return video;
  }

  Future<String> loginWithCookies(
    String serverUrl,
    String username,
    String password, {
    Map<String, String>? headers,
  }) async {
    final uri = _instanceEndpoint(
      serverUrl,
      '/login',
    ).replace(queryParameters: {'type': 'invidious'});
    final response = await _send(
      uri,
      method: 'POST',
      body: {'email': username, 'password': password},
      headers: headers,
    );
    if (response.statusCode == 302 || response.statusCode == 303) {
      final cookie = RegExp(
        r'(?:^|,)\s*(SID=[^;,\s]+)',
      ).firstMatch(response.headers['set-cookie'] ?? '')?.group(1);
      if (cookie != null) return cookie;
    } else if (response.statusCode >= 500) {
      handleResponse(response);
    }
    throw InvidiousServiceError('Wrong username or password');
  }

  Future<String> logIn(String serverUrl) async {
    const callbackScheme = 'clipious-auth';
    final random = kIsWeb ? Random.secure() : null;
    final callback = random == null
        ? null
        : Uri.base
              .resolve('auth.html')
              .replace(
                queryParameters: {
                  'state': base64UrlEncode(
                    List.generate(24, (_) => random.nextInt(256)),
                  ),
                },
              );
    final url = _instanceEndpoint(serverUrl, '/authorize_token').replace(
      queryParameters: {
        'scopes': ':feed,:subscriptions*,:playlists*,:history*',
        'callback_url': callback?.toString() ?? '$callbackScheme://',
      },
    );
    final result = await FlutterWebAuth2.authenticate(
      url: url.toString(),
      callbackUrlScheme: callbackScheme,
    );

    final response = Uri.parse(result);
    if (callback != null &&
        (response.scheme != callback.scheme ||
            response.origin != callback.origin ||
            response.path != callback.path ||
            response.queryParameters['state'] !=
                callback.queryParameters['state'])) {
      throw InvidiousServiceError('Invalid login callback');
    }
    final token = response.queryParameters['token'];
    if (token == null || token.isEmpty) {
      throw InvidiousServiceError('Missing login token');
    }
    final authToken = Uri.decodeComponent(token);

    Server? server = db.getServer(serverUrl);

    if (server != null) {
      server = server.copyWith(authToken: authToken);

      await db.upsertServer(server);
      if (server.inUse) {
        fileDb.useServer(server);
      }

      return authToken;
    } else {
      throw InvidiousServiceError('logging in to deleted server');
    }
  }

  Map<String, String> getAuthenticationHeaders(Server s) {
    if (s.authToken != null && s.authToken!.isNotEmpty) {
      log.fine('logged in with token');
      return {'Authorization': 'Bearer ${s.authToken}'};
    } else if (s.sidCookie != null && s.sidCookie!.isNotEmpty) {
      log.fine('logged in with cookie');
      return {'Cookie': s.sidCookie!};
    } else {
      throw InvidiousServiceError(
        'No authentication method provided to access authenticated endpoint',
      );
    }
  }

  Future<List<Video>> getTrending({String? type}) async {
    String countryCode = db.getSettings(browsingCountry)?.value ?? 'US';
    // parse.queryParameters['region'] = countryCode;
    Map<String, String>? query = {'region': countryCode};

    if (type != null) {
      query.putIfAbsent('type', () => type);
    }

    var req = await buildRequest(urlGetTrending, query: query);
    final response = await _send(req.uri, headers: req.headers);

    Iterable i = handleResponse(response);
    var list = List<Video>.from(i.map((e) => Video.fromJson(e)));
    list = (await postProcessVideos(list));
    return list;
  }

  Future<List<Video>> getPopular() async {
    var req = await buildRequest(urlGetPopular);
    final response = await _send(req.uri, headers: req.headers);
    Iterable i = handleResponse(response);
    var list = List<Video>.from(i.map((e) => Video.fromJson(e)));
    list = (await postProcessVideos(list)).cast();
    return list;
  }

  Future<SearchResults> search(
    String query, {
    SearchType? type,
    int? page,
    SearchSortBy? sortBy,
    SearchDate date = SearchDate.any,
    SearchDuration duration = SearchDuration.any,
  }) async {
    String countryCode = db.getSettings(browsingCountry)?.value ?? 'US';
    final req = await buildRequest(
      urlSearch,
      query: {
        'q': Uri.encodeQueryComponent(query),
        'type': type?.name,
        'page': page?.toString() ?? '1',
        'sort': sortBy?.name,
        'region': countryCode,
        'date': date != SearchDate.any ? date.name : null,
        'duration': duration != SearchDuration.any ? duration.name : null,
      },
    );
    final response = await _send(req.uri, headers: req.headers);
    Iterable i = handleResponse(response);
    // only getting videos for now
    SearchResults results = SearchResults();
    try {
      for (var e in i) {
        switch (e['type']) {
          case 'video':
            results.videos.add(Video.fromJson(e));
            break;
          case 'playlist':
            results.playlists.add(Playlist.fromJson(e));
            break;
          case 'channel':
            results.channels.add(Channel.fromJson(e));
        }
      }
    } catch (err) {
      log.info((err as Error).stackTrace?.toString());
      rethrow;
    }
    log.info(results);

    results.videos = (await postProcessVideos(results.videos)).cast();
    return results;
  }

  Future<UserFeed> getUserFeed({
    int? maxResults,
    int? page,
    bool saveLastSeen = true,
  }) async {
    // for background service to be able to use
    final req = await buildRequest(
      urlGetUserFeed,
      query: {'max_results': maxResults?.toString(), 'page': page?.toString()},
      authenticated: true,
    );

    final response = await _send(req.uri, headers: req.headers);
    var feed = UserFeed.fromJson(handleResponse(response));
    feed.videos = (await postProcessVideos(feed.videos ?? [])).cast();
    feed.notifications = (await postProcessVideos(
      feed.notifications ?? [],
    )).cast();

    // we only save the last video seen if we're on the first page otherwise it does not make sense
    if (saveLastSeen && (page ?? 1) == 1) {
      var videos = List.from(feed.notifications ?? [], growable: true);
      videos.addAll(feed.videos ?? []);
      if (videos.isNotEmpty) {
        var toSave = SubscriptionNotification(
          videos.first.videoId,
          DateTime.now().millisecondsSinceEpoch,
        );
        await fileDb.setLastSubscriptionNotification(toSave);
      }
    }

    return feed;
  }

  Future<List<SponsorSegment>> getSponsorSegments(
    String videoId,
    List<SponsorSegmentType> categories,
  ) async {
    try {
      String url = urlGetSponsorSegments.replaceAll(":id", videoId);

      if (categories.isNotEmpty) {
        url +=
            '&categories=[${categories.map((e) => '"${e.segmentName}"').join(",")}]';
      }

      log.info('Calling $url');
      final response = await httpClient.get(Uri.parse(url));
      Iterable i = handleResponse(response);
      return List<SponsorSegment>.from(
        i.map((e) => SponsorSegment.fromJson(e)),
      );
    } catch (err) {
      return [];
    }
  }

  Future<DeArrow?> getDeArrow(String videoId) async {
    try {
      String url = urlGetDeArrow.replaceAll(":id", videoId);

      log.fine("calling $url");
      final response = await httpClient.get((Uri.parse(url)));
      var body = utf8.decode(response.bodyBytes);
      var deArrow = DeArrow.fromJson(jsonDecode(body));
      deArrow.videoId = videoId;
      return deArrow;
    } catch (err) {
      return null;
    }
  }

  Future<bool> testDeArrowThumbnail(String? url) async {
    if (url != null) {
      final response = await httpClient.head(Uri.parse(url));
      log.fine("calling $url => ${response.statusCode}");
      return response.statusCode == 200;
    } else {
      return false;
    }
  }

  Future<SearchSuggestion> getSearchSuggestion(String query) async {
    if (query.isEmpty) return SearchSuggestion(query, []);
    var request = await buildRequest(
      urlSearchSuggestions,
      query: {"q": Uri.encodeQueryComponent(query)},
    );
    final response = await _send(request.uri, headers: request.headers);
    SearchSuggestion search = SearchSuggestion.fromJson(
      handleResponse(response),
    );
    if (search.suggestions.any((element) => element.contains(";"))) {
      search.suggestions = search.suggestions
          .map(
            (s) => s
                .replaceAll(" ", "&#32;")
                .replaceAllMapped(
                  RegExp(r"&#\w*;"),
                  (m) => String.fromCharCode(
                    int.parse(m[0]!.replaceAll(RegExp(r"&#|;"), "")),
                  ),
                ),
          )
          .toList();
    }

    return search;
  }

  Future<void> validateServer(
    String serverUrl,
    Map<String, String>? headers,
  ) async {
    try {
      final response = await _send(
        _instanceEndpoint(serverUrl, urlStats),
        headers: headers,
      );
      final json = handleResponse(response);
      if (json is Map &&
          json['software'] is Map &&
          json['software']['name'] == 'invidious') {
        return;
      } else {
        throw MissingSoftwareKeyError(jsonEncode(json));
      }
    } catch (err) {
      if (err is InvidiousServiceError) {
        throw UnreachableServerError(error: err.message);
      } else if (err is CannotAddServerError) {
        rethrow;
      } else {
        throw CannotAddServerError(error: err.toString());
      }
    }
  }

  Future<bool> isLoggedIn() async {
    return await db.isLoggedInToCurrentServer();
  }

  Future<bool> subscribe(String channelId) async {
    if (!await isLoggedIn()) return false;
    final req = await buildRequest(
      urlAddDeleteSubscriptions,
      pathParams: {":ucid": channelId},
      authenticated: true,
    );

    final response = await _send(req.uri, headers: req.headers, method: 'POST');
    log.info('${response.statusCode} - ${response.body}');

    if (response.statusCode == 204 || response.statusCode == 403) {
      return response.statusCode == 204;
    } else {
      throw InvidiousServiceError("Couldn't subscribe to channel");
    }
  }

  Future<bool> unSubscribe(String channelId) async {
    if (!await isLoggedIn()) return false;

    final req = await buildRequest(
      urlAddDeleteSubscriptions,
      pathParams: {":ucid": channelId},
      authenticated: true,
    );

    final response = await _send(
      req.uri,
      headers: req.headers,
      method: 'DELETE',
    );
    log.info('${response.statusCode} - ${response.body}');

    if (response.statusCode == 204 || response.statusCode == 403) {
      return response.statusCode == 204;
    } else {
      throw InvidiousServiceError("Couldn't subscribe to channel");
    }
  }

  Future<bool> isSubscribedToChannel(String channelId) async {
    if (!await isLoggedIn()) return false;

    return (await getSubscriptions()).indexWhere(
          (element) => element.authorId == channelId,
        ) >
        -1;
  }

  Future<List<Subscription>> getSubscriptions() async {
    if (!await isLoggedIn()) return [];

    var req = await buildRequest(urlGetSubscriptions, authenticated: true);

    final response = await _send(req.uri, headers: req.headers);
    Iterable i = handleResponse(response);

    return List<Subscription>.from(i.map((e) => Subscription.fromJson(e)));
  }

  Future<VideoComments> getComments(
    String videoId, {
    String? continuation,
    String? sortBy,
    String? source,
  }) async {
    Map<String, String> queryStr = {};
    if (continuation != null) {
      queryStr.putIfAbsent('continuation', () => continuation);
    }
    if (sortBy != null) queryStr.putIfAbsent('sort_by', () => sortBy);
    if (source != null) queryStr.putIfAbsent('source', () => source);

    var req = await buildRequest(
      urlGetComments,
      pathParams: {':id': videoId},
      query: queryStr,
    );
    final response = await _send(req.uri, headers: req.headers);
    return VideoComments.fromJson(handleResponse(response));
  }

  Future<Channel> getChannel(String channelId) async {
    // sometimes the api gives the channel with /channel/<channelid> format
    channelId = channelId.replaceAll("/channel/", '');
    var req = await buildRequest(
      urlGetChannel,
      pathParams: {':id': channelId},
      utf16: true,
    );

    final response = await _send(req.uri, headers: req.headers);

    var channel = Channel.fromJson(handleResponse(response));
    channel.latestVideos = (await postProcessVideos(
      channel.latestVideos ?? [],
    )).cast();

    if (channel.latestVideos != null && channel.latestVideos!.isNotEmpty) {
      await fileDb.setChannelNotificationLastViewedVideo(
        channel.authorUrl,
        channel.latestVideos![0].videoId,
      );
    }
    return channel;
  }

  Future<VideosWithContinuation> getChannelVideos(
    String channelId,
    String? continuation, {
    bool saveLastSeen = true,
    ChannelSortBy sortBy = ChannelSortBy.newest,
  }) async {
    final req = await buildRequest(
      urlGetChannelVideos,
      pathParams: {':id': channelId},
      query: {'continuation': continuation, 'sort_by': sortBy.name},
      utf16: true,
    );
    final response = await _send(req.uri, headers: req.headers);

    var videosWithContinuation = VideosWithContinuation.fromJson(
      handleResponse(response),
    );
    videosWithContinuation.videos = (await postProcessVideos(
      videosWithContinuation.videos,
    )).cast();

    if (saveLastSeen && videosWithContinuation.videos.isNotEmpty) {
      await fileDb.setChannelNotificationLastViewedVideo(
        channelId,
        videosWithContinuation.videos.first.videoId,
      );
    }
    return videosWithContinuation;
  }

  Future<VideosWithContinuation> getChannelStreams(
    String channelId,
    String? continuation,
  ) async {
    final req = await buildRequest(
      urlGetChannelStreams,
      pathParams: {':id': channelId},
      query: {'continuation': continuation},
      utf16: true,
    );
    final response = await _send(req.uri, headers: req.headers);

    var videosWithContinuation = VideosWithContinuation.fromJson(
      handleResponse(response),
    );
    videosWithContinuation.videos = (await postProcessVideos(
      videosWithContinuation.videos,
    )).cast();
    return videosWithContinuation;
  }

  Future<VideosWithContinuation> getChannelShorts(
    String channelId,
    String? continuation,
  ) async {
    final req = await buildRequest(
      urlGetChannelShorts,
      pathParams: {':id': channelId},
      query: {'continuation': continuation},
      utf16: true,
    );
    final response = await _send(req.uri, headers: req.headers);

    var videosWithContinuation = VideosWithContinuation.fromJson(
      handleResponse(response),
    );
    videosWithContinuation.videos = (await postProcessVideos(
      videosWithContinuation.videos,
    )).cast();
    return videosWithContinuation;
  }

  Future<List<Playlist>> getUserPlaylists({bool postProcessing = true}) async {
    try {
      var req = await buildRequest(urlGetUserPlaylists, authenticated: true);

      final response = await _send(req.uri, headers: req.headers);
      Iterable i = handleResponse(response);
      var list = List<Playlist>.from(i.map((e) => Playlist.fromJson(e)));
      if (postProcessing) {
        for (int i = 0; i < list.length; i++) {
          var pl = list[i];
          pl = pl.copyWith(videos: await postProcessVideos(pl.videos));
          list[i] = pl;
        }
      }
      return list.sortByReversed((e) => e.updated ?? 0).toList();
    } catch (e) {
      return [];
    }
  }

  Future<ChannelPlaylists> getChannelPlaylists(
    String channelId, {
    String? continuation,
  }) async {
    final req = await buildRequest(
      urlGetChannelPlaylists,
      pathParams: {':id': channelId},
      query: {'continuation': continuation},
    );

    final response = await _send(req.uri, headers: req.headers);
    var channelPlaylists = ChannelPlaylists.fromJson(handleResponse(response));
    for (int i = 0; i < channelPlaylists.playlists.length; i++) {
      var pl = channelPlaylists.playlists[i];
      pl = pl.copyWith(videos: await postProcessVideos(pl.videos));
      channelPlaylists.playlists[i] = pl;
    }
    return channelPlaylists;
  }

  Future<String?> createPlayList(String name, String type) async {
    var req = await buildRequest(
      urlPostUserPlaylists,
      authenticated: true,
      forceJson: true,
    );

    Map<String, String> body = {'title': name, 'privacy': type};

    log.info(jsonEncode(body));

    final response = await _send(
      req.uri,
      method: 'POST',
      headers: req.headers,
      body: jsonEncode(body),
    );
    Map<String, dynamic> playlist = handleResponse(response);
    return playlist['playlistId'] as String;
  }

  Future<void> addVideoToPlaylist(String playListId, String videoId) async {
    var req = await buildRequest(
      urlPostUserPlaylistVideo,
      pathParams: {":id": playListId},
      authenticated: true,
      forceJson: true,
    );

    Map<String, String> body = {'videoId': videoId};

    final response = await _send(
      req.uri,
      method: 'POST',
      headers: req.headers,
      body: jsonEncode(body),
    );
    handleResponse(response);
  }

  Future<void> deleteUserPlaylist(String playListId) async {
    var req = await buildRequest(
      urlDeleteUserPlaylist,
      pathParams: {":id": playListId},
      authenticated: true,
      forceJson: true,
    );

    final response = await _send(
      req.uri,
      headers: req.headers,
      method: 'DELETE',
    );
    handleResponse(response);
  }

  Future<void> deleteUserPlaylistVideo(
    String playListId,
    String indexId,
  ) async {
    final req = await buildRequest(
      urlDeleteUserPlaylistVideo,
      pathParams: {':id': playListId, ':index': indexId},
      authenticated: true,
      forceJson: true,
    );

    final response = await _send(
      req.uri,
      headers: req.headers,
      method: 'DELETE',
    );
    handleResponse(response);
  }

  Future<List<String>> getUserHistory(int page, int maxResults) async {
    final req = await buildRequest(
      urlGetClearHistory,
      query: {'page': page.toString(), 'max_results': maxResults.toString()},
      authenticated: true,
      forceJson: true,
    );

    final response = await _send(req.uri, headers: req.headers);
    Iterable i = handleResponse(response);

    return List<String>.from(i.map((e) => e as String));
  }

  void syncHistory() async {
    try {
      if (await db.isLoggedInToCurrentServer()) {
        (await getUserHistory(
          1,
          200,
        )).where((element) => db.getVideoProgress(element) == 0).forEach((
          element,
        ) async {
          await db.saveProgress(Progress.named(progress: 1, videoId: element));
          notifyVideoWatched(element);
          log.fine('updated watch status of $element');
        });
      }
    } catch (err) {
      log.fine('failed to sync history, probably not logged in');
    }
  }

  Future<void> clearUserHistory() async {
    var req = await buildRequest(
      urlGetClearHistory,
      authenticated: true,
      forceJson: true,
    );

    final response = await _send(
      req.uri,
      headers: req.headers,
      method: 'DELETE',
    );
    handleResponse(response);
  }

  Future<void> deleteFromUserHistory(String videoId) async {
    var req = await buildRequest(
      urlAddDeleteHistory,
      pathParams: {':id': videoId},
      authenticated: true,
      forceJson: true,
    );
    final response = await _send(
      req.uri,
      headers: req.headers,
      method: 'DELETE',
    );
    handleResponse(response);
  }

  // Watched = server history entry (shown as watched by Invidious) + local progress 1 (check icon).
  Future<void> markVideoWatched(String videoId) async {
    if (await isLoggedIn()) {
      await addToUserHistory(videoId);
    }
    await db.saveProgress(Progress.named(progress: 1, videoId: videoId));
    notifyVideoWatched(videoId);
  }

  Future<void> addToUserHistory(String videoId) async {
    var req = await buildRequest(
      urlAddDeleteHistory,
      pathParams: {':id': videoId},
      authenticated: true,
      forceJson: true,
    );

    final response = await _send(req.uri, headers: req.headers, method: 'POST');
    handleResponse(response);
  }

  Future<Duration?> pingServer(String url) async {
    final timer = Stopwatch()..start();
    try {
      await validateServer(url, null);
      return timer.elapsed;
    } catch (err, stacktrace) {
      log.fine('Could not ping instance', err, stacktrace);
      return null;
    }
  }

  Future<List<InvidiousPublicServer>> getPublicServers() async {
    final response = await _send(Uri.parse(urlGetInvidiousPublicServers));
    List<InvidiousPublicServer> servers = [];
    Iterable i = handleResponse(response);

    for (var element in i) {
      Iterable s = element as Iterable;
      if (s.length == 2) {
        servers.add(
          InvidiousPublicServer.fromJson(s.toList()[1] as Map<String, dynamic>),
        );
      }
    }

    return servers
        .where((s) => (s.api ?? false) && (s.stats?.openRegistrations ?? false))
        .toList();
  }

  Future<Playlist> getPublicPlaylists(
    String playlistId, {
    int? page,
    bool saveLastSeen = true,
  }) async {
    final req = await buildRequest(
      urlGetPublicPlaylist,
      pathParams: {':id': playlistId},
      query: {'page': page?.toString()},
    );

    final response = await _send(req.uri, headers: req.headers);
    var playlist = Playlist.fromJson(handleResponse(response));
    var oldLength = playlist.videos.length;
    playlist = playlist.copyWith(
      videos: await postProcessVideos(playlist.videos),
      removedByFilter: oldLength - playlist.videos.length,
    );

    if (saveLastSeen) {
      await fileDb.setPlaylistNotificationLastViewedVideo(
        playlist.playlistId,
        playlist.videoCount,
      );
    }

    return playlist;
  }

  Future<Playlist> getUserPlaylist(String playlistId) async {
    final req = await buildRequest(
      urlGetUserPlaylist,
      pathParams: {':id': playlistId},
      authenticated: true,
    );

    final response = await _send(req.uri, headers: req.headers);
    var playlist = Playlist.fromJson(handleResponse(response));
    var oldLength = playlist.videos.length;
    playlist = playlist.copyWith(
      videos: await postProcessVideos(playlist.videos),
      removedByFilter: oldLength - playlist.videos.length,
    );

    return playlist;
  }

  Future<Dislike> getDislikes(String videoId) async {
    final customUrl =
        db.getSettings(returnYoutubeDislikeUrlSettingName)?.value ?? '';

    Uri uri = Uri.parse(
      (customUrl.trim().isNotEmpty
              ? '${customUrl}votes?videoId='
              : urlGetDislikes) +
          videoId,
    );

    final response = await httpClient.get(uri);
    return Dislike.fromJson(handleResponse(response));
  }
}

class ServerRequest {
  final Uri uri;
  final Map<String, String> headers;

  ServerRequest({required this.uri, required this.headers});
}
