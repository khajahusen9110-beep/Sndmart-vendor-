package com.example.util

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The website maths and the Settings / Look checks, held to the same numbers as the server tests (vendor_website_phase1_test.sql). */
class WebsiteMathTest {

    @Test
    fun deliveryCharge_baseThenEveryStartedKm() {
        assertEquals(50.0, WebsiteMath.deliveryCharge(0.0), 0.0)
        assertEquals(50.0, WebsiteMath.deliveryCharge(5.0), 0.0)
        assertEquals(60.0, WebsiteMath.deliveryCharge(5.5), 0.0)
        assertEquals(80.0, WebsiteMath.deliveryCharge(7.2), 0.0)
        assertEquals(100.0, WebsiteMath.deliveryCharge(10.0), 0.0)
        assertEquals(60.0, WebsiteMath.deliveryCharge(3.0, baseCharge = 60.0), 0.0)
    }

    @Test
    fun breakEven_andDiscount() {
        assertEquals(200, WebsiteMath.breakEvenOrders(999.0, 100.0, 5.0))
        assertNull(WebsiteMath.breakEvenOrders(999.0, 0.0, 5.0))
        assertEquals(108.0, WebsiteMath.discountedPrice(120.0, 10.0), 0.0)
        assertEquals(1.0, WebsiteMath.discountedPrice(1.0, 90.0), 0.0)
        assertEquals(120.0, WebsiteMath.discountedPrice(120.0, 0.0), 0.0)
    }

    @Test
    fun customerDeliveryFee_modes() {
        assertEquals(0.0, WebsiteMath.customerDeliveryFee("free", 30.0, null, 100.0), 0.0)
        assertEquals(30.0, WebsiteMath.customerDeliveryFee("fixed", 30.0, null, 1000.0), 0.0)
        assertEquals(30.0, WebsiteMath.customerDeliveryFee("free_above", 30.0, 300.0, 108.0), 0.0)
        assertEquals(0.0, WebsiteMath.customerDeliveryFee("free_above", 30.0, 300.0, 300.0), 0.0)
    }

    @Test
    fun slug_cleanAndShape() {
        assertEquals("biryani-house", WebsiteMath.cleanSlug("  Biryani  House!! "))
        assertTrue(WebsiteMath.isValidSlugShape("biryani-house"))
        assertFalse(WebsiteMath.isValidSlugShape("ab"))
        assertFalse(WebsiteMath.isValidSlugShape("a--b"))
        assertFalse(WebsiteMath.isValidSlugShape("-abc"))
    }

    @Test
    fun settings_hours() {
        assertTrue(WebsiteMath.isValidTime("00:00"))
        assertTrue(WebsiteMath.isValidTime("18:30"))
        assertTrue(WebsiteMath.isValidTime("23:59"))
        assertFalse(WebsiteMath.isValidTime("24:00"))
        assertFalse(WebsiteMath.isValidTime("9:00"))
        assertFalse(WebsiteMath.isValidTime("18:60"))
    }

    @Test
    fun look_contactAndLinks() {
        assertTrue(WebsiteMath.isValidPhone(""))
        assertTrue(WebsiteMath.isValidPhone("98765 43210"))
        assertTrue(WebsiteMath.isValidPhone("+919876543210"))
        assertFalse(WebsiteMath.isValidPhone("12345"))
        assertTrue(WebsiteMath.isValidInstagram(""))
        assertTrue(WebsiteMath.isValidInstagram("https://instagram.com/biryani_house"))
        assertTrue(WebsiteMath.isValidInstagram("https://www.instagram.com/biryani.house/"))
        assertFalse(WebsiteMath.isValidInstagram("http://insta.example/x"))
        assertTrue(WebsiteMath.isValidFacebook("https://m.facebook.com/biryanihouse"))
        assertFalse(WebsiteMath.isValidFacebook("facebook.com/biryanihouse"))
        assertTrue(WebsiteMath.isValidColor(""))
        assertTrue(WebsiteMath.isValidColor("#E23744"))
        assertFalse(WebsiteMath.isValidColor("red"))
    }

    @Test
    fun look_categoryOrder() {
        assertEquals(listOf("b", "a", "c"), WebsiteMath.move(listOf("a", "b", "c"), 1, 0))
        assertEquals(listOf("a", "c", "b"), WebsiteMath.move(listOf("a", "b", "c"), 1, 2))
        assertEquals(listOf("a", "b", "c"), WebsiteMath.move(listOf("a", "b", "c"), 0, -1))
    }
}
