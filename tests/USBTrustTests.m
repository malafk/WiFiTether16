#import "../WiFiTetherDaemon/WTUSBTrust.h"
#import "../WiFiTetherPrefs/WTDiagnosticExport.h"
#include <assert.h>
#include <stdio.h>

// Substitute only the iOS entry points, not parsing, sampling or decisions.
static id liveHost, liveTrust, errorValue;
static int opened, closed, pairCalls;
static BOOL unavailable, pairing;
static dispatch_semaphore_t stalled, finished;

static void *Connect(void) {
    if (unavailable) return NULL;
    opened++;
    return &opened;
}
static void Disconnect(void *session) {
    assert(session == &opened);
    closed++;
}
static CFTypeRef CopyFlag(void *session, CFStringRef domain, CFStringRef key) {
    assert(session == &opened && !domain);
    assert(CFEqual(key, CFSTR("Host")) || CFEqual(key, CFSTR("Trusted")));
    return CFBridgingRetain(CFEqual(key, CFSTR("Host")) ? liveHost : liveTrust);
}
static Boolean Pair(CFStringRef client, CFDictionaryRef options, CFTypeRef *error) {
    assert(CFEqual(client, CFSTR("com.mal.wifitether16")) && !options);
    pairCalls++;
    if (errorValue) *error = CFBridgingRetain(errorValue);
    return pairing;
}
static Boolean LatePair(CFStringRef client, CFDictionaryRef options, CFTypeRef *error) {
    (void)client; (void)options; (void)error;
    dispatch_semaphore_wait(stalled, DISPATCH_TIME_FOREVER);
    dispatch_semaphore_signal(finished);
    return true;
}
static WTUSBTrust *Read(WTLockdownAPI api) {
    WTUSBTrust *answer = [WTUSBTrust checkWithAPI:api attached:@2];
    assert(opened == closed);
    assert([NSPropertyListSerialization propertyList:answer.details
        isValidForFormat:NSPropertyListXMLFormat_v1_0]);
    return answer;
}
int main(void) {
    @autoreleasepool {
        WTLockdownAPI api = {Connect, CopyFlag, Disconnect, CFSTR("Host"), CFSTR("Trusted"), Pair};
        WTTrustGate *gate = [WTTrustGate new];

        // #2: USB function accepted, en1 exists, driver HostAttached=2,
        // but the legacy pairing query alone could not confirm trust.
        liveHost = @YES;
        liveTrust = @NO;
        WTUSBTrust *wait = Read(api);
        assert(wait.decision == WTTrustPending && pairCalls == 1);
        assert(![gate accept:wait interfaceIndex:8]);
        liveTrust = @YES;
        WTUSBTrust *yes = Read(api);
        assert(yes.decision == WTTrustConfirmed && pairCalls == 1);
        assert(![gate accept:yes interfaceIndex:8]);
        assert([gate accept:Read(api) interfaceIndex:8]);
        assert(![gate accept:yes interfaceIndex:9]);
        assert([gate accept:yes interfaceIndex:9]);
        assert(![gate accept:wait interfaceIndex:9]);
        assert(![gate accept:yes interfaceIndex:9]);
        assert(![gate accept:yes interfaceIndex:0]);
        assert(![gate accept:yes interfaceIndex:9]);
        assert([gate accept:yes interfaceIndex:9]);
        assert(![gate accept:[WTUSBTrust unavailable:@"timeout"] interfaceIndex:9]);
        assert([gate.diagnostics[@"ConsecutiveConfirmations"] integerValue] == 0);

        pairing = YES;
        liveHost = @NO;
        assert(Read(api).decision == WTTrustDetached);
        assert([WTUSBTrust checkWithAPI:api attached:@0].decision == WTTrustDetached);
        liveHost = @1;
        liveTrust = @0;
        assert(Read(api).decision == WTTrustPending); // explicit negative overrides pairing
        liveTrust = @1;
        assert(Read(api).decision == WTTrustConfirmed);
        liveTrust = nil;
        assert(Read(api).decision == WTTrustConfirmed); // iOS without live property
        unavailable = YES;
        assert(Read(api).decision == WTTrustConfirmed);
        unavailable = NO;
        pairing = NO;
        for (id invalid in @[@2, @"yes", @(-1), @1.0, @[], @{}]) {
            liveTrust = invalid;
            assert(Read(api).decision != WTTrustConfirmed);
        }
        WTLockdownAPI missing = {0};
        assert(Read(missing).decision == WTTrustUnknown);
        missing.queryPairing = Pair;
        pairing = YES;
        assert([WTUSBTrust checkWithAPI:missing attached:nil].decision != WTTrustConfirmed);

        errorValue = @"Permission denied for SecretComputerName 123456";
        WTUSBTrust *error = Read(missing);
        assert(error.decision == WTTrustUnknown);
        assert(![error.details.description containsString:@"SecretComputerName"]);
        assert([error.details[@"PairingError"] containsString:@"permission"]);
        errorValue = [NSError errorWithDomain:NSPOSIXErrorDomain code:13
                                     userInfo:@{NSLocalizedDescriptionKey: @"private-data"}];
        error = Read(missing);
        assert(error.decision == WTTrustUnknown);
        assert([error.details[@"PairingError"] containsString:@"code=13"]);
        assert(![error.details.description containsString:@"private-data"]);
        errorValue = @[];
        assert(Read(missing).decision == WTTrustUnknown);
        errorValue = nil;

        stalled = dispatch_semaphore_create(0);
        finished = dispatch_semaphore_create(0);
        WTTrustProbe *probe = [WTTrustProbe new];
        WTLockdownAPI slow = {.queryPairing = LatePair};
        assert([probe sampleWithAPI:slow attached:@2 timeoutMS:10].decision == WTTrustUnknown);
        assert([probe sampleWithAPI:slow attached:@2 timeoutMS:10].decision == WTTrustUnknown);
        dispatch_semaphore_signal(stalled);
        assert(!dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)));
        pairing = NO;
        BOOL recovered = NO;
        for (int i = 0; i < 100 && !recovered; i++) {
            WTUSBTrust *sample = [probe sampleWithAPI:missing attached:@2 timeoutMS:500];
            assert(sample.decision != WTTrustConfirmed); // discard late positive
            recovered = sample.decision == WTTrustPending;
            if (!recovered) [NSThread sleepForTimeInterval:0.001];
        }
        assert(recovered && opened == closed);
        NSString *events = @"a pid=1 Starting 0.2.4~beta4 on phone\na pid=1 old\n"
                            "a pid=2 Starting 0.2.4~beta5 on phone\na pid=2 event1\n"
                            "a pid=3 Starting 0.2.4~beta5 on phone\na pid=3 event2";
        NSArray *recent = WTRecentEvents(events, @"0.2.4~beta5");
        assert(recent.count == 4 && [recent.lastObject hasSuffix:@"event2"]);
        assert(!WTRecentEvents(events, @"0.2.4~beta6").count);
        assert(!WTRecentEvents(nil, @"0.2.4~beta5").count);
        NSArray *reports = WTExportCrashes(@[@{@"matchesRunningDaemon": @NO, @"images": @[@1]},
                                              @{@"matchesRunningDaemon": @YES, @"images": @[@1]},
                                              @{@"images": @[@1]}]);
        assert(!reports[0][@"images"] && reports[1][@"images"] && reports[2][@"images"]);
        puts("Passed current build log selection and crash summary checks.");
        puts("Passed issue #2 trust, approval, revocation, cable change, API errors, privacy and timeout tests.");
    }
}
