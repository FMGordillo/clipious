import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/player/states/linux_video_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/player/views/components/player_controls.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:media_kit_video/media_kit_video.dart' as mkv;
import 'package:river_player/river_player.dart';

class VideoPlayer extends StatefulWidget {
  final Video? video;
  final DownloadedVideo? offlineVideo;
  final bool miniPlayer;
  final bool? playNow;
  final bool? disableControls;
  final Duration? startAt;

  const VideoPlayer({
    super.key,
    this.video,
    required this.miniPlayer,
    this.playNow,
    this.disableControls,
    this.offlineVideo,
    this.startAt,
  }) : assert(
         video == null || offlineVideo == null,
         'cannot provide both video and offline video\n',
       );

  @override
  State<VideoPlayer> createState() => _VideoPlayerState();
}

class _VideoPlayerState extends State<VideoPlayer> {
  final GlobalKey _betterPlayerKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    Color overFlowTextColor =
        Theme.of(context).textTheme.bodyMedium?.color ?? Colors.black;

    var player = context.read<PlayerCubit>();
    var settings = context.read<SettingsCubit>();

    final initial = VideoPlayerState(
      startAt: widget.startAt,
      overFlowTextColor: overFlowTextColor,
      colors: colorScheme,
      key: _betterPlayerKey,
      video: widget.video,
      offlineVideo: widget.offlineVideo,
      disableControls: widget.disableControls,
    );

    if (kIsWeb || isLinuxDesktop) {
      return BlocProvider(
        create: (context) => LinuxVideoPlayerCubit(initial, player, settings),
        child: BlocBuilder<LinuxVideoPlayerCubit, VideoPlayerState>(
          builder: (context, playerState) {
            final cubit = context.read<LinuxVideoPlayerCubit>();
            return BlocListener<PlayerCubit, PlayerState>(
              listenWhen: (previous, current) =>
                  previous.mediaCommand != current.mediaCommand &&
                  current.mediaCommand != null,
              listener: (context, state) =>
                  cubit.handleCommand(state.mediaCommand!),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  mkv.Video(
                    controller: cubit.videoController,
                    controls: mkv.NoVideoControls,
                    // The cubit serializes browser wake lock requests.
                    wakelock: !kIsWeb,
                  ),
                  if (!(widget.disableControls ?? false))
                    PlayerControls(mediaPlayerCubit: cubit),
                ],
              ),
            );
          },
        ),
      );
    }

    final subtitleSize = context.select(
      (SettingsCubit cubit) => cubit.state.subtitleSize,
    );
    return BlocProvider(
      create: (context) => VideoPlayerCubit(initial, player, settings),
      child: BlocBuilder<VideoPlayerCubit, VideoPlayerState>(
        builder: (context, playerState) {
          var cubit = context.read<VideoPlayerCubit>();
          return BlocListener<PlayerCubit, PlayerState>(
            listenWhen: (previous, current) =>
                previous.mediaCommand != current.mediaCommand &&
                current.mediaCommand != null,
            listener: (context, state) => context
                .read<VideoPlayerCubit>()
                .handleCommand(state.mediaCommand!),
            child: cubit.videoController == null
                ? const SizedBox.shrink()
                : KeyedSubtree(
                    key: _betterPlayerKey,
                    child: BetterPlayer(
                      // River Player reads subtitle styles when its drawer mounts.
                      key: ValueKey(subtitleSize),
                      controller: cubit.videoController!,
                    ),
                  ),
          );
        },
      ),
    );
  }
}
