#import "WTUSBTrust.h"

#if TARGET_OS_IOS
#define WT_OPTIONAL __attribute__((weak_import))
extern void *lockdown_connect(void) WT_OPTIONAL;
extern CFTypeRef lockdown_copy_value(void *, CFStringRef, CFStringRef) WT_OPTIONAL;
extern void lockdown_disconnect(void *) WT_OPTIONAL;
extern CFStringRef kLockdownHostAttachedKey WT_OPTIONAL;
extern CFStringRef kLockdownTrustedHostAttachedKey WT_OPTIONAL;
extern Boolean lockdown_is_host_trusted(CFStringRef, CFDictionaryRef, CFTypeRef *) WT_OPTIONAL;

WTLockdownAPI WTSystemLockdownAPI(void) {
    return (WTLockdownAPI){
        .connect = lockdown_connect, .copyValue = lockdown_copy_value,
        .disconnect = lockdown_disconnect,
        .attachedKey = &kLockdownHostAttachedKey ? kLockdownHostAttachedKey : NULL,
        .trustedKey = &kLockdownTrustedHostAttachedKey ? kLockdownTrustedHostAttachedKey : NULL,
        .queryPairing = lockdown_is_host_trusted
    };
}
#endif

// Never boolValue a string, an arbitrary number, or an attachment enum.
// Lockdown's actual trust value must be a boolean or an exact integer 0/1.
static NSNumber *WTReadFlag(void *session, WTLockdownAPI api, CFStringRef key,
                            NSMutableDictionary *details, NSString *field) {
    if (!key) { details[field] = @"key unavailable"; return nil; }
    CFTypeRef value = api.copyValue(session, NULL, key);
    if (!value) { details[field] = @"no value"; return nil; }
    NSNumber *flag = nil;
    if (CFGetTypeID(value) == CFBooleanGetTypeID()) {
        flag = @(CFBooleanGetValue(value));
    } else if (CFGetTypeID(value) == CFNumberGetTypeID() && !CFNumberIsFloatType(value)) {
        int64_t number = -1;
        if (CFNumberGetValue(value, kCFNumberSInt64Type, &number) && (number == 0 || number == 1))
            flag = @(number == 1);
    }
    details[field] = flag ?: (CFGetTypeID(value) == CFNumberGetTypeID()
        ? @"unexpected number" : @"unexpected type");
    CFRelease(value);
    return flag;
}

// Depending on iOS the failure object can be a string, not a CFError.
// Never export an arbitrary string, userInfo, host name or pairing record.
static NSString *WTFailureClass(CFTypeRef failure) {
    if (CFGetTypeID(failure) == CFErrorGetTypeID()) {
        CFStringRef domain = CFErrorGetDomain((CFErrorRef)failure);
        NSString *kind = CFEqual(domain, kCFErrorDomainPOSIX) ? @"POSIX" :
                         CFEqual(domain, kCFErrorDomainMach) ? @"Mach" : @"other";
        return [NSString stringWithFormat:@"CFError %@ code=%ld", kind, (long)CFErrorGetCode((CFErrorRef)failure)];
    }
    if (CFGetTypeID(failure) != CFStringGetTypeID()) return @"unexpected error type";
    NSString *message = [(__bridge NSString *)failure lowercaseString];
    for (NSString *term in @[@"entitlement", @"permission", @"denied", @"locked", @"pending",
                             @"timeout", @"timed out", @"not connected", @"disconnect",
                             @"pair", @"unsupported", @"invalid", @"unavailable"]) {
        if ([message containsString:term]) return [@"iOS error: " stringByAppendingString:term];
    }
    return @"unclassified iOS error string (redacted)";
}

@implementation WTUSBTrust
+ (instancetype)result:(WTTrustDecision)decision reason:(NSString *)reason details:(NSDictionary *)details {
    WTUSBTrust *sample = [self new];
    sample->_decision = decision;
    NSMutableDictionary *snapshot = [details mutableCopy];
    snapshot[@"Reason"] = reason;
    sample->_details = [snapshot copy];
    return sample;
}

+ (instancetype)unavailable:(NSString *)reason {
    return [self result:WTTrustUnknown reason:reason details:@{}];
}

