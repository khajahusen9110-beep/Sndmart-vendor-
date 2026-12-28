package com.example.data.model

import com.squareup.moshi.Json
import com.squareup.moshi.JsonClass

@JsonClass(generateAdapter = true)
data class AuthRequest(
    val email: String? = null,
    val phone: String? = null,
    val password: String
)

@JsonClass(generateAdapter = true)
data class SignUpRequest(
    val email: String? = null,
    val phone: String? = null,
    val password: String
)

@JsonClass(generateAdapter = true)
data class VerifyOtpRequest(
    val phone: String? = null,
    val email: String? = null,
    val token: String,
    val type: String = "sms"
)

@JsonClass(generateAdapter = true)
data class AuthResponse(
    @Json(name = "access_token") val accessToken: String? = null,
    @Json(name = "token_type") val tokenType: String? = null,
    @Json(name = "expires_in") val expiresIn: Long? = null,
    @Json(name = "refresh_token") val refreshToken: String? = null,
    val user: AuthUser? = null,
    @Json(name = "error_description") val errorDescription: String? = null,
    val error: String? = null,
    val msg: String? = null,
    val message: String? = null
)

@JsonClass(generateAdapter = true)
data class AuthUser(
    val id: String,
    val email: String? = null,
    val phone: String? = null,
    @Json(name = "created_at") val createdAt: String? = null
)

@JsonClass(generateAdapter = true)
data class City(
    val id: String = "",
    val name: String = "",
    val state: String? = null,
    val status: String? = "active",
    @Json(name = "created_at") val createdAt: String? = null
)

@JsonClass(generateAdapter = true)
data class StorageUploadResponse(
    @Json(name = "Key") val key: String? = null,
    @Json(name = "Id") val id: String? = null,
    val message: String? = null,
    val error: String? = null,
    val statusCode: String? = null
)

data class SelectedDocument(
    val uriString: String? = null,
    val fileName: String,
    val fileSizeFormatted: String,
    val bytes: ByteArray,
    val extension: String,
    val mimeType: String
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (javaClass != other?.javaClass) return false
        other as SelectedDocument
        if (fileName != other.fileName) return false
        if (!bytes.contentEquals(other.bytes)) return false
        return true
    }

    override fun hashCode(): Int {
        var result = fileName.hashCode()
        result = 31 * result + bytes.contentHashCode()
        return result
    }
}

@JsonClass(generateAdapter = true)
data class Vendor(
    val id: String = "",
    @Json(name = "user_id") val userId: String = "",
    val name: String = "",
    @Json(name = "owner_name") val ownerName: String? = null,
    val phone: String? = null,
    val email: String? = null,
    @Json(name = "vendor_type") val vendorType: String? = "hotel",
    val address: String? = null,
    val latitude: Double? = null,
    val longitude: Double? = null,
    @Json(name = "opening_time") val openingTime: String? = null,
    @Json(name = "closing_time") val closingTime: String? = null,
    @Json(name = "banner_url") val bannerUrl: String? = null,
    @Json(name = "logo_url") val logoUrl: String? = null,
    @Json(name = "is_open") val isOpen: Boolean = true,
    @Json(name = "is_active") val isActive: Boolean = true,
    @Json(name = "approval_status") val approvalStatus: String = "pending", // 'pending', 'approved', 'rejected'
    @Json(name = "rejection_reason") val rejectionReason: String? = null,
    @Json(name = "commission_percent") val commissionPercent: Double? = null,
    @Json(name = "city_id") val cityId: String? = null,
    @Json(name = "food_license_url") val foodLicenseUrl: String? = null,
    @Json(name = "aadhar_document_url") val aadharDocumentUrl: String? = null,
    @Json(name = "is_featured") val isFeatured: Boolean? = false,
    @Json(name = "created_at") val createdAt: String? = null,
    // Shops: the confirmed category (decides which options the app shows) and the one asked for at registration
    @Json(name = "store_category_id") val storeCategoryId: String? = null,
    @Json(name = "requested_store_category_id") val requestedStoreCategoryId: String? = null
)

