#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import "../WTCompatibility.h"
#import "XPCMinimal.h"
#import "WTUSBSharing.h"

#include <arpa/inet.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <mach-o/ldsyms.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <notify.h>
#include <signal.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/sockio.h>
#include <sys/stat.h>
#include <unistd.h>

#import "WTPacketFilter.h"
#import "WTRulePolicy.h"

static NSString *const WTInterceptPath = @"/var/mobile/Library/Preferences/com.mal.wifitether16.beta-intercept.plist";
static const char *WTNotification = "com.mal.wifitether16/Reload";
static const NSTimeInterval WTPollInterval = 2.0;
// The .ips directory outlives package upgrades. Compare executable UUIDs,
// not timestamps or version labels, before attributing a crash to this build.
static NSString *WTDaemonUUID(void) {
    static NSString *uuid;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const struct mach_header_64 *header = &_mh_execute_header;
        const uint8_t *cursor = (const uint8_t *)(header + 1);
        const uint8_t *end = cursor + header->sizeofcmds;
        for (uint32_t i = 0; i < header->ncmds && end - cursor >= (long)sizeof(struct load_command); i++) {
            const struct load_command *cmd = (const struct load_command *)cursor;
            if (cmd->cmdsize < sizeof(*cmd) || cmd->cmdsize > (size_t)(end - cursor)) break;
            if (cmd->cmd == LC_UUID && cmd->cmdsize >= sizeof(struct uuid_command)) {
                const struct uuid_command *image = (const struct uuid_command *)cursor;
                uuid = [[NSUUID alloc] initWithUUIDBytes:image->uuid].UUIDString;
                break;
            }
            cursor += cmd->cmdsize;
        }
    });
    return uuid ?: @"unknown";
}

static NSDictionary *WTLatestDiagnostics;
static NSDictionary *WTInstalledPackages;
static NSArray *WTRecentCrashes;

static NSArray *WTCollectCrashSummaries(void) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSMutableArray *reports = [NSMutableArray array];
    for (NSString *directory in @[@"/var/mobile/Library/Logs/CrashReporter",
                                  @"/Library/Logs/CrashReporter"]) {
        NSArray *names = [files contentsOfDirectoryAtPath:directory error:nil];
        names = [names sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *name in [names reverseObjectEnumerator]) {
            if (![name hasSuffix:@".ips"] ||
                (![name hasPrefix:@"wifitether16d"] && ![name hasPrefix:@"Preferences"])) continue;
            NSString *path = [directory stringByAppendingPathComponent:name];
            NSDictionary *attributes = [files attributesOfItemAtPath:path error:nil];
            if (![attributes[NSFileType] isEqual:NSFileTypeRegular] ||
                [attributes[NSFileSize] unsignedLongLongValue] > 512 * 1024) continue;
            NSData *data = [NSData dataWithContentsOfFile:path];
            NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
            if (!text || ([name hasPrefix:@"Preferences"] && ![text containsString:@"WiFiTether16Prefs"])) continue;
            NSRange line = [text rangeOfString:@"\n"];
            NSString *body = line.location == NSNotFound ? text : [text substringFromIndex:NSMaxRange(line)];
            id crash = [NSJSONSerialization JSONObjectWithData:[body dataUsingEncoding:NSUTF8StringEncoding]
                                                     options:0 error:nil];
            if (![crash isKindOfClass:[NSDictionary class]]) continue;
            NSMutableDictionary *summary = [NSMutableDictionary dictionaryWithObject:name forKey:@"file"];
            for (NSString *key in @[@"procName", @"pid", @"procLaunch", @"captureTime", @"exception", @"termination", @"faultingThread"]) {
                if (crash[key]) summary[key] = crash[key];
            }
            NSArray *threads = crash[@"threads"];
            id faultingThread = crash[@"faultingThread"];
            NSUInteger index = [faultingThread isKindOfClass:[NSNumber class]]
                ? [faultingThread unsignedIntegerValue] : NSNotFound;
            if ([threads isKindOfClass:[NSArray class]] && index < threads.count &&
                [threads[index] isKindOfClass:[NSDictionary class]]) {
                NSArray *frames = threads[index][@"frames"];
                if ([frames isKindOfClass:[NSArray class]]) {
                    summary[@"faultingFrames"] = [frames subarrayWithRange:NSMakeRange(0, MIN(frames.count, 40))];
                }
            }
            NSMutableArray *images = [NSMutableArray array];
            id usedImages = crash[@"usedImages"];
            if (![usedImages isKindOfClass:[NSArray class]]) usedImages = @[];
            for (NSDictionary *image in usedImages) {
                if (![image isKindOfClass:[NSDictionary class]]) continue;
                NSMutableDictionary *info = [NSMutableDictionary dictionary];
                for (NSString *key in @[@"name", @"uuid", @"arch", @"base", @"size"]) {
                    if (image[key]) info[key] = image[key];
                }
                if ([info[@"name"] isEqual:@"wifitether16d"] &&
                    [info[@"uuid"] isKindOfClass:NSString.class] && ![WTDaemonUUID() isEqual:@"unknown"]) {
                    summary[@"matchesRunningDaemon"] = @([WTDaemonUUID() caseInsensitiveCompare:info[@"uuid"]] == NSOrderedSame);
                }
                [images addObject:info];
            }
            summary[@"images"] = images;
            if ([NSPropertyListSerialization propertyList:summary isValidForFormat:NSPropertyListXMLFormat_v1_0]) {
                [reports addObject:summary];
            }
            if (reports.count == 2) return reports;
        }
    }
    return reports;
}
static NSDictionary *WTHotspotPreferences(void) {
    NSDictionary *source = [NSDictionary dictionaryWithContentsOfFile:
        @"/Library/Preferences/SystemConfiguration/com.apple.MobileInternetSharing.plist"];
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"State", @"UState", @"Version"]) {
        if ([source[key] isKindOfClass:[NSNumber class]]) result[key] = source[key];
    }
    return result;
}

