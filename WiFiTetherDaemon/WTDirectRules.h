#pragma once
#include "WTLease.h"
#include "WTRulePolicy.h"

// The iOS 16 idle trace returns NULL for an absent base_v4 ruleset. Require
// separate idle samples plus the interface and forwarding guards before use.
static inline BOOL WTDirectRulesIdle(xpc_object_t rules) {
    return !rules || (xpc_get_type(rules) == XPC_TYPE_ARRAY && !xpc_array_get_count(rules));
}

// Scoped to the single address leased on the cable, never all traffic on Wi-Fi.
static inline xpc_object_t WTDirectRule(NSString *interface, BOOL nat) {
    xpc_object_t rule = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_uint64(rule, kPFAction, nat ? 4 : 0);
    xpc_dictionary_set_uint64(rule, "family", AF_INET);
    xpc_dictionary_set_string(rule, kPFInterface, interface.UTF8String);
    xpc_object_t from = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(from, "address-number", WT_USB_CLIENT);
    xpc_dictionary_set_value(rule, "from", from);
    xpc_release(from);
    xpc_object_t to = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(to, "address-label", "any");
    xpc_dictionary_set_value(rule, "to", to);
    xpc_release(to);
    if (nat) {
        xpc_object_t address = xpc_dictionary_create(NULL, NULL, 0);
        xpc_dictionary_set_string(address, kPFSubDynInterface,
                                  [interface stringByAppendingString:@":0"].UTF8String);
        xpc_dictionary_set_value(rule, kPFNATRDRAddress, address);
        xpc_release(address);
        xpc_dictionary_set_uint64(rule, "extmap", 3);
        xpc_dictionary_set_uint64(rule, "extfilter", 3);
    } else {
        xpc_dictionary_set_uint64(rule, "state", 1);
        xpc_dictionary_set_uint64(rule, "direction", 0);
        xpc_dictionary_set_uint64(rule, kPFRTableID, 0);
    }
    return rule;
}

static inline BOOL WTDirectRulesMatch(xpc_object_t rules, NSString *usb, NSString *wifi) {
    if (!rules || xpc_get_type(rules) != XPC_TYPE_ARRAY || xpc_array_get_count(rules) != 2) return NO;
    __block BOOL pass = NO, nat = NO;
    BOOL valid = xpc_array_apply(rules, ^bool(size_t i, xpc_object_t rule) {
        (void)i;
        if (xpc_get_type(rule) != XPC_TYPE_DICTIONARY ||
            xpc_dictionary_get_uint64(rule, "family") != AF_INET) return false;
        xpc_object_t from = xpc_dictionary_get_value(rule, "from");
        if (!from || xpc_get_type(from) != XPC_TYPE_DICTIONARY) return false;
        const char *source = xpc_dictionary_get_string(from, "address-number");
        if (!source || (strcmp(source, WT_USB_CLIENT) && strcmp(source, WT_USB_CLIENT "/32"))) return false;
        if (WTMainTablePass(rule, usb)) { pass = YES; return true; }
        const char *name = xpc_dictionary_get_string(rule, kPFInterface);
        xpc_object_t addr = xpc_dictionary_get_value(rule, kPFNATRDRAddress);
        if (!name || strcmp(name, wifi.UTF8String) || xpc_dictionary_get_uint64(rule, kPFAction) != 4 ||
            !addr || xpc_get_type(addr) != XPC_TYPE_DICTIONARY) return false;
        const char *dynamic = xpc_dictionary_get_string(addr, kPFSubDynInterface);
        nat = dynamic && !strcmp(dynamic, [wifi stringByAppendingString:@":0"].UTF8String);
        return nat;
    });
    return valid && pass && nat;
}