@JsonClass(generateAdapter = true)
data class Category(
    val id: String = "",
    @Json(name = "vendor_id") val vendorId: String = "",
    val name: String = "",
    @Json(name = "name_kn") val nameKn: String? = null,
    val slug: String? = null,
    @Json(name = "image_url") val imageUrl: String? = null,
    @Json(name = "sort_order") val sortOrder: Int? = 0,
    @Json(name = "is_active") val isActive: Boolean = true,
    @Json(name = "vendor_type") val vendorType: String? = "hotel",
    @Json(name = "city_id") val cityId: String? = null,
    @Json(name = "created_at") val createdAt: String? = null
)

@JsonClass(generateAdapter = true)
data class Product(
    val id: String = "",
    @Json(name = "vendor_id") val vendorId: String = "",
    @Json(name = "category_id") val categoryId: String? = null,
    val name: String = "",
    @Json(name = "name_kn") val nameKn: String? = null,
    val description: String? = null,
    val price: Double = 0.0,
    val mrp: Double? = null,
    val unit: String? = "piece",
    @Json(name = "stock_qty") val stockQty: Int? = null,
    @Json(name = "stock_quantity") val stockQuantity: Int? = null,
    @Json(name = "low_stock_threshold") val lowStockThreshold: Int? = null,
    @Json(name = "is_available") val isAvailable: Boolean = true,
    @Json(name = "is_featured") val isFeatured: Boolean = false,
    @Json(name = "image_url") val imageUrl: String? = null,
    @Json(name = "is_active") val isActive: Boolean = true,
    @Json(name = "available_from") val availableFrom: String? = null,
    @Json(name = "available_until") val availableUntil: String? = null,
    @Json(name = "created_at") val createdAt: String? = null,
    // Shops: made-to-order options (message / photo / notice) the customer is asked for
    @Json(name = "is_customizable") val isCustomizable: Boolean = false,
    @Json(name = "custom_allow_note") val customAllowNote: Boolean = true,
    @Json(name = "custom_allow_photo") val customAllowPhoto: Boolean = false,
    @Json(name = "custom_note_label") val customNoteLabel: String? = null,
    @Json(name = "custom_required") val customRequired: Boolean = false,
    @Json(name = "custom_lead_hours") val customLeadHours: Int = 0,
    @Json(name = "custom_extra_charge") val customExtraCharge: Double = 0.0,
    @Json(name = "min_order_qty") val minOrderQty: Int = 1,
    // Shops: the price is quoted by the shop for each request (the customer asks first)
    @Json(name = "needs_quote") val needsQuote: Boolean = false,
    val brand: String? = null
) {
    /** The maker ("Samsung"). The database fills in "sndmart" when a shop gave none. */
    val brandName: String? get() = brand?.trim()?.takeIf { it.isNotEmpty() && !it.equals("sndmart", ignoreCase = true) }
    val effectiveStock: Int get() = stockQty ?: stockQuantity ?: 0
    val isSoldOut: Boolean get() = effectiveStock <= 0
}

@JsonClass(generateAdapter = true)
data class Customer(
    val id: String? = null,
    val full_name: String? = null,
    val phone: String? = null
) {
    val fullName: String? get() = full_name
}

@JsonClass(generateAdapter = true)
data class Address(
    val address_line: String? = null,
    val landmark: String? = null,
    val recipient_name: String? = null,
    val phone: String? = null
) {
    val addressLine: String? get() = address_line
    val recipientName: String? get() = recipient_name
}

@JsonClass(generateAdapter = true)
data class OrderItem(
    val id: String = "",
    val product_name: String? = null,
    val quantity: Double? = 1.0,
    val unit_price: Double? = 0.0,
    val total_price: Double? = 0.0,
    val order_id: String? = null,
    val product_id: String? = null,
    val vendor_id: String? = null,
    val variant_label: String? = null,
    val name: String? = null,
    // Shops: what the customer wrote / the photo they added for this made-to-order line
    val custom_note: String? = null,
    val custom_photo_path: String? = null,
    // 'active' or 'rejected' (the store said it cannot give this item)
    val item_status: String? = null,
    val reject_reason: String? = null
) {
    val isRejected: Boolean get() = item_status == "rejected"
    val productName: String? get() = product_name ?: name
    val unitPrice: Double get() = unit_price ?: 0.0
    val totalPrice: Double get() = total_price ?: 0.0
    val displayName: String get() = product_name ?: name ?: "Item"
    /** The item with the size / weight / colour the customer chose, e.g. "Brinjal (500 g)". Just the name when there is no variant. */
    val nameWithVariant: String get() = displayName + (variant_label?.trim()?.takeIf { it.isNotEmpty() }?.let { " ($it)" } ?: "")
    val intQuantity: Int get() = quantity?.toInt() ?: 1
}

