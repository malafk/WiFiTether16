#pragma once
#import <Foundation/Foundation.h>

// Put the result before the interface list so email truncation doesn't
// bury it. Permissions describe the daemon; they are not a host decision.
static inline NSArray *WTTrustReport(NSDictionary *usb) {
    NSMutableArray *lines = [NSMutableArray array];
    NSDictionary *trust = usb[@"USBTrust"], *access = usb[@"TrustAccess"];
    if (trust.count) {
        [lines addObject:[NSString stringWithFormat:@"Trust: %@ (%@), liveHost=%@ liveTrust=%@ pairing=%@",
            trust[@"Stage"] ?: @"unknown", trust[@"Reason"] ?: @"not checked",
            trust[@"LiveHost"] ?: @"n/a", trust[@"LiveTrust"] ?: @"n/a", trust[@"PairingQuery"] ?: @"n/a"]];
        if (trust[@"PairingError"] || trust[@"LastCheckError"])
            [lines addObject:[NSString stringWithFormat:@"Last trust error (%@, %@ failed checks): %@",
                trust[@"PairingErrorType"] ?: @"previous check", trust[@"FailedChecks"] ?: @"?",
                trust[@"PairingError"] ?: trust[@"LastCheckError"]]];
    }
    if (access.count) [lines addObject:[NSString stringWithFormat:
        @"Trust permissions: HostAttached=%@ TrustedHostAttached=%@ PairingClient=%@",
        access[@"HostAttached"] ?: @"unknown", access[@"TrustedHostAttached"] ?: @"unknown",
        access[@"PairingClient"] ?: @"unknown"]];
    return lines;
}

static inline NSArray *WTDHCPReport(NSDictionary *usb) {
    NSDictionary *direct = usb[@"DirectUSB"];
    if (!direct.count) return @[];
    return @[[NSString stringWithFormat:
        @"USB DHCP: received=%@ offers=%@ acks=%@ naks=%@ failures=%@ retries=%@",
        direct[@"DHCPReceived"] ?: @"?", direct[@"DHCPOffers"] ?: @"?",
        direct[@"DHCPACKs"] ?: @"?", direct[@"DHCPNAKs"] ?: @"?",
        direct[@"DHCPSendFailures"] ?: @"?", direct[@"DHCPRetries"] ?: @"?"],
        [NSString stringWithFormat:@"Last DHCP reply: %@", direct[@"DHCPDelivery"] ?: @"unavailable"]];
}

// A single Settings export can otherwise contain several earlier betas'
// startup loops. Keep all recent restarts from this build, not only its PID.
static inline NSArray<NSString *> *WTRecentEvents(NSString *log, NSString *version) {
    if (!log.length) return @[];
    NSArray *events = [log componentsSeparatedByString:@"\n"];
    NSString *marker = [NSString stringWithFormat:@" Starting %@ on ", version];
    NSUInteger start = events.count > 160 ? events.count - 160 : 0;
    BOOL matched = NO;
    for (NSUInteger i = start; i < events.count; i++) {
        NSString *line = events[i];
        if (![line containsString:@" pid="] || ![line containsString:@" Starting 0."]) continue;
        if ([line containsString:marker]) {
            if (!matched) start = i;
            matched = YES;
        } else {
            matched = NO;
            start = events.count;
        }
    }
    return [events subarrayWithRange:NSMakeRange(start, events.count - start)];
}

static inline NSArray *WTExportCrashes(NSArray *crashes) {
    if (![crashes isKindOfClass:NSArray.class]) return @[];
    NSMutableArray *result = [NSMutableArray array];
    for (NSDictionary *crash in crashes) {
        if (![crash isKindOfClass:NSDictionary.class]) continue;
        // Keep full unknown and matching stacks. A previous daemon's
        // addresses are meaningless when symbolicated with this build.
        if ([crash[@"matchesRunningDaemon"] isEqual:@NO]) {
            [result addObject:@{@"matchesRunningDaemon": @NO,
                                @"file": crash[@"file"] ?: @"previous daemon build"}];
        } else {
            [result addObject:crash];
        }
    }
    return result;
}
