package com.godotx.revenuecat

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.revenuecat.purchases.CacheFetchPolicy
import com.revenuecat.purchases.CustomerInfo
import com.revenuecat.purchases.LogLevel
import com.revenuecat.purchases.Offerings
import com.revenuecat.purchases.PurchaseParams
import com.revenuecat.purchases.Purchases
import com.revenuecat.purchases.PurchasesConfiguration
import com.revenuecat.purchases.PurchasesError
import com.revenuecat.purchases.PurchasesErrorCode
import com.revenuecat.purchases.getProductsWith
import com.revenuecat.purchases.interfaces.GetStoreProductsCallback
import com.revenuecat.purchases.interfaces.LogInCallback
import com.revenuecat.purchases.interfaces.PurchaseCallback
import com.revenuecat.purchases.interfaces.ReceiveCustomerInfoCallback
import com.revenuecat.purchases.interfaces.ReceiveOfferingsCallback
import com.revenuecat.purchases.interfaces.UpdatedCustomerInfoListener
import com.revenuecat.purchases.models.StoreProduct
import com.revenuecat.purchases.models.StoreTransaction
import com.revenuecat.purchases.restorePurchasesWith
import org.godotengine.godot.Dictionary
import org.godotengine.godot.Godot
import org.godotengine.godot.plugin.GodotPlugin
import org.godotengine.godot.plugin.SignalInfo
import org.godotengine.godot.plugin.UsedByGodot

class RevenueCatPlugin(godot: Godot) : GodotPlugin(godot) {

    companion object {
        private val TAG = RevenueCatPlugin::class.java.simpleName
    }

    private var currentCustomerInfo: CustomerInfo? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun getPluginName(): String {
        return "GodotxRevenueCat"
    }

    override fun getPluginSignals(): Set<SignalInfo> {
        return setOf(
            SignalInfo("customer_info_changed", Dictionary::class.java),
            SignalInfo("customer_info", Dictionary::class.java),
            SignalInfo("purchase_result", Dictionary::class.java),
            SignalInfo("offerings", Dictionary::class.java),
            SignalInfo("products", Dictionary::class.java),
            SignalInfo("login_finished", Dictionary::class.java),
            SignalInfo("logout_finished", Dictionary::class.java),
            SignalInfo("subscriber", Boolean::class.javaObjectType),
            SignalInfo("entitlement", String::class.java, Boolean::class.javaObjectType),
            SignalInfo("restore_finished", Dictionary::class.java)
        )
    }

    private fun act(): Activity? {
        val a = activity
        if (a == null) {
            Log.e(TAG, "Activity is null")
        }
        return a
    }

    private fun dictOf(vararg pairs: Pair<String, Any?>): Dictionary {
        val d = Dictionary()
        for ((k, v) in pairs) {
            d[k] = v ?: ""
        }
        return d
    }