static NSArray<NSString *> *WTMissingPacketFilterSymbols(void) {
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
#define WT_CHECK_FUNCTION(symbol) if (!(symbol)) [missing addObject:@#symbol]
#define WT_CHECK_KEY(symbol) if (!&(symbol) || !(symbol)) [missing addObject:@#symbol]
    WT_CHECK_FUNCTION(PFUserCreate);
    WT_CHECK_FUNCTION(PFUserCopyRules_S);
    WT_CHECK_FUNCTION(PFUserBeginRules);
    WT_CHECK_FUNCTION(PFUserAddRule);
    WT_CHECK_FUNCTION(PFUserCommitRules);
    WT_CHECK_FUNCTION(PFUserClearRules);
    WT_CHECK_FUNCTION(PFUserRelease);
    WT_CHECK_KEY(kPFInternetSharing);
    WT_CHECK_KEY(kPFBase_v4);
    WT_CHECK_KEY(kPFAction);
    WT_CHECK_KEY(kPFInterface);
    WT_CHECK_KEY(kPFRTableID);
    WT_CHECK_KEY(kPFNATRDRAddress);
    WT_CHECK_KEY(kPFSubDynInterface);
#undef WT_CHECK_FUNCTION
#undef WT_CHECK_KEY
    return missing;
}

