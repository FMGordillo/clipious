import 'dart:async';
import 'dart:io';

import 'package:bloc/bloc.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:dio/dio.dart';
import 'package:downloadsfolder/downloadsfolder.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/extensions.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;

import '../../player/states/player.dart';
import '../../videos/models/video.dart';

part 'download_manager.freezed.dart';

final Logger log = Logger('DownloadState');
const _downloadMuxer = MethodChannel('clipious/download_muxer');

Future<bool> supportsDownloadMuxing() async =>
    (await DeviceInfoPlugin().androidInfo).version.sdkInt >= 29;

class DownloadProgress {
  CancelToken cancelToken;
  int count = 0, total = 1;

  List<Function(double progress)> listeners = [];

  DownloadProgress(this.cancelToken);

  addListener(Function(double progress) f) {
    listeners.add(f);
  }

  removeListener(Function(double progress) f) {
    listeners.remove(f);
  }
}

class DownloadManagerCubit extends Cubit<DownloadManagerState> {
  final PlayerCubit player;

  DownloadManagerCubit(super.initialState, this.player) {
    onReady();
  }

  onReady() {
    setVideos();
  }

  setVideos() async {
    var vids = List<DownloadedVideo>.from(db.getAllDownloads());
    // checking if we have any video that are not fail, not completed and not currently downloading
    for (int i = 0; i < vids.length; i++) {
      var v = vids[i];
      if (!v.downloadComplete &&
          !v.downloadFailed &&
          !state.downloadProgresses.containsKey(v.videoId)) {
        // this download was interrupted by app restart or crash or something else, we set it as errored
        v = v.copyWith(downloadFailed: true);
        vids[i] = v;
        await db.upsertDownload(v);
      }
    }

    emit(state.copyWith(videos: vids));
  }

  void playAll() {
    setVideos();
    player.playOfflineVideos(
      state.videos
          .where(
            (element) => element.downloadComplete && !element.downloadFailed,
          )
          .toList(),
    );
  }

  onProgress(
    int count,
    int total,
    DownloadedVideo video, {
    required int step,
    required int totalSteps,
  }) async {
    if (count == total && step == totalSteps) {
      var progresses = Map<String, DownloadProgress>.from(
        state.downloadProgresses,
      );
      var downloadProgress = progresses[video.videoId];

      if (downloadProgress == null ||
          downloadProgress.cancelToken.isCancelled) {
        return;
      }

      progresses.remove(video.videoId);
      video = video.copyWith(downloadComplete: true);
      await db.upsertDownload(video);
      emit(state.copyWith(downloadProgresses: progresses));
      setVideos();
      for (var f in downloadProgress.listeners) {
        f(count / total);
      }
    } else {
      EasyThrottle.throttle(
        'download-${video.videoId}',
        const Duration(milliseconds: 500),
        () {
          log.fine(
            'Download of video ${video.videoId}, $count / $total =  ${count / total}, Total: ${state.totalProgress}',
          );
          var progresses = Map<String, DownloadProgress>.from(
            state.downloadProgresses,
          );
          var downloadProgress = progresses[video.videoId];
          downloadProgress?.count = count;
          downloadProgress?.total = total;
          emit(state.copyWith(downloadProgresses: progresses));
          setVideos();
          for (var f in downloadProgress?.listeners ?? []) {
            f(count / total);
          }
        },
      );
    }
  }

