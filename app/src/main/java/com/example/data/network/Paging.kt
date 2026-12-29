package com.example.data.network

/**
 * Where a list goes on: after the row with this time and id. Unlike "skip the first 200 rows" the server jumps straight to it
 * (the index is sorted the same way), and a new order on top never makes a row come twice or get lost.
 */
data class PageCursor(val at: String, val id: String) {
    /** The first filter lets the server start in the right place, the second one keeps rows with the same time apart. */
    val timeFilter: String get() = "lte.$at"
    val orFilter: String get() = "(created_at.lt.\"$at\",and(created_at.eq.\"$at\",id.lt.$id))"

    /** True when a row stands behind this place in the list (newest first). */
    fun isBefore(at: String?, id: String): Boolean = at != null && (at < this.at || (at == this.at && id < this.id))

    companion object {
        fun of(at: String?, id: String?): PageCursor? = if (at.isNullOrBlank() || id.isNullOrBlank()) null else PageCursor(at, id)
        /** The one that is further down the list. */
        fun older(a: PageCursor?, b: PageCursor?): PageCursor? = when { a == null -> b; b == null -> a; a.isBefore(b.at, b.id) -> b; else -> a }
    }
}

/** One page of a list: [more] = there are older rows, [next] = where they start. */
data class Page<T>(val rows: List<T>, val more: Boolean, val next: PageCursor?)

/** What somebody typed, as a "contains" filter; characters with a meaning in the filter language are left out. */
fun containsFilter(text: String): String? = text.filter { it !in "*%_\\\"(),"}.trim().takeIf { it.length >= 2 }?.let { "ilike.\"*$it*\"" }
