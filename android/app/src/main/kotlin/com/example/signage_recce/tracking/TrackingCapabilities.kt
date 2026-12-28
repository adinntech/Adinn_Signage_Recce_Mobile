package com.example.signage_recce.tracking

import android.content.Context
import org.json.JSONObject

/**
 * Additive fields a server announced it understands (zod bodies are strict: an older server refuses unknown fields and the whole
 * batch would bounce). Learned from each upload answer and kept per server address; a server that stops announcing a flag (rolled
 * back) loses it at the next answer.
 */
object TrackingCapabilities {
    val KNOWN = listOf("heartbeatGps", "heartbeatReading", "streamSeq", "stationarySummaryUpload", "offlineEnd", "recovery", "stationaryCheckpointUpload", "stationaryRawUpload")
    private const val SERVER = "trackingCapsServer"
    private const val CAPS = "trackingCaps"

    fun parse(data: JSONObject): Set<String> = KNOWN.filter { data.optBoolean(it, false) }.toSet()

    fun of(ctx: Context, baseUrl: String): Set<String> {
        val p = ctx.getSharedPreferences(TrackingService.PREFS, Context.MODE_PRIVATE)
        val key = baseUrl.trimEnd('/')
        val caps = if (p.getString(SERVER, null) == key) p.getString(CAPS, "")!!.split(',').filter { it.isNotEmpty() }.toMutableSet() else mutableSetOf()
        // Older builds kept only the heartbeat GPS flag under its own key.
        if (p.getString(TrackingUploader.PREF_HB_GPS, null) == key) caps += "heartbeatGps"
        return caps
    }

    fun note(ctx: Context, baseUrl: String, data: JSONObject) {
        val p = ctx.getSharedPreferences(TrackingService.PREFS, Context.MODE_PRIVATE)
        val key = baseUrl.trimEnd('/')
        val caps = parse(data)
        val e = p.edit().putString(SERVER, key).putString(CAPS, caps.sorted().joinToString(","))
        if ("heartbeatGps" in caps) e.putString(TrackingUploader.PREF_HB_GPS, key) else if (p.getString(TrackingUploader.PREF_HB_GPS, null) == key) e.remove(TrackingUploader.PREF_HB_GPS)
        e.apply()
    }
}
