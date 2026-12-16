package expo.modules.audiolistener

import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper

/** Both live notifications and drawer playback temporarily pause other media. */
internal class SpeechFocus(private val audio: AudioManager) {
  companion object {
    val attributes: AudioAttributes = AudioAttributes.Builder()
      .setUsage(AudioAttributes.USAGE_MEDIA)
      .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
      .build()
  }

  private val handler = Handler(Looper.getMainLooper())
  private var request: AudioFocusRequest? = null
  private var listener: AudioManager.OnAudioFocusChangeListener? = null

  @Suppress("DEPRECATION")
  fun acquire(onLost: () -> Unit): Boolean {
    val callback = object : AudioManager.OnAudioFocusChangeListener {
      override fun onAudioFocusChange(change: Int) {
        if (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
          handler.post { if (listener === this) onLost() }
        }
      }
    }
    listener = callback
    val result = if (Build.VERSION.SDK_INT >= 26) {
      val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
        .setAudioAttributes(attributes).setOnAudioFocusChangeListener(callback, handler).build()
      request = focus
      audio.requestAudioFocus(focus)
    } else {
      audio.requestAudioFocus(callback, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
    }
    if (result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return true
    release()
    return false
  }

  @Suppress("DEPRECATION")
  fun release() {
    val callback = listener ?: return
    listener = null
    if (Build.VERSION.SDK_INT >= 26) request?.let { audio.abandonAudioFocusRequest(it) }
    else audio.abandonAudioFocus(callback)
    request = null
  }
}