static void WTLog(NSString *message) {
    NSLog(@"[WiFiTether16 beta] %@", message);
    int fd = open(WT_BETA_LOG_PATH.fileSystemRepresentation,
                  O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0644);
    if (fd < 0) return;
    struct stat info;
    if (fstat(fd, &info) == 0 && S_ISREG(info.st_mode) && info.st_uid == geteuid() &&
        info.st_nlink == 1) {
        if ((info.st_mode & 0777) != 0644) (void)fchmod(fd, 0644);
        if (info.st_size >= 64 * 1024) (void)ftruncate(fd, 0);
        NSString *singleLine = [message stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        NSString *entry = [NSString stringWithFormat:@"%@ pid=%d %@\n",
                           [NSDate date], getpid(), singleLine];
        NSData *data = [entry dataUsingEncoding:NSUTF8StringEncoding];
        (void)write(fd, data.bytes, data.length);
    }
    close(fd);
}

@interface WTInterface : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic, copy) NSString *address;
@property(nonatomic) uint32_t functionalType;
@property(nonatomic) unsigned int flags;
@property(nonatomic) uint32_t mtu;
@property(nonatomic) uint64_t packetsIn;
@property(nonatomic) uint64_t packetsOut;
@property(nonatomic) uint64_t errorsIn;
@property(nonatomic) uint64_t errorsOut;
@property(nonatomic) BOOL hasIPv6;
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
@property(nonatomic, copy) NSString *appliedWiFi;
@property(nonatomic, copy) NSString *appliedBridge;
@property(nonatomic, strong) NSDate *lastAppliedAt;
@property(nonatomic, copy) NSString *compatibilityError;
@property(nonatomic) BOOL sampledBridge;
@property(nonatomic) BOOL verificationFailed;
@property(nonatomic, strong) WTUSBSharing *usbSharing;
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
        if (!item->ifa_name || !item->ifa_addr) continue;
        NSString *name = [NSString stringWithUTF8String:item->ifa_name];
        if (!name) continue;
        WTInterface *interface = result[name];
        if (!interface) {
            interface = [WTInterface new];
            interface.name = name;
            interface.flags = item->ifa_flags;
            interface.functionalType = WTFunctionalType(socketDescriptor, item->ifa_name);
            result[name] = interface;
        }
        if (item->ifa_addr->sa_family == AF_INET) interface.address = WTIPv4String(item->ifa_addr);
        if (item->ifa_addr->sa_family == AF_INET6) interface.hasIPv6 = YES;
        if (item->ifa_addr->sa_family == AF_LINK && item->ifa_data) {
            struct if_data *data = item->ifa_data;
            interface.mtu = data->ifi_mtu;
            interface.packetsIn = data->ifi_ipackets;
            interface.packetsOut = data->ifi_opackets;
            interface.errorsIn = data->ifi_ierrors;
            interface.errorsOut = data->ifi_oerrors;
        }
    }
    if (socketDescriptor >= 0) close(socketDescriptor);
    freeifaddrs(list);
    return result;
}

static WTInterface *WTWiFiInterface(NSDictionary<NSString *, WTInterface *> *interfaces) {
    WTInterface *wifi = nil;
    for (WTInterface *item in interfaces.allValues) {
        // IPsec and peer-to-peer interfaces can inherit the Wi-Fi functional type.
        if (!WTNumberedInterface(item.name.UTF8String, "en") ||
            item.functionalType != IFRTYPE_FUNCTIONAL_WIFI_INFRA ||
            (item.flags & (IFF_UP | IFF_RUNNING)) != (IFF_UP | IFF_RUNNING) ||
            (item.flags & IFF_POINTOPOINT) || !item.address.length ||
            [item.address hasPrefix:@"169.254."] || [item.address isEqual:@"0.0.0.0"]) continue;
        if (wifi) return nil;
        wifi = item;
    }
    return wifi;
}

static NSArray *WTInterfaceDiagnostics(NSDictionary<NSString *, WTInterface *> *interfaces) {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *name in [interfaces.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        WTInterface *item = interfaces[name];
        [rows addObject:@{@"name": name, @"type": @(item.functionalType),
            @"flags": [NSString stringWithFormat:@"0x%x", item.flags],
            @"IPv4": @(item.address.length > 0), @"IPv6": @(item.hasIPv6),
            @"MTU": @(item.mtu), @"packetsIn": @(item.packetsIn),
            @"packetsOut": @(item.packetsOut), @"errorsIn": @(item.errorsIn),
            @"errorsOut": @(item.errorsOut)}];
    }
    return rows;
}

