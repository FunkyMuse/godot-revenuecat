#import "godotx_revenuecat.h"
#import <Foundation/Foundation.h>

@import RevenueCat;

GodotxRevenueCat *GodotxRevenueCat::instance = nullptr;

@interface GodotxRevenueCatDelegate : NSObject <RCPurchasesDelegate>
@end

@implementation GodotxRevenueCatDelegate

static GodotxRevenueCatDelegate *s_delegate = nullptr;
static RCCustomerInfo *currentCustomerInfo = nullptr;

// String(const char *) reads Latin-1, which garbles every accent and turns a price's no-break space
// into a stray "Â". What the SDK hands us is UTF-8.
static String to_godot(const char *utf8) {
    return String::utf8(utf8);
}

// Keep the last GOOD CustomerInfo. A failed call hands us nil, and an emptied cache reads exactly
// like a customer who owns nothing: a client reconciling against it would revoke every purchase.
static void remember_info(RCCustomerInfo *info) {
    if (info) {
        currentCustomerInfo = info;
    }
}

// What THIS answer holds, so a client need not read the cache, which a later call may have moved on.
// The lists are present only when the call brought a CustomerInfo: absent means "unknown", not "none".
static void add_info(Dictionary &d, RCCustomerInfo *info) {
    d["active_entitlements"] = info ? (int)info.entitlements.active.count : 0;
    if (!info) {
        return;
    }

    PackedStringArray ids;
    for (NSString *key in info.entitlements.active.allKeys) {
        ids.push_back(to_godot(key.UTF8String));
    }
    d["entitlement_ids"] = ids;

    PackedStringArray products;
    for (NSString *pid in info.allPurchasedProductIdentifiers) {
        products.push_back(to_godot(pid.UTF8String));
    }
    d["purchased_products"] = products;

    // Each one-time purchase by itself: the list above names a consumable once, however often it was
    // bought, so it can't tell a client that another one has arrived.
    Array transactions;
    for (RCNonSubscriptionTransaction *t in info.nonSubscriptions) {
        Dictionary one;
        one["id"] = to_godot(t.transactionIdentifier.UTF8String);
        one["product_id"] = to_godot(t.productIdentifier.UTF8String);
        one["purchased_at"] = (int64_t)t.purchaseDate.timeIntervalSince1970;
        transactions.append(one);
    }
    d["transactions"] = transactions;
}

- (void)purchases:(RCPurchases *)purchases receivedUpdatedCustomerInfo:(RCCustomerInfo *)info {
    remember_info(info);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        Dictionary d;
        add_info(d, info);
        GodotxRevenueCat::get_singleton()->emit_signal("customer_info_changed", d);
    });
}

@end

GodotxRevenueCat *GodotxRevenueCat::get_singleton() {
    return instance;
}

GodotxRevenueCat::GodotxRevenueCat() {
    if (instance != nullptr) {
        ERR_FAIL_MSG("Instance already exists");
    }
    instance = this;
    currentCustomerInfo = nullptr;
}

GodotxRevenueCat::~GodotxRevenueCat() {
    if (instance == this) {
        instance = nullptr;
    }
    
    currentCustomerInfo = nullptr;
}

