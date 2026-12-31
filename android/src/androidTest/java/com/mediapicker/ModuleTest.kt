package com.mediapicker

import android.app.Activity
import android.app.Instrumentation
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.net.Uri
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import androidx.exifinterface.media.ExifInterface
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.rules.ActivityScenarioRule
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.filters.SdkSuppress
import androidx.test.platform.app.InstrumentationRegistry
import com.canhub.cropper.CropImage
import com.canhub.cropper.CropImageOptions
import com.facebook.react.bridge.BridgeReactContext
import com.facebook.react.bridge.JavaOnlyArray
import com.facebook.react.bridge.JavaOnlyMap
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.PromiseImpl
import com.facebook.react.bridge.ReadableMap
import com.facebook.react.soloader.OpenSourceMergedSoMapping
import com.facebook.soloader.SoLoader
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.RandomAccessFile
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** The app's activity as the module sees it: results go back into React the way ReactActivity sends them. */
class HostActivity : Activity() {
  var react: BridgeReactContext? = null

  @Deprecated("Deprecated in Java")
  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
    super.onActivityResult(requestCode, resultCode, data)
    react?.onActivityResult(this, requestCode, resultCode, data)
  }
}

/**
 * The module itself, from the call JS makes to the result it gets. The system
 * screens are answered by the test; everything between them is the real thing.
 * Answering them takes ActivityMonitor.onStartActivity, which came in API 26.
 */
@SdkSuppress(minSdkVersion = 26)
@RunWith(AndroidJUnit4::class)
class ModuleTest {

  companion object {
    @BeforeClass
    @JvmStatic
    fun loadReactNative() =
      SoLoader.init(ApplicationProvider.getApplicationContext<Context>(), OpenSourceMergedSoMapping)
  }

  @get:Rule
  val host = ActivityScenarioRule(HostActivity::class.java)

  private val instrumentation = InstrumentationRegistry.getInstrumentation()
  private val context: Context = ApplicationProvider.getApplicationContext()
  private var monitor: Instrumentation.ActivityMonitor? = null
  private lateinit var module: MediaPickerModule

  @Before
  fun startModule() {
    val react = BridgeReactContext(context)
    module = MediaPickerModule(react)
    host.scenario.onActivity {
      it.react = react
      react.onHostResume(it)
    }
  }

  @After
  fun cleanUp() {
    monitor?.let(instrumentation::removeMonitor)
    MediaFiles.deleteTemp(context, "")
    shared.deleteRecursively()
  }

  // --- helpers ------------------------------------------------------------

  private fun options(vararg pairs: Pair<String, Any?>) = JavaOnlyMap().apply {
    for ((key, value) in pairs) {
      when (value) {
        is Boolean -> putBoolean(key, value)
        is Int -> putInt(key, value)
        is Double -> putDouble(key, value)
        is String -> putString(key, value)
        is List<*> -> putArray(key, JavaOnlyArray.from(value))
      }
    }
  }

  private fun resultOf(call: (Promise) -> Unit): ReadableMap {
    val settled = CountDownLatch(1)
    var result: Any? = null
    call(PromiseImpl({ result = it.firstOrNull(); settled.countDown() }, { result = it.firstOrNull(); settled.countDown() }))
    assertTrue("the call never settled", settled.await(60, TimeUnit.SECONDS))
    return result as ReadableMap
  }

  /** Answers every system screen opened from here on, without showing it. */
  private fun answerEach(answer: (Intent) -> Instrumentation.ActivityResult) {
    monitor?.let(instrumentation::removeMonitor)
    monitor = object : Instrumentation.ActivityMonitor() {
      override fun onStartActivity(intent: Intent) = answer(intent)
    }.also(instrumentation::addMonitor)
  }

  private fun answerWith(resultCode: Int, data: Intent? = null) =
    answerEach { Instrumentation.ActivityResult(resultCode, data) }

  /** Outside the module's own temp files, where a gallery's originals would be. */
  private val shared = File(MediaFiles.cacheDir(context), "gallery").apply { mkdirs() }

  private fun contentUri(file: File): Uri =
    FileProvider.getUriForFile(context, "${context.packageName}.mediapickerprovider", file)

  private fun picked(file: File) =
    Instrumentation.ActivityResult(
      Activity.RESULT_OK,
      Intent().apply { clipData = ClipData.newRawUri("", contentUri(file)) }
    )

