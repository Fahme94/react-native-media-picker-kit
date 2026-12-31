package com.mediapicker

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Rect
import android.graphics.RectF
import androidx.exifinterface.media.ExifInterface
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.ReadableMap
import com.facebook.react.bridge.WritableMap
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream

/** Resizing, re-encoding and compressing still images, and reading what they carry. */
object ImageProcessing {

  private const val MIN_JPEG_QUALITY = 10
  private const val MAX_JPEG_QUALITY = 95
  private const val MIN_IMAGE_EDGE = 64

  /**
   * A pick or a shot with the caller's maxWidth, maxHeight, quality and forceJpg
   * applied. Its type and extension are read off the file that came out, since a
   * re-encode does not always land on the format that was asked about. Without a
   * [name] of its own it is called what the file is called. Video passes through.
   */
  internal fun process(
    context: Context,
    source: File,
    mime: String,
    name: String?,
    options: ReadableMap
  ): Processed {
    val file = if (MediaFiles.isVideo(mime)) source else processImage(
      context = context,
      source = source,
      mime = mime,
      maxWidth = options.intOr("maxWidth", 0),
      maxHeight = options.intOr("maxHeight", 0),
      quality = options.doubleOr("quality", 1.0),
      forceJpg = options.flag("forceJpg", true)
    )
    return Processed(
      file,
      if (file == source) mime else MediaFiles.mimeForPath(file.name),
      MediaFiles.withExtension(name ?: file.name, file.extension)
    )
  }

  /**
   * Resize and/or re-encode in place. Returns the file that should be reported
   * back to JS — the original when no work was required. Throws when a JPEG was
   * asked for and the source cannot be read as an image.
   */
  fun processImage(
    context: Context,
    source: File,
    mime: String,
    maxWidth: Int,
    maxHeight: Int,
    quality: Double,
    forceJpg: Boolean
  ): File {
    if (mime == "image/gif") return source // re-encoding would drop the animation

    // Sized upright: the bitmap is rotated below, so sizing it by the stored
    // (sensor-oriented) pixels would squash every portrait camera shot.
    val (srcW, srcH) = imageDimensions(source)
    if (srcW <= 0 || srcH <= 0) {
      check(!forceJpg) { "Could not read the image" }
      return source
    }

    val needsResize = maxWidth > 0 || maxHeight > 0
    val needsRecode = quality < 1.0 || (forceJpg && mime != "image/jpeg")
    if (!needsResize && !needsRecode) return source

    val targetW = if (maxWidth > 0) maxWidth else srcW
    val targetH = if (maxHeight > 0) maxHeight else srcH
    val scale = minOf(
      targetW.toDouble() / srcW,
      targetH.toDouble() / srcH,
      1.0
    )

    val decodeOptions = BitmapFactory.Options().apply {
      inSampleSize = sampleSizeFor(srcW, srcH, targetW, targetH)
    }
    var bitmap = BitmapFactory.decodeFile(source.absolutePath, decodeOptions) ?: return source
    bitmap = applyExifOrientation(source, bitmap)

    if (scale < 1.0) {
      val w = (srcW * scale).toInt().coerceAtLeast(1)
      val h = (srcH * scale).toInt().coerceAtLeast(1)
      if (w != bitmap.width || h != bitmap.height) {
        val scaled = Bitmap.createScaledBitmap(bitmap, w, h, true)
        if (scaled != bitmap) bitmap.recycle()
        bitmap = scaled
      }
    }

    val usePng = !forceJpg && mime == "image/png"
    if (!usePng) bitmap = onWhite(bitmap)
    val output = MediaFiles.newCacheFile(context, if (usePng) "png" else "jpg")
    FileOutputStream(output).use { out ->
      bitmap.compress(
        if (usePng) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG,
        (quality * 100).toInt().coerceIn(1, 100),
        out
      )
    }
    bitmap.recycle()
    source.delete()
    return output
  }

  private fun sampleSizeFor(width: Int, height: Int, reqWidth: Int, reqHeight: Int): Int {
    var sample = 1
    var w = width
    var h = height
    while (w / 2 >= reqWidth && h / 2 >= reqHeight) {
      w /= 2
      h /= 2
      sample *= 2
    }
    return sample
  }

  /** How the stored pixels have to be mirrored, then turned, to be seen upright. */
  private class Orientation(val flipped: Boolean, val degrees: Int) {
    fun matrix() = Matrix().apply {
      if (flipped) postScale(-1f, 1f)
      postRotate(degrees.toFloat())
    }
  }

  private fun orientationOf(file: File): Orientation = try {
    ExifInterface(file.absolutePath).let { Orientation(it.isFlipped, it.rotationDegrees) }
  } catch (_: Exception) {
    Orientation(false, 0)
  }

  private fun applyExifOrientation(file: File, bitmap: Bitmap): Bitmap {
    val orientation = orientationOf(file)
    if (!orientation.flipped && orientation.degrees == 0) return bitmap
    val upright = Bitmap.createBitmap(
      bitmap, 0, 0, bitmap.width, bitmap.height, orientation.matrix(), true
    )
    if (upright != bitmap) bitmap.recycle()
    return upright
  }

