#pragma once
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

// A fatal Mach guard exception cannot be caught in this process. Leave a
// marker across launchd restarts, but never retry an interrupted operation
// or guess whether iOS granted us ownership of the USB function.
static inline NSString *WTGuardUSBRequest(const char *path, BOOL add, BOOL *paused,
                                           NSString *(^request)(void)) {
    *paused = YES;
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) {
        if (errno == EEXIST) {
            return @"Previous USB request was interrupted. Copy Diagnostics, then turn the tweak off and back on to retry.";
        }
        return [NSString stringWithFormat:@"Cannot guard USB startup (errno %d). No request sent.", errno];
    }
    // Existence is the guard. The contents are only for diagnostics.
    const char *operation = add ? "add" : "remove";
    (void)write(fd, operation, strlen(operation));
    close(fd);
    NSString *error = request();
    *paused = unlink(path) != 0;
    // Preserve a successful result even if unlink failed: we still own the
    // function and must not issue a second add.
    return error;
}
