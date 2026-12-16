package expo.modules.audiolistener

import android.content.Context
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

/** Reuse the original WAV without asking the server to synthesize an expired delivery. */
internal object ReplayCache {
  private const val MAX_BYTES = 32L * 1024 * 1024
  private val cleanup = Executors.newSingleThreadExecutor()

  fun file(context: Context, id: String): File {
    val key = UUID.nameUUIDFromBytes(id.toByteArray())
    return File(context.cacheDir, "replay/$key.wav")
  }

  fun keep(context: Context, id: String, audio: File) {
    val target = file(context, id)
    val directory = requireNotNull(target.parentFile)
    directory.mkdirs()
    if (!audio.renameTo(target)) return
    cleanup.execute {
      var total = 0L
      directory.listFiles()?.sortedByDescending { it.lastModified() }?.forEach {
        total += it.length()
        if (total > MAX_BYTES) it.delete()
      }
    }
  }
}
