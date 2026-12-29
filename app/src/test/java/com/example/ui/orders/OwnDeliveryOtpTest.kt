package com.example.ui.orders

import com.example.data.model.DeliveryMode
import com.example.data.model.OwnDeliveryOtpSent
import com.example.data.model.OwnDeliveryResult
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Own delivery: City Admin approval and the customer's OTP (20261220100000_own_delivery_approval_otp.sql). */
class OwnDeliveryOtpTest {
    @Test fun otpBoxKeepsFourDigits() {
        assertEquals("1234", cleanOtpInput("12a3 45"))
        assertEquals("0071", cleanOtpInput(" 0071 "))
        assertEquals("", cleanOtpInput("abc"))
    }

    @Test fun deliveredHasNoMessage() {
        assertNull(OwnDeliveryResult.parse("""{"ok": true}""").message)
        assertTrue(OwnDeliveryResult.parse("""{"ok": true, "already_delivered": true}""").ok)
    }

    @Test fun wrongOtpSaysTriesLeft() {
        assertEquals("Wrong OTP. Ask the customer again. 3 tries left.", OwnDeliveryResult.parse("""{"ok": false, "reason": "wrong_otp", "tries_left": 3}""").message)
        assertEquals("Wrong OTP. Ask the customer again. 1 try left.", OwnDeliveryResult.parse("""{"ok": false, "reason": "wrong_otp", "tries_left": 1}""").message)
        assertEquals("Wrong OTP 5 times. Try again after 15 minutes.", OwnDeliveryResult.parse("""{"ok": false, "reason": "wrong_otp", "tries_left": 0}""").message)
    }

    @Test fun lockedSaysHowLong() {
        assertEquals("Too many wrong OTPs. Try again after 1 minute.", OwnDeliveryResult.parse("""{"ok": false, "reason": "locked", "wait_minutes": 1}""").message)
        assertEquals("Too many wrong OTPs. Try again after 12 minutes.", OwnDeliveryResult.parse("""{"ok": false, "reason": "locked", "wait_minutes": 12}""").message)
    }

    @Test fun sendOtpMessages() {
        assertEquals("OTP sent to the customer's Sndmart app and WhatsApp.", OwnDeliveryOtpSent.parse("""{"ok": true, "app": true, "whatsapp": "template"}""").message)
        assertEquals("OTP sent to the customer's Sndmart app notifications.", OwnDeliveryOtpSent.parse("""{"ok": true, "app": true, "whatsapp": null}""").message)
        assertEquals("Sent just now. You can send again in 42 seconds.", OwnDeliveryOtpSent.parse("""{"ok": false, "reason": "wait", "seconds": 42}""").message)
        assertEquals("Mark the order out for delivery first.", OwnDeliveryOtpSent.parse("""{"ok": false, "reason": "not_ready"}""").message)
    }

    @Test fun ownDeliveryLockedUntilApproved() {
        val off = DeliveryMode.parse("""{"mode": "sndmart", "allowed": false, "open_own_deliveries": 0, "open_rider_deliveries": 2}""")
        assertFalse(off.allowed)
        assertFalse(off.canChooseOwn)
        assertTrue(DeliveryMode.parse("""{"mode": "sndmart", "allowed": true}""").canChooseOwn)
        // already on own delivery: the choice stays visible so the shop can switch back
        assertTrue(DeliveryMode.parse("""{"mode": "own", "allowed": false}""").canChooseOwn)
        // a server without the approval migration sends no "allowed" and decides by itself
        assertTrue(DeliveryMode.parse("""{"mode": "sndmart"}""").allowed)
    }

    /** 20261231150000_city_delivery_switch_admin_website.sql: no Sndmart delivery in the whole city. */
    @Test fun cityWithoutSndmartDelivery() {
        val off = DeliveryMode.parse("""{"mode": "own", "allowed": true, "city_delivery": false}""")
        assertTrue(off.isOwn)
        assertFalse(off.cityDelivery)
        // a server without that migration sends no "city_delivery": riders deliver as before
        assertTrue(DeliveryMode.parse("""{"mode": "sndmart", "allowed": false}""").cityDelivery)
    }
}
