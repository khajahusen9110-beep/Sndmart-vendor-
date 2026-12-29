package com.example.data

import com.example.data.model.DashboardKind
import com.example.data.model.DashboardOrder
import com.example.data.model.DashboardPeriod
import com.example.data.model.OrderDashboard
import com.example.data.model.OrderDashboards
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OrderDashboardsTest {
    // 29 Dec 2026, 01:30 in India (still 28 Dec in UTC)
    private val now = java.time.Instant.parse("2026-12-28T20:00:00Z").toEpochMilli()

    @Test fun homeNumbers() {
        val d = OrderDashboards.parse("""{"has_tables":true,"has_website":false,"today":{"table":{"orders":4,"amount":409.99,"pending":129.99},"website":{"orders":0,"amount":0,"pending":0},"app":{"orders":3,"amount":665.00,"pending":125.00}}}""")
        assertTrue(d.hasTables); assertFalse(d.hasWebsite)
        assertEquals(4, d.of(DashboardKind.TABLE).orders)
        assertEquals(125.0, d.of(DashboardKind.APP).pending, 0.0)
        assertEquals(0.0, d.of(DashboardKind.WEBSITE).amount, 0.0)
    }

    @Test fun oldServerIsNoDashboard() {
        assertTrue(runCatching { OrderDashboards.parse("""{"message":"Could not find the function"}""") }.isFailure)
        assertTrue(runCatching { OrderDashboard.parse("""{"message":"x"}""") }.isFailure)
        assertTrue(runCatching { DashboardOrder.pageFrom("""{"message":"x"}""") }.isFailure)
    }

    @Test fun daysAreIndianDays() {
        assertEquals("2026-12-29" to "2026-12-29", DashboardPeriod.TODAY.range(now))
        assertEquals("2026-12-28" to "2026-12-28", DashboardPeriod.FIXED[1].range(now))
        assertEquals("2026-12-23" to "2026-12-29", DashboardPeriod.FIXED[2].range(now))
        assertEquals("2026-11-30" to "2026-12-29", DashboardPeriod.FIXED[3].range(now))
        assertEquals("29 Dec 2026", DashboardPeriod.TODAY.text(now))
        assertEquals("1 Nov 2026 – 30 Nov 2026", DashboardPeriod.dates("2026-11-01", "2026-11-30").text(now))
        assertTrue(DashboardPeriod.FIXED[3].includesToday(now)); assertFalse(DashboardPeriod.FIXED[1].includesToday(now))
        assertFalse(DashboardPeriod.dates("2026-11-01", "2026-11-30").includesToday(now))
    }

    @Test fun chosenDates() {
        assertEquals("Choose a day, or the first and the last day.", DashboardPeriod.problem(null, null, now))
        assertNull(DashboardPeriod.problem("2026-12-01", null, now))
        assertNull(DashboardPeriod.problem("2025-12-28", "2026-12-29", now))
        assertEquals("Choose up to 1 year at a time.", DashboardPeriod.problem("2025-12-27", "2026-12-29", now))
        assertEquals("The last day is before the first day.", DashboardPeriod.problem("2026-12-05", "2026-12-01", now))
        assertEquals("This day is not here yet.", DashboardPeriod.problem("2026-12-30", null, now))
    }

    private fun dash(days: Int) = OrderDashboard.parse("""{"orders":3,"delivered":2,"open":1,"cancelled":0,"amount":409.99,"upi":200,"upi_orders":1,"cash":80,"cash_orders":1,"cash_rider":0,"cash_due":99.99,"cash_due_orders":1,"upi_due":30,"upi_due_orders":1,
        "earning":274.4,"earlier":{"orders":1,"amount":33.33},"by_day":[${(0 until days).joinToString(",") { val d = java.time.LocalDate.of(2026, 10, 1).plusDays(it.toLong()); """{"day":"$d","orders":1,"amount":10.5,"upi":10,"cash":0.5,"pending":0}""" }}],"tables":[{"name":"Table 1","orders":2,"amount":280,"pending":0}],"top_items":[{"name":"Naan","qty":2,"amount":80}]}""")

    @Test fun oneDashboard() {
        val d = dash(2)
        assertEquals(129.99, d.pending, 0.001); assertEquals(2, d.pendingOrders)
        assertEquals(d.amount, d.upi + d.cash + d.pending, 0.001)
        assertEquals(136.66, d.average, 0.01)
        assertEquals(1, d.earlierOrders); assertEquals("Table 1", d.tables.single().name); assertEquals("Naan", d.topItems.single().name)
        assertFalse(d.isEmpty)
    }

    @Test fun longPeriodsAreShownByMonth() {
        assertEquals(31, dash(31).bars().size)
        val months = dash(62).bars()
        assertEquals(listOf("2026-10", "2026-11", "2026-12"), months.map { it.day })
        assertEquals(31, months[0].orders); assertEquals(31 * 10.5, months[0].amount, 0.001); assertEquals(1, months[2].orders)
        assertEquals("Oct 2026", OrderDashboard.barLabel("2026-10")); assertEquals("1 Oct", OrderDashboard.barLabel("2026-10-01"))
    }

    @Test fun daysWithoutOrdersAreShownToo() {
        fun d(vararg days: String) = OrderDashboard.parse("""{"orders":2,"by_day":[${days.joinToString(",") { """{"day":"$it","orders":1,"amount":10,"upi":10,"cash":0,"pending":0}""" }}]}""").bars()
        assertEquals(listOf("2026-12-30" to 1, "2026-12-31" to 0, "2027-01-01" to 0, "2027-01-02" to 1), d("2026-12-30", "2027-01-02").map { it.day to it.orders })
        assertEquals(31, d("2026-12-01", "2026-12-31").size)
        assertEquals(listOf("2026-12", "2027-01"), d("2026-12-01", "2027-01-01").map { it.day })  // 32 days: by month
        assertEquals(emptyList<String>(), d().map { it.day })
        assertNull(com.example.util.WebsiteMath.nextDay("2026-12"))
    }

    @Test fun moneyText() {
        assertEquals("₹0", OrderDashboard.money(0.0)); assertEquals("₹1,250", OrderDashboard.money(1250.0)); assertEquals("₹409.99", OrderDashboard.money(409.99)); assertEquals("−₹12.50", OrderDashboard.money(-12.5))
        assertEquals("1 order", OrderDashboard.orders(1)); assertEquals("0 orders", OrderDashboard.orders(0))
    }

    private fun order(pay: String, status: String, way: String, rider: Boolean = false, table: String? = null) = DashboardOrder.pageFrom(
        """{"rows":[{"id":"o1","number":"SM1","at":"2026-12-28T20:00:00+00:00","status":"$status","pay":"$pay","upi":0,"cash":0,"cash_due":0,"upi_due":0,"rider":$rider,"table":${table?.let { "\"$it\"" }},"way":"$way","customer":null,"subtotal":80,"total":80,"earning":78.4,"refund":null,"items":[{"name":"Naan","size":null,"qty":2,"price":40,"total":80,"removed":false}]}],"more":true}""").let { (rows, more) -> assertTrue(more); rows.single() }

    @Test fun whoHasTheMoney() {
        assertEquals("The cash is with you.", order("cash_paid", "delivered", "own").payNote)
        assertEquals("The Sndmart rider took the cash.", order("cash_paid", "delivered", "sndmart", rider = true).payNote)
        assertEquals("Collect it at the table or at the counter.", order("cash_due", "confirmed", "table", table = "Table 2").payNote)
        assertEquals("Collect it when the customer picks up.", order("cash_due", "ready", "pickup").payNote)
        assertEquals("The Sndmart rider collects it at the door.", order("cash_due", "ready", "sndmart", rider = true).payNote)
        assertEquals("The customer did not finish the payment. Do not prepare it yet.", order("upi_due", "pending", "table", table = "Table 2").payNote)
        assertEquals("Paid online. It comes to your Sndmart wallet when the order is done.", order("upi_paid", "preparing", "own").payNote)
        assertEquals("Paid online. Your part is in your Sndmart wallet.", order("upi_paid", "delivered", "own").payNote)
    }

    @Test fun oneOrder() {
        val o = order("cash_due", "confirmed", "table", table = "Table 2")
        assertTrue(o.isOpen); assertFalse(o.isClosed); assertEquals("Table 2", o.wayLabel); assertEquals("Customer", o.customer); assertNull(o.refund); assertNull(o.items.single().size)
        assertEquals("Cash to collect", o.payLabel)
        assertTrue(order("not_paid", "cancelled", "own").isClosed); assertFalse(order("cash_paid", "delivered", "own").isOpen)
        assertEquals(listOf("all", "pending", "cash", "upi", "cancelled"), DashboardOrder.FILTERS.map { it.first })
    }
}
