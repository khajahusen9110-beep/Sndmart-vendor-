package com.example.data.network

import com.example.data.model.*
import okhttp3.RequestBody
import retrofit2.Response
import retrofit2.http.*

interface SupabaseApi {
    companion object {
        const val ORDERS_SELECT = "id,order_number,status,subtotal,discount_amount,delivery_fee,handling_fee,total_amount,commission_amount,vendor_amount,notes,cooking_instructions,payment_status,payment_method,created_at,scheduled_for,scheduled_until,prepare_from,customer_id,address_id,channel,delivery_by,fulfilment,table_name,table_check,order_items(id,product_name,variant_label,quantity,unit_price,total_price,custom_note,custom_photo_path,item_status,reject_reason),address:customer_addresses!orders_address_id_fkey(address_line,landmark,recipient_name)"
    }


    // 1. Auth Login & Registration (GoTrue)
    @POST("auth/v1/token?grant_type=password")
    suspend fun signInWithPassword(
        @Body request: AuthRequest
    ): Response<AuthResponse>

    @POST("auth/v1/signup")
    suspend fun signUp(
        @Body request: SignUpRequest
    ): Response<AuthResponse>

    @POST("auth/v1/verify")
    suspend fun verifyOtp(
        @Body request: VerifyOtpRequest
    ): Response<AuthResponse>

    @POST("auth/v1/token?grant_type=refresh_token")
    suspend fun refreshToken(
        @Body request: Map<String, String>
    ): Response<AuthResponse>

