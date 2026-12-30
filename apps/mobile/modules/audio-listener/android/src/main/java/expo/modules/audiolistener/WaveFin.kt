package expo.modules.audiolistener

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.os.Build
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.Button
import kotlin.math.PI
import kotlin.math.roundToInt
import kotlin.math.sin

/** One small, non-focusable window per playback. All calls run on the service main thread. */
internal class WaveFin(private val context: Context) {
  private var current: View? = null

  @Suppress("DEPRECATION")
  fun show(skip: () -> Unit) {
    if (current != null || !Settings.canDrawOverlays(context)) return
    val density = context.resources.displayMetrics.density
    val params = WindowManager.LayoutParams(
      (36 * density).roundToInt(), (94 * density).roundToInt(),
      if (Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
      else WindowManager.LayoutParams.TYPE_PHONE,
      WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
      PixelFormat.TRANSLUCENT
    ).apply {
      gravity = Gravity.RIGHT or Gravity.CENTER_VERTICAL
      title = "Wave fin"
    }
    val fin = FinView(context)
    fin.setOnClickListener { if (current === fin) skip() }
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

  private class FinView(context: Context) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val outline = Path().apply {
      moveTo(37f, 0f)
      cubicTo(37f, 20f, 2f, 16f, 2f, 47f)
      cubicTo(2f, 78f, 37f, 74f, 37f, 94f)
      close()
    }
    private val heights = floatArrayOf(7f, 16f, 24f, 16f, 7f)
    private val pulse = ValueAnimator.ofFloat(0f, 1f).apply {
      duration = 850
      repeatCount = ValueAnimator.INFINITE
      interpolator = null
      addUpdateListener { invalidate() }
    }

    init { contentDescription = "Skip current voice notification" }
    override fun getAccessibilityClassName() = Button::class.java.name
    override fun onAttachedToWindow() { super.onAttachedToWindow(); pulse.start() }
    override fun onDetachedFromWindow() { pulse.cancel(); super.onDetachedFromWindow() }

    override fun onDraw(canvas: Canvas) {
      canvas.scale(width / 36f, height / 94f)
      paint.style = Paint.Style.FILL
      paint.color = 0xffff8935.toInt()
      canvas.drawPath(outline, paint)
      paint.style = Paint.Style.STROKE
      paint.strokeWidth = 1.2f
      paint.color = 0xffffd6a9.toInt()
      canvas.drawPath(outline, paint)
      paint.strokeCap = Paint.Cap.ROUND
      paint.strokeWidth = 2.64f
      paint.color = 0xff14171c.toInt()
      for (i in heights.indices) {
        val x = 14f + i * 4f
        val scale = .85f + .2f * sin(2 * PI * pulse.animatedFraction + i * 1.6).toFloat()
        val half = heights[i] * .4f * scale - 1.32f
        canvas.drawLine(x, 47f - half, x, 47f + half, paint)
      }
    }
  }
}
