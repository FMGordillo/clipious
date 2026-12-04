import 'package:media_kit/media_kit.dart';

class WebAdaptivePlayer {
  static WebAdaptivePlayer? create(Player player) => null;

  Future<void> load(String url, Duration? startAt, {required bool hls}) async {}

  List<String> get qualities => [];

  int get selectedQuality => -1;

  void selectQuality(int index) {}

  List<String> get audioTracks => [];

  int get selectedAudioTrack => -1;

  void selectAudioTrack(int index) {}

  Future<void> dispose() async {}
}
