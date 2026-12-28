package com.example.data

import com.example.data.model.Order
import com.example.data.model.StaffOrder
import com.example.data.model.StaffTables
import com.example.data.model.TableAlert
import com.example.data.model.TableCall
import com.example.data.model.TableLogLine
import com.example.data.model.WebsiteDashboard
import com.example.data.model.WebsiteTables
import com.example.ui.staff.ringsFor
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

    // ---- waiters and guest checks (20261231130000)
    private val board = """{"on_duty":true,"can_bill":true,"can_cancel":false,"tables":[
      {"id":"t1","name":"Table 1","pin":"4821","mine":true,"waiter_id":"w1","waiter":"Ravi","fakes":1,"calls":[{"id":"c1","kind":"water","at":"2026-12-28T16:15:00+00:00","times":2}],
        "orders":[{"id":"o1","number":"A","status":"pending","check":"waiting","total":110,"at":"x","pay_at":"waiter","earlier":2,"signs":{"near":true,"warn":["A program orders, not a person"]},"items":[]},
                  {"id":"o2","number":"B","status":"ready","check":"ok","total":50,"at":"x","served":false,"items":[]},{"id":"o3","number":"C","status":"ready","check":"ok","total":50,"at":"x","served":true,"items":[]}]},
      {"id":"t2","name":"Table 2","mine":false,"waiter_id":"w2","waiter":"Sita","calls":[{"id":"c2","kind":"clean","at":"x","times":1},{"id":"c3","kind":"waiter","at":"x","times":3}],"orders":[{"id":"o4","number":"D","status":"pending","check":"waiting","total":1,"at":"x","items":[]}]},
      {"id":"t3","name":"Table 3","is_on":false,"calls":[],"orders":[{"id":"o5","number":"E","status":"pending","check":"ok","total":1,"at":"x","items":[]}]}]}"""

    @Test fun waiterBoard() {
        val d = StaffTables.from(board); val t = d.tables[0]
        assertTrue(d.onDuty && d.canBill); assertFalse(d.canCancel)
        assertEquals("4821", t.pin); assertEquals("Ravi", t.waiter); assertEquals(1, t.fakes); assertFalse(d.tables[2].isOn)
        val o = t.orders[0]
        assertTrue(o.mustCheck && o.near); assertNull(o.nextStep); assertFalse(o.canServe)
        assertEquals("Check the guest", o.statusName); assertEquals("Regular guest: 2 orders before", o.guestLine); assertEquals("waiter", o.payAt)
        assertEquals(listOf("A program orders, not a person"), o.warnings)
        assertTrue(t.orders[1].canServe); assertFalse(t.orders[2].canServe); assertEquals("Served", t.orders[2].statusName)
        // an order that the staff saw goes on as before
        assertEquals("confirmed" to "Accept", d.tables[2].orders[0].nextStep)
    }

    @Test fun whoRings() {
        val d = StaffTables.from(board)
        // the own table: check, call, food. Another waiter's table: only the guest who had to call again. A table that is already served is silent
        assertEquals(listOf("check:o1" to "Table 1: is the guest there?", "call:c1:2" to "Table 1 asks for water (again)", "ready:o2" to "Food is ready for Table 1", "call:c3:3" to "Table 2 calls the waiter (again)"), ringsFor(d.tables))
    }

    @Test fun pushAndScreenRingOnce() {
        val call = StaffTables.from(board).tables[0].calls[0]
        assertEquals(TableAlert(call.alertKey, 30_000), TableAlert.from(mapOf("type" to "table_call", "event" to "call:c1:2")))
        assertEquals(TableAlert("check:o1", 60_000), TableAlert.from(mapOf("type" to "table_check", "orderId" to "o1")))
        assertEquals("ready:o1", TableAlert.from(mapOf("type" to "table_ready", "order_id" to "o1"))?.key)
        assertNull(TableAlert.from(mapOf("type" to "new_order", "order_id" to "o1"))); assertNull(TableAlert.from(mapOf("type" to "table_call")))
    }

    @Test fun ownerRules() {
        val old = WebsiteTables.from(raw)
        assertFalse(old.hasRules); assertEquals("none", old.place)
        val d = WebsiteTables.from("""{"fits":true,"allowed":true,"enabled":true,"counter_pay":true,"upi":false,"website_upi":true,"waiter_bill":true,"guest_check":true,"location_check":false,"radius_m":150,"auto_accept":false,"session_minutes":90,"place":"saved","place_wrong":false,"stopped":4,
          "waiters":[{"id":"s1","name":"Ravi","on_duty":true,"rings":false}],"blocked":[{"id":"b1","name":"X","phone_end":"0041","by":"Ravi","at":"x"}],"tables":[]}""")
        assertTrue(d.hasRules && d.waiterCash && d.guestCheck && d.websiteUpi); assertFalse(d.locationCheck || d.autoAccept || d.upi)
        assertEquals(150, d.radius); assertEquals(90, d.sessionMinutes); assertEquals(4, d.stopped); assertEquals("saved", d.place)
        assertTrue(d.waiters[0].onDuty); assertFalse(d.waiters[0].rings); assertEquals("0041", d.blocked[0].phoneEnd)
        assertEquals("1 h 30 min", WebsiteTables.sessionName(90)); assertEquals("3 hours", WebsiteTables.sessionName(180)); assertEquals("30 minutes", WebsiteTables.sessionName(30))
        val log = TableLogLine.listFrom("""[{"at":"x","table":"Table 1","what":"fake","who":"Ravi","text":"Nobody was there"},{"at":"x","table":null,"what":"ok","who":null,"text":"Guest seen"}]""")
        assertTrue(log[0].bad); assertFalse(log[1].bad); assertNull(log[1].table)
    }

    @Test fun kitchenWaitsForTheGuestCheck() {
        val l = StaffOrder.listFrom("""[{"id":"1","status":"pending","check":"waiting","table":"Table 5","items":[]},{"id":"2","status":"confirmed","check":"ok","table":"Table 5","items":[]}]""")
        assertTrue(l[0].mustCheck); assertNull(l[0].nextStep); assertFalse(l[1].mustCheck); assertEquals("preparing", l[1].nextStep)
        assertTrue(Order(id = "1", status = "pending", table_name = "T", table_check = "waiting").mustCheckGuest); assertFalse(Order(id = "1", status = "pending", table_name = "T").mustCheckGuest)
    }
}
