#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import "XPCMinimal.h"

#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <notify.h>
#include <signal.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/sockio.h>
#include <sys/stat.h>
#include <unistd.h>

typedef void *PFUserRef;
typedef void *PFRulesRef;

extern const char *kPFInternetSharing;
extern const char *kPFBase_v4;
extern const char *kPFAction;
extern const char *kPFInterface;
extern const char *kPFRTableID;
extern const char *kPFNATRDRAddress;
extern const char *kPFSubDynInterface;

extern PFUserRef PFUserCreate(const char *userName, const char *ruleSetName,
                              dispatch_queue_t queue, void *callback);
extern xpc_object_t PFUserCopyRules_S(PFUserRef user);
extern PFRulesRef PFUserBeginRules(PFUserRef user);
extern bool PFUserAddRule(PFUserRef user, PFRulesRef rules, xpc_object_t rule);
extern void PFUserCommitRules(PFUserRef user, PFRulesRef rules,
                              void *callback, void *context);
extern void PFUserClearRules(PFUserRef user, PFRulesRef rules);
extern void PFUserRelease(PFUserRef user, void *context);

static NSString *const WTStatusPath = @"/var/mobile/Library/Preferences/com.mal.wifitether16.status.plist";
static NSString *const WTInterceptPath = @"/var/mobile/Library/Preferences/com.mal.wifitether16.intercept.plist";
static const char *WTNotification = "com.mal.wifitether16/Reload";
static const NSTimeInterval WTPollInterval = 2.0;

@interface WTInterface : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic, copy) NSString *address;
@property(nonatomic) uint32_t functionalType;
@end

@implementation WTInterface
@end

@interface WTMonitor : NSObject {
    xpc_object_t _originalRules;
}
@property(nonatomic) dispatch_queue_t queue;
@property(nonatomic) dispatch_source_t timer;
@property(nonatomic) dispatch_source_t terminationSource;
@property(nonatomic) BOOL stopped;
@property(nonatomic) BOOL applied;
@property(nonatomic, strong) NSDate *lastAppliedAt;
- (void)start;
- (void)tick;
- (void)stop;
@end

static NSString *WTIPv4String(struct sockaddr *address) {
    if (!address || address->sa_family != AF_INET) return nil;
    char buffer[INET_ADDRSTRLEN] = {0};
    const void *bytes = &((struct sockaddr_in *)address)->sin_addr;
    if (!inet_ntop(AF_INET, bytes, buffer, sizeof(buffer))) return nil;
    return [NSString stringWithUTF8String:buffer];
}

static uint32_t WTFunctionalType(int socketDescriptor, const char *name) {
    if (socketDescriptor < 0 || !name) return IFRTYPE_FUNCTIONAL_UNKNOWN;
    struct ifreq request = {0};
    strlcpy(request.ifr_name, name, sizeof(request.ifr_name));
    if (ioctl(socketDescriptor, SIOCGIFFUNCTIONALTYPE, &request) != 0) {
        return IFRTYPE_FUNCTIONAL_UNKNOWN;
    }
    return request.ifr_ifru.ifru_functional_type;
}

static NSDictionary<NSString *, WTInterface *> *WTInterfaces(void) {
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) return @{};
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    int socketDescriptor = socket(AF_INET, SOCK_DGRAM, 0);
    for (struct ifaddrs *item = list; item; item = item->ifa_next) {
        if (!item->ifa_name || !item->ifa_addr || item->ifa_addr->sa_family != AF_INET) continue;
        if (!(item->ifa_flags & IFF_UP)) continue;
        NSString *name = [NSString stringWithUTF8String:item->ifa_name];
        NSString *address = WTIPv4String(item->ifa_addr);
        if (!name || !address) continue;
        WTInterface *interface = [WTInterface new];
        interface.name = name;
        interface.address = address;
        interface.functionalType = WTFunctionalType(socketDescriptor, item->ifa_name);
        result[name] = interface;
    }
    if (socketDescriptor >= 0) close(socketDescriptor);
    freeifaddrs(list);
    return result;
}

static WTInterface *WTWiFiInterface(NSDictionary<NSString *, WTInterface *> *interfaces) {
    for (WTInterface *interface in interfaces.allValues) {
        if (interface.functionalType == IFRTYPE_FUNCTIONAL_WIFI_INFRA) return interface;
    }
    return nil;
}

