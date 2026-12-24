#pragma once
#import <Foundation/Foundation.h>

// This client must match the single entry in the daemon's pairing entitlement.
#define WT_LOCKDOWN_CLIENT "com.mal.wifitether16"
#define WT_LOCKDOWN_READ "com.apple.private.lockdown.finegrained-get"
#define WT_LOCKDOWN_QUERY "com.apple.private.lockdown.is-host-trusted"

// These describe the calling process, not the PC. They must never authorize a host.
NSDictionary *WTDescribeTrustAccess(id reads, id clients);
NSDictionary *WTCurrentTrustAccess(void);
