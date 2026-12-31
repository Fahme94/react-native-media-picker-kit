# react-native-media-picker-kit

Pick photos and videos in React Native — from the gallery **without asking for a single runtime permission**, straight from the camera, cropped, or compressed to a size your backend accepts — all in the same call. Built as a TurboModule for the New Architecture.

[![npm version](https://img.shields.io/npm/v/react-native-media-picker-kit.svg)](https://www.npmjs.com/package/react-native-media-picker-kit)
[![types](https://img.shields.io/npm/types/react-native-media-picker-kit.svg)](src/types.ts)
[![install size](https://img.shields.io/npm/unpacked-size/react-native-media-picker-kit.svg)](https://www.npmjs.com/package/react-native-media-picker-kit)
[![license](https://img.shields.io/npm/l/react-native-media-picker-kit.svg)](./LICENSE)
![platforms](https://img.shields.io/badge/platforms-iOS%20%7C%20Android-lightgrey)
![New Architecture](https://img.shields.io/badge/New%20Architecture-required-F0A93B)

## See it in action

<table>
  <tr>
    <td align="center"><img src="https://raw.githubusercontent.com/Fahme94/react-native-media-picker-kit/main/docs/media/pick-ios.gif" width="180" alt="Picking a photo" /><br />Pick</td>
    <td align="center"><img src="https://raw.githubusercontent.com/Fahme94/react-native-media-picker-kit/main/docs/media/multi-select-ios.gif" width="180" alt="Picking several photos" /><br />Pick several</td>
    <td align="center"><img src="https://raw.githubusercontent.com/Fahme94/react-native-media-picker-kit/main/docs/media/crop-ios.gif" width="180" alt="Cropping a photo" /><br />Crop</td>
    <td align="center"><img src="https://raw.githubusercontent.com/Fahme94/react-native-media-picker-kit/main/docs/media/camera-android.gif" width="180" alt="Taking a photo" /><br />Camera</td>
    <td align="center"><img src="https://raw.githubusercontent.com/Fahme94/react-native-media-picker-kit/main/docs/media/preselected-ios.gif" width="180" alt="Reopening with earlier picks ticked" /><br />Keep earlier picks</td>
  </tr>
</table>

Recorded from the [example app](example), which has a button for every option.

## Features

| Feature | iOS | Android | Guide |
|---|:---:|:---:|---|
| Pick photos, videos, or both, with **no runtime permission** | ✓ | ✓ | [Picking](docs/picking.md) |
| Pick several at once, in the order tapped | ✓ | ✓ | [Picking](docs/picking.md) |
| Take a photo | ✓ | ✓ | [Camera](docs/camera.md) |
| Record a video | ✓ | ✓ | [Camera](docs/camera.md) |
| Choose the front camera | ✓ | Hint<sup>1</sup> | [Camera](docs/camera.md#options) |
| Crop after a pick or a shot, no extra library | ✓ | ✓ | [Cropping](docs/cropping.md) |
| Resize and re-encode (`maxWidth`, `maxHeight`, `quality`, `forceJpg`) | ✓ | ✓ | [Picking](docs/picking.md#resize-and-re-encode-on-the-way-out) |
| Compress images and video to a file size<sup>2</sup> | ✓ | ✓ | [Compression](docs/compression.md) |
| Video compression progress and cancel | ✓ | ✓ | [Compression](docs/compression.md) |
| Progress while a video loads from the library (iCloud included) and converts to MP4 | ✓ | No | [Compression](docs/compression.md#before-compression-ios) |
| Reopen the gallery with earlier picks ticked | ✓ | Android 16<sup>3</sup> | [Keeping earlier picks selected](docs/preselection.md) |
| EXIF | Full | Common tags | [Metadata](docs/metadata.md#includeexif) |
| Base64 | ✓ | ✓ | [Metadata](docs/metadata.md#includebase64) |
| Every asset a real `file://`, never `content://`, with cleanup | ✓ | ✓ | [Temp files](docs/temp-files.md) |
| Expo config plugin | ✓ | Nothing to set | [Expo](docs/expo.md) |
| Typed, and **never throws**: a cancel is a result | ✓ | ✓ | [API reference](docs/api.md) |
| Save to the photo library | No | No | Not in 1.0 |

1. Android has no standard way to pick the lens, so the camera app may ignore it.
2. Nothing under 10 MB is compressed unless you lower `minimumFileSizeForCompress`.
3. Or any device whose photo picker has SDK extension R-15. Elsewhere the pick still works, without the
   earlier items ticked.

See the [changelog](CHANGELOG.md) for what changed between releases.

## Install

```sh
npm install react-native-media-picker-kit
# or: yarn add react-native-media-picker-kit

cd ios && pod install
```

Expo projects install and prebuild instead — the bundled config plugin writes the iOS keys for you:

```sh
npx expo install react-native-media-picker-kit
npx expo prebuild
```

### Supported versions

| | Minimum | Tested on |
|---|---|---|
| React Native | 0.79, New Architecture on (`newArchEnabled=true`) | 0.79 (example app, CI), 0.86, 0.88, 0.89 |
| Expo | SDK 53, development build | SDK 57, 58 |
| iOS | 15.1 | iOS 18, 26 and 27 simulators |
| Android | `minSdkVersion` 24 | API 24 to 31, 34 (CI) and 36 emulators |

There is no legacy-architecture fallback, and Expo Go cannot load it. See [Expo](docs/expo.md).
[`preselected`](docs/preselection.md) is the one feature that depends on the OS version: it shows ticks
only where the system picker supports them.

## Quick start

```ts
import { pickMedia, MediaType } from "react-native-media-picker-kit"

const result = await pickMedia({
  mediaType: MediaType.photo,
})

if (result.didCancel) return
if (result.errorCode) {
  console.warn(result.errorMessage)
  return
}

const [asset] = result.assets
console.log(asset.uri) // file:///.../photo.jpg
```

That is the whole setup. No permission request, no `Info.plist` key, no manifest entry — the system
picker runs out of process and hands back only what the user chose. Nothing ever throws: a cancel is
a result, not an error.

### Send it to your backend

Every asset is a real file with the three fields `FormData` wants:

```ts
const body = new FormData()
body.append("file", {
  uri: asset.uri,
  name: asset.fileName,
  type: asset.type,
} as any)

await fetch("https://api.example.com/upload", { method: "POST", body })
```

## Comparison

The option and result shapes are a merge of the two libraries most people reach for, with the inconsistencies between them resolved.

|                       | react-native-media-picker-kit                                   | react-native-image-picker                                       | react-native-image-crop-picker                                                    |
| --------------------- | --------------------------------------------------------------- | --------------------------------------------------------------- | --------------------------------------------------------------------------------- |
| Cropping              | Built in — `cropping: true` on a pick or a capture              | Not supported                                                   | Built in                                                                          |
| Cancelling            | Resolves with `didCancel: true`                                 | Resolves with `didCancel: true`                                 | **Rejects** — every call site needs a `catch` that string-matches the cancel code |
| Android gallery video | Real `file://` copied into app cache                            | Read-only `content://` URI, which breaks uploads and `fs` calls | Real file                                                                         |
| `duration` units      | Milliseconds on both platforms                                  | Seconds                                                         | Milliseconds                                                                      |
| Asset field names     | One shape everywhere — `uri` / `fileName` / `fileSize` / `type` | `uri` / `fileName` / `fileSize` / `type`                        | `path` / `filename` / `size` / `mime`                                             |
| Extra Android setup   | None                                                            | None                                                            | Add the JitPack repo to your root `build.gradle` for uCrop                        |
| Architecture          | New Architecture only (TurboModule)                             | Both, with a legacy fallback                                    | Both                                                                              |

Reflects the behaviour these libraries document and that this package was built to reconcile — verify against their current releases before relying on a row.

Coming from react-native-image-crop-picker? The [migration guide](docs/migrating-from-image-crop-picker.md) maps every function, option and result field.

## Documentation

- [**API reference**](docs/api.md): every option, the `Asset` shape, error codes, and all eight exports.
- [Picking](docs/picking.md): one or many, photos and video, resizing, and what comes back.
- [Camera](docs/camera.md): photos, video, the front camera, and the one permission iOS needs.
- [Cropping](docs/cropping.md): sizing, free-form vs aspect-locked, and what the cropper can't do.
- [Compression](docs/compression.md): target file sizes for images and video, and what it costs.
- [Keeping earlier picks selected](docs/preselection.md): `preselected`, `deselected`, and what each platform can show.
- [Metadata](docs/metadata.md): EXIF, base64, and the extra fields.
- [Permissions](docs/permissions.md): why the gallery needs none, and the one camera key that isn't optional.
- [Expo](docs/expo.md): the bundled config plugin and development builds.
- [Temp files](docs/temp-files.md): where assets live and how to clean them up.
- [Migrating from react-native-image-crop-picker](docs/migrating-from-image-crop-picker.md): the function, option and result renames, and what to remove afterwards.
- [Troubleshooting](docs/troubleshooting.md): autolinking, older Android, and the Xcode `fmt` build failure.
- [Example app](example): a runnable project with a button per option.
- [Changelog](CHANGELOG.md): what changed in each release.
- [Contributing](CONTRIBUTING.md): code layout, running the tests, and releasing.

[Report a bug](https://github.com/Fahme94/react-native-media-picker-kit/issues)

## License

MIT © [Ahmed Fahmy](https://github.com/Fahme94)