+ (instancetype)checkWithAPI:(WTLockdownAPI)api attached:(NSNumber *)attached {
    NSMutableDictionary *info = [@{@"DriverHostAttached": attached ?: @"unknown",
        @"PairingQuery": @"not needed", @"LiveHost": @"not read",
        @"LiveTrust": @"not read"} mutableCopy];
    if (attached && !attached.boolValue)
        return [self result:WTTrustDetached reason:@"USB driver detached" details:info];

    NSNumber *host = nil, *trust = nil;
    if (!api.connect || !api.copyValue || !api.disconnect || !api.trustedKey) {
        info[@"LiveQuery"] = @"API or trust key unavailable";
    } else {
        void *session = api.connect();
        if (session) {
            info[@"LiveQuery"] = @"connected";
            host = WTReadFlag(session, api, api.attachedKey, info, @"LiveHost");
            trust = WTReadFlag(session, api, api.trustedKey, info, @"LiveTrust");
            api.disconnect(session);
        } else {
            info[@"LiveQuery"] = @"connection failed";
        }
    }
    if (host && !host.boolValue)
        return [self result:WTTrustDetached reason:@"iOS reports no attached host" details:info];
    if (trust.boolValue && (host.boolValue || attached.boolValue))
        return [self result:WTTrustConfirmed reason:@"iOS TrustedHostAttached" details:info];

    // A normal pairing query lets iOS handle consent. It is not a request
    // to reset trust or to ignore an earlier rejection. A live negative takes
    // precedence, even if a pairing completes in the middle of this sample.
    if (!api.queryPairing) {
        info[@"PairingQuery"] = @"API unavailable";
        return [self result:trust ? WTTrustPending : WTTrustUnknown
                     reason:@"Pairing query unavailable" details:info];
    }
    CFTypeRef failure = NULL;
    Boolean paired = api.queryPairing(CFSTR("com.mal.wifitether16"), NULL, &failure);
    info[@"PairingQuery"] = @(paired);
    if (failure) {
        info[@"PairingError"] = WTFailureClass(failure);
        CFRelease(failure);
        return [self result:WTTrustUnknown reason:@"Pairing query failed" details:info];
    }
    if (!paired || (trust && !trust.boolValue))
        return [self result:WTTrustPending reason:paired ? @"Waiting for live trust" : @"Pairing not confirmed" details:info];
    if (!attached.boolValue && !host.boolValue)
        return [self result:WTTrustUnknown reason:@"Cannot confirm USB attachment" details:info];
    return [self result:WTTrustConfirmed reason:@"iOS pairing query" details:info];
}

- (NSString *)stage {
    switch (self.decision) {
        case WTTrustDetached: return @"Waiting for USB";
        case WTTrustPending: return @"Waiting for trust";
        case WTTrustConfirmed: return @"Confirming USB trust";
        default: return @"Trust check failed";
    }
}

- (NSString *)message {
    switch (self.decision) {
        case WTTrustDetached: return @"Unlock the phone and reconnect the USB data cable.";
        case WTTrustPending: return @"Unlock the phone. Open iTunes on Windows or Finder on Mac, select the phone and approve Trust if prompted.";
        case WTTrustConfirmed: return @"Checking the same USB connection again before starting sharing.";
        default: return @"iOS could not verify USB trust. Keep the phone unlocked and copy diagnostics.";
    }
}
@end

@implementation WTTrustProbe {
    dispatch_group_t _pending;
}

- (WTUSBTrust *)sampleWithAPI:(WTLockdownAPI)api attached:(NSNumber *)attached
                 timeoutMS:(unsigned int)timeout {
    if (_pending && dispatch_group_wait(_pending, DISPATCH_TIME_NOW))
        return [WTUSBTrust unavailable:@"Previous trust query still pending"];
    _pending = dispatch_group_create();
    __block WTUSBTrust *answer = nil;
    dispatch_group_async(_pending, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            answer = [WTUSBTrust checkWithAPI:api attached:attached];
        }
    });
    if (dispatch_group_wait(_pending, dispatch_time(DISPATCH_TIME_NOW, (int64_t)timeout * NSEC_PER_MSEC)))
        return [WTUSBTrust unavailable:@"Trust query timed out"];
    return answer;
}
@end

@implementation WTTrustGate {
    unsigned int _index;
    WTUSBTrust *_last;
}
- (BOOL)accept:(WTUSBTrust *)sample interfaceIndex:(unsigned int)index {
    _samples++;
    _last = index ? sample : [WTUSBTrust unavailable:@"USB interface disappeared"];
    if (index != _index || _last.decision != WTTrustConfirmed) _consecutive = 0;
    _index = index;
    if (_last.decision == WTTrustConfirmed && _consecutive < 2) _consecutive++;
    return _consecutive == 2;
}
- (NSDictionary *)diagnostics {
    NSMutableDictionary *info = [_last.details mutableCopy] ?: [NSMutableDictionary dictionary];
    info[@"Samples"] = @(_samples);
    info[@"ConsecutiveConfirmations"] = @(_consecutive);
    info[@"InterfaceIndex"] = @(_index);
    info[@"Stage"] = _consecutive == 2 ? @"Trusted" : _last.stage ?: @"Not checked";
    return info;
}
- (NSString *)stage { return _last.stage; }
- (NSString *)message { return _last.message; }
@end
