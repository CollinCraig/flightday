package app.flightday

import android.content.Context
import android.content.Intent
import android.media.tv.TvContract
import android.media.tv.TvInputInfo
import android.media.tv.TvInputManager
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject

/**
 * HDMI inputs of the TV this app runs on, and "Back to Apple TV".
 *
 * Inputs are passthrough TV inputs; switching is a VIEW intent on
 *   content://android.media.tv/passthrough/<input id>
 * On the Sony Bravias a CEC device shows up as its own input next to the raw port, e.g.
 *   com.sony.dtv.tvinput.external/.ExternalTvInputService/HDMI300004   (HDMI 3, CEC playback device)
 *   com.sony.dtv.tvinput.external/.ExternalTvInputService/HW3          (the bare port)
 */
object TvInputs {
    private fun manager(ctx: Context) = ctx.getSystemService(Context.TV_INPUT_SERVICE) as? TvInputManager

    fun list(ctx: Context): JSONArray {
        val out = JSONArray()
        val tm = manager(ctx) ?: return out
        runCatching {
            tm.tvInputList.filter { it.isPassthroughInput }.forEach { info ->
                val label = (info.loadCustomLabel(ctx) ?: info.loadLabel(ctx))?.toString() ?: ""
                out.put(
                    JSONObject().put("id", info.id).put("label", label)
                        .put("hdmi", info.type == TvInputInfo.TYPE_HDMI)
                        .put("cec", Regex("/HDMI\\d+$").containsMatchIn(info.id))
                        .put("connected", tm.getInputState(info.id) == TvInputManager.INPUT_STATE_CONNECTED)
                )
            }
        }
        return out
    }

    /** Best guess for the Apple TV input: an explicit id, a label that says Apple TV, else the first CEC device. */
    fun appleTvInput(ctx: Context, preferred: String?): String? {
        val all = list(ctx)
        val items = (0 until all.length()).map { all.getJSONObject(it) }
        if (!preferred.isNullOrBlank() && items.any { it.getString("id") == preferred }) return preferred
        return (items.firstOrNull { it.getString("label").contains("apple", true) }
            ?: items.firstOrNull { it.getBoolean("cec") }
            ?: items.firstOrNull { it.getBoolean("hdmi") && it.getBoolean("connected") })?.getString("id")
    }

    fun switchTo(ctx: Context, inputId: String): Boolean = runCatching {
        ctx.startActivity(
            Intent(Intent.ACTION_VIEW, TvContract.buildChannelUriForPassthroughInput(inputId))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        Log.i(WallWeb.TAG, "switched to input $inputId")
        true
    }.getOrElse { Log.w(WallWeb.TAG, "input switch failed", it); false }
}
