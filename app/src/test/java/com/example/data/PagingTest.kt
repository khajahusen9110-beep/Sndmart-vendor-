package com.example.data

import com.example.data.model.Order
import com.example.data.model.Product
import com.example.data.network.Page
import com.example.data.network.PageCursor
import com.example.data.network.containsFilter
import com.example.ui.viewmodel.MenuUiState
import com.example.ui.viewmodel.OrdersUiState
import org.junit.Assert.*
import org.junit.Test

class PagingTest {
    private fun at(n: Int) = "2026-12-29T10:%02d:%02d+00:00".format(n / 60, n % 60)
    private fun o(n: Int, status: String = "delivered") = Order(id = "id%04d".format(n), status = status, created_at = at(n))
    /** The server: newest first, [limit] rows after [after]. */
    private fun page(all: List<Order>, limit: Int, after: PageCursor? = null): Page<Order> {
        val rows = all.sortedByDescending { it.created_at + it.id }.filter { after == null || after.isBefore(it.created_at, it.id) }.take(limit)
        return Page(rows, rows.size >= limit, rows.lastOrNull()?.let { PageCursor.of(it.created_at, it.id) } ?: after)
    }
    private fun OrdersUiState.more(all: List<Order>) = page(all, 20, next).let { p -> copy(orders = with(p.rows), page = page + 1, next = PageCursor.older(next, p.next), canLoadMore = p.more) }
    private fun ids(l: List<Order>) = l.map { it.id }

    @Test fun `filters for the server`() {
        val c = PageCursor("2026-12-29T09:27:31.30456+00:00", "3b38fce7-229a-446e-9167-de3100ff333d")
        assertEquals("lte.2026-12-29T09:27:31.30456+00:00", c.timeFilter)
        assertEquals("(created_at.lt.\"2026-12-29T09:27:31.30456+00:00\",and(created_at.eq.\"2026-12-29T09:27:31.30456+00:00\",id.lt.3b38fce7-229a-446e-9167-de3100ff333d))", c.orFilter)
        assertNull(PageCursor.of(null, "x")); assertNull(PageCursor.of("t", ""))
        assertEquals("ilike.\"*paneer 65*\"", containsFilter(" paneer 65 ")); assertEquals("ilike.\"*ab*\"", containsFilter("a*\"b)%")); assertNull(containsFilter("a")); assertNull(containsFilter("(("))
    }

    @Test fun `place in the list, also with the same time or less digits`() {
        val c = PageCursor("2026-12-29T09:27:31.3+00:00", "m")
        assertTrue(c.isBefore("2026-12-29T09:27:31+00:00", "z")); assertFalse(c.isBefore("2026-12-29T09:27:31.30456+00:00", "a"))
        assertTrue(c.isBefore(c.at, "a")); assertFalse(c.isBefore(c.at, "m")); assertFalse(c.isBefore(null, "a"))
        val d = PageCursor("2026-12-28T00:00:00+00:00", "a")
        assertEquals(d, PageCursor.older(c, d)); assertEquals(d, PageCursor.older(d, c)); assertEquals(c, PageCursor.older(null, c)); assertEquals(c, PageCursor.older(c, null))
    }

    @Test fun `pages follow each other without a gap or a double, while new orders come in`() {
        var all = (1..95).map { o(it) }
        var s = OrdersUiState().refreshed(page(all, 20))
        s = s.more(all)
        all = all + (96..103).map { o(it, "confirmed") }   // 8 new orders while the owner scrolls
        while (s.canLoadMore) s = s.more(all)
        assertEquals(ids(page(all.filter { it.status == "delivered" }, 500).rows), ids(s.orders))
        s = s.refreshed(page(all, 100))
        assertEquals(ids(page(all, 500).rows), ids(s.orders)); assertEquals(s.orders, s.inOrder); assertFalse(s.canLoadMore)
    }

    @Test fun `a refresh keeps the older orders and takes the new status`() {
        var all = (1..300).map { o(it) }
        var s = OrdersUiState().refreshed(page(all, 20))
        repeat(8) { s = s.more(all) }
        assertEquals(180, s.orders.size)
        all = all.map { if (it.id == "id0299") it.copy(status = "cancelled") else it } + o(301, "confirmed")
        s = s.copy(selectedOrder = o(299)).refreshed(page(all, 100))
        assertEquals(181, s.orders.size); assertEquals(ids(page(all, 181).rows), ids(s.inOrder)); assertEquals("cancelled", s.selectedOrder?.status); assertTrue(s.canLoadMore)
        s = s.more(all); assertEquals(ids(page(all, 201).rows), ids(s.inOrder))
    }

    @Test fun `more new orders than one page while the app slept leaves no hidden gap`() {
        var all = (1..60).map { o(it) }
        var s = OrdersUiState().refreshed(page(all, 20))
        while (s.canLoadMore) s = s.more(all)               // everything was loaded
        all = all + (61..95).map { o(it) }
        s = s.refreshed(page(all, 20)); assertTrue(s.canLoadMore)
        assertEquals(ids(page(all, 20).rows), ids(s.inOrder))
        while (s.canLoadMore) s = s.more(all)
        assertEquals(ids(page(all, 500).rows), ids(s.inOrder))
    }

    @Test fun `what a search found does not leave a gap in the full list`() {
        val all = (1..100).map { o(it, if (it == 7) "cancelled" else "delivered") }
        var s = OrdersUiState().refreshed(page(all, 20))
        s = s.copy(orders = s.with(listOf(all[6])))
        assertEquals(21, s.orders.size); assertEquals(20, s.inOrder.size)
        s = s.refreshed(page(all, 20)); assertTrue("id0007" in ids(s.orders)); assertEquals(20, s.inOrder.size)
        while (s.canLoadMore) s = s.more(all)
        assertEquals(ids(page(all, 500).rows), ids(s.orders))
    }

    @Test fun `menu without a filter shows only the items without a gap`() {
        val p = (1..5).map { Product(id = "p$it", createdAt = at(it)) }.reversed()
        val s = MenuUiState(products = p, next = PageCursor(at(3), "p3"), canLoadMore = true)
        assertEquals(listOf("p5", "p4", "p3"), s.inOrder.map { it.id }); assertEquals(5, s.copy(canLoadMore = false).inOrder.size)
    }
}