static WTInterface *WTHotspotInterface(NSDictionary<NSString *, WTInterface *> *interfaces) {
    for (NSString *name in @[@"bridge100", @"bridge101", @"bridge0"]) {
        WTInterface *interface = interfaces[name];
        if (interface && [interface.address hasPrefix:@"172.20.10."]) return interface;
    }
    for (WTInterface *interface in interfaces.allValues) {
        if ([interface.address hasPrefix:@"172.20.10."]) return interface;
    }
    return nil;
}

static BOOL WTEnabled(void) {
    CFStringRef domain = CFSTR("com.mal.wifitether16");
    CFPreferencesSynchronize(domain, CFSTR("mobile"), kCFPreferencesAnyHost);
    CFPropertyListRef stored = CFPreferencesCopyValue(CFSTR("Enabled"),
                                                       domain,
                                                       CFSTR("mobile"),
                                                       kCFPreferencesAnyHost);
    if (!stored) {
        CFStringRef legacyDomain = CFSTR("com.matt.wifitether16");
        CFPreferencesSynchronize(legacyDomain, CFSTR("mobile"),
                                 kCFPreferencesAnyHost);
        stored = CFPreferencesCopyValue(CFSTR("Enabled"), legacyDomain,
                                        CFSTR("mobile"), kCFPreferencesAnyHost);
        if (stored) {
            CFPreferencesSetValue(CFSTR("Enabled"), stored, domain,
                                  CFSTR("mobile"), kCFPreferencesAnyHost);
            CFPreferencesSynchronize(domain, CFSTR("mobile"),
                                     kCFPreferencesAnyHost);
        }
    }
    if (!stored) return NO;
    BOOL enabled = NO;
    CFTypeID type = CFGetTypeID(stored);
    if (type == CFBooleanGetTypeID() || type == CFNumberGetTypeID()) {
        enabled = [(__bridge NSNumber *)stored boolValue];
    }
    CFRelease(stored);
    return enabled;
}

static NSDictionary *WTIntercept(void) {
    return [NSDictionary dictionaryWithContentsOfFile:WTInterceptPath] ?: @{};
}

static void WTWriteStatus(NSString *state, NSString *message, BOOL enabled,
                          WTInterface *upstream, WTInterface *downstream,
                          NSNumber *ruleCount, NSString *routeInterface) {
    NSDictionary *intercept = WTIntercept();
    NSMutableDictionary *status = [NSMutableDictionary dictionary];
    status[@"State"] = state ?: @"Unknown";
    status[@"Message"] = message ?: @"";
    status[@"Enabled"] = @(enabled);
    status[@"Timestamp"] = [NSDate date];
    status[@"UplinkInterface"] = upstream.name ?: @"—";
    status[@"UplinkAddress"] = upstream.address ?: @"—";
    status[@"DownstreamInterface"] = downstream.name ?: @"—";
    status[@"DownstreamAddress"] = downstream.address ?: @"—";
    status[@"RouteInterface"] = routeInterface ?: @"—";
    status[@"LastIntercept"] = intercept[@"Summary"] ?: @"No route change submitted yet";
    if (ruleCount) status[@"RuleCount"] = ruleCount;
    if (![status writeToFile:WTStatusPath atomically:YES]) {
        NSLog(@"[WiFiTether16] Could not write status file");
        return;
    }
    chmod(WTStatusPath.fileSystemRepresentation, 0644);
    chown(WTStatusPath.fileSystemRepresentation, 501, 501);
    notify_post("com.mal.wifitether16/StatusChanged");
}

static void WTInspectRulesObject(xpc_object_t object, NSString *wifiName,
                                 BOOL *wifiNAT, BOOL *cellularNAT,
                                 NSString * __strong *routeInterface, size_t *ruleCount) {
    if (!object) return;
    xpc_type_t type = xpc_get_type(object);
    if (type == XPC_TYPE_ARRAY) {
        xpc_array_apply(object, ^bool(size_t index, xpc_object_t value) {
            (void)index;
            WTInspectRulesObject(value, wifiName, wifiNAT, cellularNAT,
                                 routeInterface, ruleCount);
            return true;
        });
        return;
    }
    if (type != XPC_TYPE_DICTIONARY) return;

    if (xpc_dictionary_get_value(object, kPFAction)) {
        (*ruleCount)++;
        uint64_t action = xpc_dictionary_get_uint64(object, kPFAction);
        const char *interfaceName = xpc_dictionary_get_string(object, kPFInterface);
        if (action == 4 && interfaceName) {
            NSString *name = [NSString stringWithUTF8String:interfaceName];
            if ([name isEqualToString:wifiName]) *wifiNAT = YES;
            if ([name hasPrefix:@"pdp_ip"]) *cellularNAT = YES;
            if (!*routeInterface) *routeInterface = name;
        }
        return;
    }

    xpc_dictionary_apply(object, ^bool(const char *key, xpc_object_t value) {
        (void)key;
        WTInspectRulesObject(value, wifiName, wifiNAT, cellularNAT,
                             routeInterface, ruleCount);
        return true;
    });
}

