import 'dart:js_interop';

import 'package:clipious/player/models/track_labels.dart';
import 'package:media_kit/media_kit.dart';

@JS('shaka')
external JSObject? get _shakaNamespace;

@JS('shaka.polyfill.installAll')
external void _installPolyfills();

@JS('shaka.Player')
extension type _ShakaPlayer._(JSObject _) implements JSObject {
  external _ShakaPlayer();
  external static bool isBrowserSupported();
  external JSPromise<JSAny?> attach(JSObject element);
  external JSPromise<JSAny?> load(String url, double? seconds, String mimeType);
  external JSArray<_VideoTrack> getVideoTracks();
  external JSArray<_AudioTrack> getAudioTracks();
  external void configure(String name, JSAny value);
  external void selectVideoTrack(_VideoTrack track, bool clearBuffer);
  external void selectAudioTrack(_AudioTrack track);
  external JSPromise<JSAny?> destroy();
}

extension type _VideoTrack._(JSObject _) implements JSObject {
  external int? get height;
  external bool get active;
}

extension type _AudioTrack._(JSObject _) implements JSObject {
  external String get language;
  external String? get label;
  external bool get active;
}

class WebAdaptivePlayer {
  WebAdaptivePlayer._(this._webPlayer, this._shaka);

  static WebAdaptivePlayer? create(Player player) {
    final platform = player.platform;
    if (platform is! WebPlayer || _shakaNamespace == null) return null;
    _installPolyfills();
    return _ShakaPlayer.isBrowserSupported()
        ? WebAdaptivePlayer._(platform, _ShakaPlayer())
        : null;
  }

  final WebPlayer _webPlayer;
  final _ShakaPlayer _shaka;
  bool _automatic = true;
  Future<void>? _disposal;

  Future<void> load(String url, Duration? startAt, {required bool hls}) async {
    // media_kit exposes the video element only on the actual web platform.
    final element = (_webPlayer as dynamic).element as JSObject;
    await _shaka.attach(element).toDart;
    if (_disposal != null) return;
    await _shaka
        .load(
          url,
          startAt == null ? null : startAt.inMilliseconds / 1000,
          hls ? 'application/x-mpegurl' : 'application/dash+xml',
        )
        .toDart;
  }

  Map<int, _VideoTrack> get _tracks {
    final tracks = <int, _VideoTrack>{};
    for (final track in _shaka.getVideoTracks().toDart) {
      final height = track.height;
      if (height != null && height > 0) {
        if (track.active || !tracks.containsKey(height)) {
          tracks[height] = track;
        }
      }
    }
    return tracks;
  }

  List<int> _heights(Map<int, _VideoTrack> tracks) =>
      tracks.keys.toList()..sort((a, b) => b.compareTo(a));

  List<String> get qualities {
    final tracks = _tracks;
    return tracks.length > 1
        ? ['Auto', for (final height in _heights(tracks)) '${height}p']
        : [];
  }

  int get selectedQuality {
    if (_automatic) return 0;
    final tracks = _tracks;
    return _heights(tracks).indexWhere((height) => tracks[height]!.active) + 1;
  }

  void selectQuality(int index) {
    final tracks = _tracks;
    if (index < 0 || index > tracks.length) return;
    _automatic = index == 0;
    _shaka.configure('abr.enabled', _automatic.toJS);
    if (!_automatic) {
      _shaka.selectVideoTrack(tracks[_heights(tracks)[index - 1]]!, true);
    }
  }

  List<_AudioTrack> get _audioTracks {
    final tracks = <(String, String?), _AudioTrack>{};
    for (final track in _shaka.getAudioTracks().toDart) {
      final key = (track.language, audioTrackName(track.label));
      if (track.active || !tracks.containsKey(key)) tracks[key] = track;
    }
    return tracks.values.toList();
  }

  List<String> get audioTracks {
    final tracks = _audioTracks;
    return tracks.length > 1
        ? [
            for (final track in tracks)
              audioTrackLabel(null, track.language, manifestLabel: track.label),
          ]
        : [];
  }

  int get selectedAudioTrack =>
      _audioTracks.indexWhere((track) => track.active);

  void selectAudioTrack(int index) {
    final tracks = _audioTracks;
    if (index < 0 || index >= tracks.length || tracks[index].active) return;
    // Shaka can pick a new rendition when switching audio.
    final manualHeight = _automatic
        ? null
        : _tracks.values.where((track) => track.active).firstOrNull?.height;
    _shaka.selectAudioTrack(tracks[index]);
    if (manualHeight != null) {
      final videoTrack = _tracks[manualHeight];
      if (videoTrack != null && !videoTrack.active) {
        _shaka.selectVideoTrack(videoTrack, true);
      }
    }
  }

  Future<void> dispose() => _disposal ??= _shaka.destroy().toDart.then((_) {});
}
