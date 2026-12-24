#import "WTTrustAccess.h"
#if __has_include(<Security/SecTask.h>)
#import <Security/SecTask.h>
#else
typedef struct __SecTask *SecTaskRef;
extern SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef) __attribute__((weak_import));
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef, CFStringRef, CFErrorRef *)
    __attribute__((weak_import));
#endif

static NSString *WTGrant(id values, NSString *expected) {
    if (!values) return @"absent";
    if (![values isKindOfClass:NSArray.class]) return @"unexpected type";
    return [values containsObject:expected] ? @"present" : @"missing entry";
}

NSDictionary *WTDescribeTrustAccess(id reads, id clients) {
    return @{@"Client": @WT_LOCKDOWN_CLIENT,
             @"HostAttached": WTGrant(reads, @"NULL/HostAttached"),
             @"TrustedHostAttached": WTGrant(reads, @"NULL/TrustedHostAttached"),
             @"PairingClient": WTGrant(clients, @WT_LOCKDOWN_CLIENT)};
}

// Read only the two grants we expect. SecTask reflects the running process,
// which may differ from the entitlements packed in the original .deb.
NSDictionary *WTCurrentTrustAccess(void) {
    static NSDictionary *snapshot;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        snapshot = @{@"Inspection": @"unavailable"};
#if !__has_include(<Security/SecTask.h>)
        if (!SecTaskCreateFromSelf || !SecTaskCopyValueForEntitlement) return;
#endif
        SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
        if (!task) return;
        CFErrorRef readError = NULL, queryError = NULL;
        id reads = CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR(WT_LOCKDOWN_READ), &readError));
        id clients = CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR(WT_LOCKDOWN_QUERY), &queryError));
        CFRelease(task);
        NSMutableDictionary *result = [WTDescribeTrustAccess(reads, clients) mutableCopy];
        if (readError) {
            result[@"HostAttached"] = result[@"TrustedHostAttached"] = @"unknown";
            result[@"ReadInspectionError"] = @(CFErrorGetCode(readError));
            CFRelease(readError);
        }
        if (queryError) {
            result[@"PairingClient"] = @"unknown";
            result[@"PairingInspectionError"] = @(CFErrorGetCode(queryError));
            CFRelease(queryError);
        }
        snapshot = [result copy];
    });
    return snapshot;
}
