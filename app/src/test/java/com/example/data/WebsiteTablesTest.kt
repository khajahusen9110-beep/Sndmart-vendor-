package com.example.data

import com.example.data.model.Order
import com.example.data.model.StaffOrder
import com.example.data.model.TableCall
import com.example.data.model.WebsiteDashboard
import com.example.data.model.WebsiteTables
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WebsiteTablesTest {
    private val raw = """{"fits":true,"live":true,"allowed":true,"plan_name":"Growth","enabled":true,"counter_pay":true,"upi":true,"order_fee_percent":2.00,"home_url":"https://biryani-house.sndmart.in",
      "tables":[{"id":"t1","name":"Table 1","code":"0a1b2c3d4e5f","due":209.99,"paid":200,"calls":[{"id":"c1","kind":"bill","at":"2026-12-28T16:15:47.88+00:00"}],
        "orders":[{"id":"o1","number":"SM101","status":"pending","total":110.00,"paid":false,"at":"2026-12-28T16:10:00+00:00","note":"less spicy","customer":"Asha","items":[{"name":"Naan","size":null,"quantity":2.000,"note":null},{"name":"Chicken Biryani","size":"Half","quantity":1,"note":null}]},
                  {"id":"o2","number":"SM102","status":"ready","total":200,"paid":true,"at":"2026-12-28T16:12:00+00:00","note":null,"customer":"Ravi","items":[]}]},
       {"id":"t2","name":"Family & friends","code":"aaaaaaaaaaaa","due":0,"paid":0,"calls":[{"id":"c2","kind":"waiter","at":"2026-12-28T16:14:00+00:00"}],"orders":[]}]}"""

    @Test fun readsTables() {
        val d = WebsiteTables.from(raw)
        assertTrue(d.allowed && d.enabled && d.counterPay)
        assertEquals(2.0, d.orderFeePercent, 0.0)
        val t = d.tables[0]
        assertEquals(209.99, t.due, 0.0); assertEquals(200.0, t.paid, 0.0)
        assertTrue(t.busy && t.hasNew)
        assertEquals(listOf("2 × Naan", "1 × Chicken Biryani (Half)"), t.orders[0].items)
        assertEquals("confirmed" to "Accept", t.orders[0].nextStep)
        assertNull(t.orders[1].nextStep)
        assertEquals("less spicy", t.orders[0].note); assertNull(t.orders[1].note)
        // who asked first comes first
        assertEquals(listOf("Family & friends calls the waiter", "Table 1 asks for the bill"), d.calls.map { it.label })
    }

    @Test fun printLinkKeepsEveryNameAndCode() {
        val d = WebsiteTables.from(raw)
        val link = d.printLink()
        assertTrue(link.startsWith("https://biryani-house.sndmart.in/poster#tables="))
        assertFalse(link.contains("+")) // the page reads %20, not "+"
        assertEquals("""[["Table 1","0a1b2c3d4e5f"],["Family & friends","aaaaaaaaaaaa"]]""", java.net.URLDecoder.decode(link.substringAfter("#tables="), "UTF-8"))
        assertEquals("""[["Family & friends","aaaaaaaaaaaa"]]""", java.net.URLDecoder.decode(d.printLink(d.tables[1]).substringAfter("#tables="), "UTF-8"))
        assertEquals("https://biryani-house.sndmart.in/?table=0a1b2c3d4e5f&s=qr", d.tableLink(d.tables[0]))
    }

    @Test fun onlyPlacesWithTables() {
        assertTrue(WebsiteTables.fitsShop(false, null)); assertTrue(WebsiteTables.fitsShop(true, "bakery_sweets"))
        assertFalse(WebsiteTables.fitsShop(true, "kirana")); assertFalse(WebsiteTables.fitsShop(true, null))
    }

    @Test fun tableOrderIsNotAPickup() {
        val o = Order(id = "1", status = "pending", channel = "website", delivery_by = "vendor", fulfilment = "pickup", table_name = "Table 5", payment_method = "cash", payment_status = "pending")
        assertTrue(o.isTable); assertFalse(o.isPickup); assertTrue(o.waitsForVendor); assertTrue(o.cashToCollect)
        assertFalse(o.copy(payment_method = "upi", payment_status = "paid").cashToCollect)
        assertTrue(o.copy(table_name = null).isPickup)
    }

    @Test fun staffSeeTheTable() {
        val l = StaffOrder.listFrom("""[{"id":"1","order_number":"A","status":"confirmed","channel":"website","fulfilment":"pickup","table":"Table 5","items":[]},{"id":"2","order_number":"B","status":"confirmed","fulfilment":"pickup","table":null,"items":[]},{"id":"3","fulfilment":"delivery","items":[]}]""")
        assertEquals(listOf("Table 5", "Pickup", "Delivery"), l.map { it.where })
        assertEquals("Table 5 calls the waiter", TableCall.listFrom("""[{"id":"c","table":"Table 5","kind":"waiter","at":"2026-12-28T16:14:00+00:00"}]""")[0].label)
    }

    @Test fun dashboardCountsTables() {
        val d = WebsiteDashboard.from("""{"days":7,"table_orders":3,"table_sales":409.99,"pickup_orders":1}""")
        assertEquals(3, d.tableOrders); assertEquals(409.99, d.tableSales, 0.0); assertEquals(1, d.pickupOrders)
    }
}
