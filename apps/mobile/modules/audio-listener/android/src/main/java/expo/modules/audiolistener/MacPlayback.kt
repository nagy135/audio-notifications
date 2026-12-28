package expo.modules.audiolistener

import okhttp3.WebSocket
import org.json.JSONObject

// The foreground service outlives the React view. Keep only the last confirmed
// snapshot for the current socket, never a preference or an offline command.
internal object MacPlayback {
  @Volatile var state: Map<String, Any>? = null
    private set
  @Volatile var notify: (() -> Unit)? = null
  private var socket: WebSocket? = null

  fun clear() {
    socket = null
    state = null
    notify?.invoke()
  }

  fun receive(ws: WebSocket, frame: JSONObject) {
    if (!frame.optBoolean("online")) {
      clear()
      return
    }
    state = mapOf(
      "revision" to frame.getString("revision"),
      "paused" to frame.getBoolean("paused"),
      "macOnly" to frame.getBoolean("macOnly"),
      "locked" to frame.getBoolean("locked")
    )
    socket = ws
    notify?.invoke()
  }

  fun request(control: String, value: Boolean, revision: String) {
    require(control == "paused" || control == "macOnly")
    check(state?.get("revision") == revision) { "Mac playback changed. Try again." }
    val frame = JSONObject().put("type", "set-playback").put("control", control)
      .put("value", value).put("revision", revision)
    check(socket?.send(frame.toString()) == true) { "Mac controls are offline." }
  }
}