  Future<bool> addDownload(
    String videoId, {
    String quality = '720p',
    bool audioOnly = false,
  }) async {
    if (kIsWeb) return false;
    if (state.videos.any((element) => element.videoId == videoId)) {
      return false;
    } else {
      Video vid = await service.getVideo(videoId);

      final server = await db.getCurrentlySelectedServer();
      final useProgressive = !audioOnly && !await supportsDownloadMuxing();
      final progressiveStream = useProgressive
          ? vid.formatStreams
                ?.sortByReversed(
                  (stream) =>
                      int.tryParse(stream.resolution.split('p').first) ?? 0,
                )
                .firstOrNull
          : null;

      var downloadedVideo = DownloadedVideo(
        videoId: vid.videoId,
        title: vid.title ?? '',
        author: vid.author,
        authorUrl: vid.authorUrl,
        audioOnly: audioOnly,
        lengthSeconds: vid.lengthSeconds ?? 0,
        quality: progressiveStream?.qualityLabel ?? quality,
      );
      await db.upsertDownload(downloadedVideo);

      Dio dio = Dio();
      CancelToken cancelToken = CancelToken();

      var progresses = Map<String, DownloadProgress>.from(
        state.downloadProgresses,
      );
      progresses[downloadedVideo.videoId] = DownloadProgress(cancelToken);
      emit(state.copyWith(downloadProgresses: progresses));

      setVideos();
      // download thumbnail
      String? thumbUrl = ImageObject.getBestThumbnail(vid.videoThumbnails)?.url;
      log.fine(thumbUrl);
      if (thumbUrl != null) {
        //download thumbnail
        var thumbnailPath = await downloadedVideo.thumbnailPath;
        log.fine("Downloading thumbnail to: $thumbnailPath");
        await dio.download(
          thumbUrl,
          thumbnailPath,
          cancelToken: cancelToken,
          options: Options(headers: server.headersForUrl(thumbUrl)),
        );
      }

      if (cancelToken.isCancelled) {
        return false;
      }

      // download video
      var mediaPath = await downloadedVideo.downloadPath;

      final tempDir = await getTemporaryDirectory();
      final audioPath = '${tempDir.path}/${videoId}_audio.webm';
      final videoPath = '${tempDir.path}/${videoId}_video.webm';
      final muxedPath = '${tempDir.path}/${videoId}_muxed.webm';

      log.info(
        "Downloading video ${vid.title}, audioOnly ? $audioOnly, quality: $quality  to path: $tempDir",
      );
      try {
        if (cancelToken.isCancelled) {
          return false;
        }
        if (useProgressive && progressiveStream == null) {
          throw StateError('No progressive download stream available');
        }
        final videoUrl = audioOnly || useProgressive
            ? null
            : vid.adaptiveFormats!
                  .firstWhere(
                    (element) =>
                        element.encoding == 'vp9' &&
                        element.qualityLabel == quality &&
                        element.type.contains('video/webm'),
                  )
                  .url;
        final firstUrl =
            progressiveStream?.url ??
            vid.adaptiveFormats!
                .sortByReversed((e) => int.parse(e.bitrate ?? "0"))
                .firstWhere((element) => element.type.contains("audio/webm"))
                .url;
        final totalSteps = videoUrl == null ? 2 : 3;
        await dio.download(
          firstUrl,
          useProgressive ? mediaPath : audioPath,
          onReceiveProgress: (count, total) => onProgress(
            count,
            total,
            downloadedVideo,
            step: 1,
            totalSteps: totalSteps,
          ),
          cancelToken: cancelToken,
          deleteOnError: true,
          options: Options(headers: server.headersForUrl(firstUrl)),
        );

        if (videoUrl == null) {
          if (audioOnly) {
            await File(audioPath).copy(mediaPath);
          }
          await onProgress(1, 1, downloadedVideo, step: 2, totalSteps: 2);
          return true;
        }
        await dio.download(
          videoUrl,
          videoPath,
          onReceiveProgress: (count, total) =>
              onProgress(count, total, downloadedVideo, step: 2, totalSteps: 3),
          cancelToken: cancelToken,
          deleteOnError: true,
          options: Options(headers: server.headersForUrl(videoUrl)),
        );
        onProgress(0, 1, downloadedVideo, step: 3, totalSteps: 3);
        try {
          await _downloadMuxer.invokeMethod<void>('muxWebm', {
            'video': videoPath,
            'audio': audioPath,
            'output': muxedPath,
          });
          if (cancelToken.isCancelled) {
            return false;
          }
          await File(muxedPath).rename(mediaPath);
        } on PlatformException catch (e) {
          await onDownloadError(
            "Couldn't merge audio and video: ${e.message}",
            downloadedVideo,
          );
          return false;
        }
        await onProgress(1, 1, downloadedVideo, step: 3, totalSteps: 3);
        return true;
      } catch (e) {
        await onDownloadError(e, downloadedVideo);
        return false;
      } finally {
        for (final path in [audioPath, videoPath, muxedPath]) {
          final file = File(path);
          if (await file.exists()) {
            await file.delete();
          }
        }
      }
    }
  }