    // Sends a login OTP to an existing user's phone (WhatsApp first, SMS as backup: the server's send-sms-hook does it)
    @POST("auth/v1/otp")
    suspend fun sendPhoneOtp(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    // Changes the signed-in user's password
    @PUT("auth/v1/user")
    suspend fun updateAuthUser(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @GET("auth/v1/user")
    suspend fun getAuthUser(): Response<AuthUser>

    // Revokes every other session of this user (single-device login); the current session stays.
    @POST("auth/v1/logout")
    suspend fun logoutOtherSessions(
        @Query("scope") scope: String = "others"
    ): Response<Unit>

    // One shop category (its template decides which options the vendor app shows)
    @GET("rest/v1/store_categories")
    suspend fun getStoreCategoryInfo(
        @Query("id") idFilter: String,
        @Query("select") select: String = "id,key,name,name_kn,template"
    ): Response<List<StoreCategoryInfo>>

    // Shop categories a new shop can register under (public list of the active ones).
    @GET("rest/v1/store_categories")
    suspend fun getStoreCategories(
        @Query("select") select: String = "id,key,name,name_kn",
        @Query("is_active") isActive: String = "eq.true",
        @Query("order") order: String = "sort_order.asc"
    ): Response<List<StoreCategoryOption>>

    // 1.1 Cities table - matching exact query: .from('cities').select('id, name').eq('status', 'active').order('name')
    @GET("rest/v1/cities")
    suspend fun getCities(
        @Query("select") select: String = "id,name",
        @Query("status") statusFilter: String? = "eq.active",
        @Query("order") order: String = "name.asc"
    ): Response<List<City>>

    // 1.2 Profiles table
    @GET("rest/v1/profiles")
    suspend fun getProfiles(
        @Query("id") idFilter: String,
        @Query("select") select: String = "id,full_name,phone"
    ): Response<List<Customer>>

    @POST("rest/v1/profiles")
    @Headers("Prefer: return=representation,resolution=merge-duplicates")
    suspend fun insertProfile(
        @Query("on_conflict") onConflict: String = "id",
        @Body profile: Map<String, @JvmSuppressWildcards Any?>
    ): Response<List<Map<String, Any>>>

    // 2. Vendors table
    @GET("rest/v1/vendors")
    suspend fun getVendorByUserId(
        @Query("user_id") userIdFilter: String = "eq.",
        @Query("select") select: String = "*"
    ): Response<List<Vendor>>

    @POST("rest/v1/vendors")
    @Headers("Prefer: return=representation")
    suspend fun insertVendor(
        @Body vendor: Map<String, @JvmSuppressWildcards Any?>
    ): Response<List<Vendor>>

    @PATCH("rest/v1/vendors")
    @Headers("Prefer: return=representation")
    suspend fun updateVendor(
        @Query("id") vendorIdFilter: String,
        @Body updates: Map<String, @JvmSuppressWildcards Any?>
    ): Response<List<Vendor>>

    // 3. Categories table
    @GET("rest/v1/categories")
    suspend fun getCategories(
        @Query("vendor_id") vendorIdFilter: String,
        @Query("select") select: String = "*",
        @Query("order") order: String = "name.asc"
    ): Response<List<Category>>

    @POST("rest/v1/categories")
    @Headers("Prefer: return=representation")
    suspend fun createCategory(
        @Body category: Map<String, @JvmSuppressWildcards Any?>
    ): Response<List<Category>>

    @PATCH("rest/v1/categories")
    @Headers("Prefer: return=representation")
    suspend fun updateCategory(
        @Query("id") categoryIdFilter: String,
        @Body updates: Map<String, @JvmSuppressWildcards Any?>
    ): Response<List<Category>>

    @DELETE("rest/v1/categories")
    @Headers("Prefer: return=representation")
    suspend fun deleteCategory(
        @Query("id") categoryIdFilter: String
    ): Response<List<Category>>

    // Short-lived link to a customer's photo for a made-to-order line (private bucket)
    @POST("storage/v1/object/sign/custom-order-photos/{path}")
    suspend fun signCustomPhoto(
        @retrofit2.http.Path("path", encoded = true) path: String,
        @Body body: Map<String, @JvmSuppressWildcards Any?>
    ): Response<okhttp3.ResponseBody>

    // 4. Products table
    @GET("rest/v1/products")
    suspend fun getProducts(
        @Query("vendor_id") vendorIdFilter: String,
        @Query("select") select: String = "id,vendor_id,category_id,name,description,price,unit,image_url,is_active,stock_qty,is_available,available_from,available_until,created_at,is_customizable,custom_allow_note,custom_allow_photo,custom_note_label,custom_required,custom_lead_hours,custom_extra_charge,min_order_qty,mrp,needs_quote,brand",
        @Query("order") order: String = "created_at.desc",
        @Query("limit") limit: Int? = 30,
        @Query("offset") offset: Int? = 0
    ): Response<List<Product>>

    // Many products in one request (bulk import); every row carries the same keys
    @POST("rest/v1/products")
    @Headers("Prefer: return=minimal")
    suspend fun createProductsBulk(@Body rows: List<@JvmSuppressWildcards Map<String, @JvmSuppressWildcards Any?>>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/products")
    @Headers("Prefer: return=representation")
    suspend fun createProduct(
        @Body product: Map<String, @JvmSuppressWildcards Any?>
    ): Response<List<Product>>

    // Sizes / options of a shop product
    @GET("rest/v1/product_variants")
    suspend fun getProductVariants(
        @Query("product_id") productIdFilter: String,
        @Query("is_active") isActive: String = "eq.true",
        @Query("select") select: String = "id,product_id,label,price,is_available,is_active",
        @Query("order") order: String = "price.asc"
    ): Response<List<ProductVariant>>

    @POST("rest/v1/product_variants")
    suspend fun createProductVariants(@Body rows: List<@JvmSuppressWildcards Map<String, @JvmSuppressWildcards Any?>>): Response<okhttp3.ResponseBody>

    @PATCH("rest/v1/product_variants")
    suspend fun updateProductVariant(
        @Query("id") idFilter: String,
        @Body updates: Map<String, @JvmSuppressWildcards Any?>
    ): Response<okhttp3.ResponseBody>

    @PATCH("rest/v1/products")
    @Headers("Prefer: return=representation")
    suspend fun updateProduct(
        @Query("id") productIdFilter: String,
        @Body updates: Map<String, @JvmSuppressWildcards Any?>
    ): Response<List<Product>>

    @DELETE("rest/v1/products")
    @Headers("Prefer: return=representation")
    suspend fun deleteProduct(
        @Query("id") productIdFilter: String
    ): Response<List<Product>>

    // 5. Orders table (with nested order_items and customer address)
    @GET("rest/v1/orders")
    suspend fun getOrders(
        @Query("vendor_id") vendorIdFilter: String,
        @Query("status") statusFilter: String = "in.(confirmed,preparing,ready,out_for_delivery,delivered,cancelled,rejected)",
        @Query("select") select: String = ORDERS_SELECT,
        @Query("order") order: String = "created_at.desc,id.desc",
        @Query("limit") limit: Int? = 20,
        @Query("offset") offset: Int? = 0
    ): Response<List<Order>>

    @GET("rest/v1/orders")
    suspend fun getTodayOrders(
        @Query("vendor_id") vendorIdFilter: String,
        @Query("created_at") createdAtGte: String,
        @Query("created_at") createdAtLt: String,
        @Query("status") statusFilter: String = "in.(confirmed,preparing,ready,out_for_delivery,delivered,cancelled,rejected)",
        @Query("select") select: String = "id,order_number,status,subtotal,discount_amount,delivery_fee,handling_fee,total_amount,commission_amount,vendor_amount,notes,cooking_instructions,payment_status,payment_method,created_at",
        @Query("order") order: String = "created_at.desc,id.desc",
        @Query("limit") limit: Int? = 1000
    ): Response<List<Order>>

    @PATCH("rest/v1/orders")
    @Headers("Prefer: return=representation")
    suspend fun updateOrderStatus(
        @Query("id") orderIdFilter: String,
        @Query("status") currentStatusFilter: String?,
        @Body updates: Map<String, @JvmSuppressWildcards Any?>
    ): Response<List<Order>>

    // 6. Order Status History
    @GET("rest/v1/order_status_history")
    suspend fun getOrderStatusHistory(
        @Query("order_id") orderIdFilter: String,
        @Query("select") select: String = "status,created_at",
        @Query("order") order: String = "created_at.asc"
    ): Response<List<OrderStatusHistory>>

    // The store cannot give one item of an order: the total, refund and everyone's screen follow
    // The shop's own logo (shown on its card and page in the customer app)
    @POST("rest/v1/rpc/vendor_set_logo")
    suspend fun setStoreLogo(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    // One discount on every item of the store (0 = remove it)
    @POST("rest/v1/rpc/vendor_set_all_discount")
    suspend fun setAllDiscount(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_reject_order_item")
    suspend fun rejectOrderItem(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    // Remote control: banners, notices and flags from the City Admin (no app update needed)
    @POST("rest/v1/rpc/get_remote_config")
    suspend fun getRemoteConfig(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    // Price quotes for custom work
    @POST("rest/v1/rpc/vendor_quotes_list")
    suspend fun vendorQuotesList(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_quote_send")
    suspend fun vendorQuoteSend(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_quote_decline")
    suspend fun vendorQuoteDecline(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    // The hotel's own website (slug.sndmart.in): "My Website" screen
    @POST("rest/v1/rpc/vendor_get_my_website")
    suspend fun vendorGetMyWebsite(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_check_website_slug")
    suspend fun vendorCheckWebsiteSlug(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_save_website")
    suspend fun vendorSaveWebsite(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_list_website_prices")
    suspend fun vendorListWebsitePrices(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_set_website_prices")
    suspend fun vendorSetWebsitePrices(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_get_website_customers")
    suspend fun vendorGetWebsiteCustomers(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_website_dashboard")
    suspend fun vendorWebsiteDashboard(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_list_website_categories")
    suspend fun vendorListWebsiteCategories(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_get_delivery_mode")
    suspend fun vendorGetDeliveryMode(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_set_delivery_mode")
    suspend fun vendorSetDeliveryMode(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_order_contact")
    suspend fun vendorOrderContact(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    // own delivery finishes only with the customer's OTP (20261220100000_own_delivery_approval_otp.sql)
    @POST("rest/v1/rpc/vendor_complete_own_delivery")
    suspend fun vendorCompleteOwnDelivery(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_send_own_delivery_otp")
    suspend fun vendorSendOwnDeliveryOtp(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_get_website_design")
    suspend fun vendorGetWebsiteDesign(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_save_website_design")
    suspend fun vendorSaveWebsiteDesign(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_apply_website_template")
    suspend fun vendorApplyWebsiteTemplate(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_publish_website_design")
    suspend fun vendorPublishWebsiteDesign(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_restore_website_version")
    suspend fun vendorRestoreWebsiteVersion(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_discard_website_draft")
    suspend fun vendorDiscardWebsiteDraft(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_reset_website_preview_link")
    suspend fun vendorResetWebsitePreviewLink(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_get_website_domain")
    suspend fun vendorGetWebsiteDomain(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_set_website_domain")
    suspend fun vendorSetWebsiteDomain(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_remove_website_domain")
    suspend fun vendorRemoveWebsiteDomain(@Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()): Response<okhttp3.ResponseBody>

    // One call for the newer website functions: "rest/v1/rpc/<name>" or "functions/v1/<name>"
    @POST
    suspend fun postWebsite(@Url path: String, @Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    @POST("rest/v1/rpc/vendor_website_delivery_charges")
    suspend fun vendorWebsiteDeliveryCharges(@Body body: Map<String, @JvmSuppressWildcards Any?>): Response<okhttp3.ResponseBody>

    // 7. Wallet Transactions
    @POST("rest/v1/rpc/get_my_vendor_wallet")
    suspend fun getMyVendorWallet(
        @Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()
    ): Response<VendorWalletResponse>

    @GET("rest/v1/vendor_wallet_transactions")
    suspend fun getWalletTransactions(
        @Query("vendor_id") vendorIdFilter: String,
        @Query("select") select: String = "id,vendor_id,order_id,type,amount,description,created_at",
        @Query("order") order: String = "created_at.desc,id.desc",
        @Query("limit") limit: Int? = 20,
        @Query("offset") offset: Int? = 0
    ): Response<List<WalletTransaction>>

    // 8. Payouts
    @GET("rest/v1/vendor_payouts")
    suspend fun getPayouts(
        @Query("vendor_id") vendorIdFilter: String,
        @Query("select") select: String = "id,vendor_id,order_id,gross_amount,commission_amount,net_amount,status,paid_at,created_at",
        @Query("order") order: String = "created_at.desc,id.desc",
        @Query("limit") limit: Int? = 20,
        @Query("offset") offset: Int? = 0
    ): Response<List<Payout>>

    // 9. Withdrawals
    @GET("rest/v1/vendor_withdrawals")
    suspend fun getWithdrawals(
        @Query("vendor_id") vendorIdFilter: String,
        @Query("select") select: String = "id,vendor_id,city_id,amount,status,note,commission_amount,net_payable_amount,paid_at,created_at,payout_details",
        @Query("order") order: String = "created_at.desc,id.desc",
        @Query("limit") limit: Int? = 20,
        @Query("offset") offset: Int? = 0
    ): Response<List<Withdrawal>>

    // Payout account (bank or UPI) used for withdrawals; RLS returns only this hotel's row
    @GET("rest/v1/vendor_bank_details")
    suspend fun getBankDetails(
        @Query("vendor_id") vendorIdFilter: String,
        @Query("select") select: String = "vendor_id,payout_method,account_holder_name,account_number,ifsc_code,bank_name,upi_id,is_verified,verified_at,updated_at"
    ): Response<List<VendorBankDetails>>

    @POST("rest/v1/rpc/vendor_upsert_bank_details")
    suspend fun upsertBankDetails(
        @Body body: Map<String, @JvmSuppressWildcards Any?>
    ): Response<VendorBankDetails>

    @POST("rest/v1/rpc/vendor_request_withdrawal")
    suspend fun vendorRequestWithdrawal(
        @Body body: Map<String, @JvmSuppressWildcards Any>
    ): Response<Withdrawal>

    // 10. Reviews
    @GET("rest/v1/vendor_reviews")
    suspend fun getReviews(
        @Query("vendor_id") vendorIdFilter: String,
        @Query("select") select: String = "id,vendor_id,order_id,customer_id,rating,comment,created_at,customer:profiles!vendor_reviews_customer_id_fkey(full_name)",
        @Query("order") order: String = "created_at.desc",
        @Query("limit") limit: Int? = 20,
        @Query("offset") offset: Int? = 0
    ): Response<List<Review>>

    // 11. Operating Hours
    @GET("rest/v1/vendor_operating_hours")
    suspend fun getOperatingHours(
        @Query("vendor_id") vendorIdFilter: String,
        @Query("select") select: String = "*"
    ): Response<List<OperatingHour>>

    @POST("rest/v1/vendor_operating_hours")
    @Headers("Prefer: return=representation")
    suspend fun createOperatingHour(
        @Body hour: Map<String, @JvmSuppressWildcards Any?>
    ): Response<List<OperatingHour>>

    @PATCH("rest/v1/vendor_operating_hours")
    @Headers("Prefer: return=representation")
    suspend fun updateOperatingHour(
        @Query("id") idFilter: String,
        @Body updates: Map<String, @JvmSuppressWildcards Any?>
    ): Response<List<OperatingHour>>

    @DELETE("rest/v1/vendor_operating_hours")
    suspend fun deleteOperatingHour(
        @Query("id") idFilter: String
    ): Response<Unit>

    // 12. FCM Tokens registration
    // Makes this phone the vendor's only active device and sends a logout push to the previous one
    @POST("rest/v1/rpc/register_my_vendor_device_token")
    suspend fun registerMyVendorDeviceToken(
        @Body body: Map<String, @JvmSuppressWildcards Any?>
    ): Response<Boolean>

    // False when the vendor account is now active on another phone
    @POST("rest/v1/rpc/is_my_vendor_device_active")
    suspend fun isMyVendorDeviceActive(
        @Body body: Map<String, @JvmSuppressWildcards Any?>
    ): Response<Boolean>

    @PATCH("rest/v1/vendor_fcm_tokens")
    @Headers("Prefer: return=representation")
    suspend fun deactivateVendorFcmTokens(
        @Query("vendor_id") vendorIdFilter: String,
        @Query("fcm_token") fcmTokenFilter: String,
        @Body updates: Map<String, @JvmSuppressWildcards Any?>
    ): Response<List<FcmTokenRegistration>>

    @POST("rest/v1/rpc/vendor_send_test_alert")
    suspend fun vendorSendTestAlert(
        @Body body: Map<String, @JvmSuppressWildcards Any?> = emptyMap()
    ): Response<TestAlertResponse>

    // 13. Supabase Storage
    @POST("storage/v1/object/{bucket}/{path}")
    suspend fun uploadStorageObject(
        @Path(value = "bucket", encoded = true) bucket: String,
        @Path(value = "path", encoded = true) path: String,
        @Body fileBytes: RequestBody,
        @Header("Content-Type") contentType: String = "image/jpeg",
        @Header("x-upsert") upsert: String = "true"
    ): Response<StorageUploadResponse>

    @POST("storage/v1/object/vendor-kyc-documents/{path}")
    suspend fun uploadKycDocument(
        @Path(value = "path", encoded = true) path: String,
        @Body fileBytes: RequestBody,
        @Header("Content-Type") contentType: String = "image/jpeg",
        @Header("x-upsert") upsert: String = "true"
    ): Response<StorageUploadResponse>

    // 14. App Versions & Maintenance Mode
    @GET("rest/v1/app_versions")
    suspend fun getAppVersions(
        @Query("platform") platformFilter: String = "eq.vendor_app",
        @Query("select") select: String = "*"
    ): Response<List<AppVersionInfo>>

    @GET("rest/v1/app_settings")
    suspend fun getAppSettings(
        @Query("key") keyFilter: String = "eq.maintenance_mode",
        @Query("select") select: String = "key,value"
    ): Response<List<AppSettingItem>>
}
