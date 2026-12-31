# Contributing

Everything here is the detail that would clutter the README: why the native side is built the way it is,
exactly what has been run on a device, and how a release goes out.

## Code layout

Both platforms split the native code the same way, one file per job:

| Job | Android (`android/src/main/java/com/mediapicker/`) | iOS (`ios/`) |
|---|---|---|
| JS entry points, the open call, compression orchestration | `MediaPickerModule.kt`, `PendingCall.kt` | `MediaPicker.mm` |
| Gallery picker | `GalleryPicker.kt` | `MPKGalleryPicker` |
| Camera | `CameraCapture.kt` | `MPKCameraCapture` |
| Cropper | `Cropper.kt` | `MPKCropper` |
| Image resize, re-encode, compression, EXIF | `ImageProcessing.kt` | `MPKImageProcessing` |
| Video metadata and compression | `VideoProcessing.kt` | `MPKVideoProcessing` |
| Temp directory, MIME types, cleanup | `MediaFiles.kt` | `MPKMediaFiles` |
| Result and asset maps, error codes | `Results.kt` | `MPKResults` |

Error codes have one owner per platform (`ErrorCode` in `Results.kt`, `MPKError*` in `MPKResults.h`), and
both mirror `ErrorCode` in `src/types.ts`. The iOS prefix is `MPK` because Apple's MediaPlayer framework
already uses `MP`.

## Design notes

**Codegen uses `UnsafeObject` for options and results** rather than generated structs. Generated structs for
a 20+ field options bag are painful to consume in Obj-C++ and force a native change for every new option.
Typing lives in `src/types.ts`, and `src/index.ts` validates before calling native.

**The Android cropper is `com.vanniktech:android-image-cropper`, not Yalantis uCrop.** uCrop ships on
JitPack, so `react-native-image-crop-picker` makes every consuming app add the JitPack repo to its root
`build.gradle`. This one is on Maven Central, so installing is just `yarn add`.

**The cropper activity's theme is pinned by this library.** The cropper declares `CropImageActivity` without
a theme, so it inherits the host app's — and React Native's default is `Theme.AppCompat.DayNight.NoActionBar`.
`CropImageActivity` puts Done/Cancel in the options menu, which needs an ActionBar to host, so under the stock
RN theme the cropper renders with no way to confirm the crop. This library's manifest overrides the theme so
consuming apps don't have to touch theirs.

**`pickMedia` and `captureMedia` converge on one path.** Both end in the same `deliver()` step that decides
between the cropper and a plain result, so cropping behaves identically whether the image came from the
gallery or the camera.

**iOS system frameworks are declared in the podspec.** Objective-C++ translation units don't get Clang module
auto-linking, so every framework the implementation touches has to be listed in `s.frameworks` or the app
fails at link time with undefined PHPicker/AVFoundation symbols.

## Checks

From the repository root:

```bash
yarn lint        # ESLint and Prettier, warnings fail
yarn format      # rewrite src/ and plugin/ with Prettier
yarn typecheck
yarn test        # JS unit tests for src/index.ts, native module mocked
```

CI (`.github/workflows/ci.yml`) runs these on every push to `main` and every pull request, then runs every
native suite below on an emulator and a simulator.

### Android

With an emulator booted, from `example/android`:

```bash
./gradlew :react-native-media-picker-kit:connectedDebugAndroidTest   # library tests
./gradlew :app:connectedReleaseAndroidTest                           # UI tests
```

- **Library tests** (`android/src/androidTest`) — compression on a real encoder, the call slot and temp-file
  safety (`SafetyTest`), the decisions each flow makes once a system screen returns (`FlowLogicTest`), and the
  module from the JS call to its result, with the system screens answered by the test (`ModuleTest`).
- **UI tests** (`example/android/app/src/androidTest`) — drive the example app through the real photo
  picker, cropper and camera, and check the JSON it renders. They run against the release build, so the JS is
  bundled and no Metro is needed, and they write their own photos into MediaStore and remove them after, so
  they do not depend on the device's gallery. The camera tests skip when the camera app does not label its
  shutter.

### iOS

From `example/ios`. `-configuration Release` bundles the JS, so the UI tests need no Metro:

