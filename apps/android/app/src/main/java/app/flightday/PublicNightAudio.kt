package app.flightday

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import org.json.JSONObject

/**
 * Night-mode audio, played by the app itself through the TV's audio output (so the TV remote's
 * volume keys work as usual).
 *
 *  - a looping "bed" (the sleep sound, later the morning bed). Loops are overlapped: the next pass
 *    starts under the tail of the current one, so a track that fades out at its end never drops to silence.
 *  - changing the bed crossfades.
 *  - one-shots on top (the launch rumble at T-0).
 *  - a master gain that can be ramped (the alarm rises from the night level).
 *
 * Everything runs on the main thread (ExoPlayer's requirement); callers may be on any thread.
 */
object NightAudio {
    private const val TAG = "FlightDay"
    private const val TICK = 100L
    private const val OVERLAP_MS = 12_000L

    private val main = Handler(Looper.getMainLooper())
    private var alarmMode=false
    fun alarmUsage(on:Boolean){alarmMode=on}
    private val attrs = AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build()

    /** one player with its own fade envelope (0..1), multiplied by the master gain */
    private class Voice(val player: ExoPlayer, val url: String) {
        var env = 0f
        var envTarget = 1f
        var envStep = 1f          // per tick
        var releaseWhenSilent = false
        var handedOver = false    // the next loop pass has already been started under this one
        var level = 1f            // this sound's own level (a rumble under the bed, not on top of it)
    }

    private var app: Context? = null
    private val voices = mutableListOf<Voice>()
    private var bed: Voice? = null
    private var master = 0.6f
    private var masterTarget = 0.6f
    private var masterStep = 0f
    private var ticking = false
    @Volatile private var lastError: String? = null
    @Volatile private var bedUrl: String? = null
    var onEvent: ((String, String) -> Unit)? = null
    var onIdle: (() -> Unit)? = null
    var onAlarmError: (() -> Unit)? = null

