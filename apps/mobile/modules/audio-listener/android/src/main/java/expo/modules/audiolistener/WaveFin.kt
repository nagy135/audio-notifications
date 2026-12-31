package expo.modules.audiolistener

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Build
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import kotlin.math.PI
import kotlin.math.roundToInt
import kotlin.math.sin

/** One small, non-focusable window per playback. All calls run on the service main thread. */
internal class WaveFin(private val context: Context) {
  private var current: View? = null

  @Suppress("DEPRECATION")
  fun show(open: (() -> Unit)?, skip: () -> Unit) {
    if (current != null || !Settings.canDrawOverlays(context)) return
    val density = context.resources.displayMetrics.density
    val params = WindowManager.LayoutParams(
      ((if (open == null) NARROW else WIDE) * density).roundToInt(), (HEIGHT * density).roundToInt(),
      if (Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
      else WindowManager.LayoutParams.TYPE_PHONE,
      WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
      PixelFormat.TRANSLUCENT
    ).apply {
      gravity = Gravity.RIGHT or Gravity.CENTER_VERTICAL
      title = "Wave fin"
    }
    val fin = FinView(context, open, skip)
    try {
      context.getSystemService(WindowManager::class.java).addView(fin, params)
      current = fin
    } catch (error: RuntimeException) {
      // Permission or display availability can change between the check and addView.
      Log.w("AudioListener", "Wave fin unavailable", error)
    }
  }

  fun hide() {
    val fin = current ?: return
    current = null
    try {
      context.getSystemService(WindowManager::class.java).removeViewImmediate(fin)
    } catch (_: IllegalArgumentException) {
      // Android already removed the overlay.
    }
  }

  /** The original fin, or a longer one with a T3 key when the message has a thread. */
  private class FinView(context: Context, open: (() -> Unit)?, skip: () -> Unit) : FrameLayout(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val hasThread = open != null
    private val finWidth = if (hasThread) WIDE else NARROW
    private val outline = Path().apply {
      if (hasThread) {
        moveTo(92f, 0f)
        cubicTo(92f, 17f, 69f, 21f, 52f, 21f)
        lineTo(24f, 21f)
        quadTo(1f, 21f, 1f, 44f)
        lineTo(1f, 50f)
        quadTo(1f, 73f, 24f, 73f)
        lineTo(52f, 73f)
        cubicTo(69f, 73f, 92f, 77f, 92f, 94f)
      } else {
        moveTo(37f, 0f)
        cubicTo(37f, 20f, 2f, 16f, 2f, 47f)
        cubicTo(2f, 78f, 37f, 74f, 37f, 94f)
      }
      close()
    }
    private val key = RectF(5f, 25f, 51f, 69f)
    private val heights = floatArrayOf(7f, 16f, 24f, 16f, 7f)
    private val pulse = ValueAnimator.ofFloat(0f, 1f).apply {
      duration = 850
      repeatCount = ValueAnimator.INFINITE
      interpolator = null
      addUpdateListener { invalidate() }
    }

    init {
      setWillNotDraw(false)
      val density = resources.displayMetrics.density
      fun target(label: String, width: Float, height: Float, side: Int, action: () -> Unit) {
        val button = object : View(context) {
          override fun getAccessibilityClassName() = Button::class.java.name
        }
        button.contentDescription = label
        button.setOnClickListener { action() }
        addView(button, LayoutParams((width * density).roundToInt(), (height * density).roundToInt(),
          side or Gravity.CENTER_VERTICAL))
      }
      // Separate touch targets. The gaps above and below the key do nothing.
      if (open != null) target("Open thread in T3 Code", KEY_REACH, 52f, Gravity.LEFT, open)
      target("Skip current voice notification", if (hasThread) WIDE - KEY_REACH else NARROW, HEIGHT, Gravity.RIGHT, skip)
    }
    override fun onAttachedToWindow() { super.onAttachedToWindow(); pulse.start() }
    override fun onDetachedFromWindow() { pulse.cancel(); super.onDetachedFromWindow() }

    override fun onDraw(canvas: Canvas) {
      canvas.scale(width / finWidth, height / HEIGHT)
      paint.style = Paint.Style.FILL
      paint.color = 0xffff8935.toInt()
      canvas.drawPath(outline, paint)
      paint.style = Paint.Style.STROKE
      paint.strokeWidth = 1.2f
      paint.color = 0xffffd6a9.toInt()
      canvas.drawPath(outline, paint)
      if (hasThread) drawKey(canvas)
      paint.style = Paint.Style.STROKE
      paint.strokeCap = Paint.Cap.ROUND
      paint.strokeWidth = 2.64f
      paint.color = 0xff14171c.toInt()
      for (i in heights.indices) {
        val x = finWidth - 22f + i * 4f
        val scale = .85f + .2f * sin(2 * PI * pulse.animatedFraction + i * 1.6).toFloat()
        val half = heights[i] * .4f * scale - 1.32f
        canvas.drawLine(x, 47f - half, x, 47f + half, paint)
      }
    }

    private fun drawKey(canvas: Canvas) {
      paint.style = Paint.Style.FILL
      paint.color = 0xff0d202f.toInt()
      canvas.drawRoundRect(key, 18f, 18f, paint)
      paint.color = 0xfff2f4f8.toInt()
      paint.textSize = 17f
      paint.textAlign = Paint.Align.CENTER
      paint.typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
      canvas.drawText("T3", key.centerX(), key.centerY() - (paint.ascent() + paint.descent()) / 2, paint)
    }
  }

  private companion object {
    const val NARROW = 36f
    const val WIDE = 91f
    const val HEIGHT = 94f
    const val KEY_REACH = 52f
  }
}