```bash
xcodebuild test -workspace MediaPickerExample.xcworkspace -scheme MediaPickerExample \
  -configuration Release -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

- **`MediaPickerExampleUITests`** — XCUITests that drive the real PHPicker, camera and cropper, picking from
  the sample photos every simulator ships with. The first test waits until iOS can supply those photos, which
  can take about a minute on a simulator that has just started.
- **`MediaPickerCaptureTests`** — unit tests hosted by the app. A simulator renders a camera but has no
  capture pipeline behind it, so its shutter never fires the delegate and everything the module does *after*
  a shot is unreachable from a UI test. These call that delegate directly with the same info dictionaries
  `UIImagePickerController` produces, which runs the real temp-file write, asset builder and crop hand-off.
  Gallery picks go through the picker's delegate method the same way. They also cover crop sizing, image
  processing, the call slot and temp-file safety.

## Recording the docs GIFs

The GIFs in `docs/media/` are recorded from the example app and converted with
`scripts/mp4-to-gif.swift`, which needs nothing beyond Xcode's command line tools.

**iOS**, from a UI test, so the taps are the same every time. `TEST_RUNNER_UI_TEST_HOLD` keeps the result
on screen for that many seconds after the test, long enough to show up in the recording:

```bash
xcrun simctl io booted recordVideo --codec h264 --force pick.mp4 &
TEST_RUNNER_UI_TEST_HOLD=4 xcodebuild test -workspace example/ios/MediaPickerExample.xcworkspace \
  -scheme MediaPickerExample -configuration Release -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MediaPickerExampleUITests/PickerUITests/test1PickPhoto