static void WTInspectInternetSharingRules(dispatch_queue_t queue, NSString *wifiName,
                                          BOOL *wifiNAT, BOOL *cellularNAT,
                                          NSString * __strong *routeInterface, size_t *ruleCount) {
    *wifiNAT = NO;
    *cellularNAT = NO;
    *routeInterface = nil;
    *ruleCount = 0;
    PFUserRef user = PFUserCreate(kPFInternetSharing, kPFBase_v4, queue, NULL);
    if (!user) return;
    xpc_object_t rules = PFUserCopyRules_S(user);
    if (rules) {
        WTInspectRulesObject(rules, wifiName, wifiNAT, cellularNAT,
                             routeInterface, ruleCount);
        xpc_release(rules);
    }
    PFUserRelease(user, NULL);
}

static BOOL WTAddRulesObject(PFUserRef user, PFRulesRef transaction, xpc_object_t object) {
    if (!object) return NO;
    xpc_type_t type = xpc_get_type(object);
    if (type == XPC_TYPE_ARRAY) {
        __block BOOL success = YES;
        __block BOOL found = NO;
        xpc_array_apply(object, ^bool(size_t index, xpc_object_t value) {
            (void)index;
            found = YES;
            if (!WTAddRulesObject(user, transaction, value)) success = NO;
            return success;
        });
        return found && success;
    }
    if (type != XPC_TYPE_DICTIONARY) return NO;
    if (xpc_dictionary_get_value(object, kPFAction)) {
        return PFUserAddRule(user, transaction, object);
    }

    __block BOOL success = YES;
    __block BOOL found = NO;
    xpc_dictionary_apply(object, ^bool(const char *key, xpc_object_t value) {
        (void)key;
        xpc_type_t valueType = xpc_get_type(value);
        if (valueType == XPC_TYPE_ARRAY || valueType == XPC_TYPE_DICTIONARY) {
            found = YES;
            if (!WTAddRulesObject(user, transaction, value)) success = NO;
        }
        return success;
    });
    return found && success;
}

static BOOL WTRewriteAndAddRulesObject(PFUserRef user, PFRulesRef transaction,
                                       xpc_object_t object, NSString *upstream,
                                       NSUInteger *ruleCount) {
    if (!object) return NO;
    xpc_type_t type = xpc_get_type(object);
    if (type == XPC_TYPE_ARRAY) {
        __block BOOL success = YES;
        __block BOOL found = NO;
        xpc_array_apply(object, ^bool(size_t index, xpc_object_t value) {
            (void)index;
            found = YES;
            if (!WTRewriteAndAddRulesObject(user, transaction, value, upstream, ruleCount)) {
                success = NO;
            }
            return success;
        });
        return found && success;
    }
    if (type != XPC_TYPE_DICTIONARY) return NO;
    if (!xpc_dictionary_get_value(object, kPFAction)) {
        __block BOOL success = YES;
        __block BOOL found = NO;
        xpc_dictionary_apply(object, ^bool(const char *key, xpc_object_t value) {
            (void)key;
            xpc_type_t valueType = xpc_get_type(value);
            if (valueType == XPC_TYPE_ARRAY || valueType == XPC_TYPE_DICTIONARY) {
                found = YES;
                if (!WTRewriteAndAddRulesObject(user, transaction, value, upstream, ruleCount)) {
                    success = NO;
                }
            }
            return success;
        });
        return found && success;
    }

    xpc_object_t rule = xpc_copy(object);
    if (!rule) return NO;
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
                return NO;
            }
            NSString *dynamicInterface = [NSString stringWithFormat:@"%@:0", upstream];
            xpc_dictionary_set_string(rewrittenAddress, kPFSubDynInterface,
                                      dynamicInterface.UTF8String);
            xpc_dictionary_set_value(rule, kPFNATRDRAddress, rewrittenAddress);
            xpc_release(rewrittenAddress);
        }
    }

    BOOL success = PFUserAddRule(user, transaction, rule);
    xpc_release(rule);
    if (success) (*ruleCount)++;
    return success;
}

