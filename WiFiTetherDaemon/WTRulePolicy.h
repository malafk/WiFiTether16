#pragma once
// Included after the PacketFilter key declarations, or equivalent fixture keys.
#include <arpa/inet.h>
#include <string.h>
#include <net/if.h>

static inline BOOL WTNumberedInterface(const char *name, const char *prefix) {
    size_t n = strlen(prefix);
    return name && strncmp(name, prefix, n) == 0 && name[n] &&
           strlen(name) < IFNAMSIZ && strspn(name + n, "0123456789") == strlen(name + n);
}

// The extra pass rule on iOS 17.0.3 has no interface or table. Only admit it
// within the reported sequence; never treat an absent interface as a wildcard.
static inline BOOL WTIsIssue2Layout(xpc_object_t rules, NSString *bridge) {
    static const uint64_t actions[] = {0, 0, 0, 0, 2, 2, 2, 4, 5, 8, 8};
    if (xpc_array_get_count(rules) != sizeof(actions) / sizeof(actions[0])) return NO;
    return xpc_array_apply(rules, ^bool(size_t i, xpc_object_t rule) {
        if (xpc_get_type(rule) != XPC_TYPE_DICTIONARY) return false;
        xpc_object_t action = xpc_dictionary_get_value(rule, kPFAction);
        xpc_object_t table = xpc_dictionary_get_value(rule, kPFRTableID);
        if (!action || xpc_get_type(action) != XPC_TYPE_UINT64 ||
            xpc_dictionary_get_uint64(rule, kPFAction) != actions[i] ||
            (i == 3 ? (!table || xpc_get_type(table) != XPC_TYPE_UINT64 ||
                       xpc_dictionary_get_uint64(rule, kPFRTableID) != 4) : table != NULL)) return false;
        if (i == 2) return !xpc_dictionary_get_value(rule, kPFInterface) &&
                           !xpc_dictionary_get_value(rule, kPFNATRDRAddress);
        const char *name = xpc_dictionary_get_string(rule, kPFInterface);
        return (i == 0 || i == 1 || i == 4 || i == 7)
            ? WTNumberedInterface(name, "pdp_ip") : name && !strcmp(name, bridge.UTF8String);
    });
}

static inline NSString *WTCheckCellularRules(xpc_object_t rules, NSString *bridge) {
    if (!rules || !bridge.length || xpc_get_type(rules) != XPC_TYPE_ARRAY) return @"Expected a flat rule array.";
    __block NSUInteger natCount = 0;
    __block BOOL bridgePass = NO;
    __block NSString *cellular = nil;
    BOOL allowUnboundPass = WTIsIssue2Layout(rules, bridge);
    __block NSString *problem = nil;
    xpc_array_apply(rules, ^bool(size_t index, xpc_object_t rule) {
        if (xpc_get_type(rule) != XPC_TYPE_DICTIONARY) {
            problem = [NSString stringWithFormat:@"Rule %zu is not a dictionary.", index];
            return false;
        }
        xpc_object_t actionValue = xpc_dictionary_get_value(rule, kPFAction);
        const char *interface = xpc_dictionary_get_string(rule, kPFInterface);
        if (!actionValue || xpc_get_type(actionValue) != XPC_TYPE_UINT64 || !interface) {
            if (allowUnboundPass && index == 2) return true;
            problem = [NSString stringWithFormat:@"Rule %zu has no recognized action or interface.", index];
            return false;
        }
        uint64_t action = xpc_dictionary_get_uint64(rule, kPFAction);
        BOOL onBridge = strcmp(interface, bridge.UTF8String) == 0;
        BOOL onCellular = WTNumberedInterface(interface, "pdp_ip");
        if (onCellular) {
            if (cellular && strcmp(interface, cellular.UTF8String) != 0) {
                problem = @"Multiple cellular uplinks in one hotspot layout.";
                return false;
            }
            cellular = [NSString stringWithUTF8String:interface];
        }
        if ((!onBridge && !onCellular) ||
            (action != 0 && action != 2 && action != 4 && action != 5 && action != 8)) {
            problem = [NSString stringWithFormat:@"Rule %zu has an unexpected interface or action (%llu).",
                       index, (unsigned long long)action];
            return false;
        }
        xpc_object_t table = xpc_dictionary_get_value(rule, kPFRTableID);
        if (table) {
            uint64_t tableID = xpc_dictionary_get_uint64(rule, kPFRTableID);
            if (!onBridge || action != 0 || xpc_get_type(table) != XPC_TYPE_UINT64 || tableID != 4) {
                problem = [NSString stringWithFormat:@"Rule %zu has an unexpected routing table (id=%llu, action=%llu).",
                           index, (unsigned long long)tableID, (unsigned long long)action];
                return false;
            }
        }
        if (onBridge && action == 0) bridgePass = YES;
        if (action != 4) return true;

        xpc_object_t nat = xpc_dictionary_get_value(rule, kPFNATRDRAddress);
        const char *dynamicIF = nat && xpc_get_type(nat) == XPC_TYPE_DICTIONARY
            ? xpc_dictionary_get_string(nat, kPFSubDynInterface) : NULL;
        xpc_object_t from = xpc_dictionary_get_value(rule, "from");
        const char *subnet = from && xpc_get_type(from) == XPC_TYPE_DICTIONARY
            ? xpc_dictionary_get_string(from, "address-number") : NULL;
        NSString *expectedIF = [NSString stringWithFormat:@"%s:0", interface];
        if (!onCellular || !dynamicIF || strcmp(dynamicIF, expectedIF.UTF8String) != 0 ||
            !subnet || strcmp(subnet, "172.20.10.0/28") != 0 ||
            xpc_dictionary_get_uint64(rule, "family") != AF_INET) {
            problem = [NSString stringWithFormat:@"Rule %zu has an unexpected IPv4 NAT address or source.", index];
            return false;
        }
        natCount++;
        return true;
    });
    if (problem) return problem;
    if (natCount != 1 || !bridgePass) {
        return [NSString stringWithFormat:@"Expected one cellular NAT and a bridge pass rule (NAT=%lu, pass=%d).",
                (unsigned long)natCount, bridgePass];
    }
    return nil;
}

