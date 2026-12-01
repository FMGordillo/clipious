package io.github.fmgordillo.flickloft

import io.flutter.embedding.android.FlutterActivity
import cl.puntito.simple_pip_mode.PipCallbackHelper
import com.ryanheise.audioservice.AudioServiceActivity;
import androidx.annotation.NonNull;
import io.flutter.embedding.engine.FlutterEngine
import android.content.res.Configuration
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer

class MainActivity : AudioServiceActivity() {
    private var callbackHelper = PipCallbackHelper()

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        callbackHelper.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(
            messenger,
            "clipious/download_muxer",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()
        ).setMethodCallHandler { call, result ->
            if (call.method != "muxWebm") {
                result.notImplemented()
            } else if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                result.error("unsupported_sdk", "WebM muxing requires Android 10 or later", null)
            } else {
                try {
                    muxWebm(
                        requireNotNull(call.argument<String>("video")),
                        requireNotNull(call.argument<String>("audio")),
                        requireNotNull(call.argument<String>("output"))
                    )
                    result.success(null)
                } catch (e: Exception) {
                    result.error("mux_failed", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    override fun onPictureInPictureModeChanged(active: Boolean, newConfig: Configuration?) {
        callbackHelper.onPictureInPictureModeChanged(active)
    }

    @androidx.annotation.RequiresApi(Build.VERSION_CODES.Q)
    private fun muxWebm(videoPath: String, audioPath: String, outputPath: String) {
        val video = MediaExtractor()
        val audio = MediaExtractor()
        try {
            video.setDataSource(videoPath)
            audio.setDataSource(audioPath)
            val muxer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_WEBM)
            try {
                fun addTrack(extractor: MediaExtractor, type: String): Int {
                    val index = (0 until extractor.trackCount).firstOrNull {
                        extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)
                            ?.startsWith(type) == true
                    } ?: error("Missing ${type.trimEnd('/')} track")
                    extractor.selectTrack(index)
                    check(extractor.sampleTrackIndex != -1) { "Empty ${type.trimEnd('/')} track" }
                    return muxer.addTrack(extractor.getTrackFormat(index))
                }

                val videoTrack = addTrack(video, "video/")
                val audioTrack = addTrack(audio, "audio/")
                val info = MediaCodec.BufferInfo()
                var buffer = ByteBuffer.allocateDirect(0)
                muxer.start()
                while (video.sampleTrackIndex != -1 || audio.sampleTrackIndex != -1) {
                    val writeVideo = audio.sampleTrackIndex == -1 ||
                        (video.sampleTrackIndex != -1 && video.sampleTime <= audio.sampleTime)
                    val extractor = if (writeVideo) video else audio
                    val size = extractor.sampleSize
                    check(size in 1..Int.MAX_VALUE.toLong()) { "Invalid WebM sample size: $size" }
                    if (size > buffer.capacity()) {
                        buffer = ByteBuffer.allocateDirect(size.toInt())
                    }
                    buffer.clear()
                    val bytesRead = extractor.readSampleData(buffer, 0)
                    check(bytesRead.toLong() == size) { "Incomplete WebM sample" }
                    val flags = extractor.sampleFlags
                    check(flags and (MediaExtractor.SAMPLE_FLAG_ENCRYPTED or
                        MediaExtractor.SAMPLE_FLAG_PARTIAL_FRAME) == 0) { "Unsupported WebM sample flags" }
                    val keyFrame = if (flags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) {
                        MediaCodec.BUFFER_FLAG_KEY_FRAME
                    } else {
                        0
                    }
                    info.set(0, bytesRead, extractor.sampleTime, keyFrame)
                    muxer.writeSampleData(if (writeVideo) videoTrack else audioTrack, buffer, info)
                    extractor.advance()
                }
                muxer.stop()
            } finally {
                muxer.release()
            }
        } finally {
            video.release()
            audio.release()
        }
    }
}
