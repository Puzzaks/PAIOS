package page.puzzak.geminilocal.overlay

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Base64
import android.util.Log
import android.view.WindowInsets
import java.io.File
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import page.puzzak.geminilocal.*

/**
 * Manages System Assist screenshot/screen-text context, TTL expiration, EXIF-aware bitmap
 * decoding, and private-path security guards for `MeshOverlayActivity`.
 */
class OverlayAssistContextStore(
    private val activity: Activity,
    private val activityScope: CoroutineScope,
    private val state: OverlayState,
    private val translations: OverlayTranslations,
    private val themeAndPrefs: OverlayThemeAndPrefs,
    private val onUpdateContextBadge: () -> Unit,
    private val onDiscoverLiveMeshContext: (String) -> Unit
) {
    companion object {
        private const val TAG = "MeshOverlayActivity"
        const val MAX_DOWNSAMPLE_DIMENSION = 768
        const val ASSIST_CACHE_TTL_MS = 1500L
        const val SCREEN_CONTEXT_TTL_TURNS = PaiosModelHelper.SCREEN_CONTEXT_TTL_TURNS
    }

    /** Snapshot of the currently available screen context (screenshot, assist text, mesh text) for `inspect_screen`. */
    data class ScreenInspectSnapshot(
        val bitmap: Bitmap?,
        val assistText: String?,
        val meshText: String?,
        val callerName: String,
        val cachedSummary: String?
    )

    var pendingScreenBitmap: Bitmap? = null
    var pendingScreenAssistText: String? = null
    var pendingScreenMeshText: String? = null
    var pendingScreenCallerName: String = ""
    var pendingScreenTurnsRemaining: Int = 0
    var pendingScreenAnalyzedSummary: String? = null

    @Volatile
    var activeInspectScreenBitmap: Bitmap? = null

    fun isSystemAssistScreenshotEnabled(): Boolean {
        return try {
            Settings.Secure.getInt(activity.contentResolver, "assist_screenshot_enabled", 1) == 1
        } catch (_: Exception) {
            true
        }
    }

    fun isSystemAssistStructureEnabled(): Boolean {
        return try {
            Settings.Secure.getInt(activity.contentResolver, "assist_structure_enabled", 1) == 1
        } catch (_: Exception) {
            true
        }
    }

    /**
     * Checks for cached System Assist data (1500ms TTL, consumed once) when launching interactive mode.
     */
    fun consumeInitialCachedAssistContext() {
        val now = System.currentTimeMillis()
        if (now - MeshOverlayActivity.latestAssistTimestampMs <= ASSIST_CACHE_TTL_MS) {
            MeshOverlayActivity.latestAssistBitmap?.let { bmp ->
                if (isSystemAssistScreenshotEnabled()) {
                    onSystemAssistScreenshotAvailable(bmp)
                }
                MeshOverlayActivity.latestAssistBitmap = null
            }
            val cachedText = MeshOverlayActivity.latestAssistScreenText
            val cachedPkg = MeshOverlayActivity.latestAssistCallerPkg
            if (!cachedText.isNullOrBlank()) {
                onSystemAssistContextAvailable(cachedPkg ?: "", cachedText)
                MeshOverlayActivity.latestAssistScreenText = null
            }
        } else {
            MeshOverlayActivity.latestAssistBitmap = null
            MeshOverlayActivity.latestAssistScreenText = null
            MeshOverlayActivity.latestAssistCallerPkg = null
        }
    }

    /**
     * Called when `PaiosVoiceInteractionSession` receives a system screenshot from the OS.
     * Strips system status bar, navigation bar, and display cutout insets, then scales and
     * converts the bitmap on `Dispatchers.IO` so the UI thread never drops frames.
     */
    fun onSystemAssistScreenshotAvailable(bitmap: Bitmap) {
        if (!state.isInteractiveMode ||
            themeAndPrefs.isLocalGgufBackendActive() ||
            !isSystemAssistScreenshotEnabled() ||
            state.rawCallerPackage.equals(activity.packageName, ignoreCase = true)
        ) {
            return
        }
        state.downsampleSetting = themeAndPrefs.resolveDownsampleSetting()
        val windowMetrics = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                activity.windowManager.currentWindowMetrics
            } catch (_: Exception) {
                null
            }
        } else {
            null
        }
        val boundsW = windowMetrics?.bounds?.width() ?: 0
        val boundsH = windowMetrics?.bounds?.height() ?: 0
        val sysInsets = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && windowMetrics != null) {
            windowMetrics.windowInsets.getInsetsIgnoringVisibility(
                WindowInsets.Type.statusBars() or
                    WindowInsets.Type.navigationBars() or
                    WindowInsets.Type.displayCutout()
            )
        } else {
            null
        }
        val insetLeft = sysInsets?.left ?: 0
        val insetTop = sysInsets?.top ?: 0
        val insetRight = sysInsets?.right ?: 0
        val insetBottom = sysInsets?.bottom ?: 0

        activityScope.launch {
            val processed = withContext(Dispatchers.IO) {
                try {
                    val softBmp = if ((Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            bitmap.config == Bitmap.Config.HARDWARE) ||
                        bitmap.config != Bitmap.Config.ARGB_8888
                    ) {
                        bitmap.copy(Bitmap.Config.ARGB_8888, false) ?: bitmap
                    } else {
                        bitmap
                    }
                    val cropRect = PaiosModelHelper.computeInsetCropRect(
                        bitmapWidth = softBmp.width,
                        bitmapHeight = softBmp.height,
                        insetLeft = insetLeft,
                        insetTop = insetTop,
                        insetRight = insetRight,
                        insetBottom = insetBottom,
                        boundsWidth = boundsW,
                        boundsHeight = boundsH
                    )
                    val croppedBmp = if (cropRect != null) {
                        Bitmap.createBitmap(
                            softBmp,
                            cropRect.left,
                            cropRect.top,
                            cropRect.width,
                            cropRect.height
                        )
                    } else {
                        softBmp
                    }
                    val finalBmp = if (state.downsampleSetting &&
                        (croppedBmp.width > MAX_DOWNSAMPLE_DIMENSION || croppedBmp.height > MAX_DOWNSAMPLE_DIMENSION)
                    ) {
                        val scale = MAX_DOWNSAMPLE_DIMENSION.toFloat() / maxOf(croppedBmp.width, croppedBmp.height).toFloat()
                        Bitmap.createScaledBitmap(
                            croppedBmp,
                            (croppedBmp.width * scale).toInt().coerceAtLeast(1),
                            (croppedBmp.height * scale).toInt().coerceAtLeast(1),
                            true
                        )
                    } else {
                        croppedBmp
                    }
                    if (croppedBmp !== softBmp && softBmp !== bitmap && !softBmp.isRecycled) {
                        runCatching { softBmp.recycle() }
                    }
                    if (finalBmp !== croppedBmp && croppedBmp !== bitmap && !croppedBmp.isRecycled) {
                        runCatching { croppedBmp.recycle() }
                    }
                    finalBmp
                } catch (e: Exception) {
                    Log.w(TAG, "Error scaling assist screenshot: ${e.message}")
                    bitmap
                }
            }
            withContext(Dispatchers.Main) {
                val isSelfCaller = state.rawCallerPackage.equals(activity.packageName, ignoreCase = true)
                if (state.isInteractiveMode && !state.isDismissing && !isSelfCaller && isSystemAssistScreenshotEnabled()) {
                    replacePendingScreenBitmap(processed)
                    if (state.callerName.isNotBlank()) {
                        pendingScreenCallerName = state.callerName
                    }
                    pendingScreenAnalyzedSummary = null
                    pendingScreenTurnsRemaining = SCREEN_CONTEXT_TTL_TURNS
                    onUpdateContextBadge()
                } else if (processed !== bitmap && processed !== MeshOverlayActivity.latestAssistBitmap) {
                    recycleBitmapSafely(processed)
                }
            }
        }
    }

    /**
     * Called when `PaiosVoiceInteractionSession` extracts text from the foreground screen's `AssistStructure`.
     */
    fun onSystemAssistContextAvailable(callerPkg: String, screenText: String) {
        if (!state.isInteractiveMode) return
        val structureEnabled = isSystemAssistStructureEnabled()
        val defaultAssist = translations.tr("assistant_context_default")
        if (callerPkg.isNotBlank() && callerPkg != "Screen") {
            if (state.rawCallerPackage.isBlank()) {
                state.rawCallerPackage = callerPkg
                onDiscoverLiveMeshContext(callerPkg)
            }
            if (state.callerName == defaultAssist) {
                state.callerName = translations.formatShortCaller(callerPkg)
            }
        }
        val isSelfCaller = state.rawCallerPackage.equals(activity.packageName, ignoreCase = true)
        if (isSelfCaller) {
            clearPendingScreenContext(recycleBitmap = true)
        } else if (structureEnabled && screenText.isNotBlank()) {
            pendingScreenAssistText = screenText
            if (state.callerName.isNotBlank()) {
                pendingScreenCallerName = state.callerName
            }
            pendingScreenAnalyzedSummary = null
            pendingScreenTurnsRemaining = SCREEN_CONTEXT_TTL_TURNS
        }
        onUpdateContextBadge()
    }

    fun hasAnyPendingScreenContent(): Boolean {
        return pendingScreenBitmap != null ||
            !pendingScreenAssistText.isNullOrBlank() ||
            !pendingScreenMeshText.isNullOrBlank()
    }

    fun hasActivePendingScreenContext(): Boolean {
        return pendingScreenTurnsRemaining > 0 && hasAnyPendingScreenContent()
    }

    /** Recycles [bitmap] only if it is no longer referenced by any active overlay session, attachment, or assist cache slot. */
    fun recycleBitmapSafely(bitmap: Bitmap?) {
        if (bitmap == null) return
        if (bitmap === activeInspectScreenBitmap ||
            bitmap === pendingScreenBitmap ||
            state.activeSessionBitmaps.contains(bitmap) ||
            bitmap === state.currentBitmap ||
            bitmap === MeshOverlayActivity.latestAssistBitmap ||
            state.userBitmaps.contains(bitmap) ||
            state.attachedBitmaps.contains(bitmap)
        ) {
            return
        }
        if (!bitmap.isRecycled) {
            runCatching { bitmap.recycle() }
        }
    }

    /** Replaces [pendingScreenBitmap] and safely recycles the previous bitmap if unreferenced. */
    fun replacePendingScreenBitmap(newBitmap: Bitmap?) {
        val oldBitmap = pendingScreenBitmap
        pendingScreenBitmap = newBitmap
        if (oldBitmap !== newBitmap) {
            recycleBitmapSafely(oldBitmap)
        }
    }

    /** Clears all pending screen-context fields and optionally recycles [pendingScreenBitmap]. */
    fun clearPendingScreenContext(recycleBitmap: Boolean = true) {
        val oldBitmap = pendingScreenBitmap
        pendingScreenBitmap = null
        pendingScreenAssistText = null
        pendingScreenMeshText = null
        pendingScreenCallerName = ""
        pendingScreenTurnsRemaining = 0
        pendingScreenAnalyzedSummary = null
        if (recycleBitmap) {
            recycleBitmapSafely(oldBitmap)
        }
    }

    /** Decrements the screen-context TTL once for [turnId] and clears/updates the badge when expired. */
    fun consumePendingScreenTurnIfNeeded(turnId: Long) {
        if (state.activeTurnIdPendingTtlConsume != turnId) return
        state.activeTurnIdPendingTtlConsume = -1L
        val nextState = PaiosModelHelper.consumeScreenContextTurn(
            turnsRemaining = pendingScreenTurnsRemaining,
            hasContent = hasAnyPendingScreenContent()
        )
        pendingScreenTurnsRemaining = nextState.nextTurnsRemaining
        if (nextState.shouldExpire) {
            clearPendingScreenContext(recycleBitmap = true)
            onUpdateContextBadge()
        }
    }

    /** Captures an immutable snapshot of active pending screen context and pins its bitmap against premature recycling. */
    fun captureScreenInspectSnapshot(): ScreenInspectSnapshot? {
        if (pendingScreenTurnsRemaining <= 0 || !hasAnyPendingScreenContent()) {
            return null
        }
        val bmp = pendingScreenBitmap?.takeUnless { it.isRecycled }
        if (bmp != null) {
            activeInspectScreenBitmap = bmp
        }
        return ScreenInspectSnapshot(
            bitmap = bmp,
            assistText = pendingScreenAssistText,
            meshText = pendingScreenMeshText,
            callerName = pendingScreenCallerName.ifBlank { state.callerName },
            cachedSummary = pendingScreenAnalyzedSummary
        )
    }

    fun cleanupPendingCameraFile() {
        state.pendingCameraPhotoFile?.let { file ->
            try {
                if (file.exists()) file.delete()
            } catch (_: Exception) {}
        }
        state.pendingCameraPhotoFile = null
    }

    /** Applies EXIF rotation/flip transforms to [bitmap], recycling the source if a new bitmap is allocated. */
    private fun applyExifOrientation(bitmap: Bitmap, exif: ExifInterface?): Bitmap {
        if (exif == null) return bitmap
        val orientation = exif.getAttributeInt(
            ExifInterface.TAG_ORIENTATION,
            ExifInterface.ORIENTATION_NORMAL
        )
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.postScale(-1f, 1f)
            }
            else -> return bitmap
        }
        return try {
            val transformed = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
            if (transformed !== bitmap) {
                bitmap.recycle()
            }
            transformed
        } catch (e: Exception) {
            Log.w(TAG, "EXIF orientation transform failed: ${e.message}")
            bitmap
        }
    }

    /**
     * Checks whether a filesystem path targets PAIOS's private app storage or chat image directories.
     */
    fun isPrivateAppStoragePath(rawPath: String): Boolean {
        val normalized = try {
            File(rawPath).canonicalPath
        } catch (_: Exception) {
            rawPath
        }.replace('\\', '/')
        val lower = normalized.lowercase(Locale.ROOT)
        val pkgLower = activity.packageName.lowercase(Locale.ROOT)
        val privateRoots = listOfNotNull(
            runCatching { activity.filesDir.canonicalPath }.getOrNull(),
            runCatching { activity.cacheDir.canonicalPath }.getOrNull(),
            runCatching { activity.applicationInfo.dataDir }.getOrNull(),
            "/data/data/${activity.packageName}",
            "/data/user/0/${activity.packageName}"
        ).map { it.replace('\\', '/').lowercase(Locale.ROOT) }
        if (privateRoots.any { root -> lower == root || lower.startsWith("$root/") }) {
            return true
        }
        if (lower.startsWith("/data/data/") || lower.startsWith("/data/user/")) {
            return true
        }
        return lower.contains("/$pkgLower/") || lower.contains("/chat_images")
    }

    /**
     * Checks whether an internal camera photo file is strictly inside PAIOS's own cache directory.
     */
    fun isOwnedInternalCacheFile(rawPath: String): Boolean {
        return try {
            val fileCanonical = File(rawPath).canonicalPath
            val cacheCanonical = activity.cacheDir.canonicalPath
            fileCanonical.startsWith("$cacheCanonical${File.separator}")
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Decodes a Bitmap from [imageUriStr] or [imageBase64] with EXIF orientation correction
     * and optionally downsamples so the longest edge is at most [MAX_DOWNSAMPLE_DIMENSION] (768px).
     *
     * Security: External/intent URIs are strictly restricted to `content://` URIs outside PAIOS's
     * own private storage/FileProvider to prevent confused-deputy local file reads. Bare filesystem
     * paths are only permitted when [allowInternalFile] is explicitly `true` for PAIOS-owned camera
     * cache files.
     */
    fun decodeVisualBitmap(
        imageBase64: String?,
        imageUriStr: String?,
        downsample: Boolean,
        allowInternalFile: Boolean = false
    ): Bitmap? {
        try {
            var exif: ExifInterface? = null
            val rawBitmap: Bitmap = when {
                !imageUriStr.isNullOrBlank() -> {
                    val trimmedUri = imageUriStr.trim()
                    val parsedUri = Uri.parse(trimmedUri)
                    val scheme = parsedUri.scheme?.lowercase(Locale.ROOT)
                    if (scheme == "content") {
                        val authority = parsedUri.authority?.lowercase(Locale.ROOT).orEmpty()
                        val selfPkgLower = activity.packageName.lowercase(Locale.ROOT)
                        val uriPath = parsedUri.path?.lowercase(Locale.ROOT).orEmpty()
                        if (authority.isEmpty() ||
                            authority == selfPkgLower ||
                            authority.startsWith("$selfPkgLower.") ||
                            (uriPath.contains("chat_images") && authority.contains(selfPkgLower))
                        ) {
                            Log.w(TAG, "Blocked content URI targeting PAIOS private authority: $authority")
                            return null
                        }
                        exif = try {
                            activity.contentResolver.openInputStream(parsedUri)?.use { ExifInterface(it) }
                        } catch (_: Exception) {
                            null
                        }
                        var sampleSize = 1
                        if (downsample) {
                            val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                            activity.contentResolver.openInputStream(parsedUri)?.use {
                                BitmapFactory.decodeStream(it, null, boundsOpts)
                            }
                            if (boundsOpts.outWidth > 0 && boundsOpts.outHeight > 0) {
                                sampleSize = PaiosModelHelper.computeSampleSize(
                                    boundsOpts.outWidth,
                                    boundsOpts.outHeight,
                                    MAX_DOWNSAMPLE_DIMENSION
                                )
                            }
                        }
                        val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
                        activity.contentResolver.openInputStream(parsedUri)?.use {
                            BitmapFactory.decodeStream(it, null, decodeOpts)
                        }
                    } else if (allowInternalFile && scheme == null && isOwnedInternalCacheFile(trimmedUri)) {
                        val file = File(trimmedUri)
                        if (file.exists()) {
                            exif = try {
                                ExifInterface(file.absolutePath)
                            } catch (_: Exception) {
                                null
                            }
                            var sampleSize = 1
                            if (downsample) {
                                val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                                BitmapFactory.decodeFile(file.absolutePath, boundsOpts)
                                if (boundsOpts.outWidth > 0 && boundsOpts.outHeight > 0) {
                                    sampleSize = PaiosModelHelper.computeSampleSize(
                                        boundsOpts.outWidth,
                                        boundsOpts.outHeight,
                                        MAX_DOWNSAMPLE_DIMENSION
                                    )
                                }
                            }
                            val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
                            BitmapFactory.decodeFile(file.absolutePath, decodeOpts)
                        } else {
                            null
                        }
                    } else {
                        val blockedPath = parsedUri.path ?: trimmedUri
                        Log.w(
                            TAG,
                            "Blocked non-content image URI (scheme=${scheme ?: "bare_path"}, private=${isPrivateAppStoragePath(blockedPath)})"
                        )
                        return null
                    }
                }
                !imageBase64.isNullOrBlank() -> {
                    val clean = imageBase64.substringAfter("base64,", imageBase64).trim()
                    val bytes = Base64.decode(clean, Base64.DEFAULT)
                    var sampleSize = 1
                    if (downsample) {
                        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, boundsOpts)
                        if (boundsOpts.outWidth > 0 && boundsOpts.outHeight > 0) {
                            sampleSize = PaiosModelHelper.computeSampleSize(
                                boundsOpts.outWidth,
                                boundsOpts.outHeight,
                                MAX_DOWNSAMPLE_DIMENSION
                            )
                        }
                    }
                    val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, decodeOpts)
                }
                else -> null
            } ?: return null

            val orientedBitmap = applyExifOrientation(rawBitmap, exif)
            if (downsample && (orientedBitmap.width > MAX_DOWNSAMPLE_DIMENSION || orientedBitmap.height > MAX_DOWNSAMPLE_DIMENSION)) {
                val scale = MAX_DOWNSAMPLE_DIMENSION.toFloat() / maxOf(orientedBitmap.width, orientedBitmap.height).toFloat()
                val newW = (orientedBitmap.width * scale).toInt().coerceAtLeast(1)
                val newH = (orientedBitmap.height * scale).toInt().coerceAtLeast(1)
                val scaled = Bitmap.createScaledBitmap(orientedBitmap, newW, newH, true)
                if (scaled !== orientedBitmap && !orientedBitmap.isRecycled) {
                    runCatching { orientedBitmap.recycle() }
                }
                return scaled
            }
            return orientedBitmap
        } catch (e: Exception) {
            Log.e(TAG, "Failed to decode visual context bitmap: ${e.message}", e)
            return null
        }
    }
}
