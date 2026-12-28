package com.example.data

import com.example.data.model.StaffList
import com.example.data.model.StaffMe
import com.example.data.model.StaffOrder
import com.example.data.model.StaffProduct
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class StaffModelsTest {
    @Test fun notStaffIsNull() {
        assertNull(StaffMe.from("null"))
        assertNull(StaffMe.from(" "))
        assertNull(StaffMe.from("""{"error":"Code galat hai."}"""))
    }

    @Test fun staffIsRead() {
        val me = StaffMe.from("""{"name":"Raju","role":"orders","vendor_name":"Biryani House","kind":"hotel","can_orders":true,"can_stock":false,"can_numbers":false,"plan_ok":true}""")!!
        assertEquals("Biryani House", me.vendorName)
        assertTrue(me.canOrders); assertFalse(me.canStock)
    }

    @Test fun ownerListAndCode() {
        val l = StaffList.from("""{"allowed":true,"plan_name":"Pro","staff":[{"id":"s1","name":"Raju","phone":"+919811122233","role":"orders","status":"invited","code_valid":true}],"code":"123456","code_for":"s1"}""")
        assertEquals("123456", l.newCode)
        assertEquals("s1", l.codeFor)
        assertTrue(l.staff[0].codeValid)
        assertEquals("Manager", StaffList.roleName("manager"))
    }

    @Test fun onlyKitchenSteps() {
        val o = StaffOrder.listFrom("""[{"id":"o","order_number":"W1","status":"confirmed","channel":"website","fulfilment":"pickup","created_at":"2026-12-28T10:15:00+05:30","total":120,"items":[{"name":"Naan","quantity":2}]},
            {"id":"p","order_number":"A2","status":"pending","created_at":"2026-12-28T10:16:00+05:30","total":50,"items":[]},
            {"id":"r","order_number":"A3","status":"ready","created_at":"2026-12-28T10:17:00+05:30","total":50,"items":[]}]""")
        assertEquals("preparing", o[0].nextStep)
        assertTrue(o[0].pickup)
        assertNull(o[1].nextStep)
        assertNull(o[2].nextStep)
        assertEquals("app", o[1].channel)
    }

    @Test fun productsAreRead() {
        val p = StaffProduct.listFrom("""[{"id":"x","name":"Rice","unit":"1 kg","available":true,"stock":null,"category":null}]""")
        assertNull(p[0].stock)
        assertTrue(p[0].available)
    }
}