@JsonClass(generateAdapter = true)
data class Order(
    val id: String = "",
    val order_number: String? = null,
    val status: String? = "pending", // 'pending', 'confirmed', 'preparing', 'ready', 'out_for_delivery', 'delivered', 'cancelled', 'rejected'
    val subtotal: Double? = null,
    val discount_amount: Double? = null,
    val delivery_fee: Double? = null,
    val handling_fee: Double? = null,
    val total_amount: Double? = 0.0,
    val commission_amount: Double? = null,
    val vendor_amount: Double? = null,
    val notes: String? = null,
    val cooking_instructions: String? = null,
    val payment_status: String? = null,
    val payment_method: String? = null,
    val created_at: String? = null,
    val order_items: List<OrderItem>? = null,
    val customer: Customer? = null,
    val address: Address? = null,
    val vendor_id: String? = null,
    val customer_id: String? = null,
    val delivery_partner_id: String? = null,
    val address_id: String? = null,
    val slot_id: String? = null,
    val placed_at: String? = null,
    val city_id: String? = null,
    // Shops (Stores): a scheduled order has a chosen delivery window (UTC ISO)
    val scheduled_for: String? = null,
    val scheduled_until: String? = null,
    // when the shop may start preparing a scheduled order (before this the server refuses "Preparing")
    val prepare_from: String? = null,
    // where the order came from: "app" or "website" (the hotel's own website)
    val channel: String? = null,
    // who delivers it: "sndmart" (rider) or "vendor" (own delivery), fixed when the order was placed
    val delivery_by: String? = null,
    // "pickup" = the customer collects it at the shop (website orders)
    val fulfilment: String? = null,
    // "Table 5": ordered at a table of the hotel with its QR code
    val table_name: String? = null,
    // "waiting" = nobody in the hotel saw this guest at the table yet
    val table_check: String? = null
) {
    val isScheduled: Boolean get() = !scheduled_for.isNullOrBlank()
    val isWebsiteOrder: Boolean get() = channel == "website"
    val isOwnDelivery: Boolean get() = delivery_by == "vendor"
    val isTable: Boolean get() = !table_name.isNullOrBlank()
    /** First order of a guest at a table: look at the table before cooking. */
    val mustCheckGuest: Boolean get() = isTable && table_check == "waiting" && status?.lowercase() == "pending"
    val isPickup: Boolean get() = fulfilment == "pickup" && !isTable
    /** Cash still to be collected by the shop. */
    val cashToCollect: Boolean get() = payment_method?.lowercase() in setOf("cash", "cod") && payment_status?.lowercase() != "paid"
    /** The customer's number and address are shown only for orders the shop delivers itself (the server enforces this too). */
    val showsCustomerContact: Boolean get() = isOwnDelivery
    /**
     * A new order from the shop's own website that the shop also delivers itself: the shop accepts or rejects it.
     * Every other pending order waits for the City Admin first and is not shown.
     */
    val waitsForVendor: Boolean
        get() = status?.lowercase() == "pending" && isWebsiteOrder && isOwnDelivery &&
            (payment_method?.lowercase() != "upi" || payment_status?.lowercase() == "paid")
    val isVisibleToVendor: Boolean get() = status?.lowercase() != "pending" || waitsForVendor
    val scheduledForMillis: Long? get() = parseIsoMillis(scheduled_for)
    val prepareFromMillis: Long? get() = parseIsoMillis(prepare_from)
    val orderNumber: String? get() = order_number
    val discountAmount: Double? get() = discount_amount
    val deliveryFee: Double? get() = delivery_fee
    val handlingFee: Double? get() = handling_fee
    val totalAmount: Double get() = total_amount ?: 0.0
    val commissionAmount: Double? get() = commission_amount
    val vendorAmount: Double? get() = vendor_amount
    val paymentStatus: String? get() = payment_status
    val paymentMethod: String? get() = payment_method
    val createdAt: String? get() = created_at
    val orderItems: List<OrderItem>? get() = order_items
    val cookingInstructions: String? get() = cooking_instructions?.takeIf { it.isNotBlank() }

    val customerName: String?
        get() = customer?.full_name?.takeIf { it.isNotBlank() } ?: "Customer"

    val customerPhone: String?
        get() = customer?.phone?.takeIf { it.isNotBlank() }

    val deliveryAddress: String?
        get() {
            val line = address?.address_line?.takeIf { it.isNotBlank() }
            val landmark = address?.landmark?.takeIf { it.isNotBlank() }
            return when {
                line != null && landmark != null -> "$line, Landmark: $landmark"
                line != null -> line
                landmark != null -> landmark
                else -> null
            }
        }
}

