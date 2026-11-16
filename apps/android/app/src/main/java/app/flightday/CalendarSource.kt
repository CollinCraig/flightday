package app.flightday

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.provider.CalendarContract
import org.json.JSONArray
import org.json.JSONObject

/** Reads real events from the device's calendar provider (Google / vendor accounts synced on the panel). */
object CalendarSource {
    fun read(ctx: Context, fromMs: Long, toMs: Long): String {
        if (ctx.checkSelfPermission(Manifest.permission.READ_CALENDAR) != PackageManager.PERMISSION_GRANTED) {
            return JSONObject().put("error", "permission").toString()
        }
        val out = JSONArray()
        return try {
            val uri = CalendarContract.Instances.CONTENT_URI.buildUpon().let {
                ContentUris.appendId(it, fromMs); ContentUris.appendId(it, toMs); it.build()
            }
            val cols = arrayOf(
                CalendarContract.Instances.EVENT_ID, CalendarContract.Instances.TITLE,
                CalendarContract.Instances.BEGIN, CalendarContract.Instances.END,
                CalendarContract.Instances.ALL_DAY, CalendarContract.Instances.EVENT_LOCATION,
                CalendarContract.Instances.DISPLAY_COLOR, CalendarContract.Instances.CALENDAR_DISPLAY_NAME,
                CalendarContract.Instances.SELF_ATTENDEE_STATUS,
            )
            ctx.contentResolver.query(
                uri, cols, "${CalendarContract.Instances.VISIBLE} = 1", null,
                "${CalendarContract.Instances.BEGIN} ASC"
            )?.use { c ->
                while (c.moveToNext() && out.length() < 200) {
                    if (c.getInt(8) == CalendarContract.Attendees.ATTENDEE_STATUS_DECLINED) continue
                    val color = c.getInt(6)
                    out.put(
                        JSONObject()
                            .put("id", "${c.getLong(0)}-${c.getLong(2)}")
                            .put("title", c.getString(1) ?: "(busy)")
                            .put("start", c.getLong(2)).put("end", c.getLong(3))
                            .put("allDay", c.getInt(4) == 1)
                            .put("where", c.getString(5) ?: "")
                            .put("color", String.format("#%06X", 0xFFFFFF and color))
                            .put("calendar", c.getString(7) ?: "")
                    )
                }
            }
            out.toString()
        } catch (t: Throwable) {
            JSONObject().put("error", t.javaClass.simpleName).toString()
        }
    }
}
