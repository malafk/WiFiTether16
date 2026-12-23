#import "WTUSBSharing.h"
#import "WTDirectUSB.h"
#import "XPCMinimal.h"
#import "WTUSBProtocol.h"
#import <IOKit/IOKitLib.h>

#include <mach/mach.h>
#include <mach/ndr.h>
#include <net/if.h>
#include <stdlib.h>
#include <string.h>

extern kern_return_t bootstrap_look_up(mach_port_t, const char *, mach_port_t *);
extern Boolean lockdown_is_host_trusted(CFStringRef, CFDictionaryRef, CFErrorRef *)
    __attribute__((weak_import));

static BOOL WTTrustedComputer(void) {
    if (!lockdown_is_host_trusted) return NO;
    CFErrorRef error = NULL;
    Boolean trusted = lockdown_is_host_trusted(CFSTR("com.mal.wifitether16"), NULL, &error);
    if (error) { CFRelease(error); return NO; }
    return trusted != 0;
}

static NSNumber *WTHostAttached(io_registry_entry_t driver) {
    if (!driver) return nil;
    id value = CFBridgingRelease(IORegistryEntrySearchCFProperty(driver, kIOServicePlane,
        CFSTR("HostAttached"), kCFAllocatorDefault, kIORegistryIterateRecursively | kIORegistryIterateParents));
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

// Apple USBEthernetSharing's device configuration MIG protocol.
// The reply has a MIG return code and a separate boolean success result.
static NSString *WTConfigureUSBEthernet(BOOL add) {
    mach_port_t service = MACH_PORT_NULL;
    kern_return_t result = bootstrap_look_up(bootstrap_port,
        "com.apple.SystemConfiguration.USBDeviceConfig", &service);
    if (result != KERN_SUCCESS) {
        return [NSString stringWithFormat:@"USBDeviceConfig lookup failed 0x%x", result];
    }
    mach_port_t reply = MACH_PORT_NULL;
    result = mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &reply);
    if (result != KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), service);
        return [NSString stringWithFormat:@"USBDeviceConfig reply port failed 0x%x", result];
    }
    union {
        struct {
            mach_msg_header_t header;
            NDR_record_t ndr;
            uint32_t offset;
            uint32_t count;
            char name[256];
        } request;
        struct {
            mach_msg_header_t header;
            NDR_record_t ndr;
            kern_return_t returnCode;
            int32_t status;
            mach_msg_max_trailer_t trailer;
        } reply;
        unsigned char storage[512];
    } message = {0};
    strlcpy(message.request.name, "AppleUSBEthernet", sizeof(message.request.name));
    message.request.count = (uint32_t)strlen(message.request.name) + 1;
    mach_msg_size_t size = 40 + ((message.request.count + 3) & ~3u);
    mach_msg_id_t requestID = add ? 30050 : 30051;
    message.request.ndr = NDR_record;
    message.request.header = (mach_msg_header_t){
        .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE),
        .msgh_size = size,
        .msgh_remote_port = service,
        .msgh_local_port = reply,
        .msgh_id = requestID
    };
    result = mach_msg(&message.request.header,
        MACH_SEND_MSG | MACH_RCV_MSG | MACH_SEND_TIMEOUT | MACH_RCV_TIMEOUT,
        size, sizeof(message), reply, 1500, MACH_PORT_NULL);
    NSString *error = nil;
    if (result != MACH_MSG_SUCCESS) {
        error = [NSString stringWithFormat:@"USBDeviceConfig RPC failed 0x%x", result];
    } else if (message.reply.header.msgh_bits & MACH_MSGH_BITS_COMPLEX) {
        mach_msg_destroy(&message.reply.header);
        error = @"USBDeviceConfig returned an unexpected complex reply.";
    } else if (message.reply.header.msgh_id != requestID + 100 ||
               message.reply.header.msgh_size < 36) {
        error = @"USBDeviceConfig returned an unrecognized reply.";
    } else if (message.reply.returnCode != KERN_SUCCESS) {
        error = [NSString stringWithFormat:@"USBDeviceConfig MIG error 0x%x", message.reply.returnCode];
    } else if (!WTValidUSBConfigurationReply((WTUSBConfigurationReply *)&message.reply, requestID)) {
        error = [NSString stringWithFormat:@"USBDeviceConfig operation status %d (size %u)",
                 message.reply.status, message.reply.header.msgh_size];
    }
    mach_port_mod_refs(mach_task_self(), reply, MACH_PORT_RIGHT_RECEIVE, -1);
    mach_port_deallocate(mach_task_self(), service);
    return error;
}

