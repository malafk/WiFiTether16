#pragma once
#import <Foundation/Foundation.h>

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
