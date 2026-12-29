@file:Suppress("DEPRECATION")

package com.mediapicker

import com.canhub.cropper.CropImageActivity

/**
 * The crop screen for `cropperTheme: 'dark'`. A theme can only be set per
 * activity in the manifest, and the colours in CropImageOptions do not reach
 * what the theme draws: the window behind the photo and the overflow menu.
 */
internal class DarkCropImageActivity : CropImageActivity()