  /** JPEG has no transparency, and the encoder turns it black. iOS turns it white. */
  private fun onWhite(bitmap: Bitmap): Bitmap {
    if (!bitmap.hasAlpha()) return bitmap
    val opaque = Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888)
    Canvas(opaque).apply {
      drawColor(Color.WHITE)
      drawBitmap(bitmap, 0f, 0f, null)
    }
    bitmap.recycle()
    return opaque
  }

  /**
   * Re-encode until the file fits in [maxBytes]. Quality is searched first
   * because it costs no pixels; only when even the lowest acceptable quality
   * still overflows does the frame get halved and searched again.
   *
   * Runs after processImage(), so maxWidth/quality have already been honoured
   * and this only takes away what the byte budget demands. [source] is left in
   * place; whether it is still needed is the caller's to know.
   */
  fun compressImage(
    context: Context,
    source: File,
    mime: String,
    maxBytes: Long,
    minBytes: Long = 0L
  ): File {
    if (maxBytes <= 0L || source.length() <= maxBytes) return source
    // Over budget, but not by enough to be worth the work the caller asked us
    // to avoid. Returns a file that is still over its budget, deliberately.
    if (minBytes > 0L && source.length() < minBytes) return source
    if (mime == "image/gif") return source // re-encoding would drop the animation

    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(source.absolutePath, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return source

    var width = bounds.outWidth
    var height = bounds.outHeight
    var encoded: ByteArray? = null

    while (true) {
      val decodeOptions = BitmapFactory.Options().apply {
        inSampleSize = sampleSizeFor(bounds.outWidth, bounds.outHeight, width, height)
      }
      val decoded = BitmapFactory.decodeFile(source.absolutePath, decodeOptions) ?: break
      // processImage() strips EXIF whenever it re-encodes, so this is a no-op on
      // an image it touched and the real rotation on one it passed through.
      val bitmap = onWhite(applyExifOrientation(source, decoded))
      encoded = encodeUnderLimit(bitmap, maxBytes)
      bitmap.recycle()
      if (encoded != null || minOf(width, height) / 2 < MIN_IMAGE_EDGE) break
      width /= 2
      height /= 2
    }

    val bytes = encoded ?: throw IllegalStateException(
      "Could not compress the image below $maxBytes bytes"
    )
    val output = MediaFiles.newCacheFile(context, "jpg")
    output.writeBytes(bytes)
    return output
  }

  /** Highest JPEG quality that still fits, or null when even the lowest does not. */
  private fun encodeUnderLimit(bitmap: Bitmap, maxBytes: Long): ByteArray? {
    fun encode(quality: Int) = ByteArrayOutputStream().use { stream ->
      bitmap.compress(Bitmap.CompressFormat.JPEG, quality, stream)
      stream.toByteArray()
    }

    // The floor first: when even it overflows, no quality will fit at this size,
    // and finding that out by bisection would cost a whole search per halving.
    var best = encode(MIN_JPEG_QUALITY).takeIf { it.size <= maxBytes } ?: return null
    var low = MIN_JPEG_QUALITY + 1
    var high = MAX_JPEG_QUALITY
    while (low <= high) {
      val quality = (low + high) / 2
      val bytes = encode(quality)
      if (bytes.size <= maxBytes) {
        best = bytes
        low = quality + 1
      } else {
        high = quality - 1
      }
    }
    return best
  }

  /**
   * Upright size — what the image displays as once its EXIF rotation is applied.
   * Zero for a file that cannot be read as an image.
   */
  fun imageDimensions(file: File): Pair<Int, Int> {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.absolutePath, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return 0 to 0
    val quarterTurn = orientationOf(file).degrees % 180 != 0
    return if (quarterTurn) bounds.outHeight to bounds.outWidth else bounds.outWidth to bounds.outHeight
  }

  /** Where a rectangle measured on the stored pixels of [file] sits once it is upright. */
  fun upright(rect: Rect, file: File): Rect {
    val stored = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.absolutePath, stored)
    val matrix = orientationOf(file).matrix()
    val whole = RectF(0f, 0f, stored.outWidth.toFloat(), stored.outHeight.toFloat())
    matrix.mapRect(whole)
    // Turning is around the corner, which leaves the photo beside it.
    matrix.postTranslate(-whole.left, -whole.top)
    return Rect().also { RectF(rect).apply(matrix::mapRect).round(it) }
  }

  fun exifMap(file: File): WritableMap {
    val map = Arguments.createMap()
    try {
      val exif = ExifInterface(file.absolutePath)
      val tags = listOf(
        ExifInterface.TAG_DATETIME,
        ExifInterface.TAG_MAKE,
        ExifInterface.TAG_MODEL,
        ExifInterface.TAG_ORIENTATION,
        ExifInterface.TAG_F_NUMBER,
        ExifInterface.TAG_EXPOSURE_TIME,
        ExifInterface.TAG_FOCAL_LENGTH,
        ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY,
        ExifInterface.TAG_GPS_LATITUDE,
        ExifInterface.TAG_GPS_LONGITUDE,
        ExifInterface.TAG_IMAGE_WIDTH,
        ExifInterface.TAG_IMAGE_LENGTH
      )
      for (tag in tags) exif.getAttribute(tag)?.let { map.putString(tag, it) }
    } catch (_: Exception) {
    }
    return map
  }
}
