package expo.modules.audiolistener

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.util.Log
import org.json.JSONObject
import java.util.concurrent.Executors

/** Incoming messages are independent of speech success and receipt retention. */
object MessageHistory {
  private val writer = Executors.newSingleThreadExecutor()
  @Volatile var revision = 0
    private set
  private var helper: SQLiteOpenHelper? = null

  @Synchronized private fun database(context: Context): SQLiteOpenHelper {
    val app = context.applicationContext
    return helper ?: object : SQLiteOpenHelper(app, "messages.db", null, 2) {
      override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("""CREATE TABLE history (
          seq INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, received_at INTEGER NOT NULL,
          body TEXT NOT NULL, thread_id TEXT, thread_title TEXT, project_id TEXT, project_name TEXT
        )""")
        // Earlier versions kept only the last spoken text, including local voice tests.
        val prefs = Store.prefs(app)
        val text = prefs.getString("lastText", "").orEmpty()
        val at = prefs.getLong("lastAt", 0)
        if (at > 0 && text.isNotBlank() && text != ListenerService.PREVIEW_TEXT) {
          db.execSQL("INSERT INTO history(id,received_at,body) VALUES('legacy',?,?)", arrayOf<Any>(at, text))
        }
      }
      override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        if (oldVersion < 2) {
          db.execSQL("ALTER TABLE history ADD COLUMN project_id TEXT")
          db.execSQL("ALTER TABLE history ADD COLUMN project_name TEXT")
        }
      }
    }.also { helper = it }
  }

  fun receive(context: Context, message: JSONObject, onSaved: ((Boolean) -> Unit)? = null) {
    val values = ContentValues().apply {
      put("id", message.getString("id"))
      put("received_at", System.currentTimeMillis())
      put("body", message.getString("text"))
      if (!message.isNull("threadId")) put("thread_id", message.getString("threadId"))
      if (!message.isNull("threadTitle")) put("thread_title", message.getString("threadTitle"))
      if (!message.isNull("projectId")) put("project_id", message.getString("projectId"))
      if (!message.isNull("projectName")) put("project_name", message.getString("projectName"))
    }
    val store = database(context)
    writer.execute {
      try {
        val seq = store.writableDatabase.insertWithOnConflict("history", null, values, SQLiteDatabase.CONFLICT_IGNORE)
        if (seq != -1L) revision++
        onSaved?.invoke(true)
      } catch (error: android.database.SQLException) {
        onSaved?.invoke(false)
        Log.w("AudioListener", "Could not save message history: ${error.javaClass.simpleName}")
      }
    }
  }

  fun since(context: Context, after: Long): List<Map<String, Any?>> {
    val db = database(context).readableDatabase
    return db.rawQuery("""SELECT seq,id,received_at,body,thread_id,thread_title,project_id,project_name FROM history
      WHERE seq > ? ORDER BY seq DESC""", arrayOf(after.toString())).use { rows ->
      buildList {
        while (rows.moveToNext()) add(mapOf(
          "seq" to rows.getLong(0).toDouble(), "id" to rows.getString(1),
          "receivedAt" to rows.getLong(2).toDouble(), "text" to rows.getString(3),
          "threadId" to rows.getString(4), "threadTitle" to rows.getString(5),
          "projectId" to rows.getString(6), "projectName" to rows.getString(7)
        ))
      }
    }
  }
}