static NSArray<NSString *> *WTUSBInterfaces(NSNumber **attached) {
    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(0, IOServiceMatching("IOEthernetInterface"), &iterator)) return @[];
    NSMutableArray *names = [NSMutableArray array];
    io_object_t interface;
    while ((interface = IOIteratorNext(iterator))) {
        io_registry_entry_t parent = IO_OBJECT_NULL;
        if (IORegistryEntryGetParentEntry(interface, kIOServicePlane, &parent) == KERN_SUCCESS) {
            if (IOObjectConformsTo(parent, "AppleUSBEthernetDevice")) {
                id name = CFBridgingRelease(IORegistryEntryCreateCFProperty(
                    interface, CFSTR("BSD Name"), kCFAllocatorDefault, 0));
                if ([name isKindOfClass:[NSString class]] && [name length] &&
                    if_nametoindex([name UTF8String])) {
                    [names addObject:name];
                    if (attached) *attached = WTHostAttached(parent);
                }
            }
            IOObjectRelease(parent);
        }
        IOObjectRelease(interface);
    }
    IOObjectRelease(iterator);
    return [names sortedArrayUsingSelector:@selector(compare:)];
}

@interface WTUSBSharing () {
    xpc_connection_t _connection;
    xpc_connection_t _listener;
    NSMutableArray<NSValue *> *_peers;
    io_registry_entry_t _linkDriver;
}
@property(nonatomic) dispatch_queue_t queue;
@property(nonatomic, copy) void (^logger)(NSString *);
@property(nonatomic, copy) NSString *wifi;
@property(nonatomic, copy) NSString *usb;
@property(nonatomic, copy) NSString *clientID;
@property(nonatomic, copy) NSString *stage;
@property(nonatomic, copy) NSString *lastReply;
@property(nonatomic, copy) NSString *lastError;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) NSUInteger request;
@property(nonatomic) NSUInteger attempts;
@property(nonatomic) BOOL pending;
@property(nonatomic) BOOL directRequested;
@property(nonatomic, strong) NSNumber *hostAttached;
@property(nonatomic, strong) NSNumber *hostTrusted;
@property(nonatomic, strong) WTDirectUSB *direct;
@property(nonatomic, copy) NSDictionary *lastDirect;
@property(nonatomic) BOOL gadgetAdded;
@property(nonatomic) BOOL ownsSession;
@property(nonatomic) BOOL hostAdded;
@property(nonatomic) NSTimeInterval retryAt;
@property(nonatomic) NSTimeInterval startedAt;
@property(nonatomic, strong) NSNumber *originalLinkStatus;
@end

@implementation WTUSBSharing
- (instancetype)initWithQueue:(dispatch_queue_t)queue logger:(void (^)(NSString *))logger {
    self = [super init];
    if (self) {
        _queue = queue;
        _logger = [logger copy];
        _stage = @"Idle";
        _peers = [NSMutableArray array];
    }
    return self;
}

- (WTDirectUSB *)newDirect {
    return [[WTDirectUSB alloc] initWithQueue:self.queue logger:self.logger];
}

- (void)recoverIfNeeded { [[self newDirect] recoverIfNeeded]; }
- (BOOL)directActive { return self.direct.active; }
- (NSString *)directInterface { return self.direct ? self.usb : nil; }

- (NSDictionary *)diagnostics {
    return @{@"USBStartupStage": self.stage ?: @"Idle",
             @"USBStartupAttempts": @(self.attempts),
             @"DirectUSB": self.direct.diagnostics ?: self.lastDirect ?: @{},
             @"Path": self.direct ? @"Direct USB" : self.directRequested ? @"Direct USB pending" :
                     _connection ? @"Apple sharing client" : @"No owned service",
             @"USBStartupInterface": self.usb ?: @"none",
             @"USBStartupReply": self.lastReply ?: @"none",
             @"USBStartupError": self.lastError ?: @"none",
             @"USBStartupOwnsSession": @(self.ownsSession),
             @"USBStartupGadgetAdded": @(self.gadgetAdded),
             @"USBStartupHostAdded": @(self.hostAdded),
             @"HostAttached": self.hostAttached ?: @"unknown",
             @"HostTrusted": self.hostTrusted ?: @"not checked",
             @"USBStartupCandidates": [WTUSBInterfaces(NULL) componentsJoinedByString:@", "]};
}

