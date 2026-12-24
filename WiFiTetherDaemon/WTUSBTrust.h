#pragma once
#import <Foundation/Foundation.h>

// The private functions are optional on every supported OS. Keep the seam
// small so tests exercise the actual CoreFoundation decoding and decisions.
typedef struct {
    void *(*connect)(void);
    CFTypeRef (*copyValue)(void *, CFStringRef, CFStringRef);
    void (*disconnect)(void *);
    CFStringRef attachedKey;
    CFStringRef trustedKey;
    Boolean (*queryPairing)(CFStringRef, CFDictionaryRef, CFTypeRef *);
} WTLockdownAPI;

typedef NS_ENUM(NSInteger, WTTrustDecision) {
    WTTrustUnknown, WTTrustDetached, WTTrustPending, WTTrustConfirmed
};

@interface WTUSBTrust : NSObject
@property(nonatomic, readonly) WTTrustDecision decision;
@property(nonatomic, copy, readonly) NSDictionary *details;
@property(nonatomic, copy, readonly) NSString *stage;
@property(nonatomic, copy, readonly) NSString *message;
+ (instancetype)checkWithAPI:(WTLockdownAPI)api attached:(NSNumber *)attached;
+ (instancetype)unavailable:(NSString *)reason;
@end

// Never let a stalled system service block the daemon's cleanup queue.
// Called on the serial monitor queue; late answers are discarded.
@interface WTTrustProbe : NSObject
- (WTUSBTrust *)sampleWithAPI:(WTLockdownAPI)api attached:(NSNumber *)attached
                 timeoutMS:(unsigned int)timeout;
@end

// Only a fresh confirmation can start or keep direct sharing. Require the
// same interface twice at startup: iOS can re-enumerate USB during pairing.
@interface WTTrustGate : NSObject
@property(nonatomic, readonly) NSUInteger samples;
@property(nonatomic, readonly) NSUInteger consecutive;
@property(nonatomic, copy, readonly) NSDictionary *diagnostics;
@property(nonatomic, copy, readonly) NSString *stage;
@property(nonatomic, copy, readonly) NSString *message;
- (BOOL)accept:(WTUSBTrust *)sample interfaceIndex:(unsigned int)index;
@end

#if TARGET_OS_IOS
WTLockdownAPI WTSystemLockdownAPI(void);
#endif