static BOOL WTRewriteInternetSharingRules(dispatch_queue_t queue, NSString *upstream,
                                          xpc_object_t *originalRules,
                                          NSUInteger *ruleCount, NSString **error) {
    PFUserRef user = PFUserCreate(kPFInternetSharing, kPFBase_v4, queue, NULL);
    if (!user) {
        if (error) *error = @"PacketFilter denied access to the sharing rules.";
        return NO;
    }
    xpc_object_t original = PFUserCopyRules_S(user);
    if (!original) {
        PFUserRelease(user, NULL);
        if (error) *error = @"Apple's Personal Hotspot rules are not active yet.";
        return NO;
    }
    PFRulesRef transaction = PFUserBeginRules(user);
    if (!transaction) {
        xpc_release(original);
        PFUserRelease(user, NULL);
        if (error) *error = @"Could not begin the PacketFilter replacement transaction.";
        return NO;
    }

    NSUInteger count = 0;
    if (!WTRewriteAndAddRulesObject(user, transaction, original, upstream, &count)) {
        PFUserClearRules(user, transaction);
        xpc_release(original);
        PFUserRelease(user, NULL);
        if (error) *error = @"One or more Apple sharing rules could not be rewritten.";
        return NO;
    }

    PFUserCommitRules(user, transaction, NULL, NULL);
    PFUserRelease(user, NULL);
    if (originalRules) *originalRules = original;
    else xpc_release(original);
    if (ruleCount) *ruleCount = count;
    return YES;
}

static BOOL WTRestoreInternetSharingRules(dispatch_queue_t queue, xpc_object_t originalRules) {
    if (!originalRules) return YES;
    PFUserRef user = PFUserCreate(kPFInternetSharing, kPFBase_v4, queue, NULL);
    if (!user) return NO;
    PFRulesRef transaction = PFUserBeginRules(user);
    if (!transaction) {
        PFUserRelease(user, NULL);
        return NO;
    }
    BOOL success = WTAddRulesObject(user, transaction, originalRules);
    if (success) PFUserCommitRules(user, transaction, NULL, NULL);
    else PFUserClearRules(user, transaction);
    PFUserRelease(user, NULL);
    return success;
}

static void WTRecordRouteChange(NSString *summary, NSString *interfaceName) {
    NSDictionary *record = @{
        @"Summary": summary ?: @"Route updated",
        @"UpstreamInterface": interfaceName ?: @"—",
        @"Timestamp": [NSDate date]
    };
    if (![record writeToFile:WTInterceptPath atomically:YES]) return;
    chmod(WTInterceptPath.fileSystemRepresentation, 0644);
    chown(WTInterceptPath.fileSystemRepresentation, 501, 501);
}

@implementation WTMonitor

- (instancetype)init {
    self = [super init];
    if (self) _queue = dispatch_queue_create("com.mal.wifitether16.monitor", DISPATCH_QUEUE_SERIAL);
    return self;
}

- (void)clearAppliedStateRestoring:(BOOL)restore {
    if (self.applied && restore && _originalRules) {
        WTRestoreInternetSharingRules(self.queue, _originalRules);
    }
    if (_originalRules) {
        xpc_release(_originalRules);
        _originalRules = NULL;
    }
    self.applied = NO;
    self.lastAppliedAt = nil;
}