static NSDictionary *WTPackageDiagnostics(void) {
    NSMutableDictionary *versions = [NSMutableDictionary dictionary];
    NSArray *packages = @[@"com.mal.wifitether16", @"preferenceloader", @"ellekit",
                           @"org.coolstar.sileo", @"xyz.willy.zebra"];
    for (NSString *path in @[@"/var/jb/Library/dpkg/status", @"/var/jb/var/lib/dpkg/status"]) {
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        if (!text.length) continue;
        for (NSString *entry in [text componentsSeparatedByString:@"\n\n"]) {
            NSString *package = nil;
            NSString *version = nil;
            NSString *status = nil;
            for (NSString *line in [entry componentsSeparatedByString:@"\n"]) {
                if ([line hasPrefix:@"Package: "]) package = [line substringFromIndex:9];
                if ([line hasPrefix:@"Version: "]) version = [line substringFromIndex:9];
                if ([line hasPrefix:@"Status: "]) status = [line substringFromIndex:8];
            }
            if (package && [packages containsObject:package] && version && [status isEqualToString:@"install ok installed"]) {
                versions[package] = version;
            }
        }
        break;
    }
    return versions;
}

static WTInterface *WTHotspotInterface(NSDictionary<NSString *, WTInterface *> *interfaces) {
    for (WTInterface *item in interfaces.allValues) {
        if (WTNumberedInterface(item.name.UTF8String, "bridge") && (item.flags & IFF_UP) &&
            [item.address isEqualToString:@"172.20.10.1"]) return item;
    }
    return nil;
}

static BOOL WTEnabled(void) {
    CFStringRef domain = CFSTR("com.mal.wifitether16");
    CFPreferencesSynchronize(domain, CFSTR("mobile"), kCFPreferencesAnyHost);
    CFPropertyListRef stored = CFPreferencesCopyValue(CFSTR(WT_BETA_ENABLE_KEY),
                                                       domain,
                                                       CFSTR("mobile"),
                                                       kCFPreferencesAnyHost);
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
    if (WTLatestDiagnostics) [status addEntriesFromDictionary:WTLatestDiagnostics];
    status[@"InstalledPackages"] = WTInstalledPackages ?: @{};
    status[@"SystemHotspotPreferences"] = WTHotspotPreferences();
    status[@"ReportSchema"] = @7;
    static NSTimeInterval crashScanAt;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!WTRecentCrashes || now >= crashScanAt) {
        WTRecentCrashes = WTCollectCrashSummaries();
        crashScanAt = now + 60.0;
    }
    status[@"RecentCrashSummaries"] = WTRecentCrashes ?: @[];
    status[@"DaemonVersion"] = WT_BETA_VERSION;
    status[@"DaemonImageUUID"] = WTDaemonUUID();
    int forwarding = -1;
    size_t forwardingSize = sizeof(forwarding);
    (void)sysctlbyname("net.inet.ip.forwarding", &forwarding, &forwardingSize, NULL, 0);
    status[@"IPv4Forwarding"] = @(forwarding);
    status[@"State"] = state ?: @"Unknown";
    status[@"Message"] = message ?: @"";
    status[@"Enabled"] = @(enabled);
    status[@"Timestamp"] = [NSDate date];
    status[@"DaemonPID"] = @(getpid());
    status[@"UplinkInterface"] = upstream.name ?: @"—";
    status[@"UplinkAddress"] = upstream.address ?: @"—";
    status[@"DownstreamInterface"] = downstream.name ?: @"—";
    status[@"DownstreamAddress"] = downstream.address ?: @"—";
    status[@"RouteInterface"] = routeInterface ?: @"—";
    status[@"LastIntercept"] = intercept[@"Summary"] ?: @"No route change submitted yet";
    if (ruleCount) status[@"RuleCount"] = ruleCount;
    NSString *event = [NSString stringWithFormat:@"%@ wifi=%@ bridge=%@ nat=%@ rules=%@. %@",
                       state, upstream.name ?: @"-", downstream.name ?: @"-",
                       routeInterface ?: @"-", ruleCount ?: @"-", message];
    static NSString *lastEvent;
    if (![lastEvent isEqualToString:event]) {
        WTLog(event);
        lastEvent = event;
    }
    if (![status writeToFile:WT_BETA_STATUS_PATH atomically:YES]) {
        NSLog(@"[WiFiTether16] Could not write status file");
        return;
    }
    chmod(WT_BETA_STATUS_PATH.fileSystemRepresentation, 0644);
    chown(WT_BETA_STATUS_PATH.fileSystemRepresentation, 501, 501);
    notify_post("com.mal.wifitether16/StatusChanged");
}

