package expo.modules.audiolistener

import android.content.Context
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import expo.modules.kotlin.Promise
import java.io.File

/** A drawer owns one local playback. No server connection, queue entry or receipt. */
internal class MessageReplay(private val context: Context, private val promise: Promise) {
  companion object {
    // All transitions, including incoming messages from ListenerService, run on the main thread.
    private var current: MessageReplay? = null

    fun play(context: Context, id: String, text: String, promise: Promise) {
      if (current != null || ListenerService.speechBusy) {
        promise.reject("ERR_BUSY", "Wait for the current message to finish.", null)
        return
      }
      val replay = MessageReplay(context.applicationContext, promise)
      current = replay
      replay.start(id, text)
    }

    fun stop() { current?.finish() }
  }

  private val handler = Handler(Looper.getMainLooper())
  private val audio = context.getSystemService(AudioManager::class.java)
  private val focus = SpeechFocus(audio)
  private var media: MediaPlayer? = null
  private var engine: TextToSpeech? = null
  private val timeout = Runnable { finish("Replay timed out. Try again.") }

  private fun start(id: String, text: String) {
    if (audio.getStreamVolume(AudioManager.STREAM_MUSIC) == 0) {
      finish("Turn up media volume to replay this message.")
      return
    }
    handler.postDelayed(timeout, 150000)
    val cached = ReplayCache.file(context, id)
    if (Store.prefs(context).getBoolean("useKokoro", true) && cached.isFile) {
      playOriginal(cached, text)
    } else {
      speak(text)
    }
  }

  private fun beginPlayback() = focus.acquire { finish() }.also {
    if (!it) finish("Audio is busy. Try again when it’s available.")
  }

  private fun playOriginal(file: File, text: String) {
    fun fallback() {
      if (current !== this || media == null) return
      media?.release()
      media = null
      focus.release()
      speak(text)
    }
    try {
      val player = MediaPlayer()
      media = player
      player.setAudioAttributes(SpeechFocus.attributes)
      player.setOnCompletionListener { if (media === it) finish() }
      player.setOnErrorListener { failed, _, _ -> if (media === failed) fallback(); true }
      player.setOnPreparedListener {
        if (media === it && beginPlayback()) {
          try { it.start() } catch (_: Exception) { fallback() }
        }
      }
      player.setDataSource(file.absolutePath)
      player.prepareAsync()
    } catch (_: Exception) {
      if (media == null) speak(text) else fallback()
    }
  }

  private fun speak(text: String) {
    val unavailable = "Android speech is unavailable. Check your voice settings."
    handler.removeCallbacks(timeout)
    handler.postDelayed(timeout, 10000)
    try {
      engine = TextToSpeech(context) { result -> handler.post {
        if (current !== this) return@post
        val tts = engine
        try {
          if (result != TextToSpeech.SUCCESS || tts == null ||
            !SpeechVoices.apply(tts, tts.defaultEngine.orEmpty(), Store.prefs(context))) {
            finish(unavailable)
            return@post
          }
          tts.setAudioAttributes(SpeechFocus.attributes)
          tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(id: String?) {}
            override fun onDone(id: String?) { handler.post { finish() } }
            @Deprecated("Android legacy callback")
            override fun onError(id: String?) { handler.post { finish("Could not replay this message.") } }
          })
          if (!beginPlayback()) return@post
          handler.removeCallbacks(timeout)
          handler.postDelayed(timeout, 150000)
          if (tts.speak(text, TextToSpeech.QUEUE_FLUSH, null, "replay") != TextToSpeech.SUCCESS) finish(unavailable)
        } catch (_: Exception) { finish(unavailable) }
      } }
    } catch (_: Exception) { finish(unavailable) }
  }

  private fun finish(error: String? = null) {
    if (current !== this) return
    current = null
    handler.removeCallbacks(timeout)
    media?.release()
    media = null
    engine?.stop()
    engine?.shutdown()
    engine = null
    focus.release()
    if (error == null) promise.resolve(null) else promise.reject("ERR_REPLAY", error, null)
  }
}
