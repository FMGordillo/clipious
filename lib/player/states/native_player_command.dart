import 'package:media_kit/media_kit.dart';

Future<void> Function(List<String>)? nativePlayerCommand(
  PlatformPlayer? platform,
) => platform is NativePlayer ? platform.command : null;