static void WTInspectRulesObject(xpc_object_t object, NSString *wifiName,
                                 BOOL *wifiNAT, BOOL *cellularNAT,
                                 NSString * __strong *routeInterface, size_t *ruleCount,
                                 NSMutableArray<NSString *> *shape) {
    if (!object) return;
    xpc_type_t type = xpc_get_type(object);
    if (type == XPC_TYPE_ARRAY) {
        xpc_array_apply(object, ^bool(size_t index, xpc_object_t value) {
            (void)index;
            WTInspectRulesObject(value, wifiName, wifiNAT, cellularNAT,
                                 routeInterface, ruleCount, shape);
            return true;
        });
        return;
    }
    if (type != XPC_TYPE_DICTIONARY) return;

    if (xpc_dictionary_get_value(object, kPFAction)) {
        (*ruleCount)++;
        uint64_t action = xpc_dictionary_get_uint64(object, kPFAction);
        const char *interfaceName = xpc_dictionary_get_string(object, kPFInterface);
        if (shape.count < 24) {
            xpc_object_t table = xpc_dictionary_get_value(object, kPFRTableID);
            NSString *tableID = table && xpc_get_type(table) == XPC_TYPE_UINT64
                ? [NSString stringWithFormat:@"%llu", (unsigned long long)xpc_dictionary_get_uint64(object, kPFRTableID)]
                : table ? @"unknown" : @"-";
            [shape addObject:[NSString stringWithFormat:@"%llu/%s/%@", (unsigned long long)action,
                              interfaceName ?: "-", tableID]];
        }
        if (action == 4 && interfaceName) {
            NSString *name = [NSString stringWithUTF8String:interfaceName];
            xpc_object_t nat = xpc_dictionary_get_value(object, kPFNATRDRAddress);
            const char *dynamicIF = nat && xpc_get_type(nat) == XPC_TYPE_DICTIONARY
                ? xpc_dictionary_get_string(nat, kPFSubDynInterface) : NULL;
            if ([name isEqualToString:wifiName] && dynamicIF &&
                strcmp(dynamicIF, [[wifiName stringByAppendingString:@":0"] UTF8String]) == 0) {
                *wifiNAT = YES;
            }
            if ([name hasPrefix:@"pdp_ip"]) *cellularNAT = YES;
            if (!*routeInterface) *routeInterface = name;
        }
        return;
    }

    xpc_dictionary_apply(object, ^bool(const char *key, xpc_object_t value) {
        (void)key;
        WTInspectRulesObject(value, wifiName, wifiNAT, cellularNAT,
                             routeInterface, ruleCount, shape);
        return true;
    });
}

static NSString *WTInspectInternetSharingRules(dispatch_queue_t queue, NSString *wifiName,
                                               NSString *bridge, BOOL *verified,
                                               BOOL *wifiNAT, BOOL *cellularNAT,
                                               NSString * __strong *routeInterface, size_t *ruleCount,
                                               NSMutableArray<NSString *> *shape) {
    *wifiNAT = NO;
    *cellularNAT = NO;
    *routeInterface = nil;
    *ruleCount = 0;
    PFUserRef user = PFUserCreate(kPFInternetSharing, kPFBase_v4, queue, NULL);
    if (!user) return @"PacketFilter could not open the internet-sharing/base_v4 rules.";
    xpc_object_t rules = PFUserCopyRules_S(user);
    BOOL readRules = rules != NULL;
    if (rules) {
        *verified = WTVerifiedHotspot(rules, wifiName, bridge);
        WTInspectRulesObject(rules, wifiName, wifiNAT, cellularNAT,
                             routeInterface, ruleCount, shape);
        xpc_release(rules);
    }
    PFUserRelease(user, NULL);
    return readRules ? nil : @"PacketFilter returned no internet-sharing/base_v4 rules.";
}

