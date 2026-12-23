#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <string.h>
#include <xpc/xpc.h>

static const char *kPFAction = "action";
static const char *kPFInterface = "interface";
static const char *kPFRTableID = "rtableid";
static const char *kPFNATRDRAddress = "nat-rdr-address";
static const char *kPFSubDynInterface = "address-dyninterface";

#import "../WiFiTetherDaemon/WTDirectRules.h"

static xpc_object_t HotspotRules(BOOL issue2) {
    // Match the actions and interfaces in the stock pre-rewrite capture.
    const uint64_t actions[] = {0, 0, 0, 2, 2, 2, 4, 5, 8, 8};
    const bool cellular[] = {true, true, false, true, false, false, true, false, false, false};
    xpc_object_t rules = xpc_array_create(NULL, 0);
    for (size_t i = 0; i < sizeof(actions) / sizeof(actions[0]); i++) {
        if (i == 2 && issue2) {
            xpc_object_t extra = xpc_dictionary_create(NULL, NULL, 0);
            xpc_dictionary_set_uint64(extra, kPFAction, 0);
            xpc_dictionary_set_string(extra, "preserve-me", "unchanged");
            xpc_array_append_value(rules, extra);
            xpc_release(extra);
        }
        xpc_object_t rule = xpc_dictionary_create(NULL, NULL, 0);
        xpc_dictionary_set_uint64(rule, kPFAction, actions[i]);
        xpc_dictionary_set_string(rule, kPFInterface, cellular[i] ? "pdp_ip0" : "bridge100");
        if (i == 2) xpc_dictionary_set_uint64(rule, kPFRTableID, 4);
        if (actions[i] == 4) {
            xpc_object_t from = xpc_dictionary_create(NULL, NULL, 0);
            xpc_dictionary_set_string(from, "address-number", "172.20.10.0/28");
            xpc_dictionary_set_value(rule, "from", from);
            xpc_release(from);
            xpc_object_t nat = xpc_dictionary_create(NULL, NULL, 0);
            xpc_dictionary_set_string(nat, kPFSubDynInterface, "pdp_ip0:0");
            xpc_dictionary_set_value(rule, kPFNATRDRAddress, nat);
            xpc_release(nat);
            xpc_dictionary_set_uint64(rule, "family", AF_INET);
        }
        xpc_array_append_value(rules, rule);
        xpc_release(rule);
    }
    return rules;
}

