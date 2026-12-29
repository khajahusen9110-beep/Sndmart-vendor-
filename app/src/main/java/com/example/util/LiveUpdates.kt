package com.example.util

import org.json.JSONObject

/** The server's short answer to "did anything change?": both texts are different after every change of the shop's orders and price requests. */
data class VendorPulse(val active: Boolean, val orders: String, val quotes: String) {
    companion object {
        fun from(raw: String): VendorPulse { val o = JSONObject(raw); return VendorPulse(o.optBoolean("active", true), o.optString("orders"), o.optString("quotes")) }
    }
}

/**
 * Says after every pulse what must be loaded again. Nothing changed = nothing is loaded, but everything is once every 5 minutes
 * (the wallet and the reviews are not in the pulse). Without an answer the screens load as often as before.
 */
class PulseWatch(private val everythingEveryMs: Long = 5 * 60_000L, private val withoutPulseMs: Long = 40_000L) {
    data class Reload(val orders: Boolean, val quotes: Boolean)

    private var last: VendorPulse? = null
    private var loadedAt = 0L

    /** False right after the login: everything was loaded a moment ago. */
    val started: Boolean get() = last != null

    fun see(pulse: VendorPulse?, now: Long): Reload {
        val old = last
        val due = now - loadedAt >= if (pulse == null) withoutPulseMs else everythingEveryMs
        val orders = due || (pulse != null && pulse.orders != old?.orders)
        if (orders) loadedAt = now
        if (pulse != null) last = pulse
        return Reload(orders, due || (pulse != null && pulse.quotes != old?.quotes))
    }

    fun forget() { last = null; loadedAt = 0L }
}

/**
 * Keeps an open screen up to date with one of the "..._live" functions: it sends the stamp of what is on the screen and gets everything only
 * when the server has something else, or after [everythingEveryMs]. [old] = how to load on a server that does not know the function yet.
 */
class LiveScreen(
    private val name: String,
    private val rpc: (String, Map<String, Any?>, (String?, String?) -> Unit) -> Unit,
    private val old: ((String?, String?) -> Unit) -> Unit,
    private val everythingEveryMs: Long = 60_000L,
    private val clock: () -> Long = android.os.SystemClock::elapsedRealtime
) {
    private var stamp: String? = null
    private var loadedAt = 0L
    private var known = true

    /** [show] gets the new data, an error, or neither when nothing changed; it says whether it took the data. */
    fun load(show: (String?, String?) -> Boolean) {
        if (!known) { old { j, e -> show(j, e) }; return }
        val mine = stamp.takeIf { clock() - loadedAt < everythingEveryMs }
        rpc(name, mapOf("p_stamp" to mine)) { j, e ->
            when {
                e != null && e.contains("Could not find the function") -> { known = false; old { x, y -> show(x, y) } }
                j == null -> show(null, e)
                else -> {
                    val o = runCatching { JSONObject(j) }.getOrNull()
                    if (o?.optBoolean("same") == true) show(null, null)
                    else if (show(j, null)) { stamp = o?.optString("stamp")?.takeIf { it.isNotEmpty() }; loadedAt = clock() }
                }
            }
        }
    }
}