@JsonClass(generateAdapter = true)
data class OrderStatusHistory(
    val id: String? = null,
    @Json(name = "order_id") val orderId: String? = null,
    val status: String? = null,
    val notes: String? = null,
    @Json(name = "created_at") val createdAt: String? = null
)

enum class WalletTransactionKind {
    CREDIT,   // Credit, order_credit: green "+₹...", positive inflow
    DEBIT,    // Debit, withdrawal, penalty: red "-₹...", deduction
    NEUTRAL   // Unknown, refund, adjustment: neutral styling, not silently credit
}

@JsonClass(generateAdapter = true)
data class WalletTransaction(
    val id: String = "",
    @Json(name = "vendor_id") val vendorId: String = "",
    @Json(name = "order_id") val orderId: String? = null,
    val type: String = "credit", // 'credit', 'debit', 'order_credit', 'withdrawal', 'penalty', 'adjustment', 'refund'
    val amount: Double = 0.0,
    val description: String? = null,
    @Json(name = "created_at") val createdAt: String? = null
) {
    val kind: WalletTransactionKind
        get() {
            val normType = type.trim().lowercase()
            return when {
                normType in listOf("credit", "order_credit") -> WalletTransactionKind.CREDIT
                normType in listOf("debit", "withdrawal") -> WalletTransactionKind.DEBIT
                amount < 0.0 -> WalletTransactionKind.DEBIT
                normType in listOf("penalty") -> WalletTransactionKind.DEBIT
                normType in listOf("refund", "adjustment") -> {
                    if (amount < 0.0) WalletTransactionKind.DEBIT else WalletTransactionKind.NEUTRAL
                }
                normType.contains("debit") -> WalletTransactionKind.DEBIT
                else -> WalletTransactionKind.NEUTRAL
            }
        }

    val isCredit: Boolean
        get() = kind == WalletTransactionKind.CREDIT

    val isDebit: Boolean
        get() = kind == WalletTransactionKind.DEBIT

    val isNeutral: Boolean
        get() = kind == WalletTransactionKind.NEUTRAL
}

@JsonClass(generateAdapter = true)
data class VendorWalletResponse(
    @Json(name = "vendor_id") val vendorId: String? = null,
    val balance: Double = 0.0,
    val rules: WithdrawalRules? = null,
    val transactions: List<WalletTransaction>? = null
)

/** The city's withdrawal rules (set by the City Admin); the server enforces them, the app only explains them. */
@JsonClass(generateAdapter = true)
data class WithdrawalRules(
    @Json(name = "min_withdrawal") val minWithdrawal: Double = 0.0,
    @Json(name = "max_withdrawal") val maxWithdrawal: Double? = null,
    @Json(name = "days_text") val daysText: String = "Any day",
    @Json(name = "can_withdraw_today") val canWithdrawToday: Boolean = true
) {
    /** One line for the vendor, e.g. "Minimum ₹500 · Mon, Thu · up to ₹10,000 at a time". Empty when there are no rules. */
    fun summary(format: (Double) -> String): String = listOfNotNull(
        minWithdrawal.takeIf { it > 0 }?.let { "Minimum ${format(it)}" },
        daysText.takeIf { it != "Any day" },
        maxWithdrawal?.let { "up to ${format(it)} at a time" }
    ).joinToString(" · ")
}

@JsonClass(generateAdapter = true)
data class Payout(
    val id: String = "",
    @Json(name = "vendor_id") val vendorId: String = "",
    @Json(name = "gross_amount") val grossAmount: Double = 0.0,
    @Json(name = "commission_amount") val commissionAmount: Double = 0.0,
    @Json(name = "net_amount") val netAmount: Double = 0.0,
    val status: String = "pending", // 'pending', 'paid', 'failed'
    @Json(name = "paid_at") val paidAt: String? = null,
    @Json(name = "created_at") val createdAt: String? = null
)

