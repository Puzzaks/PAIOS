package page.puzzak.geminilocal.model

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.InputStream
import page.puzzak.geminilocal.PaiosModelHelper

typealias CropRect = PaiosModelHelper.CropRect

/**
 * Stateless bitmap decoding, EXIF orientation normalization, downsampling, and inset crop math.
 * Safe to call from any background thread; intermediate bitmaps are recycled when scaled or rotated.
 */
object PaiosBitmapDecoder {
    const val MAX_SAFE_IMAGE_DIMENSION = 2048

    /** Computes the largest power-of-two `inSampleSize` keeping the longest dimension at or above [maxDim]. */
    fun computeSampleSize(outWidth: Int, outHeight: Int, maxDim: Int): Int {
        if (outWidth <= 0 || outHeight <= 0 || maxDim <= 0) return 1
        var sampleSize = 1
        val longest = maxOf(outWidth, outHeight)
        while (longest / (sampleSize * 2) >= maxDim) {
            sampleSize *= 2
        }
        return sampleSize
    }

    private fun resolveEffectiveMaxDim(maxDim: Int, downsample: Boolean): Int {
        return if (downsample && maxDim > 0) {
            minOf(maxDim, MAX_SAFE_IMAGE_DIMENSION)
        } else {
            MAX_SAFE_IMAGE_DIMENSION
        }
    }

    /** Applies EXIF rotation/flip transforms and recycles the source [bitmap] if a new instance is created. */
    private fun applyExifOrientation(bitmap: Bitmap?, orientation: Int): Bitmap? {
        if (bitmap == null) return null
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.preScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.preScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.preScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.preScale(-1f, 1f)
            }
            else -> return bitmap
        }
        val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        if (rotated !== bitmap && !bitmap.isRecycled) {
            bitmap.recycle()
        }
        return rotated
    }

    /** Scales [raw] down to [effectiveMaxDim] (if exceeded), applies EXIF orientation, and recycles intermediates. */
    private fun finalizeSampledBitmap(
        raw: Bitmap?,
        effectiveMaxDim: Int,
        exifOrientation: Int = ExifInterface.ORIENTATION_NORMAL
    ): Bitmap? {
        if (raw == null) return null
        val scaled = if (effectiveMaxDim > 0 && (raw.width > effectiveMaxDim || raw.height > effectiveMaxDim)) {
            val scale = effectiveMaxDim.toFloat() / maxOf(raw.width, raw.height).toFloat()
            val newW = (raw.width * scale).toInt().coerceAtLeast(1)
            val newH = (raw.height * scale).toInt().coerceAtLeast(1)
            val resized = Bitmap.createScaledBitmap(raw, newW, newH, true)
            if (resized !== raw && !raw.isRecycled) {
                raw.recycle()
            }
            resized
        } else {
            raw
        }
        return applyExifOrientation(scaled, exifOrientation)
    }

    /** Decodes and downsamples a bitmap from a reopenable stream supplier with EXIF orientation applied. */
    fun decodeSampledBitmapFromStream(
        openStream: () -> InputStream?,
        maxDim: Int = 768,
        downsample: Boolean = true
    ): Bitmap? {
        val effectiveMaxDim = resolveEffectiveMaxDim(maxDim, downsample)
        val orientation = runCatching {
            openStream()?.use { stream ->
                ExifInterface(stream).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL
                )
            } ?: ExifInterface.ORIENTATION_NORMAL
        }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)

        var sampleSize = 1
        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        openStream()?.use { stream ->
            BitmapFactory.decodeStream(stream, null, boundsOpts)
        }
        if (boundsOpts.outWidth > 0 && boundsOpts.outHeight > 0) {
            sampleSize = computeSampleSize(boundsOpts.outWidth, boundsOpts.outHeight, effectiveMaxDim)
        }
        val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
        val raw = openStream()?.use { stream ->
            BitmapFactory.decodeStream(stream, null, decodeOpts)
        }
        return finalizeSampledBitmap(raw, effectiveMaxDim, orientation)
    }

    /** Decodes and downsamples a bitmap from raw image [bytes] with EXIF orientation applied. */
    fun decodeSampledBitmapFromBytes(
        bytes: ByteArray,
        maxDim: Int = 768,
        downsample: Boolean = true
    ): Bitmap? {
        if (bytes.isEmpty()) return null
        val effectiveMaxDim = resolveEffectiveMaxDim(maxDim, downsample)
        val orientation = runCatching {
            ByteArrayInputStream(bytes).use { stream ->
                ExifInterface(stream).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL
                )
            }
        }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)

        var sampleSize = 1
        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, boundsOpts)
        if (boundsOpts.outWidth > 0 && boundsOpts.outHeight > 0) {
            sampleSize = computeSampleSize(boundsOpts.outWidth, boundsOpts.outHeight, effectiveMaxDim)
        }
        val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
        val raw = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, decodeOpts)
        return finalizeSampledBitmap(raw, effectiveMaxDim, orientation)
    }

    /** Decodes and downsamples a bitmap from a file [path] with EXIF orientation applied. */
    fun decodeSampledBitmapFromFile(
        path: String,
        maxDim: Int = 768,
        downsample: Boolean = true
    ): Bitmap? {
        if (path.isBlank()) return null
        val effectiveMaxDim = resolveEffectiveMaxDim(maxDim, downsample)
        val orientation = runCatching {
            ExifInterface(path).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL
            )
        }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)

        var sampleSize = 1
        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, boundsOpts)
        if (boundsOpts.outWidth > 0 && boundsOpts.outHeight > 0) {
            sampleSize = computeSampleSize(boundsOpts.outWidth, boundsOpts.outHeight, effectiveMaxDim)
        }
        val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
        val raw = BitmapFactory.decodeFile(path, decodeOpts)
        return finalizeSampledBitmap(raw, effectiveMaxDim, orientation)
    }

    /** Maps display-space system bar insets into bitmap pixel coordinates, returning null if nothing to crop or too small. */
    fun computeInsetCropRect(
        bitmapWidth: Int,
        bitmapHeight: Int,
        insetLeft: Int,
        insetTop: Int,
        insetRight: Int,
        insetBottom: Int,
        boundsWidth: Int = bitmapWidth,
        boundsHeight: Int = bitmapHeight,
        minRemainingPx: Int = 64
    ): CropRect? {
        if (bitmapWidth <= 0 || bitmapHeight <= 0) return null
        val scaleX = if (boundsWidth > 0) bitmapWidth.toFloat() / boundsWidth.toFloat() else 1f
        val scaleY = if (boundsHeight > 0) bitmapHeight.toFloat() / boundsHeight.toFloat() else 1f
        val left = (insetLeft * scaleX).toInt().coerceIn(0, bitmapWidth)
        val top = (insetTop * scaleY).toInt().coerceIn(0, bitmapHeight)
        val right = (insetRight * scaleX).toInt().coerceIn(0, bitmapWidth)
        val bottom = (insetBottom * scaleY).toInt().coerceIn(0, bitmapHeight)
        if (left == 0 && top == 0 && right == 0 && bottom == 0) return null
        val cropW = bitmapWidth - left - right
        val cropH = bitmapHeight - top - bottom
        if (cropW < minRemainingPx || cropH < minRemainingPx) return null
        return CropRect(left = left, top = top, width = cropW, height = cropH)
    }
}