kill -INT %1
```

**Android**, on an emulator with the release APK installed, driving it by hand or with `adb shell input`.
Record at half the screen size, or `screenrecord` falls back to a size that adds black bars:

```bash
adb shell screenrecord --size 672x1496 /sdcard/camera.mp4   # Ctrl+C to stop
adb pull /sdcard/camera.mp4
```

Then trim and convert. `--from`/`--to` cut away the launch, `--speed` shortens a slow flow, and `--hold`
keeps the last frame up when the result appears just before the recording ends:

```bash
swift scripts/mp4-to-gif.swift pick.mp4 docs/media/pick-ios.gif --from 9.5 --to 18
```

Keep each GIF under about 1 MB: 300 px wide at 8 frames a second does that for a 15 second flow.

## Running the example

`example/` is a React Native CLI app that links the package and builds on both platforms.

```bash
cd example
yarn install
yarn android            # or: yarn ios  (cd ios && pod install first)
```

It renders one button per test case and dumps the raw `PickerResult` JSON on screen, so every option can be
exercised by hand.

## Verification status

### Android — emulator, API 36

No permission prompt in any flow.

- picking a photo, a video, and three photos at once from the gallery
- capturing a photo and recording a video with the camera
- cropping after a pick and after a capture, with `cropRect` and output size checked against the source
- `maxWidth`/`maxHeight`/`quality`, `includeBase64`, `includeExif`, `includeExtra`
- `cameraType: 'front'` completes, but the AOSP camera ignores the hint — as documented, it is best-effort
- `invalid_options` for `mediaType: 'mixed'` on capture

The UI tests also pass on a release build minified by R8, without any keep rules for this package.

### Android — emulator, API 24 and 31

The `ACTION_OPEN_DOCUMENT` fallback engages (the photo picker is absent), returns a
`com.android.providers.media.documents` URI, and copies to cache like any other asset. Picking one photo and
several, cancelling, resizing, cropping in both themes, `cropImage`, `compressMedia`, and shooting with and
without a crop were driven by hand on both. On API 31, so were returning through the launcher with the picker
open and "Don't keep activities".

### Android — emulator, API 25 to 30

The library tests pass on API 26, 27 and 30. What fails elsewhere is the emulator's own video code:

| API | Library tests | A real clip over its budget |
| --- | --- | --- |
| 24, 25 | The H.264 encoder crashes while the tests write their own clip; the rest pass | `compress_failed` |
| 26, 27 | Pass | The encoder fails and leaves the transcoder waiting; `compress_failed` after 30 seconds |
| 28, 29 | All but those that compress a video. The only encoder gives a 1x1 surface, a known emulator bug | `compress_failed` |
| 30 | Pass | Compressed under its budget, sound included |

After each `compress_failed` the next call works.

The API 36 emulator compresses a real clip too, but only one without B-frames. Its `c2.goldfish.h264.decoder` returns
reordered frames out of order, and the call resolves with `compress_failed` and `Timestamps must be monotonically
increasing`. The `c2.android.avc.decoder` on the same emulator returns them in order.

On a slow host the video tests can fail while they write their own clip: Android gives up on an encoder that is fed
too slowly (`previous call to queue exceeded timeout` in logcat). Compiling the test app first avoids it:
`adb shell cmd package compile -m speed -f com.mediapicker.test`.

### iOS — simulator, iOS 26 and 27

Every test passes on an iPhone with iOS 26.5 and 27.2 and on an iPad with iOS 27.2, with no permission prompt
beyond the system camera alert.

- picking one photo and three, cropping after a pick, `includeBase64`/`includeExif`/`includeExtra`,
  `maxWidth`/`quality`
- `captureMedia` presenting the camera in photo mode, and the shutter leaving the promise unsettled rather
  than hanging
- video capture turned away by the media-type guard with `camera_unavailable` — the simulated camera reports
  no movie support, and without the guard the promise would never settle at all
- a captured photo becoming a file-backed `image/jpeg` asset at its true pixel size, with `fileSize` matching
  the bytes on disk
- a captured photo honouring `maxWidth`/`maxHeight`/`quality` through the same builder a gallery pick uses
- a captured recording copied out of the system temp file into the module's own directory, with duration in
  milliseconds and the track's real dimensions
- a captured photo with `cropping: true` reaching the cropper instead of resolving early, then resolving at
  exactly `cropWidth` × `cropHeight` with the `cropRect` it was cropped at
- `cannot_process_asset` when the camera returns no image, and when the recording cannot be read

### Expo — SDK 57 / RN 0.86

Installed from the packed npm tarball, not a symlink, so the published layout and the `files` allowlist are
part of the test. `expo prebuild` runs the config plugin and writes all three `Info.plist` keys (custom
overrides honoured), CocoaPods links the pod, and both platforms build. The merged Android manifest
namespaces the FileProvider to the app's own id and declares no camera or storage permission. Picking and
capturing a photo both work on an emulator; on the iOS simulator the module loads and round-trips.

On **Expo SDK 58 / RN 0.88** and a bare **RN 0.89** app, the packed tarball builds and loads on both platforms and
its calls resolve. No picker was opened there.

### Not verified anywhere

On iOS, that a real shutter calls the delegate at all — every line that runs after it is covered above, but
the camera hardware itself is not, and neither is video *recording*, since no simulator offers it. Both need
a physical device; `test8CaptureShutter` runs the full flow through **Use Photo** when one is attached.

## Releasing

`files` in `package.json` is an allowlist, so there is no `.npmignore`: only `src`, the built `lib`, the
native sources, the podspec and the Expo plugin are published. `src` has to ship because React Native's
codegen reads the TurboModule spec out of it when the consuming app builds. `prepare` runs `bob build`,
which npm invokes before packing, so a stale `lib` can't be published.

1. Merge to `main` and wait for every CI job to pass.
2. Set `version` in `package.json`, and in `CHANGELOG.md` replace `Unreleased` with the date and point the
   version's compare link at the new tag.
3. Point the README's GIFs at `main`. npm shows the README but not `docs/`, so relative image paths break
   on the package page. Once the GIFs are on `main` the absolute URLs work everywhere, so this only needs
   doing once:

   ```bash
   sed -i '' 's|src="docs/media/|src="https://raw.githubusercontent.com/Fahme94/react-native-media-picker-kit/main/docs/media/|' README.md
   ```

4. Pack, publish and tag:

   ```bash
   npm pack --dry-run   # 61 files, no build output, no example app, no GIFs
   npm publish
   git tag "v$(node -p "require('./package.json').version")" && git push --tags
   ```

From 1.0.0 the package follows [Semantic Versioning](https://semver.org/): renaming or removing an option,
a result field or an error code needs a major version. Adding one is a minor version.

The podspec takes its version from `package.json` and its tag from `v<version>`, so tagging that way is what
lets CocoaPods resolve a release.
