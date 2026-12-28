package com.example.data

import com.example.data.model.Order
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WebsiteOrderVisibilityTest {
    private fun order(status: String, channel: String, by: String, method: String = "cash", paid: String = "pending") =
        Order(id = "1", status = status, channel = channel, delivery_by = by, payment_method = method, payment_status = paid)

    @Test fun ownWebsiteOrderWaitsForTheShop() {
        assertTrue(order("pending", "website", "vendor").waitsForVendor)
        assertTrue(order("pending", "website", "vendor", "upi", "paid").waitsForVendor)
        assertFalse("unpaid UPI is not an order yet", order("pending", "website", "vendor", "upi").isVisibleToVendor)
        assertFalse("already accepted", order("confirmed", "website", "vendor").waitsForVendor)
    }

    @Test fun otherPendingOrdersStayWithTheCityAdmin() {
        assertFalse(order("pending", "app", "vendor").isVisibleToVendor)
        assertFalse(order("pending", "app", "sndmart").isVisibleToVendor)
        assertFalse(order("pending", "website", "sndmart").isVisibleToVendor)
        assertTrue(order("confirmed", "app", "sndmart").isVisibleToVendor)
    }

    @Test fun customerContactOnlyWhenTheShopDelivers() {
        assertTrue(order("confirmed", "app", "vendor").showsCustomerContact)
        assertTrue(order("confirmed", "website", "vendor").showsCustomerContact)
        assertFalse(order("confirmed", "website", "sndmart").showsCustomerContact)
        assertFalse(order("confirmed", "app", "sndmart").showsCustomerContact)
    }
}