static BOOL WTSubmitRules(PFUserRef user, PFRulesRef transaction,
                          xpc_object_t rules, NSString *upstream) {
    if (!rules || xpc_get_type(rules) != XPC_TYPE_ARRAY || !xpc_array_get_count(rules)) return NO;
    return xpc_array_apply(rules, ^bool(size_t index, xpc_object_t original) {
        (void)index;
        if (!upstream) return PFUserAddRule(user, transaction, original);
        xpc_object_t rule = WTCopyWiFiRule(original, upstream);
        if (!rule) return false;
        BOOL added = PFUserAddRule(user, transaction, rule);
        xpc_release(rule);
        return added;
    });
}

static BOOL WTRewriteInternetSharingRules(dispatch_queue_t queue, NSString *upstream,
                                          NSString *bridge,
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
    NSString *problem = WTCheckCellularRules(original, bridge);
    if (problem) {
        if (error) *error = [@"Unrecognized hotspot rule layout. " stringByAppendingString:problem];
        xpc_release(original);
        PFUserRelease(user, NULL);
        return NO;
    }
    WTLog([NSString stringWithFormat:@"Opening PF transaction for %zu rules (Wi-Fi %@, bridge %@).",
           xpc_array_get_count(original), upstream, bridge]);
    PFRulesRef transaction = PFUserBeginRules(user);
    if (!transaction) {
        xpc_release(original);
        PFUserRelease(user, NULL);
        if (error) *error = @"Could not begin the PacketFilter replacement transaction.";
        return NO;
    }

    NSUInteger count = xpc_array_get_count(original);
    if (!WTSubmitRules(user, transaction, original, upstream)) {
        PFUserClearRules(user, transaction);
        xpc_release(original);
        PFUserRelease(user, NULL);
        if (error) *error = @"One or more Apple sharing rules could not be rewritten.";
        return NO;
    }

    WTLog([NSString stringWithFormat:@"Submitting PF transaction (%lu rules).", (unsigned long)count]);
    PFUserCommitRules(user, transaction, NULL, NULL);
    PFUserRelease(user, NULL);
    if (originalRules) *originalRules = original;
    else xpc_release(original);
    if (ruleCount) *ruleCount = count;
    return YES;
}

static BOOL WTRestoreInternetSharingRules(dispatch_queue_t queue, xpc_object_t originalRules,
                                         NSString *wifi, NSString *bridge) {
    if (!originalRules) return YES;
    PFUserRef user = PFUserCreate(kPFInternetSharing, kPFBase_v4, queue, NULL);
    if (!user) return NO;
    xpc_object_t live = PFUserCopyRules_S(user);
    BOOL ours = WTVerifiedHotspot(live, wifi, bridge);
    if (live) xpc_release(live);
    if (!ours) {
        WTLog(@"Sharing route changed or disappeared. Skipping stale restoration.");
        PFUserRelease(user, NULL);
        return YES;
    }
    PFRulesRef transaction = PFUserBeginRules(user);
    if (!transaction) {
        PFUserRelease(user, NULL);
        return NO;
    }
    BOOL success = WTSubmitRules(user, transaction, originalRules, nil);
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
        WTLog(@"Submitting the saved Apple hotspot rules for restoration.");
        if (!WTRestoreInternetSharingRules(self.queue, _originalRules, self.appliedWiFi, self.appliedBridge)) {
            WTLog(@"Restoration failed. Restart Personal Hotspot to restore its rules.");
        }
    }
    if (_originalRules) {
        xpc_release(_originalRules);
        _originalRules = NULL;
    }
    self.applied = NO;
    self.appliedWiFi = nil;
    self.appliedBridge = nil;
    self.lastAppliedAt = nil;
}

