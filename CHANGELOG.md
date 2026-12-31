# Changelog

All notable changes to this package. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and from 1.0.0 the package follows [Semantic Versioning](https://semver.org/): option names, result fields
and error codes only change in a major version.

## [1.1.0] - 2027-01-01

### Added

- `cropperTheme: 'dark'` for a black crop screen on Android in both light and dark mode, where
  `cropperActiveWidgetColor` also tints the confirm label, the crop corners and the spinner. The default,
  `'system'`, keeps the existing screen. See [Dark crop screen](docs/cropping.md#dark-crop-screen).
  ([#3](https://github.com/Fahme94/react-native-media-picker-kit/issues/3))

### Fixed

- Android: the rotate and flip icons were invisible on the crop screen by default, because
  `cropperActiveWidgetColor` and `cropperToolbarColor` were both `'#424242'`. The first is now `'#FFFFFF'`.
  ([#3](https://github.com/Fahme94/react-native-media-picker-kit/issues/3))
- Android 15+: the status bar icons were white on the default crop screen's white background, in light and dark
  mode alike. They are now dark.
  ([#9](https://github.com/Fahme94/react-native-media-picker-kit/issues/9))
- iOS: closing the crop screen left the screen under it blank when that screen was a sheet, such as
  `presentation: 'modal'` in React Navigation. The crop screen now slides up and down instead of cross-fading.
  ([#4](https://github.com/Fahme94/react-native-media-picker-kit/issues/4))
- iOS: swiping the gallery down to close it left the promise pending, and every later call resolved with
  `picker_busy` until the app was restarted. The swipe is now a cancel, like the Cancel button.
  ([#7](https://github.com/Fahme94/react-native-media-picker-kit/issues/7))
- iOS: closing the screen under an open gallery, camera or cropper, such as a React Native `Modal` that the
  picker was opened from, left the module stuck on `picker_busy` in the same way. The call now resolves as a
  cancel. See [Opening the picker from a modal](docs/troubleshooting.md#ios-the-picker-closes-as-soon-as-it-opens).
  ([#8](https://github.com/Fahme94/react-native-media-picker-kit/issues/8))
- iOS: `cropping: true` with `writeTempFile: false` closed the app on a gallery pick.
- Android: a photo too large for the memory the app is given closed the app. The call now resolves with an error.
- Android: when the phone's video encoder failed part-way through a clip, the promise could stay pending and every
  later call resolved with `picker_busy` until the app was restarted. The call now resolves with `compress_failed`
  after 30 seconds without progress.
- Android 12+: a very detailed clip could fail with `compress_failed` on a budget it had room for. The system keeps
  an encoder above a minimum quality, so a lower bitrate alone did not shrink the clip. Up to four passes now run
  instead of two, each with a smaller frame.
- iOS: `width` and `height` of a portrait photo were swapped, on a shot and on a pick that kept its EXIF rotation.
- iOS: with `cropping: true`, a gallery pick was compressed to `maxImageFileSize` before the crop screen as well
  as after it, so the user cropped a degraded photo. The result could also carry a `compressionSkipped` that was
  about the photo before the crop.
- Android: a crop that failed resolved as a cancel. It is now `crop_failed`, and `cropImage` on a file that is
  missing or not an image is `cannot_process_asset`, as on iOS.
- `compressMedia` deleted the file it was given when that was an asset from an earlier pick.
- `cropRect` is measured on the photo as it was picked, upright, on both platforms. Android measured a portrait
  photo on its unrotated pixels, and iOS measured on the photo as turned in the crop screen.
- Android: mirrored photos (EXIF orientations 2, 4, 5 and 7) came out mirrored or on their side when re-encoded.
- Android: transparent areas turned black when a PNG was converted to JPEG. They are white, as on iOS.
- Android: a `selectionLimit` above 100 failed to open the photo picker. It is now capped at 100.
- Android: `fileName`, `uri` and `type` did not match the file for a GIF (named `.jpg`), a HEIC with
  `forceJpg: false` (named `.jpg`), and a WebP or HEIC resized with `forceJpg: false` (typed as the original).
- Android 7: a picked `.mov` was renamed `.qt`.
- Android: `cropImage`, `compressMedia` and `cleanTempFiles` did not find a file given as a percent-encoded URI.
  iOS did not find one given as an unencoded URI with a `%` in it.
- iOS: GIFs are left alone, as documented and as on Android. They were converted to a still JPEG.
- iOS: a PNG resized with `forceJpg: false` stays a PNG, as on Android.
- A picked file that is not a readable image resolves with `cannot_process_asset` instead of an asset without a
  size, unless `forceJpg` is `false`. An empty file always does, a video included.
- `cropImage` checks its options like every other call, so `quality: 5` is `invalid_options`.
- The copy a photo was cropped from is removed after the crop, and after a cancelled one.

## [1.0.2] - 2026-12-21

### Fixed

- iOS: with `cropping: true`, the cropper was presented while the camera or library was still closing. It
  could be dropped, leaving the promise unsettled, or show as a blank, frozen screen. The cropper now waits
  for that dismissal to finish.
- Android: the module did not compile on newer React Native versions (0.88 among them), where
  `ReactContextBaseJavaModule` is Kotlin and `currentActivity` no longer resolves. It now reads the activity from
  `reactApplicationContext`, which works from 0.79 on.
- The README's GIFs did not show on the npm page. They now load from the repository.

## [1.0.1] - 2026-10-30

Documentation and package metadata only. No code changes.

### Added

- A [migration guide from react-native-image-crop-picker](docs/migrating-from-image-crop-picker.md) that maps
  every function, option and result field.

### Fixed

- The npm page, the podspec and the docs linked to the repository's old name. They now point at
  `Fahme94/react-native-media-picker-kit`.

## [1.0.0] - 2026-10-14

The API is now stable. Nothing a caller uses changes from 0.2.2 apart from the one removal below.

### Removed

- `no_library_permission` from `ErrorCode`. No platform ever returned it: the gallery needs no permission,
  `includeExtra` included. Code that only compared against it can drop the branch.

### Fixed

- Several photos picked at once on iOS now come back in the order the user tapped them, not the order they
  finished loading.
- Android: several photos picked at once come back in the order the user tapped them on every photo picker
  that supports ordered selection (SDK extension R-12), not only on the ones that kept that order by default.
- A second call made while a picker is still settling can no longer resolve the first call's promise, on
  either platform.
- `cleanTempFiles(path)` refuses any path outside the module's own temp directory, including one that
  reaches it through `..` or a symlink.
- Android: a picked `.mov` keeps its `.mov` extension instead of being renamed `.mp4`.
- Android: image compression tries the lowest JPEG quality first, so an image that cannot meet its budget
  fails fast instead of after a full quality search.
- The `expo` peer dependency now asks for SDK 53 or later, the first on React Native 0.79. It said 50.

### Changed

- iOS: videos come back as MP4 (`video/mp4`, `.mp4`), picked or recorded. The camera and most library
  clips are QuickTime `.mov`, which was handed over untouched whenever no transcode ran, and many upload
  services refuse it. The clip is rewrapped without re-encoding, so quality and size stay the same; one
  whose tracks an MP4 cannot hold is still returned as it was. `compressMedia` is unchanged.
- The native code on both platforms is split into one file per job (picker, camera, cropper, image and
  video processing, files, results). See [Code layout](CONTRIBUTING.md#code-layout).

### Added

- `addProcessProgressListener`: progress for the steps before compression on iOS, copying a picked video
  out of the photo library (`stage: 'loading'`, iCloud download included) and rewrapping it as MP4
  (`stage: 'converting'`). See [Progress](docs/compression.md#before-compression-ios).
- Supported versions table in the README, and a guide per feature under `docs/`, with recordings.
- CI on every pull request: lint, type check and JS tests, then the native test suites on an Android
  emulator and an iOS simulator.

## [0.2.2] - 2026-10-12

### Added

- `preselected`: reopen the gallery with earlier picks still ticked. Picks the user unticks come back in
  the new `deselected` field, which every result now carries. See [Keeping earlier picks selected](docs/preselection.md).
- `MediaType`, `CameraType` and `VideoQuality` constants, so `MediaType.photo` can be written instead of
  `'photo'`. The string values still work.

## [0.2.1] - 2026-09-27

### Fixed

- Android: resizing a photo taken in portrait used the stored, unrotated size, so `maxWidth` and
  `maxHeight` were applied to the wrong edges.

## [0.2.0] - 2026-09-21

### Added

- `addCompressProgressListener` and `cancelCompression` for video compression. A cancelled asset comes
  back uncompressed with `compressionSkipped: 'cancelled'`.
- `minimumFileSizeForCompress`, which defaults to 10 MB.

### Changed

- Files under 10 MB are no longer compressed, whatever `maxImageFileSize` or `maxVideoFileSize` says, and
  come back with `compressionSkipped: 'below_minimum'`. Set `minimumFileSizeForCompress: 0` for the
  0.1.1 behaviour.

## [0.1.1] - 2026-09-15

### Added

- `compressMedia`, and the `maxImageFileSize` and `maxVideoFileSize` options on every call, to bring a
  file under a byte budget.

### Fixed

- Android: the FileProvider uses its own class, so it no longer clashes with another library's provider
  in the same app.

## [0.1.0] - 2026-09-12

First release: `pickMedia`, `captureMedia`, `cropImage` and `cleanTempFiles`, with the Expo config plugin.

[1.1.0]: https://github.com/Fahme94/react-native-media-picker-kit/compare/v1.0.2...v1.1.0
[1.0.2]: https://github.com/Fahme94/react-native-media-picker-kit/compare/v1.0.1...v1.0.2
[1.0.1]: https://github.com/Fahme94/react-native-media-picker-kit/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/Fahme94/react-native-media-picker-kit/compare/v0.2.2...v1.0.0
[0.2.2]: https://github.com/Fahme94/react-native-media-picker-kit/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/Fahme94/react-native-media-picker-kit/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/Fahme94/react-native-media-picker-kit/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/Fahme94/react-native-media-picker-kit/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/Fahme94/react-native-media-picker-kit/releases/tag/v0.1.0