- (NSString *)replySummary:(xpc_object_t)object {
    if (xpc_get_type(object) != XPC_TYPE_DICTIONARY) {
        char *description = xpc_copy_description(object);
        NSString *value = description ? [NSString stringWithUTF8String:description] : @"XPC error";
        free(description);
        return value.length > 300 ? [value substringToIndex:300] : value;
    }
    NSMutableArray *fields = [NSMutableArray array];
    for (NSString *key in @[@"response", @"notification", @"state", @"reason", @"error", @"xpcKey"]) {
        xpc_object_t value = xpc_dictionary_get_value(object, key.UTF8String);
        if (!value) continue;
        if (xpc_get_type(value) == XPC_TYPE_UINT64) {
            [fields addObject:[NSString stringWithFormat:@"%@=%llu", key,
                              (unsigned long long)xpc_dictionary_get_uint64(object, key.UTF8String)]];
        } else if (xpc_get_type(value) == XPC_TYPE_INT64) {
            [fields addObject:[NSString stringWithFormat:@"%@=%lld", key,
                              (long long)xpc_dictionary_get_int64(object, key.UTF8String)]];
        } else {
            [fields addObject:[key stringByAppendingString:@"=<present>"]];
        }
    }
    return fields.count ? [fields componentsJoinedByString:@" "] : @"dictionary without known status keys";
}

- (void)closeConnection {
    self.directRequested = NO;
    if (self.direct) {
        self.lastDirect = self.direct.diagnostics;
        [self.direct stop];
        self.direct = nil;
    }
    self.generation++;
    self.pending = NO;
    self.ownsSession = NO;
    self.hostAdded = NO;
    if (_linkDriver) {
        kern_return_t result = IORegistryEntrySetCFProperty(_linkDriver, CFSTR("LinkStatus"),
            (__bridge CFNumberRef)(self.originalLinkStatus ?: @0));
        self.logger([NSString stringWithFormat:@"Restored USB LinkStatus result=0x%x", result]);
        IOObjectRelease(_linkDriver);
        _linkDriver = IO_OBJECT_NULL;
        self.originalLinkStatus = nil;
    }
    if (_connection) {
        // Connection teardown releases only this client's service and host count.
        xpc_connection_cancel(_connection);
        xpc_release(_connection);
        _connection = NULL;
    }
    if (_listener) {
        xpc_connection_cancel(_listener);
        xpc_release(_listener);
        _listener = NULL;
    }
    for (NSValue *peer in _peers) {
        xpc_connection_cancel(peer.pointerValue);
        xpc_release(peer.pointerValue);
    }
    [_peers removeAllObjects];
    self.clientID = nil;
}

- (BOOL)enableUSBLink {
    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(0, IOServiceMatching("IOEthernetInterface"), &iterator)) return NO;
    io_object_t interface;
    BOOL enabled = NO;
    while ((interface = IOIteratorNext(iterator))) {
        id name = CFBridgingRelease(IORegistryEntryCreateCFProperty(
            interface, CFSTR("BSD Name"), kCFAllocatorDefault, 0));
        io_registry_entry_t parent = IO_OBJECT_NULL;
        if ([name isEqual:self.usb] &&
            IORegistryEntryGetParentEntry(interface, kIOServicePlane, &parent) == KERN_SUCCESS) {
            if (IOObjectConformsTo(parent, "AppleUSBEthernetDevice")) {
                id old = CFBridgingRelease(IORegistryEntryCreateCFProperty(
                    parent, CFSTR("LinkStatus"), kCFAllocatorDefault, 0));
                if ([old isKindOfClass:[NSNumber class]]) self.originalLinkStatus = old;
                kern_return_t result = IORegistryEntrySetCFProperty(parent, CFSTR("LinkStatus"),
                                                                    (__bridge CFNumberRef)@1);
                self.logger([NSString stringWithFormat:@"Enabled USB LinkStatus interface=%@ result=0x%x",
                             self.usb, result]);
                if (result == KERN_SUCCESS) {
                    _linkDriver = parent;
                    parent = IO_OBJECT_NULL;
                    enabled = YES;
                }
            }
            if (parent) IOObjectRelease(parent);
        }
        IOObjectRelease(interface);
        if (enabled) break;
    }
    IOObjectRelease(iterator);
    return enabled;
}

- (void)fail:(NSString *)error {
    self.lastError = error;
    self.logger([@"USB startup failed: " stringByAppendingString:error]);
    [self closeConnection];
    self.stage = @"Startup failed";
    self.retryAt = NSProcessInfo.processInfo.systemUptime + 30.0;
}