- (void)tick {
    if (self.stopped) return;
    BOOL enabled = WTEnabled();
    NSDictionary *interfaces = WTInterfaces();
    WTInterface *upstream = WTWiFiInterface(interfaces);
    WTInterface *downstream = WTHotspotInterface(interfaces);
    NSArray *rows = WTInterfaceDiagnostics(interfaces);
    WTLatestDiagnostics = @{@"Interfaces": rows};

    if (self.compatibilityError) {
        WTWriteStatus(@"Unsupported setup", self.compatibilityError, enabled,
                      upstream, downstream, nil, nil);
        return;
    }
    if (!enabled || !downstream) {
        self.sampledBridge = NO;
        self.verificationFailed = NO;
    }
    if (!enabled) {
        [self clearAppliedStateRestoring:(downstream != nil)];
        [self.usbSharing stop];
        [self.usbSharing resetInterruptedRequest];
        WTLatestDiagnostics = @{@"Interfaces": rows, @"USBStartup": self.usbSharing.diagnostics};
        WTWriteStatus(@"Disabled", @"Enable the switch before connecting the USB tether client.",
                      NO, upstream, downstream, nil, nil);
        return;
    }
    if (!upstream) {
        [self clearAppliedStateRestoring:(downstream != nil)];
        [self.usbSharing stop];
        NSString *names = [[interfaces.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "];
        WTWriteStatus(@"Waiting for Wi-Fi",
                      [NSString stringWithFormat:@"No unique IPv4 Wi-Fi uplink. Disconnect USB to avoid cellular fallback. Interfaces: %@.",
                       names.length ? names : @"none"],
                      YES, nil, downstream, nil, nil);
        return;
    }

    if (!downstream && self.applied) {
        [self clearAppliedStateRestoring:NO];
    }
    [self.usbSharing updateWithWiFi:upstream.name bridgePresent:(downstream != nil)];
    NSDictionary *usb = self.usbSharing.diagnostics;
    WTLatestDiagnostics = @{@"Interfaces": rows, @"USBStartup": usb};
    if (!downstream) {
        WTInterface *direct = interfaces[self.usbSharing.directInterface ?: @""];
        if (direct && self.usbSharing.directActive) {
            WTWriteStatus(@"Active — Wi-Fi → USB",
                          @"Direct USB: DHCP lease issued, forwarding enabled and Wi-Fi NAT verified.",
                          YES, upstream, direct, @2, upstream.name);
            return;
        }
        BOOL failed = [usb[@"USBStartupStage"] isEqual:@"Startup failed"];
        NSString *hint = usb[@"USBTrustHint"];
        WTWriteStatus(failed ? @"USB startup failed" : usb[@"USBStartupStage"],
                      failed ? usb[@"USBStartupError"] : (hint.length ? hint : @"Keep Wi-Fi on and the trusted computer connected over USB."),
                      YES, upstream, direct, nil, nil);
        return;
    }
    if (!self.sampledBridge) {
        WTLog([NSString stringWithFormat:@"Reading Apple hotspot rules (Wi-Fi %@, bridge %@).",
               upstream.name, downstream.name]);
        self.sampledBridge = YES;
    }

    BOOL verified = NO;
    BOOL wifiNAT = NO;
    BOOL cellularNAT = NO;
    NSString *routeInterface = nil;
    size_t ruleCount = 0;
    NSMutableArray<NSString *> *shape = [NSMutableArray array];
    NSString *inspectError = WTInspectInternetSharingRules(
        self.queue, upstream.name, downstream.name, &verified, &wifiNAT, &cellularNAT, &routeInterface, &ruleCount, shape);
    NSMutableDictionary *diagnostics = [WTLatestDiagnostics mutableCopy];
    diagnostics[@"PFRuleSummary"] = [shape componentsJoinedByString:@", "];
    diagnostics[@"PFReadError"] = inspectError ?: @"none";
    WTLatestDiagnostics = diagnostics;
    static NSString *previousShape;
    NSString *currentShape = diagnostics[@"PFRuleSummary"];
    if (![previousShape isEqualToString:currentShape]) {
        WTLog([NSString stringWithFormat:@"PF action/interface/table layout: %@ read=%@",
               currentShape, diagnostics[@"PFReadError"]]);
        previousShape = currentShape;
    }

    if (wifiNAT && !cellularNAT) {
        if (!verified) {
            WTWriteStatus(@"Routing error",
                          @"Could not verify a single Wi-Fi NAT for this hotspot and a main-table bridge pass. Copy Diagnostics.",
                          YES, upstream, downstream, @(ruleCount), routeInterface);
            return;
        }
        self.lastAppliedAt = nil;
        NSString *message = [NSString stringWithFormat:
            @"Verified: iOS Personal Hotspot NAT is using %@, not cellular.", upstream.name];
        WTWriteStatus(@"Active — Wi-Fi → USB", message, YES, upstream, downstream,
                      @(ruleCount), routeInterface);
        return;
    }
    if (cellularNAT) {
        if (self.applied) {
            NSTimeInterval elapsed = self.lastAppliedAt
                ? -[self.lastAppliedAt timeIntervalSinceNow] : 4.0;
            if (elapsed < 3.0) {
                WTWriteStatus(@"Verifying Wi-Fi route",
                              @"The corrected rules were submitted; waiting for the live route to settle.",
                              YES, upstream, downstream, @(ruleCount), routeInterface);
                return;
            }
            if (self.lastAppliedAt) self.verificationFailed = YES;

            // Personal Hotspot can regenerate its cellular rule set after a
            // respring. Discard the stale snapshot and rewrite the new live
            // rules instead of waiting for a manual off/on cycle.
            [self clearAppliedStateRestoring:NO];
        }
        if (self.verificationFailed) {
            WTWriteStatus(@"Routing error",
                          @"iOS kept a cellular NAT rule after the rewrite. Disconnect USB to stop cellular use.",
                          YES, upstream, downstream, @(ruleCount), routeInterface);
            return;
        }

        NSString *error = nil;
        NSUInteger rewrittenCount = 0;
        xpc_object_t originalRules = NULL;
        if (!WTRewriteInternetSharingRules(self.queue, upstream.name, downstream.name, &originalRules,
                                           &rewrittenCount, &error)) {
            NSString *detail = [NSString stringWithFormat:@"%@ PF action/interface/table: %@.",
                                error ?: @"Could not replace the cellular route.",
                                [shape componentsJoinedByString:@", "]];
            WTWriteStatus(@"Routing error", detail,
                          YES, upstream, downstream, @(ruleCount), routeInterface);
            return;
        }
        _originalRules = originalRules;
        self.applied = YES;
        self.appliedWiFi = upstream.name;
        self.appliedBridge = downstream.name;
        self.lastAppliedAt = [NSDate date];
        NSString *summary = [NSString stringWithFormat:@"Wi-Fi %@ route submitted", upstream.name];
        WTRecordRouteChange(summary, upstream.name);
        WTWriteStatus(@"Verifying Wi-Fi route",
                      @"The corrected Wi-Fi NAT and main routing-table rules were submitted; waiting for live verification.",
                      YES, upstream, downstream, @(rewrittenCount), upstream.name);
        return;
    }
    NSString *detail = inspectError ?: [NSString stringWithFormat:
        @"No recognized cellular or Wi-Fi NAT. PF action/interface/table: %@.",
        shape.count ? [shape componentsJoinedByString:@", "] : @"none"];
    WTWriteStatus(@"Waiting for hotspot rules", detail, YES, upstream, downstream,
                  @(ruleCount), routeInterface);
}

- (void)start {
    NSProcessInfo *process = [NSProcessInfo processInfo];
    NSInteger major = process.operatingSystemVersion.majorVersion;
    self.usbSharing = [[WTUSBSharing alloc] initWithQueue:self.queue logger:^(NSString *entry) {
        WTLog(entry);
    }];
    WTInstalledPackages = WTPackageDiagnostics();
    WTLog([NSString stringWithFormat:@"Installed package versions: %@", WTInstalledPackages]);
    WTLog([NSString stringWithFormat:@"Starting %@ on %@, iOS %@, build %@, euid=%u.",
           WT_BETA_VERSION, WTSystemString("hw.machine"), process.operatingSystemVersionString,
           WTSystemString("kern.osversion"), geteuid()]);
    if (major < 15 || major > 17) {
        self.compatibilityError = @"This beta only attempts routing on iOS 15, 16 and 17.";
    } else {
        NSArray<NSString *> *missing = WTMissingPacketFilterSymbols();
        if (missing.count) {
            self.compatibilityError = [@"Missing PacketFilter symbols: "
                stringByAppendingString:[missing componentsJoinedByString:@", "]];
        } else {
            WTLog(@"Required PacketFilter symbols are available.");
            [self.usbSharing recoverIfNeeded];
        }
    }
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
    [self.usbSharing stop];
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