    // Straight to the main looper, not through the activity (or Godot's runOnHostThread, which needs
    // it too): with no activity for a moment both drop the action, which would lose a finished
    // purchase and leave the game waiting for an answer.
    private fun emitOnMain(name: String, vararg args: Any?) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            emitSignal(name, *args)
        } else {
            mainHandler.post { emitSignal(name, *args) }
        }
    }

    /**
     * What THIS answer holds, so a client need not read the cache, which a later call may have moved
     * on. Only added when the call brought a CustomerInfo: absent means "unknown", not "none".
     */
    private fun Dictionary.addInfo(info: CustomerInfo): Dictionary {
        this["active_entitlements"] = info.entitlements.active.size
        this["entitlement_ids"] = info.entitlements.active.keys.toTypedArray()
        this["purchased_products"] = info.allPurchasedProductIds.toTypedArray()
        // Each one-time purchase by itself: the list above names a consumable once, however often it
        // was bought, so it can't tell a client that another one has arrived.
        val bought = info.nonSubscriptionTransactions
        this["transactions"] = Array<Any>(bought.size) { index ->
            val t = bought[index]
            Dictionary().apply {
                this["id"] = t.transactionIdentifier
                this["product_id"] = t.productIdentifier
                this["purchased_at"] = t.purchaseDate.time / 1000
            }
        }
        return this
    }

    @UsedByGodot
    fun initialize(api_key: String, user_id: String, debug: Boolean) {
        // initialize the sdk. It only needs a Context: giving up for want of an activity would leave it
        // unconfigured, and every later call unanswered, for the whole session.
        Purchases.logLevel = if (debug) LogLevel.DEBUG else LogLevel.ERROR

        val builder = PurchasesConfiguration.Builder(activity ?: context, api_key)
        if (user_id.isNotEmpty()) {
            builder.appUserID(user_id)
        }

        Purchases.configure(builder.build())

        // push customer-info changes (a refund, a chargeback etc...)
        Purchases.sharedInstance.updatedCustomerInfoListener =
            UpdatedCustomerInfoListener { customerInfo ->
                currentCustomerInfo = customerInfo
                emitOnMain(
                    "customer_info_changed",
                    dictOf().addInfo(customerInfo)
                )
            }

        get_customer_info()
    }

    @UsedByGodot
    fun get_customer_info() {
        Purchases.sharedInstance.getCustomerInfo(
            CacheFetchPolicy.CACHED_OR_FETCHED,
            object : ReceiveCustomerInfoCallback {
                override fun onError(error: PurchasesError) {
                    emitOnMain("customer_info", dictOf("active_entitlements" to 0, "error" to error.message))
                }

                override fun onReceived(customerInfo: CustomerInfo) {
                    currentCustomerInfo = customerInfo
                    emitOnMain(
                        "customer_info",
                        dictOf().addInfo(customerInfo)
                    )
                }
            }
        )
    }

    @UsedByGodot
    fun purchase(pid: String) {
        val a = act()
        if (a == null) {
            val d = Dictionary()
            d["cancelled"] = false
            d["active_entitlements"] = 0
            d["error"] = "activity_null"
            d["started"] = false
            d["product_id"] = pid
            d["transaction_id"] = ""
            emitOnMain("purchase_result", d)
            return
        }

        Purchases.sharedInstance.getProducts(listOf(pid), object : GetStoreProductsCallback {
            override fun onError(error: PurchasesError) {
                val d = Dictionary()
                d["cancelled"] = false
                d["active_entitlements"] = 0
                d["error"] = error.message
                d["started"] = false
                d["product_id"] = pid
                d["transaction_id"] = ""
                emitOnMain("purchase_result", d)
            }

            override fun onReceived(storeProducts: List<StoreProduct>) {
                if (storeProducts.isEmpty()) {
                    val d = Dictionary()
                    d["cancelled"] = false
                    d["active_entitlements"] = 0
                    d["error"] = "not_found"
                    d["started"] = false
                    d["product_id"] = pid
                    d["transaction_id"] = ""
                    emitOnMain("purchase_result", d)
                    return
                }

                val product = storeProducts.first()
                val params = PurchaseParams.Builder(activity ?: a, product).build()

                Purchases.sharedInstance.purchase(params, object : PurchaseCallback {
                    override fun onError(error: PurchasesError, userCancelled: Boolean) {
                        val d = Dictionary()
                        d["cancelled"] = userCancelled
                        // Not a failure: it waits for approval (cash, slow cards), and may still be charged.
                        d["pending"] = error.code == PurchasesErrorCode.PaymentPendingError
                        d["active_entitlements"] = 0
                        d["error"] = error.message
                        d["product_id"] = pid
                        d["transaction_id"] = ""
                        emitOnMain("purchase_result", d)
                    }

                    override fun onCompleted(
                        storeTransaction: StoreTransaction,
                        customerInfo: CustomerInfo
                    ) {
                        currentCustomerInfo = customerInfo
                        val d = Dictionary()

                        val transactionId = storeTransaction.orderId ?: ""

                        d["cancelled"] = false
                        d.addInfo(customerInfo)
                        d["error"] = ""
                        d["product_id"] = pid
                        d["transaction_id"] = transactionId

                        emitOnMain("purchase_result", d)
                    }
                })
            }
        })
    }

    @UsedByGodot
    fun restore_purchases() {
        Purchases.sharedInstance.restorePurchasesWith(
            // Without this a failed restore never answers at all.
            onError = { error ->
                emitOnMain(
                    "restore_finished",
                    dictOf(
                        "success" to false,
                        "active_entitlements" to 0,
                        "restored" to false,
                        "error" to error.message
                    )
                )
            },

            onSuccess = { customerInfo ->
                currentCustomerInfo = customerInfo
                emitOnMain(
                    "restore_finished",
                    dictOf(
                        "success" to true,
                        "restored" to customerInfo.entitlements.active.isNotEmpty()
                    ).addInfo(customerInfo)
                )
            }
        )
    }

    @UsedByGodot
    fun fetch_offerings() {
        Purchases.sharedInstance.getOfferings(
            object : ReceiveOfferingsCallback {
                override fun onError(error: PurchasesError) {
                    emitOnMain("offerings", dictOf("error" to error.message))
                }

                override fun onReceived(offerings: Offerings) {
                    val current = offerings.current
                    emitOnMain(
                        "offerings",
                        dictOf(
                            "identifier" to (current?.identifier ?: ""),
                            "available_packages" to (current?.availablePackages?.size ?: 0)
                        )
                    )
                }
            }
        )
    }

    @UsedByGodot
    fun fetch_products(ids: Array<String>) {
        Purchases.sharedInstance.getProductsWith(
            productIds = ids.toList(),

            onError = { error ->
                val result = Dictionary()
                result["products"] = emptyArray<Any>()
                result["error"] = error.message ?: ""
                emitOnMain("products", result)
            },

            onGetStoreProducts = { products ->
                val arr = Array<Any>(products.size) { index ->
                    val p = products[index]

                    Dictionary().apply {
                        this["id"] = p.id
                        this["title"] = p.title
                        this["description"] = p.description
                        this["price"] = p.price.formatted
                        this["amount"] = p.price.amountMicros / 1_000_000.0
                    }
                }

                val result = Dictionary()
                result["products"] = arr
                result["error"] = ""
                emitOnMain("products", result)
            }
        )
    }

    @UsedByGodot
    fun login(user_id: String) {
        Purchases.sharedInstance.logIn(
            user_id,
            object : LogInCallback {

                override fun onError(error: PurchasesError) {
                    emitOnMain(
                        "login_finished",
                        dictOf("success" to false, "active_entitlements" to 0, "error" to error.message)
                    )
                }

                override fun onReceived(customerInfo: CustomerInfo, created: Boolean) {
                    currentCustomerInfo = customerInfo
                    emitOnMain(
                        "login_finished",
                        dictOf(
                            "success" to true,
                            "created" to created
                        ).addInfo(customerInfo)
                    )
                }
            }
        )
    }

    @UsedByGodot
    fun logout() {
        val before = Purchases.sharedInstance.appUserID

        Purchases.sharedInstance.logOut(
            object : ReceiveCustomerInfoCallback {
                override fun onError(error: PurchasesError) {
                    // The SDK switches user first and fetches after. If only the fetch failed, the
                    // cache still holds the PREVIOUS customer's purchases, so it has to go.
                    if (Purchases.sharedInstance.appUserID != before) {
                        currentCustomerInfo = null
                    }
                    emitOnMain(
                        "logout_finished",
                        dictOf("success" to false, "active_entitlements" to 0, "error" to error.message)
                    )
                }

                override fun onReceived(customerInfo: CustomerInfo) {
                    currentCustomerInfo = customerInfo
                    emitOnMain(
                        "logout_finished",
                        dictOf(
                            "success" to true
                        ).addInfo(customerInfo)
                    )
                }
            }
        )
    }

    @UsedByGodot
    fun is_subscriber() {
        Purchases.sharedInstance.getCustomerInfo(
            CacheFetchPolicy.CACHED_OR_FETCHED,
            object : ReceiveCustomerInfoCallback {
                override fun onError(error: PurchasesError) {
                    emitOnMain("subscriber", false)
                }

                override fun onReceived(customerInfo: CustomerInfo) {
                    currentCustomerInfo = customerInfo
                    val isSubscriber: Boolean = customerInfo.entitlements.active.isNotEmpty()
                    emitOnMain("subscriber", isSubscriber)
                }
            }
        )
    }

    @UsedByGodot
    fun check_entitlement(entitlement_id: String) {
        Purchases.sharedInstance.getCustomerInfo(
            CacheFetchPolicy.CACHED_OR_FETCHED,
            object : ReceiveCustomerInfoCallback {
                override fun onError(error: PurchasesError) {
                    emitOnMain("entitlement", entitlement_id, false)
                }

                override fun onReceived(customerInfo: CustomerInfo) {
                    currentCustomerInfo = customerInfo

                    val ent = try {
                        customerInfo.entitlements[entitlement_id]
                    } catch (e: Throwable) {
                        null
                    }

                    emitOnMain("entitlement", entitlement_id, ent?.isActive == true)
                }
            }
        )
    }

    @UsedByGodot
    fun has_entitlement(entitlement_id: String): Boolean {
        val info = currentCustomerInfo ?: return false
        val ent = info.entitlements[entitlement_id]
        return ent?.isActive == true
    }

    /**
     * The IDS of every ACTIVE entitlement, from the cached CustomerInfo.
     *
     */
    @UsedByGodot
    fun get_active_entitlements(): Array<String> {
        val info = currentCustomerInfo ?: return emptyArray()
        return info.entitlements.active.keys.toTypedArray()
    }

    /**
     * Every product id this customer has purchased — INCLUDING non-consumables that carry no
     * entitlement at all.
     *
     * This is what lets a catalogue sell individual items without minting one entitlement per
     * item: ownership of an à la carte product is resolved by product id instead.
     */
    @UsedByGodot
    fun get_purchased_products(): Array<String> {
        val info = currentCustomerInfo ?: return emptyArray()
        return info.allPurchasedProductIds.toTypedArray()
    }

}