@JsonClass(generateAdapter = true)
data class Withdrawal(
    val id: String = "",
    @Json(name = "vendor_id") val vendorId: String = "",
    @Json(name = "city_id") val cityId: String? = null,
    val amount: Double = 0.0,
    val status: String = "pending", // 'pending', 'approved', 'paid', 'rejected'
    val note: String? = null,
    @Json(name = "rejection_reason") val rejectionReason: String? = null,
    @Json(name = "commission_amount") val commissionAmount: Double? = null,
    @Json(name = "net_payable_amount") val netPayableAmount: Double? = null,
    @Json(name = "paid_at") val paidAt: String? = null,
    @Json(name = "created_at") val createdAt: String? = null,
    @Json(name = "updated_at") val updatedAt: String? = null,
    // Copy of the payout account taken by the server when the request was made
    @Json(name = "payout_details") val payoutDetails: PayoutDetailsSnapshot? = null
)

@JsonClass(generateAdapter = true)
data class PayoutDetailsSnapshot(
    @Json(name = "payout_method") val payoutMethod: String? = null,
    @Json(name = "account_holder_name") val accountHolderName: String? = null,
    @Json(name = "account_number") val accountNumber: String? = null,
    @Json(name = "ifsc_code") val ifscCode: String? = null,
    @Json(name = "bank_name") val bankName: String? = null,
    @Json(name = "upi_id") val upiId: String? = null,
    @Json(name = "is_verified") val isVerified: Boolean? = null
) {
    /** e.g. "UPI: name@okaxis" or "SBI A/c ••••1234". */
    val summary: String
        get() = payoutAccountSummary(payoutMethod, bankName, accountNumber, upiId)
}

/** One row per hotel; changing it resets [isVerified] until the City Admin verifies it again. */
@JsonClass(generateAdapter = true)
data class VendorBankDetails(
    @Json(name = "vendor_id") val vendorId: String = "",
    @Json(name = "payout_method") val payoutMethod: String = "",
    @Json(name = "account_holder_name") val accountHolderName: String? = null,
    @Json(name = "account_number") val accountNumber: String? = null,
    @Json(name = "ifsc_code") val ifscCode: String? = null,
    @Json(name = "bank_name") val bankName: String? = null,
    @Json(name = "upi_id") val upiId: String? = null,
    @Json(name = "is_verified") val isVerified: Boolean = false,
    @Json(name = "verified_at") val verifiedAt: String? = null,
    @Json(name = "updated_at") val updatedAt: String? = null
) {
    val isUpi: Boolean get() = payoutMethod.equals("upi", ignoreCase = true)

    /** e.g. "UPI: name@okaxis" or "SBI A/c ••••1234". */
    val summary: String
        get() = payoutAccountSummary(payoutMethod, bankName, accountNumber, upiId)
}

/** Only the last 4 digits of a bank account are ever shown. */
fun maskAccountNumber(accountNumber: String?): String {
    val digits = accountNumber?.trim().orEmpty()
    return if (digits.length <= 4) digits else "••••" + digits.takeLast(4)
}

private fun payoutAccountSummary(method: String?, bankName: String?, accountNumber: String?, upiId: String?): String =
    if (method.equals("upi", ignoreCase = true)) {
        "UPI: ${upiId.orEmpty()}"
    } else {
        val bank = bankName?.takeIf { it.isNotBlank() } ?: "Bank"
        "$bank A/c ${maskAccountNumber(accountNumber)}"
    }

@JsonClass(generateAdapter = true)
data class ReviewCustomer(
    @Json(name = "full_name") val fullName: String? = null
)

@JsonClass(generateAdapter = true)
data class Review(
    val id: String = "",
    @Json(name = "vendor_id") val vendorId: String = "",
    @Json(name = "order_id") val orderId: String? = null,
    @Json(name = "customer_id") val customerId: String? = null,
    val rating: Double = 5.0,
    val comment: String? = null,
    @Json(name = "order_number") val orderNumber: String? = null,
    @Json(name = "customer") val customer: ReviewCustomer? = null,
    @Json(name = "profiles") val profilesCustomer: ReviewCustomer? = null,
    @Json(name = "customer_name") val rawCustomerName: String? = null,
    @Json(name = "created_at") val createdAt: String? = null
) {
    val customerName: String?
        get() = customer?.fullName?.takeIf { it.isNotBlank() }
            ?: profilesCustomer?.fullName?.takeIf { it.isNotBlank() }
            ?: rawCustomerName?.takeIf { it.isNotBlank() }
            ?: "Customer"
}