int main(void) {
    @autoreleasepool {
        xpc_object_t rules = HotspotRules(NO);
        NSCAssert(WTCheckCellularRules(rules, @"bridge100") == nil, @"iOS 16 rule layout rejected");
        NSCAssert(WTCheckCellularRules(rules, @"bridge101") != nil, @"Unrelated bridge accepted");

        xpc_object_t pass = xpc_array_get_value(rules, 2);
        xpc_dictionary_set_uint64(pass, kPFRTableID, 9);
        NSCAssert(WTCheckCellularRules(rules, @"bridge100") != nil, @"Unknown table accepted");
        xpc_dictionary_set_uint64(pass, kPFRTableID, 4);

        xpc_object_t nat = xpc_array_get_value(rules, 6);
        xpc_object_t from = xpc_dictionary_get_value(nat, "from");
        xpc_dictionary_set_string(from, "address-number", "10.0.0.0/8");
        NSCAssert(WTCheckCellularRules(rules, @"bridge100") != nil, @"Unrelated source accepted");
        xpc_dictionary_set_string(from, "address-number", "172.20.10.0/28");
        xpc_array_append_value(rules, nat);
        NSCAssert(WTCheckCellularRules(rules, @"bridge100") != nil, @"Duplicate NAT accepted");
        xpc_release(rules);
        rules = HotspotRules(YES);
        NSCAssert(!WTCheckCellularRules(rules, @"bridge100"), @"issue #2");
        xpc_object_t rewritten = xpc_array_create(NULL, 0);
        xpc_array_apply(rules, ^bool(size_t index, xpc_object_t rule) {
            (void)index;
            xpc_object_t copy = WTCopyWiFiRule(rule, @"en0");
            xpc_array_append_value(rewritten, copy);
            xpc_release(copy);
            return true;
        });
        NSCAssert(WTVerifiedHotspot(rewritten, @"en0", @"bridge100"), @"issue #2 readback");
        NSCAssert(!WTVerifiedHotspot(rewritten, @"en1", @"bridge100"), @"changed Wi-Fi");
        NSCAssert(!WTVerifiedHotspot(rules, @"en0", @"bridge100"), @"cellular is not verified");
        xpc_array_append_value(rewritten, xpc_array_get_value(rules, 7));
        NSCAssert(!WTVerifiedHotspot(rewritten, @"en0", @"bridge100"), @"secondary cellular NAT");
        xpc_release(rewritten);
        xpc_object_t extra = xpc_array_get_value(rules, 2);
        xpc_object_t preserved = WTCopyWiFiRule(extra, @"en0");
        NSCAssert(xpc_equal(preserved, extra), @"unbound pass must survive unchanged");
        xpc_release(preserved);
        pass = xpc_array_get_value(rules, 3);
        xpc_object_t mainPass = WTCopyWiFiRule(pass, @"en0");
        NSCAssert(WTMainTablePass(mainPass, @"bridge100") && !WTMainTablePass(pass, @"bridge100"),
                  @"only the copy should use the main table");
        xpc_release(mainPass);
        nat = xpc_array_get_value(rules, 7);
        xpc_object_t mapped = WTCopyWiFiRule(nat, @"en0");
        NSCAssert(!strcmp(xpc_dictionary_get_string(mapped, kPFInterface), "en0") &&
            !strcmp(xpc_dictionary_get_string(xpc_dictionary_get_value(mapped, kPFNATRDRAddress),
                                               kPFSubDynInterface), "en0:0"), @"NAT follows Wi-Fi");
        NSCAssert(!strcmp(xpc_dictionary_get_string(xpc_dictionary_get_value(nat, kPFNATRDRAddress),
                                               kPFSubDynInterface), "pdp_ip0:0"), @"original NAT kept");
        xpc_release(mapped);
        xpc_dictionary_set_uint64(extra, kPFRTableID, 4);
        NSCAssert(WTCheckCellularRules(rules, @"bridge100"), @"unbound pass cannot select table");
        xpc_dictionary_set_value(extra, kPFRTableID, NULL);
        xpc_dictionary_set_uint64(extra, kPFAction, 2);
        NSCAssert(WTCheckCellularRules(rules, @"bridge100"), @"unbound scrub");
        xpc_dictionary_set_uint64(extra, kPFAction, 0);
        xpc_dictionary_set_string(extra, kPFInterface, "utun0");
        NSCAssert(WTCheckCellularRules(rules, @"bridge100"), @"foreign tunnel");
        xpc_dictionary_set_value(extra, kPFInterface, NULL);
        xpc_dictionary_set_string(xpc_array_get_value(rules, 1), kPFInterface, "pdp_ip1");
        NSCAssert(WTCheckCellularRules(rules, @"bridge100"), @"mixed uplinks");
        NSCAssert(WTNumberedInterface("en0", "en") && WTNumberedInterface("en2", "en") &&
                  !WTNumberedInterface("ipsec4", "en") && !WTNumberedInterface("en", "en") &&
                  !WTNumberedInterface("en0x", "en"), @"interface names");
        xpc_release(rules);
        xpc_object_t direct = xpc_array_create(NULL, 0);
        NSCAssert(WTDirectRulesIdle(NULL) && WTDirectRulesIdle(direct), @"idle captures");
        xpc_object_t client = WTDirectRule(@"en1", NO);
        xpc_object_t uplink = WTDirectRule(@"en0", YES);
        xpc_array_append_value(direct, client);
        xpc_array_append_value(direct, uplink);
        NSCAssert(!WTDirectRulesIdle(direct) && !WTDirectRulesIdle(client), @"nonempty or unknown PF shape");
        NSCAssert(WTDirectRulesMatch(direct, @"en1", @"en0"), @"direct round trip");
        NSCAssert(!WTDirectRulesMatch(direct, @"en0", @"en1"), @"reversed interfaces");
        xpc_dictionary_set_uint64(client, kPFRTableID, 4);
        NSCAssert(!WTDirectRulesMatch(direct, @"en1", @"en0"), @"cellular table");
        xpc_dictionary_set_uint64(client, kPFRTableID, 0);
        xpc_dictionary_set_string(xpc_dictionary_get_value(uplink, "from"), "address-number", "0.0.0.0/0");
        NSCAssert(!WTDirectRulesMatch(direct, @"en1", @"en0"), @"overbroad NAT source");
        xpc_dictionary_set_string(xpc_dictionary_get_value(uplink, "from"), "address-number", WT_USB_CLIENT);
        xpc_array_append_value(direct, client);
        NSCAssert(!WTDirectRulesMatch(direct, @"en1", @"en0"), @"foreign rules added");
        xpc_release(client);
        xpc_release(uplink);
        xpc_release(direct);
        NSLog(@"Passed iOS 16, issue #2 and direct USB rule policy checks.");
    }
}
