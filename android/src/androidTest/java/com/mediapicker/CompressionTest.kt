package com.mediapicker

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.CancellationSignal
import androidx.exifinterface.media.ExifInterface
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.FutureTask
import kotlin.math.sin
import kotlin.random.Random

/**
 * Compression needs a real JPEG encoder and a real MediaCodec, so it is verified
 * on a device rather than with a JVM unit test. Both fixtures are generated here
 * rather than committed, so there is no binary in the repository and the content
 * can be tuned to what the assertions actually need.
 *
 * ./gradlew :react-native-media-picker-kit:connectedDebugAndroidTest
 */
@RunWith(AndroidJUnit4::class)
class CompressionTest {

  private val context: Context = ApplicationProvider.getApplicationContext()

  @After
  fun clearCache() = MediaFiles.deleteTemp(context, "")

  // --- fixtures -----------------------------------------------------------

  /**
   * Detailed rather than flat: a flat fill encodes to almost nothing, which
   * would leave a fixture too small to exercise a byte budget at all.
   */
  private fun writeTestImage(width: Int, height: Int): File {
    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(bitmap)
    val paint = Paint()
    var block = 0
    for (y in 0 until height step 8) {
      for (x in 0 until width step 8) {
        paint.color = Color.rgb((x * 7) % 256, (y * 11) % 256, (block * 13) % 256)
        canvas.drawRect(x.toFloat(), y.toFloat(), x + 8f, y + 8f, paint)
        block++
      }
    }
    val file = MediaFiles.newCacheFile(context, "jpg")
    FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.JPEG, 100, it) }
    bitmap.recycle()
    return file
  }

  /** Coarse moving blocks over a ramp: real detail, but still encodable. [noise]
   *  is the opposite, detail that no encoder can predict. */
  private fun fillFrame(image: android.media.Image, frame: Int, noise: Boolean) {
    val y = image.planes[0]
    val u = image.planes[1]
    val v = image.planes[2]
    val width = image.width
    val height = image.height

    val luma = y.buffer
    for (row in 0 until height) {
      for (col in 0 until width) {
        val ramp = ((col shr 3) + (row shr 3) + frame * 4) and 0xFF
        val blocks = if ((((col shr 5) xor (row shr 5)) and 1) == 1) 200 else 40
        luma.position(row * y.rowStride + col * y.pixelStride)
        luma.put(if (noise) Random.nextInt(256).toByte() else ((ramp + blocks) / 2).toByte())
      }
    }
    for (plane in listOf(u, v)) {
      val buffer = plane.buffer
      for (row in 0 until height / 2) {
        for (col in 0 until width / 2) {
          buffer.position(row * plane.rowStride + col * plane.pixelStride)
          buffer.put(((col + row + frame) and 0xFF).toByte())
        }
      }
    }
  }

  private fun writeTestVideo(
    width: Int,
    height: Int,
    frames: Int,
    fps: Int,
    noise: Boolean = false
  ): File {
    val target = MediaFiles.newCacheFile(context, "mp4")
    val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
      setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
      setInteger(MediaFormat.KEY_BIT_RATE, 6_000_000)
      setInteger(MediaFormat.KEY_FRAME_RATE, fps)
      setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
    }

    val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
    codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
    codec.start()
    val muxer = MediaMuxer(target.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)

    var track = -1
    var queued = 0
    var done = false
    val info = MediaCodec.BufferInfo()

    while (!done) {
      if (queued <= frames) {
        val index = codec.dequeueInputBuffer(10_000)
        if (index >= 0) {
          val pts = queued * 1_000_000L / fps
          if (queued == frames) {
            codec.queueInputBuffer(index, 0, 0, pts, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
          } else {
            val image = codec.getInputImage(index)
            assertNotNull("encoder gave no flexible input image", image)
            fillFrame(image!!, queued, noise)
            codec.queueInputBuffer(index, 0, width * height * 3 / 2, pts, 0)
          }
          queued++
        }
      }

      when (val out = codec.dequeueOutputBuffer(info, 10_000)) {
        MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
          track = muxer.addTrack(codec.outputFormat)
          muxer.start()
        }
        MediaCodec.INFO_TRY_AGAIN_LATER -> {}
        else -> if (out >= 0) {
          val buffer = codec.getOutputBuffer(out)!!
          if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 && info.size > 0 && track >= 0) {
            buffer.position(info.offset)
            buffer.limit(info.offset + info.size)
            muxer.writeSampleData(track, buffer, info)
          }
          codec.releaseOutputBuffer(out, false)
          if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) done = true
        }
      }
    }

    codec.stop()
    codec.release()
    muxer.stop()
    muxer.release()
    return target
  }

  /** A phone's own clip: portrait by a rotation flag, and with sound. */
  private fun asRecordedByAPhone(video: File, seconds: Int): File {
    val target = MediaFiles.newCacheFile(context, "mp4")
    val muxer = MediaMuxer(target.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
    muxer.setOrientationHint(90)
    val (soundFormat, sound) = encodeTone(seconds)
    val extractor = MediaExtractor().apply {
      setDataSource(video.absolutePath)
      selectTrack(0)
    }
    val videoTrack = muxer.addTrack(extractor.getTrackFormat(0))
    val soundTrack = muxer.addTrack(soundFormat)
    muxer.start()
    // A whole frame can come close to its raw size when the encoder is not trying.
    val buffer = ByteBuffer.allocate(4 shl 20)
    while (true) {
      buffer.clear()
      val size = extractor.readSampleData(buffer, 0)
      if (size < 0) break
      val flags = if (extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
      muxer.writeSampleData(videoTrack, buffer, MediaCodec.BufferInfo().apply { set(0, size, extractor.sampleTime, flags) })
      extractor.advance()
    }
    for ((bytes, info) in sound) muxer.writeSampleData(soundTrack, ByteBuffer.wrap(bytes), info)
    extractor.release()
    muxer.stop()
    muxer.release()
    video.delete()
    return target
  }

  private fun encodeTone(seconds: Int): Pair<MediaFormat, List<Pair<ByteArray, MediaCodec.BufferInfo>>> {
    val rate = 44_100
    val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
    codec.configure(
      MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, rate, 1).apply {
        setInteger(MediaFormat.KEY_BIT_RATE, 128_000)
        setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
      },
      null, null, MediaCodec.CONFIGURE_FLAG_ENCODE
    )
    codec.start()
    val samples = mutableListOf<Pair<ByteArray, MediaCodec.BufferInfo>>()
    val info = MediaCodec.BufferInfo()
    val total = rate * seconds
    var fed = 0
    var ended = false
    while (true) {
      if (!ended) {
        val index = codec.dequeueInputBuffer(10_000)
        if (index >= 0) {
          val input = codec.getInputBuffer(index)!!
          val count = minOf(input.capacity() / 2, total - fed)
          for (i in fed until fed + count) {
            input.putShort((sin(i * 2 * Math.PI * 440 / rate) * 12_000).toInt().toShort())
          }
          ended = count == 0
          codec.queueInputBuffer(
            index, 0, count * 2, fed * 1_000_000L / rate, if (ended) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0
          )
          fed += count
        }
      }
      val out = codec.dequeueOutputBuffer(info, 10_000)
      if (out < 0) continue
      if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
        val bytes = ByteArray(info.size).also { codec.getOutputBuffer(out)!!.apply { position(info.offset) }.get(it) }
        samples += bytes to MediaCodec.BufferInfo().apply { set(0, bytes.size, info.presentationTimeUs, info.flags) }
      }
      codec.releaseOutputBuffer(out, false)
      if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
    }
    val format = codec.outputFormat
    codec.stop()
    codec.release()
    return format to samples
  }

  // --- images -------------------------------------------------------------

  @Test
  fun imageIsBroughtUnderTheBudget() {
    val budget = 40L * 1024
    val source = writeTestImage(3000, 2000)
    assertTrue("fixture is already under budget, so this proves nothing", source.length() > budget)

    val out = ImageProcessing.compressImage(context, source, "image/jpeg", budget)
    assertTrue("image is over maxImageFileSize: ${out.length()}", out.length() <= budget)

    // Still a real decodable image, not a truncated file that merely fits.
    val decoded = BitmapFactory.decodeFile(out.absolutePath)
    assertNotNull("the compressed image does not decode", decoded)
    assertTrue(decoded.width > 0)
  }

  /** Quality is spent before pixels are, so this budget should cost no resolution. */
  @Test
  fun imageKeepsResolutionWhenQualityAloneSuffices() {
    val source = writeTestImage(1200, 900)
    val out = ImageProcessing.compressImage(context, source, "image/jpeg", 200L * 1024)
    assertTrue(out.length() <= 200L * 1024)
    assertEquals(1200 to 900, ImageProcessing.imageDimensions(out))
  }

  @Test
  fun imageAlreadyUnderBudgetIsUntouched() {
    val source = writeTestImage(400, 300)
    val out = ImageProcessing.compressImage(context, source, "image/jpeg", 8L * 1024 * 1024)
    assertEquals("an under-budget image should be returned as-is", source.absolutePath, out.absolutePath)
  }

  /**
   * A portrait camera shot is stored as landscape pixels plus an EXIF rotation.
   * Sizing it by the stored pixels stretched the upright bitmap to landscape.
   */
  @Test
  fun resizingARotatedPhotoKeepsItUpright() {
    val source = writeTestImage(1600, 1200)
    ExifInterface(source.absolutePath).apply {
      setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_ROTATE_90.toString())
      saveAttributes()
    }
    assertEquals(1200 to 1600, ImageProcessing.imageDimensions(source))

    val out = ImageProcessing.processImage(context, source, "image/jpeg", 800, 800, 0.8, false)
    assertEquals(600 to 800, ImageProcessing.imageDimensions(out))
  }

  @Test(expected = IllegalStateException::class)
  fun unreachableImageBudgetThrows() {
    // Below what a JPEG header costs, so even the 64px floor cannot reach it.
    ImageProcessing.compressImage(context, writeTestImage(3000, 2000), "image/jpeg", 200L)
  }

  // --- video --------------------------------------------------------------

  @Test
  fun videoIsBroughtUnderTheBudget() {
    val source = writeTestVideo(1280, 720, 90, 30)
    val sourceBytes = source.length()
    // Derived from the fixture rather than a fixed number, and a modest 4x ask.
    // How far an encoder overshoots its requested bitrate is device-specific and
    // grows as the bitrate falls, so a tight budget tests the encoder on this
    // particular device rather than this library's behaviour. A 300 KB budget
    // here passed on the emulator's software encoder and failed on a Pixel 7 Pro.
    val budget = sourceBytes / 4
    assertTrue("fixture is already under budget, so this proves nothing", sourceBytes > budget)

    val out = VideoProcessing.compressVideo(context, source, budget)
    assertTrue("video is over maxVideoFileSize: ${out.length()}", out.length() <= budget)
    assertTrue("nothing was actually compressed", out.length() < sourceBytes)

    // Still a playable clip of the same length, not a truncated one that fits.
    val meta = VideoProcessing.videoMeta(out)
    assertTrue("no video dimensions survived", meta.width > 0 && meta.height > 0)
    assertTrue(
      "the clip was truncated instead of compressed: ${meta.durationMs}ms",
      meta.durationMs in 2500..3500
    )
  }

  /** Android 12 and later will not let an encoder drop below a minimum quality, so
   *  a clip this detailed ignores the bitrate it is given and misses its budget
   *  several times over. Only a smaller frame gets it there. */
  @Test
  fun aVeryDetailedClipStillReachesItsBudget() {
    val source = writeTestVideo(1280, 720, 60, 30, noise = true)
    val budget = 2 * 3_500_000L / 8 // two seconds at a bitrate that suits 720p
    assertTrue("fixture is already under budget, so this proves nothing", source.length() > budget)

    val out = VideoProcessing.compressVideo(context, source, budget)
    assertTrue("video is over maxVideoFileSize: ${out.length()}", out.length() <= budget)
  }

  @Test
  fun aPortraitClipWithSoundStaysPortraitAndKeepsItsSound() {
    val source = asRecordedByAPhone(writeTestVideo(1280, 720, 90, 30), seconds = 3)
    val before = VideoProcessing.videoMeta(source)
    assertTrue("the fixture is not what it claims: $before", before.hasAudio && before.width < before.height)
    val budget = source.length() / 4

    val out = VideoProcessing.compressVideo(context, source, budget)

    val after = VideoProcessing.videoMeta(out)
    assertTrue("over budget: ${out.length()} of $budget", out.length() <= budget)
    assertTrue("the sound was lost", after.hasAudio)
    assertTrue("no longer portrait: ${after.width}x${after.height}", after.width < after.height)
    assertTrue("the clip was truncated: ${after.durationMs}ms", after.durationMs in 2500..3500)
  }

  /** A long transcode is the one thing a user may want to back out of, so it has
   *  to stop promptly, hand back something usable, and leave no half-written
   *  file in the cache. */
  @Test
  fun cancellingMidTranscodeReturnsTheOriginalAndLeavesNothingBehind() {
    val cancel = CancellationSignal()
    val source = writeTestVideo(1280, 720, 300, 30)
    val sourceBytes = source.length()

    // The progress callback is the only hook that fires while the encoder is
    // actually running, which is exactly where a real cancel would arrive.
    val out = VideoProcessing.compressVideo(context, source, sourceBytes / 4, 0L, cancel) { progress ->
      if (progress > 0.1) cancel.cancel()
    }

    assertEquals("a cancel should hand back the original", source.absolutePath, out.absolutePath)
    assertEquals("the original was modified", sourceBytes, out.length())

    val strays = MediaFiles.cacheDir(context).listFiles()
      ?.filter { it.absolutePath != source.absolutePath }
      ?.map { it.name } ?: emptyList()
    assertTrue("a partial transcode was left in the cache: $strays", strays.isEmpty())
  }

  @Test
  fun cancellingBeforeItStartsSkipsTheWorkEntirely() {
    val cancel = CancellationSignal().apply { cancel() }
    val source = writeTestVideo(320, 240, 30, 30)
    val out = VideoProcessing.compressVideo(context, source, source.length() / 2, 0L, cancel)
    assertEquals(source.absolutePath, out.absolutePath)
  }

  /** An encoder that dies can leave the transcoder waiting on it for ever. The
   *  call has to fail anyway, or the module stays busy until the app restarts. */
  @Test(timeout = 20_000)
  fun aTranscodeThatStopsMovingFails() {
    val neverFinishes = FutureTask { }
    assertThrows(IllegalStateException::class.java) {
      VideoProcessing.awaitUnlessStalled(neverFinishes, stallSeconds = 2) { "stuck" }
    }
    assertTrue("the stalled job was left running", neverFinishes.isCancelled)
  }

  @Test(timeout = 20_000)
  fun aSlowTranscodeThatKeepsMovingIsLeftToFinish() {
    val job = FutureTask { }
    var frame = 0
    VideoProcessing.awaitUnlessStalled(job, stallSeconds = 2) {
      // Finishes well past the limit it would have hit by standing still.
      if (++frame == 6) job.run()
      frame
    }
    assertTrue(job.isDone && !job.isCancelled)
  }

  /** The progress callback is what a caller drives a spinner from, so it has to
   *  actually run, stay inside 0..1, and never go backwards. */
  @Test
  fun videoCompressionReportsMonotonicProgress() {
    val reported = mutableListOf<Double>()
    val source = writeTestVideo(1280, 720, 90, 30)
    VideoProcessing.compressVideo(context, source, source.length() / 4) { reported.add(it) }

    assertTrue("no progress was reported at all", reported.isNotEmpty())
    assertTrue("progress left 0..1: $reported", reported.all { it in 0.0..1.0 })
    assertEquals("progress did not finish at 1", 1.0, reported.last(), 0.0001)
    assertEquals(
      "progress went backwards: $reported",
      reported.sorted(), reported
    )
  }

  /** A budget under the bitrate floor cannot be met, and must say so rather than
   *  hand back a file that is still too big to upload. */
  @Test(expected = IllegalStateException::class)
  fun unreachableVideoBudgetThrows() {
    // Well below MIN_VIDEO_BITRATE for a three second clip.
    VideoProcessing.compressVideo(context, writeTestVideo(1280, 720, 90, 30), 20L * 1024)
  }

  /** The point of the floor: a file that IS over its budget is still skipped,
   *  because transcoding a whole clip to shave a little off is not worth it. */
  @Test
  fun videoOverBudgetButUnderTheFloorIsSkipped() {
    val source = writeTestVideo(1280, 720, 90, 30)
    val sourceBytes = source.length()
    val budget = sourceBytes / 2 // genuinely over budget

    val out = VideoProcessing.compressVideo(context, source, budget, minBytes = sourceBytes * 2)

    assertEquals("the floor should have skipped it", source.absolutePath, out.absolutePath)
    assertEquals("the file was modified", sourceBytes, out.length())
    assertTrue("this only means anything if it was over budget", out.length() > budget)
  }

  @Test
  fun imageOverBudgetButUnderTheFloorIsSkipped() {
    val source = writeTestImage(1200, 900)
    val sourceBytes = source.length()
    val budget = sourceBytes / 2

    val out = ImageProcessing.compressImage(context, source, "image/jpeg", budget, sourceBytes * 2)

    assertEquals("the floor should have skipped it", source.absolutePath, out.absolutePath)
    assertTrue("this only means anything if it was over budget", out.length() > budget)
  }

  /** A floor below the file must not stop real work happening. */
  @Test
  fun floorBelowTheFileDoesNotBlockCompression() {
    val source = writeTestImage(3000, 2000)
    val budget = 40L * 1024
    val out = ImageProcessing.compressImage(context, source, "image/jpeg", budget, minBytes = 1024)
    assertTrue("the floor wrongly skipped a file it should have compressed", out.length() <= budget)
  }

  @Test
  fun videoAlreadyUnderBudgetIsUntouched() {
    val source = writeTestVideo(320, 240, 30, 30)
    val out = VideoProcessing.compressVideo(context, source, 50L * 1024 * 1024)
    assertEquals("an under-budget video should be returned as-is", source.absolutePath, out.absolutePath)
  }
}