@JsonClass(generateAdapter = true)
data class OperatingHour(
    val id: String = "",
    @Json(name = "vendor_id") val vendorId: String = "",
    @Json(name = "day_of_week") val dayOfWeek: String? = null,
    @Json(name = "start_time") val startTime: String = "08:00",
    @Json(name = "end_time") val endTime: String = "22:00",
    @Json(name = "is_active") val isActive: Boolean = true,
    @Json(name = "is_closed") val isClosed: Boolean = false
) {
    val isSlotActive: Boolean
        get() = isActive && !isClosed
}

@JsonClass(generateAdapter = true)
data class FcmTokenRegistration(
    val id: String? = null,
    @Json(name = "vendor_id") val vendorId: String,
    @Json(name = "vendor_type") val vendorType: String = "hotel",
    @Json(name = "vendor_email") val vendorEmail: String? = null,
    @Json(name = "fcm_token") val fcmToken: String,
    val platform: String = "android",
    @Json(name = "is_active") val isActive: Boolean = true,
    @Json(name = "firebase_project") val firebaseProject: String = "native_vendor"
)

@JsonClass(generateAdapter = true)
data class AppVersionInfo(
    val id: String? = null,
    val platform: String? = null,
    @Json(name = "min_version_code") val minVersionCode: Int? = null,
    @Json(name = "latest_version_code") val latestVersionCode: Int? = null,
    @Json(name = "minimum_supported_version") val minimumSupportedVersion: String? = null,
    @Json(name = "current_version") val currentVersion: String? = null,
    @Json(name = "force_update") val forceUpdate: Boolean = false,
    @Json(name = "update_message") val updateMessage: String? = null,
    @Json(name = "update_url") val updateUrl: String? = null
)

@JsonClass(generateAdapter = true)
data class AppSettingItem(
    val key: String? = null,
    val value: Map<String, Any?>? = null
) {
    val isMaintenanceEnabled: Boolean
        get() {
            val enabledVal = value?.get("enabled")
            return (enabledVal as? Boolean) == true || enabledVal?.toString()?.equals("true", ignoreCase = true) == true
        }

    val maintenanceMessage: String?
        get() = value?.get("message")?.toString()
}

@JsonClass(generateAdapter = true)
data class TestAlertResponse(
    val sent: Boolean = false,
    val reason: String? = null
)




/** A shop category a new shop can register under (Kirana, Vegetables & Fruits, Bakery ...). The City Admin confirms it. */
@JsonClass(generateAdapter = true)
data class StoreCategoryOption(
    val id: String = "",
    val key: String = "",
    val name: String = "",
    @Json(name = "name_kn") val nameKn: String? = null
)


/** What a shop asks the customer for on one product (message, photo, notice in hours). */
data class ProductCustomization(
    val enabled: Boolean = false,
    val allowNote: Boolean = true,
    val allowPhoto: Boolean = false,
    val noteLabel: String? = null,
    val required: Boolean = false,
    val leadHours: Int = 0,
    /** Sizes / options with their own price (null = leave the product's variants untouched) */
    val variants: List<VariantInput>? = null,
    /** Extra charge per piece when the customer customises (message / photo) */
    val extraCharge: Double = 0.0,
    /** Original price (MRP) for an offer: the app shows the discount. null = no offer */
    val mrp: Double? = null,
    /** Smallest quantity a customer can order */
    val minOrderQty: Int = 1,
    /** The price is quoted by the shop for each request */
    val needsQuote: Boolean = false,
    /** The maker ("Samsung"); empty = none, null = not asked, leave it as it is */
    val brand: String? = null
) {
    /** Shop rules that apply to every shop product, customisable or not */
    fun shopMap(): Map<String, Any?> = mapOf("mrp" to mrp, "min_order_qty" to minOrderQty.coerceIn(1, 1000), "needs_quote" to needsQuote) +
        // "sndmart" is the database's word for "no brand"; "veg_market" belongs to another part of Sndmart
        listOfNotNull(brand?.let { "brand" to it.trim().take(40).takeIf { b -> b.isNotEmpty() && !b.equals("veg_market", ignoreCase = true) }.let { b -> b ?: "sndmart" } })

    fun toMap(): Map<String, Any?> = mapOf(
        "is_customizable" to enabled,
        "custom_allow_note" to allowNote,
        "custom_allow_photo" to allowPhoto,
        "custom_note_label" to noteLabel?.trim()?.ifBlank { null },
        "custom_required" to required,
        "custom_lead_hours" to leadHours.coerceIn(0, 168),
        "custom_extra_charge" to extraCharge.coerceAtLeast(0.0)
    )
}