- (void)send:(uint64_t)command parameters:(xpc_object_t)parameters
        then:(void (^)(xpc_object_t))completion {
    xpc_object_t message = parameters ?: xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_uint64(message, "xpcKey", command);
    if (self.clientID) xpc_dictionary_set_string(message, "clientid", self.clientID.UTF8String);
    NSUInteger generation = self.generation;
    NSUInteger request = ++self.request;
    self.pending = YES;
    self.logger([NSString stringWithFormat:@"MIS request %llu stage=%@ attempt=%lu",
                 (unsigned long long)command, self.stage, (unsigned long)self.attempts]);
    __weak typeof(self) weakSelf = self;
    xpc_connection_send_message_with_reply(_connection, message, self.queue, ^(xpc_object_t reply) {
        WTUSBSharing *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.generation != generation || strongSelf.request != request) return;
        strongSelf.pending = NO;
        strongSelf.lastReply = [strongSelf replySummary:reply];
        strongSelf.logger([NSString stringWithFormat:@"MIS reply %llu %@",
                           (unsigned long long)command, strongSelf.lastReply]);
        if (WTDirectCandidate(command, reply)) {
            [strongSelf closeConnection];
            strongSelf.stage = @"Preparing direct USB";
            strongSelf.directRequested = YES;
            strongSelf.logger(@"MIS declined Wi-Fi sharing. Checking direct USB on the next interface sample.");
            return;
        }
        if (xpc_get_type(reply) != XPC_TYPE_DICTIONARY ||
            xpc_dictionary_get_uint64(reply, "response") != 2001) {
            [strongSelf fail:[NSString stringWithFormat:@"MIS %llu rejected: %@",
                              (unsigned long long)command, strongSelf.lastReply]];
            return;
        }
        completion(reply);
    });
    xpc_release(message);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), self.queue, ^{
        WTUSBSharing *strongSelf = weakSelf;
        if (strongSelf.generation == generation && strongSelf.request == request && strongSelf.pending) {
            [strongSelf fail:[NSString stringWithFormat:@"MIS %llu timed out after 8 seconds.",
                              (unsigned long long)command]];
        }
    });
}

- (void)handleEvent:(xpc_object_t)event generation:(NSUInteger)generation {
    if (generation != self.generation) return;
    NSString *summary = [self replySummary:event];
    self.logger([@"MIS event " stringByAppendingString:summary]);
    if (xpc_get_type(event) != XPC_TYPE_DICTIONARY) {
        [self fail:summary];
    }
}

- (void)startService {
    self.attempts++;
    self.stage = @"Registering sharing client";
    self.lastError = nil;
    self.startedAt = NSProcessInfo.processInfo.systemUptime;
    NSUInteger generation = ++self.generation;
    __weak typeof(self) weakSelf = self;
    _connection = xpc_connection_create_mach_service("com.apple.MobileInternetSharing", self.queue, 0);
    _listener = xpc_connection_create(NULL, self.queue);
    if (!_connection || !_listener) {
        [self fail:@"Could not create MIS connection or callback listener."];
        return;
    }
    xpc_connection_set_event_handler(_connection, ^(xpc_object_t event) {
        [weakSelf handleEvent:event generation:generation];
    });
    xpc_connection_set_event_handler(_listener, ^(xpc_object_t peer) {
        WTUSBSharing *strongSelf = weakSelf;
        if (!strongSelf || generation != strongSelf.generation) return;
        if (xpc_get_type(peer) != XPC_TYPE_CONNECTION) {
            [strongSelf handleEvent:peer generation:generation];
            return;
        }
        xpc_retain(peer);
        [strongSelf->_peers addObject:[NSValue valueWithPointer:peer]];
        xpc_connection_set_event_handler(peer, ^(xpc_object_t event) {
            [weakSelf handleEvent:event generation:generation];
        });
        xpc_connection_resume(peer);
    });
    xpc_connection_resume(_listener);
    xpc_connection_resume(_connection);
    xpc_object_t registration = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_connection(registration, "clientCommunication", _listener);
    [self send:1000 parameters:registration then:^(xpc_object_t reply) {
        WTUSBSharing *strongSelf = weakSelf;
        const char *clientID = xpc_dictionary_get_string(reply, "clientid");
        if (!clientID || !clientID[0]) {
            [strongSelf fail:@"MIS registration returned no client ID."];
            return;
        }
        strongSelf.clientID = [NSString stringWithUTF8String:clientID];
        strongSelf.stage = @"Starting Wi-Fi USB service";
        xpc_object_t request = WTCreateUSBStartParameters(strongSelf.usb, strongSelf.wifi);
        if (!request) {
            [strongSelf fail:@"Refusing a missing, ambiguous or invalid USB/Wi-Fi interface pair."];
            return;
        }
        strongSelf.logger([NSString stringWithFormat:@"MIS start USB=%@ upstream=%@ mode=201 bridge=302 device=5 NAT=500",
                           strongSelf.usb, strongSelf.wifi]);
        [strongSelf send:1001 parameters:request then:^(xpc_object_t startReply) {
            (void)startReply;
            WTUSBSharing *owner = weakSelf;
            owner.ownsSession = YES;
            owner.stage = @"Registering USB host";
            xpc_object_t host = xpc_dictionary_create(NULL, NULL, 0);
            xpc_dictionary_set_uint64(host, "hostType", 5);
            [owner send:1008 parameters:host then:^(xpc_object_t hostReply) {
                (void)hostReply;
                WTUSBSharing *owner = weakSelf;
                owner.hostAdded = YES;
                if (![owner enableUSBLink]) {
                    [owner fail:@"MIS accepted the service but the Apple USB driver link could not be enabled."];
                    return;
                }
                owner.stage = @"Waiting for bridge and Wi-Fi NAT";
            }];
        }];
    }];
}