  private fun pick(file: File, options: JavaOnlyMap = options()): ReadableMap {
    answerEach { picked(file) }
    return resultOf { module.pickMedia(options, it) }
  }

  private fun tempFiles() = MediaFiles.cacheDir(context).listFiles()!!.filter { it.isFile }

  private fun ReadableMap.onlyAsset(): ReadableMap {
    assertFalse("failed: ${getStringOrNull("errorCode")} ${getStringOrNull("errorMessage")}", hasKey("errorCode"))
    assertEquals(1, getArray("assets")!!.size())
    return getArray("assets")!!.getMap(0)!!
  }

  private fun ReadableMap.getStringOrNull(key: String) = if (hasKey(key)) getString(key) else null

  private fun ReadableMap.file() = File(getString("uri")!!.removePrefix("file://"))

  /** What is said about a file has to match what is in it. */
  private fun assertDescribesItsBytes(asset: ReadableMap) {
    val file = asset.file()
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.path, bounds)
    val extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(bounds.outMimeType)
    assertEquals("type", bounds.outMimeType, asset.getString("type"))
    assertEquals("uri extension", extension, file.extension)
    assertEquals("fileName extension", extension, asset.getString("fileName")!!.substringAfterLast('.'))
    assertEquals("fileSize", file.length(), asset.getDouble("fileSize").toLong())
  }

  private fun write(name: String, width: Int, height: Int, format: Bitmap.CompressFormat, draw: Canvas.() -> Unit): File {
    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
    Canvas(bitmap).draw()
    val file = File(shared, name)
    file.outputStream().use { bitmap.compress(format, 100, it) }
    bitmap.recycle()
    return file
  }

  /** Red on the left half, blue on the right, so a flip or a turn shows. */
  private fun writeTwoTone(name: String, width: Int, height: Int, format: Bitmap.CompressFormat) =
    write(name, width, height, format) {
      drawColor(Color.BLUE)
      drawRect(0f, 0f, width / 2f, height.toFloat(), Paint().apply { color = Color.RED })
    }

  // --- what is reported matches the file ------------------------------------

  @Test
  fun aGifIsReportedAsAGif() {
    val gif = File(shared, "party.gif").apply {
      writeBytes("47494638396101000100800000000000ffffff21f90401000000002c00000000010001000002024401003b"
        .chunked(2).map { it.toInt(16).toByte() }.toByteArray())
    }

    val asset = pick(gif, options("maxWidth" to 100)).onlyAsset()

    assertDescribesItsBytes(asset)
    assertEquals("party.gif", asset.getString("fileName"))
  }

  @Test
  fun aWebpResizedWithForceJpgOffIsReportedAsWhatItBecame() {
    @Suppress("DEPRECATION")
    val webp = writeTwoTone("sticker.webp", 400, 200, Bitmap.CompressFormat.WEBP)

    val asset = pick(webp, options("forceJpg" to false, "maxWidth" to 100)).onlyAsset()

    assertDescribesItsBytes(asset)
    assertEquals(100, asset.getInt("width"))
  }

  @Test
  fun transparencyBecomesWhiteInAJpeg() {
    val logo = write("logo.png", 100, 100, Bitmap.CompressFormat.PNG) { drawColor(Color.TRANSPARENT) }

    val asset = pick(logo).onlyAsset()

    val pixel = BitmapFactory.decodeFile(asset.file().path).getPixel(50, 50)
    assertEquals(Integer.toHexString(Color.WHITE), Integer.toHexString(pixel))
  }

  /** All eight EXIF orientations, mirrored ones included: re-encoding drops the tag, so the pixels must be right. */
  @Test
  fun everyOrientationComesOutUpright() {
    // The corner each orientation shows the stored top left in, as (right, bottom).
    val corners = listOf(
      false to false, true to false, true to true, false to true,
      false to false, true to false, true to true, false to true
    )
    val wrong = (1..8).filterNot { orientation ->
      val photo = write("o$orientation.jpg", 400, 200, Bitmap.CompressFormat.JPEG) {
        drawColor(Color.BLUE)
        drawRect(0f, 0f, 200f, 100f, Paint().apply { color = Color.RED })
      }
      ExifInterface(photo.path).apply {
        setAttribute(ExifInterface.TAG_ORIENTATION, orientation.toString())
        saveAttributes()
      }
      val (width, height) = if (orientation >= 5) 100 to 200 else 200 to 100

      val asset = pick(photo, options("maxWidth" to width, "maxHeight" to height)).onlyAsset()

      val out = BitmapFactory.decodeFile(asset.file().path)
      val red = listOf(false to false, true to false, true to true, false to true).filter { (right, bottom) ->
        Color.red(out.getPixel(if (right) out.width - 10 else 10, if (bottom) out.height - 10 else 10)) > 200
      }
      out.width to out.height == width to height && red == listOf(corners[orientation - 1])
    }

    assertEquals("orientations that came out wrong", emptyList<Int>(), wrong)
  }

  @Test
  fun aFileThatIsNotAnImageIsAnError() {
    val broken = File(shared, "broken.jpg").apply { writeText("not a jpeg") }

    assertEquals("cannot_process_asset", pick(broken).getStringOrNull("errorCode"))
  }

  @Test
  fun anEmptyFileIsAnError() {
    val photo = File(shared, "empty.jpg").apply { writeBytes(ByteArray(0)) }
    val clip = File(shared, "empty.mp4").apply { writeBytes(ByteArray(0)) }

    assertEquals("cannot_process_asset", pick(photo).getStringOrNull("errorCode"))
    assertEquals("cannot_process_asset", pick(photo, options("forceJpg" to false)).getStringOrNull("errorCode"))
    assertEquals("cannot_process_asset", pick(clip, options("mediaType" to "video")).getStringOrNull("errorCode"))
  }

  /** Running out of memory is not an Exception, and nothing else would keep it from closing the app. */
  @Test
  fun aPhotoTooLargeForTheAppsMemoryIsAnErrorNotACrash() {
    val photo = writeTwoTone("huge.jpg", 400, 200, Bitmap.CompressFormat.JPEG)
    // Decoders ignore what follows the image, but base64 has to hold all of it.
    RandomAccessFile(photo, "rw").use { it.setLength(Runtime.getRuntime().maxMemory() * 6 / 10) }

    val result = pick(photo, options("includeBase64" to true))

    assertEquals("cannot_process_asset", result.getStringOrNull("errorCode"))
  }

  // --- the gallery ----------------------------------------------------------

  @Test
  fun aLimitAboveThePickersOwnStillOpensIt() {
    var asked: Intent? = null
    answerEach {
      asked = it
      Instrumentation.ActivityResult(Activity.RESULT_CANCELED, null)
    }

    val result = resultOf { module.pickMedia(options("selectionLimit" to 500), it) }

    assertTrue("errorMessage: ${result.getStringOrNull("errorMessage")}", result.getBoolean("didCancel"))
    if (asked!!.action == MediaStore.ACTION_PICK_IMAGES) {
      assertEquals(100, asked!!.getIntExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, -1))
    }
  }

  // --- the cropper ----------------------------------------------------------

  @Test
  fun croppingAFileThatIsNotThereIsAnErrorNotACancel() {
    val result = resultOf { module.cropImage(options("path" to "file:///does/not/exist.jpg"), it) }

    assertEquals("cannot_process_asset", result.getStringOrNull("errorCode"))
  }

  @Test
  fun aCropThatFailedIsAnErrorNotACancel() {
    val photo = writeTwoTone("photo.jpg", 400, 200, Bitmap.CompressFormat.JPEG)
    val failure = CropImage.ActivityResult(null, null, IllegalStateException("disk full"), FloatArray(8), null, 0, null, 1)
    answerWith(
      CropImage.CROP_IMAGE_ACTIVITY_RESULT_ERROR_CODE,
      Intent().putExtra(CropImage.CROP_IMAGE_EXTRA_RESULT, failure)
    )

    val result = resultOf { module.cropImage(options("path" to photo.path), it) }

    assertEquals("crop_failed", result.getStringOrNull("errorCode"))
    assertEquals("disk full", result.getStringOrNull("errorMessage"))
  }

  @Test
  fun backingOutOfTheCropperIsACancel() {
    val photo = writeTwoTone("photo.jpg", 400, 200, Bitmap.CompressFormat.JPEG)
    answerWith(Activity.RESULT_CANCELED)

    val result = resultOf { module.cropImage(options("path" to photo.path), it) }

    assertTrue(result.getBoolean("didCancel"))
    assertFalse(result.hasKey("errorCode"))
  }

  private fun pickAndCrop(photo: File, crop: (Intent) -> Instrumentation.ActivityResult): ReadableMap {
    answerEach { if (it.component?.className?.contains("Crop") == true) crop(it) else picked(photo) }
    return resultOf { module.pickMedia(options("cropping" to true), it) }
  }

  /** What the crop screen hands back, with [rect] measured on the stored pixels as it does. */
  @Suppress("DEPRECATION")
  private fun cropped(intent: Intent, rect: Rect): Instrumentation.ActivityResult {
    val asked = intent.getBundleExtra(CropImage.CROP_IMAGE_EXTRA_BUNDLE)!!
    val source = asked.getParcelable<Uri>(CropImage.CROP_IMAGE_EXTRA_SOURCE)!!
    val output = asked.getParcelable<CropImageOptions>(CropImage.CROP_IMAGE_EXTRA_OPTIONS)!!.customOutputUri!!
    File(source.path!!).copyTo(File(output.path!!))
    val crop = CropImage.ActivityResult(source, output, null, FloatArray(8), rect, 0, null, 1)
    return Instrumentation.ActivityResult(Activity.RESULT_OK, Intent().putExtra(CropImage.CROP_IMAGE_EXTRA_RESULT, crop))
  }

  /** The caller only ever learns of the cropped file, so nothing else may be left for it to clean. */
  @Test
  fun aPickedPhotoLeavesOnlyItsCropBehind() {
    val photo = writeTwoTone("photo.jpg", 400, 200, Bitmap.CompressFormat.JPEG)

    val asset = pickAndCrop(photo) { cropped(it, Rect(10, 20, 110, 70)) }.onlyAsset()

    assertEquals(listOf(asset.file()), tempFiles())
    assertEquals(contentUri(photo).toString(), asset.getString("originalPath"))
    MediaFiles.deleteTemp(context, asset.getString("uri")!!)

    val cancelled = pickAndCrop(photo) { Instrumentation.ActivityResult(Activity.RESULT_CANCELED, null) }
    assertTrue(cancelled.getBoolean("didCancel"))
    assertEquals(emptyList<File>(), tempFiles())
  }

  /** The same photo is reported as 200x400, so its crop has to be measured on that. */
  @Test
  fun theCropRectOfAPortraitPhotoIsMeasuredUpright() {
    val photo = writeTwoTone("photo.jpg", 400, 200, Bitmap.CompressFormat.JPEG)
    ExifInterface(photo.path).apply {
      setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_ROTATE_90.toString())
      saveAttributes()
    }

    val rect = pickAndCrop(photo) { cropped(it, Rect(10, 20, 110, 70)) }.onlyAsset().getMap("cropRect")!!

    // Turned right, the bottom of the stored photo is its left edge: x = 200 - 70, y = 10.
    assertEquals(listOf(130, 10, 50, 100), listOf("x", "y", "width", "height").map(rect::getInt))
  }

  // --- compression ----------------------------------------------------------

  @Test
  fun aPickBroughtUnderItsBudgetLeavesOnlyOneFile() {
    val photo = writeTwoTone("photo.jpg", 1200, 900, Bitmap.CompressFormat.JPEG)

    val asset = pick(photo, options("maxImageFileSize" to 2_000)).onlyAsset()

    assertTrue(asset.file().length() <= 2_000)
    assertEquals(listOf(asset.file()), tempFiles())
  }

  private fun compress(path: String) =
    resultOf { module.compressMedia(options("path" to path, "maxImageFileSize" to 2_000), it) }

  /** The caller may still be showing the file, one of this module's own included. */
  @Test
  fun compressMediaLeavesTheFileItWasGivenInPlace() {
    val picked = pick(writeTwoTone("photo.jpg", 1200, 900, Bitmap.CompressFormat.JPEG)).onlyAsset()
    assertTrue("already under budget, so this proves nothing", picked.file().length() > 2_000)

    val compressed = compress(picked.getString("uri")!!).onlyAsset()

    assertTrue(compressed.file().length() <= 2_000)
    assertTrue("the picked file was deleted", picked.file().exists())
  }

  @Test
  fun aPathMayBePercentEncodedOrNot() {
    val spaced = writeTwoTone("my photo.jpg", 1200, 900, Bitmap.CompressFormat.JPEG)
    val percent = writeTwoTone("100%20off.jpg", 1200, 900, Bitmap.CompressFormat.JPEG)

    for (path in listOf(Uri.fromFile(spaced).toString(), "file://${spaced.path}", spaced.path, "file://${percent.path}", percent.path)) {
      val result = compress(path)
      assertEquals("$path: ${result.getStringOrNull("errorMessage")}", null, result.getStringOrNull("errorCode"))
    }
  }
}
