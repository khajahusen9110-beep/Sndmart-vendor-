package com.example.data

import com.example.data.model.Order
import com.example.data.model.OrderItem
import com.squareup.moshi.Moshi
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Test

class OrderItemVariantTest {
    @Test fun anItemShowsTheVariantTheCustomerChose() {
        assertEquals("Brinjal (500 g)", OrderItem(product_name = "Brinjal", variant_label = "500 g").nameWithVariant)
        assertEquals("ನುಗ್ಗೆ ಕಾಯಿ (250 g)", OrderItem(product_name = "ನುಗ್ಗೆ ಕಾಯಿ", variant_label = "250 g").nameWithVariant)
    }

    @Test fun anItemWithoutAVariantIsJustItsName() {
        assertEquals("ಪಾಲಕ್ ಪಲ್ಲೆ", OrderItem(product_name = "ಪಾಲಕ್ ಪಲ್ಲೆ", variant_label = "").nameWithVariant)
        assertEquals("ಪಾಲಕ್ ಪಲ್ಲೆ", OrderItem(product_name = "ಪಾಲಕ್ ಪಲ್ಲೆ", variant_label = null).nameWithVariant)
        assertEquals("Item", OrderItem(variant_label = "  ").nameWithVariant)
    }

    @Test fun theServersAnswerKeepsTheVariantOfEveryLine() {
        // the three lines of order SND-B22A341800 as the server sends them: one without a variant, two with
        val json = """{"id":"o1","order_number":"SND-B22A341800","order_items":[
            {"id":"a","product_name":"ಪಾಲಕ್ ಪಲ್ಲೆ","variant_label":"","quantity":4.0,"unit_price":13.0,"total_price":52.0},
            {"id":"b","product_name":"ನುಗ್ಗೆ ಕಾಯಿ","variant_label":"250 g","quantity":2.0,"unit_price":30.0,"total_price":60.0},
            {"id":"c","product_name":"Brinjal","variant_label":"500 g","quantity":1.0,"unit_price":25.0,"total_price":25.0}]}"""
        val order = Moshi.Builder().build().adapter(Order::class.java).fromJson(json)
        assertNotNull(order)
        val lines = order!!.orderItems.orEmpty().map { "${it.intQuantity}x ${it.nameWithVariant}" }
        assertEquals(listOf("4x ಪಾಲಕ್ ಪಲ್ಲೆ", "2x ನುಗ್ಗೆ ಕಾಯಿ (250 g)", "1x Brinjal (500 g)"), lines)
    }
}
