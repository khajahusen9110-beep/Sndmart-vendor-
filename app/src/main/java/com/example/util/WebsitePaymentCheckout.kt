package com.example.util

import android.app.Activity
import android.util.Log
import com.example.data.model.WebsitePayOrder
import com.razorpay.Checkout
import org.json.JSONObject

/** Opens Razorpay Checkout for the vendor's website plan or AI credits. The amount and the order come from the server. */
object WebsitePaymentCheckout {
    fun open(activity: Activity, order: WebsitePayOrder, phone: String?): Result<Unit> = try {
        val checkout = Checkout()
        checkout.setKeyID(order.keyId)
        val options = JSONObject().apply {
            put("key", order.keyId)
            if (order.subscriptionId != null) put("subscription_id", order.subscriptionId) // auto pay: Razorpay knows the amount
            else {
                put("amount", order.amountPaise)
                put("currency", "INR")
                put("order_id", order.razorpayOrderId)
            }
            put("name", "Sndmart")
            put("description", order.description)
            val digits = phone.orEmpty().filter { it.isDigit() }.takeLast(10)
            if (digits.length == 10) put("prefill", JSONObject().put("contact", "+91$digits").put("email", "$digits@sndmart.in"))
        }
        checkout.open(activity, options)
        Result.success(Unit)
    } catch (e: Exception) {
        Log.e("WebsitePayment", "Could not open Razorpay", e)
        Result.failure(e)
    }
}