// Only called on a preflighted flat array. Never modify the saved originals.
static inline xpc_object_t WTCopyWiFiRule(xpc_object_t object, NSString *upstream) {
    xpc_object_t rule = xpc_copy(object);
    if (!rule) return NULL;
    const char *interfaceName = xpc_dictionary_get_string(rule, kPFInterface);
    if (interfaceName && strncmp(interfaceName, "pdp_ip", 6) == 0) {
        xpc_dictionary_set_string(rule, kPFInterface, upstream.UTF8String);
    }
    if (xpc_dictionary_get_value(rule, kPFRTableID)) {
        xpc_dictionary_set_uint64(rule, kPFRTableID, 0);
    }
    if (xpc_dictionary_get_uint64(rule, kPFAction) == 4) {
        xpc_object_t natAddress = xpc_dictionary_get_value(rule, kPFNATRDRAddress);
        if (natAddress) {
            xpc_object_t rewrittenAddress = xpc_copy(natAddress);
            if (!rewrittenAddress) {
                xpc_release(rule);
                return NULL;
            }
            NSString *dynamicInterface = [NSString stringWithFormat:@"%@:0", upstream];
            xpc_dictionary_set_string(rewrittenAddress, kPFSubDynInterface,
                                      dynamicInterface.UTF8String);
            xpc_dictionary_set_value(rule, kPFNATRDRAddress, rewrittenAddress);
            xpc_release(rewrittenAddress);
        }
    }
    return rule;
}

static inline BOOL WTMainTablePass(xpc_object_t rule, NSString *downstream) {
    xpc_object_t action = xpc_dictionary_get_value(rule, kPFAction);
    const char *name = xpc_dictionary_get_string(rule, kPFInterface);
    if (!name || !downstream.length || strcmp(name, downstream.UTF8String) ||
        !action || xpc_get_type(action) != XPC_TYPE_UINT64 ||
        xpc_dictionary_get_uint64(rule, kPFAction) != 0) return NO;
    xpc_object_t table = xpc_dictionary_get_value(rule, kPFRTableID);
    return !table || (xpc_get_type(table) == XPC_TYPE_UINT64 &&
                     xpc_dictionary_get_uint64(rule, kPFRTableID) == 0);
}

// Verify the live route itself, independent of how many rules fit in diagnostics.
static inline BOOL WTVerifiedHotspot(xpc_object_t rules, NSString *wifi, NSString *bridge) {
    if (!rules || !wifi.length || !bridge.length || xpc_get_type(rules) != XPC_TYPE_ARRAY) return NO;
    __block BOOL pass = NO, nat = NO;
    BOOL valid = xpc_array_apply(rules, ^bool(size_t index, xpc_object_t rule) {
        (void)index;
        if (xpc_get_type(rule) != XPC_TYPE_DICTIONARY) return false;
        xpc_object_t kind = xpc_dictionary_get_value(rule, kPFAction);
        if (!kind || xpc_get_type(kind) != XPC_TYPE_UINT64) return false;
        uint64_t action = xpc_dictionary_get_uint64(rule, kPFAction);
        const char *name = xpc_dictionary_get_string(rule, kPFInterface);
        if (action == 0 && name && !strcmp(name, bridge.UTF8String)) {
            if (!WTMainTablePass(rule, bridge)) return false;
            pass = YES;
        }
        if (action != 4) return true;
        if (nat || !name || strcmp(name, wifi.UTF8String) ||
            xpc_dictionary_get_uint64(rule, "family") != AF_INET) return false;
        xpc_object_t addr = xpc_dictionary_get_value(rule, kPFNATRDRAddress);
        xpc_object_t from = xpc_dictionary_get_value(rule, "from");
        if (!addr || xpc_get_type(addr) != XPC_TYPE_DICTIONARY ||
            !from || xpc_get_type(from) != XPC_TYPE_DICTIONARY) return false;
        const char *dynamic = xpc_dictionary_get_string(addr, kPFSubDynInterface);
        const char *subnet = xpc_dictionary_get_string(from, "address-number");
        nat = dynamic && !strcmp(dynamic, [wifi stringByAppendingString:@":0"].UTF8String) &&
              subnet && !strcmp(subnet, "172.20.10.0/28");
        return nat;
    });
    return valid && nat && pass;
}
