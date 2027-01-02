package page.puzzak.geminilocal.overlay

import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.drawable.Drawable

// =========================================================================
// CUSTOM MATERIAL 3 VECTOR ICON DRAWABLES (ZERO EMOJIS)
// =========================================================================
/** Icon glyphs rendered programmatically by [M3VectorDrawable] for the native overlay UI. */
enum class M3IconType {
    SPARKLE,
    CLOSE,
    OPEN_IN_FULL,
    ADD_PHOTO,
    CAMERA,
    SEND,
    MIC,
    STOP,
    SPEAKER
}

/**
 * Programmatic Canvas-drawn Material 3 vector icon [Drawable] used by the native Android overlay
 * so icons scale cleanly across densities without XML drawable bloat or emoji fallbacks.
 */
class M3VectorDrawable(
    private val type: M3IconType,
    private val tintColor: Int,
    private val sizePx: Int
) : Drawable() {

    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = tintColor
        style = Paint.Style.STROKE
        strokeWidth = (sizePx * 0.105f).coerceAtLeast(2f)
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = tintColor
        style = Paint.Style.FILL
    }

    override fun getIntrinsicWidth(): Int = sizePx
    override fun getIntrinsicHeight(): Int = sizePx

    override fun draw(canvas: Canvas) {
        val b = bounds
        if (b.isEmpty) return
        val w = b.width().toFloat()
        val h = b.height().toFloat()
        val cx = b.exactCenterX()
        val cy = b.exactCenterY()
        val r = minOf(w, h) * 0.44f

        when (type) {
            M3IconType.SPARKLE -> {
                val path = Path().apply {
                    moveTo(cx, cy - r)
                    quadTo(cx, cy, cx + r, cy)
                    quadTo(cx, cy, cx, cy + r)
                    quadTo(cx, cy, cx - r, cy)
                    quadTo(cx, cy, cx, cy - r)
                    close()
                }
                canvas.drawPath(path, fillPaint)
            }

            M3IconType.CLOSE -> {
                val d = r * 0.72f
                canvas.drawLine(cx - d, cy - d, cx + d, cy + d, strokePaint)
                canvas.drawLine(cx + d, cy - d, cx - d, cy + d, strokePaint)
            }

            M3IconType.OPEN_IN_FULL -> {
                val d = r * 0.70f
                val boxLeft = cx - d
                val boxBottom = cy + d
                val boxTop = cy - d * 0.15f
                val boxRight = cx + d * 0.15f
                val boxPath = Path().apply {
                    moveTo(boxLeft, boxTop)
                    lineTo(boxLeft, boxBottom)
                    lineTo(boxRight, boxBottom)
                }
                canvas.drawPath(boxPath, strokePaint)

                val ax = cx + d
                val ay = cy - d
                val startX = cx - d * 0.20f
                val startY = cy + d * 0.20f
                canvas.drawLine(startX, startY, ax, ay, strokePaint)
                val headSize = d * 0.48f
                canvas.drawLine(ax - headSize, ay, ax, ay, strokePaint)
                canvas.drawLine(ax, ay + headSize, ax, ay, strokePaint)
            }

            M3IconType.ADD_PHOTO -> {
                val rect = RectF(cx - r * 0.82f, cy - r * 0.72f, cx + r * 0.82f, cy + r * 0.78f)
                canvas.drawRoundRect(rect, r * 0.25f, r * 0.25f, strokePaint)
                canvas.drawCircle(cx - r * 0.34f, cy - r * 0.24f, r * 0.15f, fillPaint)
                val mtn = Path().apply {
                    moveTo(cx - r * 0.62f, cy + r * 0.52f)
                    lineTo(cx - r * 0.15f, cy + r * 0.02f)
                    lineTo(cx + r * 0.18f, cy + r * 0.34f)
                    lineTo(cx + r * 0.42f, cy + r * 0.10f)
                    lineTo(cx + r * 0.65f, cy + r * 0.52f)
                }
                canvas.drawPath(mtn, strokePaint)
            }

            M3IconType.CAMERA -> {
                val left = cx - r * 0.85f
                val right = cx + r * 0.85f
                val top = cy - r * 0.42f
                val bottom = cy + r * 0.72f
                val cr = r * 0.22f
                val bodyPath = Path().apply {
                    moveTo(left + cr, top)
                    lineTo(cx - r * 0.36f, top)
                    lineTo(cx - r * 0.22f, cy - r * 0.70f)
                    lineTo(cx + r * 0.22f, cy - r * 0.70f)
                    lineTo(cx + r * 0.36f, top)
                    lineTo(right - cr, top)
                    quadTo(right, top, right, top + cr)
                    lineTo(right, bottom - cr)
                    quadTo(right, bottom, right - cr, bottom)
                    lineTo(left + cr, bottom)
                    quadTo(left, bottom, left, bottom - cr)
                    lineTo(left, top + cr)
                    quadTo(left, top, left + cr, top)
                    close()
                }
                canvas.drawPath(bodyPath, strokePaint)
                canvas.drawCircle(cx, cy + r * 0.15f, r * 0.32f, strokePaint)
                canvas.drawCircle(cx + r * 0.50f, cy - r * 0.14f, r * 0.08f, fillPaint)
            }

            M3IconType.SEND -> {
                val path = Path().apply {
                    moveTo(cx - r * 0.78f, cy - r * 0.72f)
                    lineTo(cx + r * 0.85f, cy)
                    lineTo(cx - r * 0.78f, cy + r * 0.72f)
                    lineTo(cx - r * 0.42f, cy)
                    close()
                }
                canvas.drawPath(path, fillPaint)
            }

            M3IconType.MIC -> {
                val capsule = RectF(
                    cx - r * 0.28f,
                    cy - r * 0.80f,
                    cx + r * 0.28f,
                    cy + r * 0.14f
                )
                canvas.drawRoundRect(capsule, r * 0.28f, r * 0.28f, strokePaint)
                val arcRect = RectF(
                    cx - r * 0.54f,
                    cy - r * 0.28f,
                    cx + r * 0.54f,
                    cy + r * 0.42f
                )
                canvas.drawArc(arcRect, 0f, 180f, false, strokePaint)
                canvas.drawLine(cx, cy + r * 0.42f, cx, cy + r * 0.78f, strokePaint)
                canvas.drawLine(cx - r * 0.30f, cy + r * 0.78f, cx + r * 0.30f, cy + r * 0.78f, strokePaint)
            }

            M3IconType.STOP -> {
                val stopRect = RectF(
                    cx - r * 0.50f,
                    cy - r * 0.50f,
                    cx + r * 0.50f,
                    cy + r * 0.50f
                )
                val cr = r * 0.16f
                canvas.drawRoundRect(stopRect, cr, cr, fillPaint)
            }

            M3IconType.SPEAKER -> {
                val cone = Path().apply {
                    moveTo(cx - r * 0.76f, cy - r * 0.24f)
                    lineTo(cx - r * 0.34f, cy - r * 0.24f)
                    lineTo(cx + r * 0.08f, cy - r * 0.62f)
                    lineTo(cx + r * 0.08f, cy + r * 0.62f)
                    lineTo(cx - r * 0.34f, cy + r * 0.24f)
                    lineTo(cx - r * 0.76f, cy + r * 0.24f)
                    close()
                }
                canvas.drawPath(cone, fillPaint)
                val innerWave = RectF(
                    cx - r * 0.06f,
                    cy - r * 0.34f,
                    cx + r * 0.42f,
                    cy + r * 0.34f
                )
                canvas.drawArc(innerWave, -45f, 90f, false, strokePaint)
                val outerWave = RectF(
                    cx - r * 0.02f,
                    cy - r * 0.60f,
                    cx + r * 0.76f,
                    cy + r * 0.60f
                )
                canvas.drawArc(outerWave, -48f, 96f, false, strokePaint)
            }
        }
    }

    override fun setAlpha(alpha: Int) {
        strokePaint.alpha = alpha
        fillPaint.alpha = alpha
    }

    override fun setColorFilter(colorFilter: ColorFilter?) {
        strokePaint.colorFilter = colorFilter
        fillPaint.colorFilter = colorFilter
    }

    @Deprecated("Deprecated in Java")
    override fun getOpacity(): Int = PixelFormat.TRANSLUCENT
}
