#import <Foundation/Foundation.h>

#include <sys/sysctl.h>

#define WT_BETA_VERSION @"0.2.4~beta6"
#define WT_BETA_ENABLE_KEY "CompatibilityBeta6Enabled"
#define WT_BETA_STATUS_PATH @"/var/mobile/Library/Preferences/com.mal.wifitether16.beta-status.plist"
#define WT_BETA_LOG_PATH @"/var/mobile/Library/Preferences/com.mal.wifitether16.beta.log"

static inline NSString *WTSystemString(const char *name) {
    char value[256] = {0};
    size_t length = sizeof(value) - 1;
    if (sysctlbyname(name, value, &length, NULL, 0) != 0 || length == 0) {
        return @"unknown";
    }
    return [NSString stringWithUTF8String:value] ?: @"unknown";
}
