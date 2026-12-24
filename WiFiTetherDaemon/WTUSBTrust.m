#import "WTUSBTrust.h"
#import "WTTrustAccess.h"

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

// Lockdown usually returns a symbolic CFString, not a CFError. Preserve
// the actual status (including new statuses we don't have in the SDK).
// Free-form errors may also contain a host ID, path or pairing details.
static NSString *WTTrustErrorText(NSString *text) {
    if (!text.length) return @"empty iOS error string";
    if (text.length > 2048) return @"oversized iOS error (not exported)";
    NSString *line = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    static NSRegularExpression *symbol, *sensitive, *spaces;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        symbol = [NSRegularExpression regularExpressionWithPattern:
            @"^(?:[A-Za-z][A-Za-z_]{1,95}|-?[0-9]{1,10}|0[xX][0-9a-fA-F]{1,8})$" options:0 error:nil];
        spaces = [NSRegularExpression regularExpressionWithPattern:@"[\\s\\p{C}]+"
            options:0 error:nil];
        sensitive = [NSRegularExpression regularExpressionWithPattern:
            @"(?i)(?:\\b(?:host[ _-]?id|udid|buid|serial(?:number)?|device[ _-]?id|"
             "computer[ _-]?name|hostname|token|password|pair(?:ing)?[ _-]?record)\\s*[:=]\\s*.*"
             "|\\b(?:for|from|on)\\s+(?:host\\s+|computer\\s+|device\\s+)?[\\w.@-]+(?=\\s|$)"
             "|(?:https?://|/|~\\/|[a-z]:\\\\)\\S+|\\S+@\\S+|[\"'][^\"']*[\"']"
             "|\\b(?:[0-9]{1,3}\\.){3}[0-9]{1,3}\\b|[0-9a-f:]{2,}:[0-9a-f:]{2,}"
             "|\\b[0-9a-f-]{12,}\\b|\\b[A-Za-z0-9_-]{16,}\\d[A-Za-z0-9_-]*\\b"
             "|\\b\\d{6,}\\b|\\b(?:DESKTOP|LAPTOP|WIN)-[\\w-]+\\b)"
            options:0 error:nil];
    });
    if (!symbol || !sensitive || !spaces) return @"error formatter unavailable";
    if ([symbol firstMatchInString:line options:0 range:NSMakeRange(0, line.length)]) return line;
    line = [spaces stringByReplacingMatchesInString:line options:0 range:NSMakeRange(0, line.length)
                                      withTemplate:@" "];
    line = [sensitive stringByReplacingMatchesInString:line options:0 range:NSMakeRange(0, line.length)
                                          withTemplate:@"[redacted]"];
    if (line.length > 240) {
        NSRange prefix = [line rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 240)];
        line = [[line substringWithRange:prefix] stringByAppendingString:@"…"];
    }
    return line.length ? line : @"blank iOS error string";
}

static NSString *WTFailureClass(CFTypeRef failure) {
    if (CFGetTypeID(failure) == CFErrorGetTypeID()) {
        CFErrorRef error = (CFErrorRef)failure;
        NSString *domain = (__bridge NSString *)CFErrorGetDomain(error);
        return [NSString stringWithFormat:@"CFError %@ code=%ld", WTTrustErrorText(domain),
                                          (long)CFErrorGetCode(error)];
    }
    if (CFGetTypeID(failure) == CFStringGetTypeID())
        return WTTrustErrorText((__bridge NSString *)failure);
    if (CFGetTypeID(failure) == CFNumberGetTypeID())
        return [NSString stringWithFormat:@"iOS code=%@", (__bridge NSNumber *)failure];
    return @"unexpected error type";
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
    Boolean paired = api.queryPairing(CFSTR(WT_LOCKDOWN_CLIENT), NULL, &failure);
    info[@"PairingQuery"] = @(paired);
    if (failure) {
        info[@"PairingErrorType"] = CFBridgingRelease(CFCopyTypeIDDescription(CFGetTypeID(failure))) ?: @"unknown";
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
    NSString *_lastError;
    NSUInteger _errors;
}
- (BOOL)accept:(WTUSBTrust *)sample interfaceIndex:(unsigned int)index {
    _samples++;
    _last = index ? sample : [WTUSBTrust unavailable:@"USB interface disappeared"];
    if (_last.decision == WTTrustUnknown) {
        _errors++;
        _lastError = _last.details[@"PairingError"] ?: _last.details[@"Reason"];
    }
    if (index != _index || _last.decision != WTTrustConfirmed) _consecutive = 0;
    _index = index;
    if (_last.decision == WTTrustConfirmed && _consecutive < 2) _consecutive++;
    return _consecutive == 2;
}
- (NSDictionary *)diagnostics {
    NSMutableDictionary *info = [_last.details mutableCopy] ?: [NSMutableDictionary dictionary];
    info[@"Samples"] = @(_samples);
    info[@"FailedChecks"] = @(_errors);
    if (_lastError) info[@"LastCheckError"] = _lastError;
    info[@"ConsecutiveConfirmations"] = @(_consecutive);
    info[@"InterfaceIndex"] = @(_index);
    info[@"Stage"] = _consecutive == 2 ? @"Trusted" : _last.stage ?: @"Not checked";
    return info;
}
- (NSString *)stage { return _last.stage; }
- (NSString *)message { return _last.message; }
@end