- (void)tick {
    if (self.stopped) return;
    BOOL enabled = WTEnabled();
    NSDictionary *interfaces = WTInterfaces();
    WTInterface *upstream = WTWiFiInterface(interfaces);
    WTInterface *downstream = WTHotspotInterface(interfaces);

    if (!enabled) {
        [self clearAppliedStateRestoring:(downstream != nil)];
        WTWriteStatus(@"Disabled", @"Enable the switch before connecting the USB tether client.",
                      NO, upstream, downstream, nil, nil);
        return;
    }
    if (!upstream) {
        [self clearAppliedStateRestoring:(downstream != nil)];
        WTWriteStatus(@"Waiting for Wi-Fi",
                      @"Join a Wi-Fi network before tethering. Disconnect USB to avoid using the normal cellular hotspot while Wi-Fi is unavailable.",
                      YES, nil, downstream, nil, nil);
        return;
    }

    if (!downstream && self.applied) {
        [self clearAppliedStateRestoring:NO];
    }

    BOOL wifiNAT = NO;
    BOOL cellularNAT = NO;
    NSString *routeInterface = nil;
    size_t ruleCount = 0;
    WTInspectInternetSharingRules(self.queue, upstream.name, &wifiNAT, &cellularNAT,
                                  &routeInterface, &ruleCount);

    if (downstream && wifiNAT) {
        self.lastAppliedAt = nil;
        NSString *message = [NSString stringWithFormat:
            @"Verified: iOS Personal Hotspot NAT is using %@, not cellular.", upstream.name];
        WTWriteStatus(@"Active — Wi-Fi → USB", message, YES, upstream, downstream,
                      @(ruleCount), routeInterface);
        return;
    }
    if (downstream && cellularNAT) {
        if (self.applied) {
            NSTimeInterval elapsed = self.lastAppliedAt
                ? -[self.lastAppliedAt timeIntervalSinceNow] : 4.0;
            if (elapsed < 3.0) {
                WTWriteStatus(@"Verifying Wi-Fi route",
                              @"The corrected rules were submitted; waiting for the live route to settle.",
                              YES, upstream, downstream, @(ruleCount), routeInterface);
                return;
            }

            // Personal Hotspot can regenerate its cellular rule set after a
            // respring. Discard the stale snapshot and rewrite the new live
            // rules instead of waiting for a manual off/on cycle.
            [self clearAppliedStateRestoring:NO];
        }

        NSString *error = nil;
        NSUInteger rewrittenCount = 0;
        xpc_object_t originalRules = NULL;
        if (!WTRewriteInternetSharingRules(self.queue, upstream.name, &originalRules,
                                           &rewrittenCount, &error)) {
            WTWriteStatus(@"Routing error", error ?: @"Could not replace the cellular route.",
                          YES, upstream, downstream, @(ruleCount), routeInterface);
            return;
        }
        _originalRules = originalRules;
        self.applied = YES;
        self.lastAppliedAt = [NSDate date];
        NSString *summary = [NSString stringWithFormat:@"Wi-Fi %@ route submitted", upstream.name];
        WTRecordRouteChange(summary, upstream.name);
        WTWriteStatus(@"Verifying Wi-Fi route",
                      @"The corrected Wi-Fi NAT and main routing-table rules were submitted; waiting for live verification.",
                      YES, upstream, downstream, @(rewrittenCount), upstream.name);
        return;
    }
    if (downstream) {
        WTWriteStatus(@"Starting Wi-Fi tether",
                      @"The USB interface is up; waiting for iOS to commit the Wi-Fi NAT service.",
                      YES, upstream, downstream, @(ruleCount), routeInterface);
        return;
    }

    WTWriteStatus(@"Ready — connect USB",
                  @"Wi-Fi is ready. Connect/trust the computer and enable Personal Hotspot; the next USB tether request will use Wi-Fi.",
                  YES, upstream, nil, @(ruleCount), routeInterface);
}

- (void)start {
    WTWriteStatus(@"Starting", @"Checking the live iOS sharing route…", WTEnabled(),
                  nil, nil, nil, nil);
    self.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.queue);
    dispatch_source_set_timer(self.timer, dispatch_time(DISPATCH_TIME_NOW, 0),
                              (uint64_t)(WTPollInterval * NSEC_PER_SEC),
                              (uint64_t)(0.2 * NSEC_PER_SEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(self.timer, ^{ [weakSelf tick]; });
    dispatch_resume(self.timer);

    int token = 0;
    notify_register_dispatch(WTNotification, &token, self.queue, ^(int notificationToken) {
        (void)notificationToken;
        [weakSelf tick];
    });

    signal(SIGTERM, SIG_IGN);
    signal(SIGINT, SIG_IGN);
    self.terminationSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, self.queue);
    dispatch_source_set_event_handler(self.terminationSource, ^{ [weakSelf stop]; });
    dispatch_resume(self.terminationSource);
}

- (void)stop {
    if (self.stopped) return;
    self.stopped = YES;
    NSDictionary *interfaces = WTInterfaces();
    [self clearAppliedStateRestoring:(WTHotspotInterface(interfaces) != nil)];
    WTWriteStatus(@"Stopped", @"The verification monitor is not running.", WTEnabled(),
                  nil, nil, nil, nil);
    exit(0);
}

@end

int main(int argc, char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        WTMonitor *monitor = [WTMonitor new];
        [monitor start];
        dispatch_main();
    }
    return 0;
}
