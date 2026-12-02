import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/player.dart';
import '../../../videos/views/components/info.dart';
import '../components/mini_player_controls.dart';

class TabletExpandedPlayer extends StatelessWidget {
  const TabletExpandedPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final (video, offlineVid, isFullScreen, isMini) = context.select(
      (PlayerCubit player) => (
        player.state.currentlyPlaying,
        player.state.offlineCurrentlyPlaying,
        player.state.fullScreenState == FullScreenState.fullScreen,
        player.state.isMini,
      ),
    );

    return !isFullScreen && !isMini && (video != null || offlineVid != null)
        ? Column(
            children: [
              MiniPlayerControls(
                videoId: video?.videoId ?? offlineVid?.videoId ?? '',
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: innerHorizontalPadding,
                  ),
                  child: Builder(
                    builder: (context) {
                      return video != null
                          ? SingleChildScrollView(
                              child: VideoInfo(
                                video: video,
                                descriptionAndTags: false,
                              ),
                            )
                          : const SizedBox.shrink();
                    },
                  ),
                ),
              ),
            ],
          )
        : const SizedBox.shrink();
  }
}
