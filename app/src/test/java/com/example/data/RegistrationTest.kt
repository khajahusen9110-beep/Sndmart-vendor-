package com.example.data

import com.example.data.model.RegistrationForm
import com.example.data.model.RegistrationInfo
import com.example.ui.auth.cleanMobile
import com.example.util.LoginMessages
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class RegistrationTest {
    private val full = RegistrationForm(
        ownerName = "Asha", shopName = "Asha Tiffins", whatsapp = "9876543210", cityId = "c1", address = "Main Road, Sindhanur",
        latitude = 15.7665, longitude = 76.75431234567, licensePath = "u/food-license-1.jpg", aadhaarPath = "u/aadhar-1.jpg"
    )

    @Test fun `each step says the first thing that is missing`() {
        assertEquals("Enter the name of your hotel or restaurant.", RegistrationForm().problem(1))
        assertEquals("Enter the owner's name.", full.copy(ownerName = "").problem(1))
        assertEquals("Enter the name of your hotel or restaurant.", full.copy(shopName = " ").problem(1))
        assertEquals("Choose what your shop sells.", full.copy(isShop = true).problem(1))
        assertEquals("Enter a 10-digit WhatsApp number.", full.copy(whatsapp = "12345").problem(1))
        assertEquals("Choose your city.", full.copy(cityId = null).problem(1))
        assertTrue(full.copy(latitude = null).problem(2)!!.startsWith("Set the place on the map"))
        assertEquals("Enter the times like 09:00 and 22:00.", full.copy(closingTime = "25:00").problem(2))
        assertEquals("Upload a photo of your food licence.", full.copy(licensePath = null).problem(3))
        assertEquals("Upload a photo of your shop licence.", full.copy(isShop = true, licensePath = null).problem(3))
        (1..3).forEach { assertNull(full.problem(it)) }
        assertEquals(1, RegistrationForm().firstOpenStep()); assertEquals(3, full.copy(aadhaarPath = null).firstOpenStep()); assertEquals(3, full.firstOpenStep())
    }

    @Test fun `what is sent comes back the same`() {
        val back = RegistrationForm.from(JSONObject(full.toMap()))
        assertEquals(full.copy(longitude = 76.7543123), back)
        assertFalse(full.copy(storeCategoryId = "x").toMap().containsKey("store_category_id"))
        assertEquals("0.00001", full.copy(latitude = 0.00001).toMap()["latitude"])
        assertFalse(RegistrationForm().toMap().containsKey("shop_name"))
    }

    @Test fun `a saved application opens at its step with its answers`() {
        val i = RegistrationInfo.from("""{"status":"draft","reason":null,"step":2,"data":{"owner_name":"Asha","vendor_type":"grocery","store_category_id":"g1","license_path":"u/a.jpg"},"missing":["City"],"phone":"+919876543210","other_login":null}""")
        assertEquals("draft", i.status); assertEquals(2, i.step); assertNull(i.reason); assertNull(i.otherLogin)
        assertTrue(i.form.isShop); assertEquals("g1", i.form.storeCategoryId); assertEquals("u/a.jpg", i.form.licensePath); assertNull(i.form.cityId)
        assertEquals("the login number is the WhatsApp number", "9876543210", i.form.whatsapp)
        assertEquals("9000000001", RegistrationInfo.from("""{"status":"pending","data":{"whatsapp":"+919000000001"},"phone":"+919876543210"}""").form.whatsapp)
        assertEquals("0101", RegistrationInfo.from("""{"status":"none","data":{},"phone":"+919876543210","other_login":"0101"}""").otherLogin)
    }

    @Test fun `numbers typed or pasted in any way`() {
        listOf("9876543210", "+91 98765 43210", "098765 43210", "91-9876543210", "98765432109").forEach { assertEquals("9876543210", cleanMobile(it)) }
        assertEquals("9198765432", cleanMobile("9198765432"))
        assertTrue(RegistrationForm.isMobile("+91 98765 43210")); assertFalse(RegistrationForm.isMobile("5876543210"))
    }

    @Test fun `messages when the code does not come or is wrong`() {
        assertEquals("Please wait 30 seconds before asking for a new code.", LoginMessages.codeNotSent(429, """{"code":429,"msg":"Please wait 30 seconds before asking for a new code."}"""))
        assertTrue(LoginMessages.codeNotSent(429, """{"msg":"For security purposes, you can only request this after 20 seconds."}""").startsWith("Too many codes"))
        assertEquals("Enter a valid Indian mobile number.", LoginMessages.codeNotSent(400, """{"msg":"Please enter a valid Indian mobile number."}"""))
        assertTrue(LoginMessages.codeNotSent(500, "<html>").startsWith("The code could not be sent"))
        assertTrue(LoginMessages.codeRefused(403, "x").startsWith("That code is wrong")); assertTrue(LoginMessages.codeRefused(null, "x").startsWith("No internet"))
    }
}