- (void)updateWithWiFi:(NSString *)wifi bridgePresent:(BOOL)bridgePresent {
    if (self.wifi && ![self.wifi isEqualToString:wifi]) [self stop];
    self.wifi = wifi;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.directRequested || self.direct) {
        if (bridgePresent) {
            [self closeConnection];
            self.stage = @"Using Apple hotspot";
            return;
        }
        NSNumber *attached = nil;
        NSArray *candidates = WTUSBInterfaces(&attached);
        self.hostAttached = attached;
        self.hostTrusted = @(WTTrustedComputer());
        if (candidates.count != 1 || ![candidates.firstObject isEqual:self.usb]) {
            [self stop];
            return;
        }
        if (!self.hostTrusted.boolValue || (attached && !attached.boolValue)) {
            if (self.direct) [self stop];
            self.stage = @"Waiting for trusted USB";
            return;
        }
        NSString *error = nil;
        if (self.directRequested) {
            self.directRequested = NO;
            self.direct = [self newDirect];
            error = [self.direct startOnUSB:self.usb wifi:wifi];
            if (!error && ![self enableUSBLink]) error = @"Could not enable the USB Ethernet link.";
        } else {
            error = [self.direct poll];
        }
        if (error) [self fail:error];
        else self.stage = self.direct.stage;
        return;
    }
    if (self.ownsSession && self.hostAdded && bridgePresent) {
        self.stage = @"Wi-Fi USB service running";
        return;
    }
    if (self.pending) return;
    if (_connection) {
        if (now - self.startedAt > 20) [self fail:@"Service accepted but bridge/NAT did not become ready within 20 seconds."];
        return;
    }
    if (bridgePresent) {
        self.stage = @"Using Apple hotspot";
        return;
    }
    if (now < self.retryAt || self.attempts >= 3) return;
    NSNumber *attached = nil;
    NSArray *names = WTUSBInterfaces(&attached);
    self.hostAttached = attached;
    if (!names.count || (attached && !attached.boolValue && names.count == 1)) {
        if (self.gadgetAdded) {
            self.stage = self.lastError ? @"Startup failed" : @"Waiting for USB Ethernet interface";
            if (now - self.startedAt > 20 && !self.lastError) {
                self.lastError = @"No attached USB computer detected within 20 seconds. Unlock, reconnect and trust the computer.";
                self.stage = @"Startup failed";
                self.logger(self.lastError);
            }
            return;
        }
        self.stage = @"Enabling USB Ethernet function";
        NSString *error = WTConfigureUSBEthernet(YES);
        self.logger(error ?: @"USBDeviceConfig added AppleUSBEthernet.");
        if (error) {
            self.attempts++;
            [self fail:error];
        } else {
            self.gadgetAdded = YES;
            self.startedAt = now;
            self.stage = @"Waiting for USB Ethernet interface";
        }
        return;
    }
    if (names.count != 1) {
        [self fail:[NSString stringWithFormat:@"Expected one Apple USB interface, found %lu.", (unsigned long)names.count]];
        self.attempts = 3;
        return;
    }
    self.usb = names.firstObject;
    [self startService];
}

- (void)stop {
    BOOL hadSession = _connection != NULL;
    [self closeConnection];
    if (hadSession) self.logger(@"Released this beta's MIS client and service.");
    if (self.gadgetAdded) {
        self.gadgetAdded = NO;
        self.logger(WTConfigureUSBEthernet(NO) ?: @"Released this beta's USB Ethernet function.");
    }
    self.wifi = nil;
    self.usb = nil;
    self.retryAt = 0;
    self.attempts = 0;
    self.stage = @"Idle";
    self.lastError = nil;
    self.lastReply = nil;
    self.lastDirect = nil;
    self.hostAttached = nil;
    self.hostTrusted = nil;
}
@end