    private fun newVoice(ctx: Context, url: String, startEnv: Float): Voice {
        val p = ExoPlayer.Builder(ctx).build()
        p.setAudioAttributes(if(alarmMode) AudioAttributes.Builder().setUsage(C.USAGE_ALARM).setContentType(C.AUDIO_CONTENT_TYPE_SONIFICATION).build() else attrs, if(alarmMode) AlarmDeliveryPolicy.automaticFocus else true)
        p.setWakeMode(C.WAKE_MODE_NETWORK)
        p.setMediaItem(MediaItem.fromUri(Uri.parse(url)))
        val v = Voice(p, url)
        v.env = startEnv
        p.volume = startEnv * master
        p.addListener(object : Player.Listener {
            override fun onPlayerError(error: PlaybackException) {
                lastError = error.errorCodeName
                Log.w(TAG, "night audio playback failed")
                onEvent?.invoke("audio-error", JSONObject().put("url", url).put("error", lastError).toString())
                if (alarmMode) onAlarmError?.invoke()
                release(v)
                if (bed === v) { bed = null; bedUrl = null }
            }

            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_READY && bed === v) onEvent?.invoke("audio-playing", JSONObject().put("url", url).toString())
                // a bed whose length was not known up front: start it again when it ends
                if (state == Player.STATE_ENDED && bed === v && !v.handedOver) { p.seekTo(0); p.play() }
                else if (state == Player.STATE_ENDED && bed !== v) release(v)
            }
        })
        p.prepare()
        p.play()
        voices.add(v)
        return v
    }

    private fun release(v: Voice) {
        voices.remove(v)
        if (voices.isEmpty()) onIdle?.invoke()
        try { v.player.release() } catch (e: Exception) { /* already gone */ }
    }

    private fun fade(v: Voice, to: Float, ms: Long, releaseAfter: Boolean = false) {
        v.envTarget = to
        v.envStep = if (ms <= 0) 1f else (TICK.toFloat() / ms)
        v.releaseWhenSilent = releaseAfter
        tick()
    }

    private val ticker = object : Runnable {
        override fun run() {
            // master gain ramp
            if (master != masterTarget) {
                master = if (masterStep <= 0f || kotlin.math.abs(masterTarget - master) <= masterStep) masterTarget
                else master + masterStep * (if (masterTarget > master) 1 else -1)
            }
            var busy = master != masterTarget
            for (v in voices.toList()) {
                if (v.env != v.envTarget) {
                    v.env = if (kotlin.math.abs(v.envTarget - v.env) <= v.envStep) v.envTarget else v.env + v.envStep * (if (v.envTarget > v.env) 1 else -1)
                    busy = true
                }
                try { v.player.volume = (v.env * v.level * master).coerceIn(0f, 1f) } catch (e: Exception) { /* released */ }
                if (v.releaseWhenSilent && v.env <= 0f) release(v)
            }
            // seamless loop: start the next pass under the tail of the current one
            val b = bed
            if (b != null && !b.handedOver) {
                val dur = b.player.duration
                if (!b.url.endsWith("morning.m4a") && dur != C.TIME_UNSET && dur > OVERLAP_MS * 3 && dur - b.player.currentPosition <= OVERLAP_MS) {
                    val ctx = app
                    if (ctx != null) {
                        b.handedOver = true
                        val next = newVoice(ctx, b.url, 0f)
                        next.level = b.level
                        fade(next, 1f, OVERLAP_MS)
                        fade(b, 0f, OVERLAP_MS, releaseAfter = true)
                        bed = next
                    }
                }
                busy = true
            }
            if (busy || bed != null) main.postDelayed(this, if (busy) TICK else 1000L) else ticking = false
        }
    }

    private fun tick() { if (!ticking) { ticking = true; main.post(ticker) } }

    /** Start (or change) the looping bed. `gain` < 0 keeps the current master gain. */
    fun play(ctx: Context, url: String, gain: Float, fadeMs: Long, level: Float = 1f) = main.post {
        app = ctx.applicationContext
        lastError = null
        if (gain >= 0f && bed == null) { master = gain; masterTarget = gain }
        else if (gain >= 0f) setGainNow(gain, fadeMs)
        val old = bed
        if (old != null && old.url == url && !old.releaseWhenSilent) { fade(old, 1f, fadeMs); return@post }
        if (old != null) fade(old, 0f, fadeMs, releaseAfter = true)
        try {
            val v = newVoice(app!!, url, 0f)
            v.level = level.coerceIn(0f, 1f)
            fade(v, 1f, fadeMs)
            bed = v; bedUrl = url
        } catch (e: Exception) {
            lastError = "Audio unavailable"; bed = null; bedUrl = null
            Log.w(TAG, "night audio could not start")
            if (alarmMode) onAlarmError?.invoke()
        }
        tick()
    }

    /** A sound played once over the bed (released when it ends). */
    fun shot(ctx: Context, url: String, fadeMs: Long, level: Float = 1f) = main.post {
        app = ctx.applicationContext
        try { val v = newVoice(app!!, url, if (fadeMs > 0) 0f else 1f); v.level = level.coerceIn(0f, 1f); fade(v, 1f, fadeMs) } catch (e: Exception) { Log.w(TAG, "night audio shot failed: ${e.message}") }
        tick()
    }

    private fun setGainNow(gain: Float, ms: Long) {
        masterTarget = gain.coerceIn(0f, 1f)
        masterStep = if (ms <= 0) 0f else kotlin.math.abs(masterTarget - master) * TICK / ms
        if (ms <= 0) master = masterTarget
        tick()
    }

    fun bedLevel(level: Float) = main.post { bed?.level = level.coerceIn(0f, 1f); tick() }

    fun gain(value: Float, ms: Long) = main.post { setGainNow(value, ms) }

    /** Fade everything out and release the players. */
    fun stop(fadeMs: Long) = main.post {
        bed = null; bedUrl = null
        for (v in voices.toList()) { v.handedOver = true; if (fadeMs <= 0) release(v) else fade(v, 0f, fadeMs, releaseAfter = true) }
        tick()
    }

    fun state(): String = JSONObject().put("playing", bedUrl != null).put("url", bedUrl ?: JSONObject.NULL)
        .put("gain", masterTarget.toDouble()).put("error", lastError ?: JSONObject.NULL).toString()
}