void GodotxRevenueCat::_bind_methods() {
    ADD_SIGNAL(MethodInfo("customer_info_changed", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("customer_info", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("purchase_result", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("offerings", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("products", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("login_finished", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("logout_finished", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("subscriber", PropertyInfo(Variant::BOOL, "value")));
    ADD_SIGNAL(MethodInfo("entitlement", PropertyInfo(Variant::STRING, "id"), PropertyInfo(Variant::BOOL, "active")));
    ADD_SIGNAL(MethodInfo("restore_finished", PropertyInfo(Variant::DICTIONARY, "data")));

    ClassDB::bind_method(D_METHOD("initialize", "api_key", "user_id", "debug"), &GodotxRevenueCat::initialize);
    ClassDB::bind_method(D_METHOD("get_customer_info"), &GodotxRevenueCat::get_customer_info);
    ClassDB::bind_method(D_METHOD("purchase", "product_id"), &GodotxRevenueCat::purchase);
    ClassDB::bind_method(D_METHOD("fetch_offerings"), &GodotxRevenueCat::fetch_offerings);
    ClassDB::bind_method(D_METHOD("fetch_products", "ids"), &GodotxRevenueCat::fetch_products);
    ClassDB::bind_method(D_METHOD("login", "user_id"), &GodotxRevenueCat::login);
    ClassDB::bind_method(D_METHOD("logout"), &GodotxRevenueCat::logout);
    ClassDB::bind_method(D_METHOD("is_subscriber"), &GodotxRevenueCat::is_subscriber);
    ClassDB::bind_method(D_METHOD("has_entitlement", "entitlement_id"), &GodotxRevenueCat::has_entitlement);
    ClassDB::bind_method(D_METHOD("get_active_entitlements"), &GodotxRevenueCat::get_active_entitlements);
    ClassDB::bind_method(D_METHOD("get_purchased_products"), &GodotxRevenueCat::get_purchased_products);
    ClassDB::bind_method(D_METHOD("check_entitlement", "entitlement_id"), &GodotxRevenueCat::check_entitlement);
    ClassDB::bind_method(D_METHOD("restore_purchases"), &GodotxRevenueCat::restore_purchases);
}

void GodotxRevenueCat::initialize(String api_key, String user_id, bool debug) {
    if (debug) {
        RCPurchases.logLevel = RCLogLevelDebug;
    } else {
        RCPurchases.logLevel = RCLogLevelError;
    }
    
    NSString *api = @(api_key.utf8().get_data());
    NSString *uid = user_id.is_empty() ? nil : @(user_id.utf8().get_data());
    
    // Before the delegate is set, never after: setting it hands us the SDK's saved CustomerInfo at once.
    currentCustomerInfo = nullptr;
    [RCPurchases configureWithAPIKey:api appUserID:uid];
    
    if (!s_delegate) {
        s_delegate = [GodotxRevenueCatDelegate new];
    }
    
    [RCPurchases sharedPurchases].delegate = s_delegate;
}

void GodotxRevenueCat::get_customer_info() {
    [[RCPurchases sharedPurchases] getCustomerInfoWithCompletion:^(RCCustomerInfo *info, NSError *error) {
        remember_info(info);
        String err = error ? to_godot(error.localizedDescription.UTF8String) : "";
        
        dispatch_async(dispatch_get_main_queue(), ^{
            Dictionary d;
            add_info(d, info);
            if (error) d["error"] = err;
            emit_signal("customer_info", d);
        });
    }];
}

void GodotxRevenueCat::purchase(String pid) {
    NSString *productId = @(pid.utf8().get_data());
    
    [[RCPurchases sharedPurchases] getProductsWithIdentifiers:@[productId] completion:^(NSArray<RCStoreProduct *> *products) {
        if (products.count == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                Dictionary d;
                d["cancelled"] = false;
                d["active_entitlements"] = 0;
                d["error"] = "not_found";
                d["started"] = false;
                d["product_id"] = pid;
                d["transaction_id"] = "";
                emit_signal("purchase_result", d);
            });
            return;
        }
        
        RCStoreProduct *p = products.firstObject;
        
        [[RCPurchases sharedPurchases] purchaseProduct:p withCompletion:^(RCStoreTransaction *tx, RCCustomerInfo *info, NSError *error, BOOL cancelled) {
            remember_info(info);
            String err = error ? to_godot(error.localizedDescription.UTF8String) : "";
            // Not a failure: it waits for approval (Ask to Buy), and may still be charged.
            bool pending = error && error.code == RCPaymentPendingError;
            String tid = tx && tx.transactionIdentifier ? to_godot(tx.transactionIdentifier.UTF8String) : "";
            
            dispatch_async(dispatch_get_main_queue(), ^{
                Dictionary d;
                d["cancelled"] = cancelled;
                d["pending"] = pending;
                add_info(d, info);
                d["error"] = error ? err : "";
                d["product_id"] = pid;
                d["transaction_id"] = tid;
                emit_signal("purchase_result", d);
            });
        }];
    }];
}

void GodotxRevenueCat::fetch_offerings() {
    [[RCPurchases sharedPurchases] getOfferingsWithCompletion:^(RCOfferings *offers, NSError *error) {
        String identifier = "";
        int count = 0;
        String err = error ? to_godot(error.localizedDescription.UTF8String) : "";
        
        if (!error && offers && offers.current) {
            identifier = to_godot(offers.current.identifier.UTF8String);
            count = (int)offers.current.availablePackages.count;
        }
        
        dispatch_async(dispatch_get_main_queue(), ^{
            Dictionary d;
            if (error) d["error"] = err;
            d["identifier"] = identifier;
            d["packages_count"] = count;
            emit_signal("offerings", d);
        });
    }];
}

void GodotxRevenueCat::fetch_products(Array ids) {
    NSMutableArray *native = [NSMutableArray array];
    for (int i = 0; i < ids.size(); i++) {
        String s = ids[i];
        [native addObject:@(s.utf8().get_data())];
    }
    
    [[RCPurchases sharedPurchases] getProductsWithIdentifiers:native completion:^(NSArray<RCStoreProduct *> *products) {
        dispatch_async(dispatch_get_main_queue(), ^{
            Array arr;
            for (RCStoreProduct *p in products) {
                Dictionary o;
                o["id"] = p.productIdentifier ? to_godot(p.productIdentifier.UTF8String) : "";
                o["title"] = p.localizedTitle ? to_godot(p.localizedTitle.UTF8String) : "";
                o["description"] = p.localizedDescription ? to_godot(p.localizedDescription.UTF8String) : "";
                o["price"] = p.localizedPriceString ? to_godot(p.localizedPriceString.UTF8String) : "";
                o["amount"] = (double)p.price.doubleValue;
                arr.append(o);
            }
            
            Dictionary result;
            result["products"] = arr;
            result["error"] = "";
            emit_signal("products", result);
        });
    }];
}

void GodotxRevenueCat::login(String user_id) {
    NSString *uid = @(user_id.utf8().get_data());
    
    [[RCPurchases sharedPurchases] logIn:uid completion:^(RCCustomerInfo *info, BOOL created, NSError *error) {
        remember_info(info);
        bool success = error == nil;
        String err = error ? to_godot(error.localizedDescription.UTF8String) : "";
        
        dispatch_async(dispatch_get_main_queue(), ^{
            Dictionary d;
            d["success"] = success;
            d["created"] = created;
            if (error) d["error"] = err;
            add_info(d, info);
            emit_signal("login_finished", d);
        });
    }];
}

void GodotxRevenueCat::logout() {
    NSString *before = [RCPurchases sharedPurchases].appUserID;

    [[RCPurchases sharedPurchases] logOutWithCompletion:^(RCCustomerInfo *info, NSError *error) {
        // The SDK switches user first and fetches after. If only the fetch failed, the cache still
        // holds the PREVIOUS customer's purchases: here, and only here, it has to go.
        if (!info && ![[RCPurchases sharedPurchases].appUserID isEqualToString:before]) {
            currentCustomerInfo = nullptr;
        }
        remember_info(info);
        bool success = error == nil;
        String err = error ? to_godot(error.localizedDescription.UTF8String) : "";
        
        dispatch_async(dispatch_get_main_queue(), ^{
            Dictionary d;
            d["success"] = success;
            if (error) d["error"] = err;
            add_info(d, info);
            emit_signal("logout_finished", d);
        });
    }];
}

void GodotxRevenueCat::is_subscriber() {
    bool active = currentCustomerInfo && ((RCCustomerInfo *)currentCustomerInfo).entitlements.active.count > 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        emit_signal("subscriber", active);
    });
}

void GodotxRevenueCat::check_entitlement(String entitlement_id) {
    NSString *eid = @(entitlement_id.utf8().get_data());
    
    [[RCPurchases sharedPurchases] getCustomerInfoWithCompletion:^(RCCustomerInfo *info, NSError *error) {
        remember_info(info);
        bool active = false;
        
        if (info) {
            RCEntitlementInfo *e = info.entitlements[eid];
            if (e && e.isActive) active = true;
        }
        
        dispatch_async(dispatch_get_main_queue(), ^{
            emit_signal("entitlement", entitlement_id, active);
        });
    }];
}

bool GodotxRevenueCat::has_entitlement(String entitlement_id) {
    if (!currentCustomerInfo) return false;

    NSString *eid = @(entitlement_id.utf8().get_data());
    RCEntitlementInfo *ent = ((RCCustomerInfo*)currentCustomerInfo).entitlements[eid];
    return ent && ent.isActive;
}

// The IDS of every ACTIVE entitlement, from the cached CustomerInfo.
//
// Upstream only ever exposed `entitlements.active.count` — a COUNT — which cannot tell you WHICH
// entitlements are held, so a client could never reconcile ownership (or notice that a specific
// one was revoked). Callers should have a CustomerInfo cached first (initialize() fetches one;
// get_customer_info() refreshes it).
PackedStringArray GodotxRevenueCat::get_active_entitlements() {
    PackedStringArray out;
    if (!currentCustomerInfo) return out;

    RCCustomerInfo *info = (RCCustomerInfo *)currentCustomerInfo;
    for (NSString *key in info.entitlements.active.allKeys) {
        out.push_back(to_godot(key.UTF8String));
    }
    return out;
}

// Every product id this customer has purchased — INCLUDING non-consumables that carry no
// entitlement at all.
//
// This is what lets a catalogue sell individual items without minting one entitlement per item:
// ownership of an à-la-carte product is resolved by product id instead.
PackedStringArray GodotxRevenueCat::get_purchased_products() {
    PackedStringArray out;
    if (!currentCustomerInfo) return out;

    RCCustomerInfo *info = (RCCustomerInfo *)currentCustomerInfo;
    for (NSString *pid in info.allPurchasedProductIdentifiers) {
        out.push_back(to_godot(pid.UTF8String));
    }
    return out;
}

void GodotxRevenueCat::restore_purchases() {
    [[RCPurchases sharedPurchases] restorePurchasesWithCompletion:^(RCCustomerInfo *info, NSError *error) {
        remember_info(info);

        String err = error ? to_godot(error.localizedDescription.UTF8String) : "";
        bool success = error == nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            Dictionary d;
            d["success"] = success;
            add_info(d, info);
            if (error) d["error"] = err;
            emit_signal("restore_finished", d);
        });
    }];
}