  Future<void> deleteVideo(DownloadedVideo vid) async {
    var progresses = Map<String, DownloadProgress>.from(
      state.downloadProgresses,
    );
    var downloadProgress = progresses[vid.videoId];
    log.fine(
      'cancelling download for video ${vid.videoId}, present ? : ${downloadProgress != null}',
    );
    downloadProgress?.cancelToken.cancel();

    progresses.remove(vid.videoId);

    try {
      String path = await vid.effectivePath;
      await File(path).delete();
    } catch (e) {
      log.fine('Video file might not be available, that\'s ok');
    }

    try {
      String path = await vid.thumbnailPath;
      await File(path).delete();
    } catch (e) {
      log.fine('Thumbnail might not be available, that\'s ok');
    }

    await db.deleteDownload(vid);
    emit(state.copyWith(downloadProgresses: progresses));

    setVideos();
  }

  FutureOr<void> onDownloadError(dynamic err, DownloadedVideo vid) async {
    if (err is DioException) {
      if (err.type == DioExceptionType.cancel) {
        log.fine("video cancelled, nothing to do");
        return;
      }
    }
    if (err is Error) {
      log.severe(
        "Failed to download video ${vid.title}, removing it",
        err.stackTrace,
      );
    } else {
      log.severe("Failed to download video ${vid.title}, removing it", err);
    }
    vid = vid.copyWith(downloadComplete: false, downloadFailed: true);
    var progresses = Map<String, DownloadProgress>.from(
      state.downloadProgresses,
    );
    progresses.remove(vid.videoId);
    await db.upsertDownload(vid);
    setVideos();
    emit(state.copyWith(downloadProgresses: progresses));
    return;
  }

  Future<void> retryDownload(DownloadedVideo vid) async {
    await deleteVideo(vid);
    await addDownload(
      vid.videoId,
      quality: vid.quality,
      audioOnly: vid.audioOnly,
    );
  }

  void addListener(
    String? videoId,
    void Function(double progress) setProgress,
  ) {
    var progresses = Map<String, DownloadProgress>.from(
      state.downloadProgresses,
    );
    progresses[videoId]?.addListener(setProgress);
    emit(state.copyWith(downloadProgresses: progresses));
  }

  void removeListener(
    String? videoId,
    void Function(double progress) setProgress,
  ) {
    var progresses = Map<String, DownloadProgress>.from(
      state.downloadProgresses,
    );

    progresses[videoId]?.removeListener(setProgress);
    emit(state.copyWith(downloadProgresses: progresses));
  }

  bool canPlayAll() =>
      state.videos.where((element) => element.downloadComplete).isNotEmpty;

  Future<void> copyToDownloadFolder(DownloadedVideo v) async {
    final downloads = await getDownloadsDirectory();
    if (downloads != null) {
      if (!await downloads.exists()) {
        downloads.create(recursive: true);
      }
      final file = File(await v.effectivePath);
      if (await file.exists()) {
        final fileName =
            '${v.title.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_').replaceAll(RegExp(r'_{2,}'), '')}_${v.videoId}${p.extension(file.path)}';

        bool? success = await copyFileIntoDownloadFolder(file.path, fileName);
        log.info(
          "file ${file.path} copied to download folder as $fileName (success ?$success)",
        );
      }
    }
  }
}

@freezed
sealed class DownloadManagerState with _$DownloadManagerState {
  const factory DownloadManagerState({
    @Default([]) List<DownloadedVideo> videos,
    @Default({}) Map<String, DownloadProgress> downloadProgresses,
  }) = _DownloadManagerState;

  const DownloadManagerState._();

  double get totalProgress {
    int downloaded = 0;
    int total = 0;

    for (var element in downloadProgresses.values) {
      downloaded += element.count;
      total += element.total;
    }

    return downloaded / total;
  }
}