/** A size / weight / colour option of a shop product, as typed in the product form. */
data class VariantInput(val id: String? = null, val label: String, val price: Double, val isAvailable: Boolean = true)

@JsonClass(generateAdapter = true)
data class ProductVariant(
    val id: String = "",
    @Json(name = "product_id") val productId: String = "",
    val label: String = "",
    val price: Double = 0.0,
    @Json(name = "is_available") val isAvailable: Boolean = true,
    @Json(name = "is_active") val isActive: Boolean = true
)


@JsonClass(generateAdapter = true)
data class StoreCategoryInfo(
    val id: String = "",
    val key: String = "",
    val name: String = "",
    @Json(name = "name_kn") val nameKn: String? = null,
    val template: String? = null
)


/** The dashboard numbers as saved on the phone (see LiveCache). */
@JsonClass(generateAdapter = true)
data class DashboardSnapshot(
    val ordersTodayCount: Int = 0,
    val deliveredOrdersTodayCount: Int = 0,
    val earningsTodaySum: Double = 0.0,
    val todayEarningsVendorAmount: String? = null,
    val foodSalesTodayDelivered: Double = 0.0,
    val confirmedOrdersCount: Int = 0,
    val averageRating: Double = 0.0,
    val walletBalance: Double = 0.0,
    val hasValidWalletBalance: Boolean = false,
    val recentOrders: List<Order> = emptyList()
)


/** "2026-11-23T04:30:00+00:00" (UTC) -> epoch millis; null when missing or unreadable. */
internal fun parseIsoMillis(iso: String?): Long? {
    if (iso.isNullOrBlank()) return null
    return try {
        java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", java.util.Locale.US).apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }
            .parse(iso.take(19))?.time
    } catch (_: Exception) { null }
}


/** A customer's request for a price (custom work), read by hand from the server's JSON. */
data class VendorQuote(
    val id: String, val customerName: String, val productName: String, val basePrice: Double?, val variantLabel: String?, val quantity: Int,
    val note: String?, val photoPath: String?, val status: String, val quotedUnitPrice: Double?, val vendorNote: String?,
    val expiresAt: String?, val validUntil: String?, val createdAt: String?
) {
    val statusLabel get() = when (status) {
        "requested" -> "Needs your price"; "quoted" -> "Price sent"; "accepted" -> "Accepted"; "declined" -> "Declined"
        "cancelled" -> "Cancelled"; "expired" -> "Expired"; "used" -> "Ordered"; else -> status
    }
    companion object {
        private fun JSONObjectS(o: org.json.JSONObject, k: String): String? = if (o.isNull(k)) null else o.optString(k).takeIf { it.isNotBlank() }
        private fun JSONObjectD(o: org.json.JSONObject, k: String): Double? = if (o.isNull(k)) null else o.optDouble(k)
        fun listFrom(raw: String): List<VendorQuote> {
            val a = org.json.JSONArray(raw)
            return (0 until a.length()).map { i ->
                val o = a.getJSONObject(i)
                VendorQuote(o.getString("id"), o.optString("customer_name", "Customer"), o.optString("product_name"), JSONObjectD(o, "base_price"), JSONObjectS(o, "variant_label"),
                    o.optDouble("quantity", 1.0).toInt(), JSONObjectS(o, "note"), JSONObjectS(o, "photo_path"), o.optString("status"), JSONObjectD(o, "quoted_unit_price"),
                    JSONObjectS(o, "vendor_note"), JSONObjectS(o, "expires_at"), JSONObjectS(o, "valid_until"), JSONObjectS(o, "created_at"))
            }
        }
    }
}
