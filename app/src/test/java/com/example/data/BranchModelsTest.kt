package com.example.data

import com.example.data.model.Branches
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BranchModelsTest {
    @Test fun mainShop() {
        val b = Branches.from("""{"role":"main","my_name":"Sri Ram Kirana","allowed":true,"plan_name":"Enterprise","code_valid":false,
            "branches":[{"vendor_id":"h","name":"Biryani House","is_open":true,"city":"Hubli","website":null,"numbers":{"today_orders":2,"today_sales":340,"week_orders":9,"week_sales":1500,"open_orders":1}}],
            "main_numbers":{"today_orders":0,"today_sales":0,"week_orders":0,"week_sales":0,"open_orders":0},"code":"ABCD2345"}""")
        assertEquals("Sri Ram Kirana", b.myName)
        assertEquals(340.0, b.branches[0].numbers.todaySales, 0.01)
        assertNull(b.branches[0].website)
        assertEquals("ABCD2345", b.newCode)
    }

    @Test fun branchShop() {
        val b = Branches.from("""{"role":"branch","main_name":"Sri Ram Kirana","allowed":true}""")
        assertEquals("branch", b.role)
        assertTrue(b.branches.isEmpty())
    }
}
