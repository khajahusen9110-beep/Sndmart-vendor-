package com.example.data

import com.example.data.model.Bill
import com.example.data.model.Csv
import com.example.data.model.CustomerNote
import com.example.data.model.LowStockItem
import com.example.data.model.ReturnRequest
import com.example.data.model.SalesReport
import com.example.data.model.TaxProfile
import com.example.util.WebsiteMath
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WebsiteBusinessTest {
    @Test fun readsSalesReport() {
        val r = SalesReport.parse("""{"orders":2,"cancelled":1,"open":0,"items_sales":419.99,"discounts":0,"commission":0,"delivery_fees":60,"earning":479.99,"average_order":210,
            "payments":{"upi":0,"cash":2},"by_day":[{"day":"2026-12-30","orders":2,"sales":419.99}],"top_items":[{"name":"Chicken Biryani","qty":1,"revenue":200}],
            "profit":{"cost":75,"items_without_cost":1,"gross_profit":404.99,"own_delivery_charges":0},"profit_allowed":true}""")
        assertEquals(2, r.orders)
        assertEquals(404.99, r.profit!!.grossProfit, 0.001)
        assertEquals("Chicken Biryani", r.topItems[0].name)
        val free = SalesReport.parse("""{"orders":1,"profit":null,"profit_allowed":false}""")
        assertNull(free.profit)
        assertFalse(free.profitAllowed)
    }

    @Test fun readsTaxProfileAndChecksNumbers() {
        val t = TaxProfile.parse("""{"profile":{"gstin":"29ABCDE1234F1Z5","legal_name":"Biryani House Pvt Ltd","prices_include_tax":true,"default_gst_rate":5,"invoice_prefix":"INV"},
            "gst_allowed":true,"reports_allowed":true,"needs_plan":"Pro","rates":[0,0.25,3,5,12,18,28],
            "products":[{"id":"p1","name":"Naan","price":40,"hsn":"1905","gst_rate":5,"cost_price":15},{"id":"p2","name":"Raita","price":30,"hsn":null,"gst_rate":null,"cost_price":null}],
            "bills":[{"order_id":"o1","invoice_no":"INV/2026-27/0001","gst":true,"total":249.99,"on":"2026-12-30"}]}""")
        assertEquals("29ABCDE1234F1Z5", t.gstin)
        assertNull(t.products[1].gstRate)
        assertEquals(15.0, t.products[0].costPrice!!, 0.0)
        assertEquals("INV/2026-27/0001", t.bills[0].invoiceNo)
        assertNull(TaxProfile.gstinProblem("29abcde1234f1z5"))
        assertNotNull(TaxProfile.gstinProblem("12345"))
        assertNull(TaxProfile.gstinProblem(""))
        assertNull(TaxProfile.hsnProblem("1905"))
        assertNotNull(TaxProfile.hsnProblem("19"))
        // no profile yet: the defaults
        val empty = TaxProfile.parse("""{"profile":null,"gst_allowed":false,"products":[],"bills":[]}""")
        assertTrue(empty.pricesIncludeTax)
        assertEquals(5.0, empty.defaultGstRate, 0.0)
    }

    @Test fun billAsText() {
        val b = Bill.parse("""{"invoice_no":"INV/2026-27/0001","gst":true,"issued_on":"2026-12-30","order_number":"W12","seller":{"name":"Biryani House Pvt Ltd","gstin":"29ABCDE1234F1Z5"},
            "buyer":{"name":"Asha"},"lines":[{"name":"Naan","qty":3,"amount":120,"discount":0,"gst_rate":5,"cgst":2.85,"sgst":2.86}],"taxable":114.29,"cgst":2.85,"sgst":2.86,"total":120}""")
        val text = b.asText(WebsiteMath::rupees)
        assertTrue(text.startsWith("TAX INVOICE"))
        assertTrue(text.contains("GSTIN: 29ABCDE1234F1Z5"))
        assertTrue(text.contains("Naan x 3: ₹120 (GST 5%)"))
        assertTrue(text.endsWith("Total: ₹120"))
    }

    @Test fun readsReturnsStockAndNotes() {
        val r = ReturnRequest.listFrom("""[{"id":"r1","order_id":"o1","order_number":"W12","kind":"refund","reason":"Jamun were stale","status":"approved","vendor_note":null,
            "refund_amount":null,"refund_method":null,"order_total":249.99,"payment":"cash","customer":"Asha","on":"2026-12-30 10:00","has_photo":false}]""")
        assertTrue(r[0].open)
        assertNull(r[0].refundAmount)
        assertEquals("Cow Ghee", LowStockItem.listFrom("""[{"id":"g","name":"Cow Ghee","stock":0,"alert_at":5}]""")[0].name)
        val n = CustomerNote.mapFrom("""{"c1":{"tags":["VIP","Pays UPI"],"note":"Likes extra raita"}}""")
        assertEquals(listOf("VIP", "Pays UPI"), n["c1"]!!.tags)
        assertEquals(listOf("VIP", "pays UPI"), CustomerNote.tagsFrom("VIP, pays UPI , , VIP"))
    }

    @Test fun csvIsSafeForExcel() {
        val csv = Csv.fromRows("""[{"order":"W12","total":249.99,"note":"Hi, \"friend\""},{"order":"=HYPERLINK(1)","total":-5,"tags":["VIP","new"]}]""", listOf("order", "total"))
        val lines = csv.trim().lines()
        assertEquals("order,total,note,tags", lines[0])  // given columns first, the rest sorted
        assertEquals("W12,249.99,\"Hi, \"\"friend\"\"\",", lines[1])
        // a formula is not run, a negative number stays a number
        assertEquals("'=HYPERLINK(1),-5,,VIP; new", lines[2])
        assertEquals("", Csv.fromRows("[]"))
    }
}
