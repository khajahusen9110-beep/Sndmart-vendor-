package com.example.data.model

import org.json.JSONObject

/** The answers of a new shop owner. Saved on the server after every change, so the form goes on where it stopped. */
data class RegistrationForm(
    val ownerName: String = "",
    val shopName: String = "",
    val whatsapp: String = "",
    val isShop: Boolean = false,
    val storeCategoryId: String? = null,
    val cityId: String? = null,
    val address: String = "",
    val latitude: Double? = null,
    val longitude: Double? = null,
    val openingTime: String = "09:00",
    val closingTime: String = "22:00",
    val licensePath: String? = null,
    val aadhaarPath: String? = null
) {
    fun toMap(): Map<String, Any?> = mapOf(
        "owner_name" to ownerName, "shop_name" to shopName, "whatsapp" to whatsapp, "vendor_type" to if (isShop) "grocery" else "hotel",
        "store_category_id" to storeCategoryId.takeIf { isShop }, "city_id" to cityId, "address" to address,
        "latitude" to latitude?.let { decimal(it) }, "longitude" to longitude?.let { decimal(it) },
        "opening_time" to openingTime, "closing_time" to closingTime, "license_path" to licensePath, "aadhaar_path" to aadhaarPath
    ).filterValues { it != null && it != "" }

    /** The first thing that is not right on this step, in plain words; null = go on. */
    fun problem(step: Int): String? = when (step) {
        1 -> when {
            isShop && storeCategoryId == null -> "Choose what your shop sells."
            shopName.trim().length < 2 -> if (isShop) "Enter the name of your shop." else "Enter the name of your hotel or restaurant."
            ownerName.trim().length < 2 -> "Enter the owner's name."
            !isMobile(whatsapp) -> "Enter a 10-digit WhatsApp number."
            cityId == null -> "Choose your city."
            else -> null
        }
        2 -> when {
            latitude == null || longitude == null -> "Set the place on the map: tap Detect, or open the map and put the pin on your shop."
            address.trim().length < 5 -> "Enter the full address."
            !isTime(openingTime) || !isTime(closingTime) -> "Enter the times like 09:00 and 22:00."
            else -> null
        }
        else -> when {
            licensePath == null -> if (isShop) "Upload a photo of your shop licence." else "Upload a photo of your food licence."
            aadhaarPath == null -> "Upload a photo of the owner's Aadhaar card."
            else -> null
        }
    }

    /** The first step that still needs something; the last step when all is there. */
    fun firstOpenStep(): Int = (1..STEPS).firstOrNull { problem(it) != null } ?: STEPS

    companion object {
        const val STEPS = 3

        fun isTime(s: String) = Regex("^([01]?\\d|2[0-3]):[0-5]\\d$").matches(s.trim())
        fun isMobile(s: String): Boolean {
            val d = s.filter(Char::isDigit)
            return Regex("^(91|0)?[6-9]\\d{9}$").matches(d)
        }
        // never 1.0E-4 style numbers: the server reads plain decimals
        private fun decimal(d: Double): String = java.math.BigDecimal(d).setScale(7, java.math.RoundingMode.HALF_UP).stripTrailingZeros().toPlainString()

        fun from(o: JSONObject?): RegistrationForm {
            fun text(k: String) = if (o == null || o.isNull(k)) null else o.optString(k).takeIf { it.isNotBlank() }
            return RegistrationForm(
                ownerName = text("owner_name").orEmpty(), shopName = text("shop_name").orEmpty(), whatsapp = text("whatsapp").orEmpty(),
                isShop = text("vendor_type") == "grocery", storeCategoryId = text("store_category_id"), cityId = text("city_id"), address = text("address").orEmpty(),
                latitude = text("latitude")?.toDoubleOrNull(), longitude = text("longitude")?.toDoubleOrNull(),
                openingTime = text("opening_time") ?: "09:00", closingTime = text("closing_time") ?: "22:00",
                licensePath = text("license_path"), aadhaarPath = text("aadhaar_path")
            )
        }
    }
}

/** Where the application of this number stands: none, draft, pending, rejected or approved. */
data class RegistrationInfo(
    val status: String,
    val reason: String? = null,
    val step: Int = 1,
    val form: RegistrationForm = RegistrationForm(),
    val phone: String? = null,
    /** Last 4 digits of the number the shop really logs in with, when this number is only its contact number. */
    val otherLogin: String? = null
) {
    companion object {
        fun from(raw: String): RegistrationInfo {
            val o = JSONObject(raw)
            fun text(k: String) = if (o.isNull(k)) null else o.optString(k).takeIf { it.isNotBlank() }
            val phone = text("phone")
            var form = RegistrationForm.from(o.optJSONObject("data"))
            // the number of the login is the WhatsApp number until the owner types another one
            if (form.whatsapp.isBlank() && phone != null) form = form.copy(whatsapp = phone.filter(Char::isDigit).takeLast(10))
            else if (RegistrationForm.isMobile(form.whatsapp)) form = form.copy(whatsapp = form.whatsapp.filter(Char::isDigit).takeLast(10))
            return RegistrationInfo(text("status") ?: "none", text("reason"), o.optInt("step", 1).coerceIn(1, RegistrationForm.STEPS), form, phone, text("other_login"))
        }
    }
}
