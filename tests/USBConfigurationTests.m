#import "../WiFiTetherDaemon/WTUSBConfiguration.h"
#import "../WiFiTetherDaemon/WTUSBRequestGuard.h"
#include <assert.h>
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;
#include <stdio.h>

// Local Mach server only. No bootstrap lookup or system USB changes.
typedef enum { OK, Refused, ShortReply, WrongID, MIGError, Timeout } Result;

static void Receive(mach_port_t service, mach_port_t clientReply, BOOL add, Result result) {
    union {
        WTUSBConfigurationRequest request;
        unsigned char space[512];
    } msg = {0};
    assert(mach_msg(&msg.request.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0,
                    sizeof(msg), service, 3000, MACH_PORT_NULL) == MACH_MSG_SUCCESS);
    WTUSBConfigurationRequest *request = &msg.request;
    assert(request->header.msgh_id == (add ? 30050 : 30051));
    assert(request->header.msgh_size == 60);
    assert(request->offset == 0 && request->count == sizeof("AppleUSBEthernet"));
    assert(!memcmp(request->name, "AppleUSBEthernet", request->count));
    assert(MACH_MSGH_BITS_REMOTE(request->header.msgh_bits) == MACH_MSG_TYPE_PORT_SEND_ONCE);
    if (result == Timeout) {
        // Client has already timed out. A stale send-once must not reach the next RPC.
        mach_msg_destroy(&request->header);
        return;
    }
    assert(MACH_PORT_VALID(request->header.msgh_remote_port));
    // Confirm the send-once right actually targets the client's MIG port.
    mach_port_status_t status = {0};
    mach_msg_type_number_t count = MACH_PORT_RECEIVE_STATUS_COUNT;
    assert(mach_port_get_attributes(mach_task_self(), clientReply, MACH_PORT_RECEIVE_STATUS,
        (mach_port_info_t)&status, &count) == KERN_SUCCESS);
    assert(status.mps_sorights == 1);
    WTUSBConfigurationReply reply = {0};
    reply.header.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0);
    reply.header.msgh_remote_port = request->header.msgh_remote_port;
    reply.header.msgh_id = request->header.msgh_id + (result == WrongID ? 101 : 100);
    reply.header.msgh_size = result == ShortReply || result == MIGError
        ? sizeof(mig_reply_error_t) : sizeof(reply);
    reply.ndr = NDR_record;
    reply.status = result != Refused;
    reply.returnCode = result == MIGError ? KERN_FAILURE : KERN_SUCCESS;
    assert(mach_msg(&reply.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, reply.header.msgh_size,
                    0, MACH_PORT_NULL, 1000, MACH_PORT_NULL) == MACH_MSG_SUCCESS);
}

static void RoundTrip(mach_port_t service, BOOL add, Result result) {
    mach_port_t before = mig_get_reply_port();
    dispatch_group_t group = dispatch_group_create();
    if (result != Timeout) {
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            Receive(service, before, add, result);
        });
    }
    // Successful calls must use and preserve the thread's MIG port. A receive
    // timeout must discard it so a late reply can't poison another operation.
    NSString *error = WTUSBConfigurationCall(service, add, result == Timeout ? 15 : 2000);
    mach_port_t after = mig_get_reply_port();
    if (result == Timeout) {
        assert(before != after);
        assert([error containsString:@"transport error"]);
        Receive(service, before, add, Timeout);
    } else if (result == OK) {
        assert(before == after && !error);
    } else {
        assert(error);
        if (result == MIGError) assert([error containsString:@"MIG error"]);
        if (result == WrongID) assert([error containsString:@"unexpected reply"]);
    }
    assert(dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) == 0);
}

static void CheckGuard(char *executable) {
    char directory[] = "/tmp/wt-guard.XXXXXX";
    assert(mkdtemp(directory));
    char marker[PATH_MAX];
    snprintf(marker, sizeof(marker), "%s/request", directory);
    pid_t child;
    char *args[] = {executable, marker, NULL};
    assert(!posix_spawn(&child, executable, NULL, NULL, args, environ));
    int status;
    assert(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 42);
    BOOL paused = NO;
    __block int calls = 0;
    NSString *(^attempt)(void) = ^NSString *{ calls++; return nil; };
    for (int i = 0; i < 10; i++) {
        assert(WTGuardUSBRequest(marker, i % 2 == 0, &paused, attempt));
        assert(paused && calls == 0);
    }
    assert(unlink(marker) == 0);
    assert(!WTGuardUSBRequest(marker, YES, &paused, attempt));
    assert(!paused && calls == 1);
    assert(WTGuardUSBRequest(marker, NO, &paused, ^{ return @"declined"; }));
    assert(!paused && access(marker, F_OK) != 0);
    assert(rmdir(directory) == 0);
    puts("Passed interrupted process, restart guard, re-arm and normal cleanup checks.");
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 2) {
            BOOL paused;
            WTGuardUSBRequest(argv[1], YES, &paused, ^NSString *{ _exit(42); });
            return 1;
        }
        CheckGuard(argv[0]);
        mach_port_t service = MACH_PORT_NULL;
        mach_port_options_t options = {.flags = MPO_INSERT_SEND_RIGHT};
        assert(mach_port_construct(mach_task_self(), &options, 0, &service) == KERN_SUCCESS);
        assert(WTUSBConfigurationCall(MACH_PORT_NULL, YES, 15));
        RoundTrip(service, YES, OK);
        RoundTrip(service, NO, OK);
        RoundTrip(service, YES, Refused);
        RoundTrip(service, YES, ShortReply);
        RoundTrip(service, NO, MIGError);
        RoundTrip(service, YES, WrongID);
        RoundTrip(service, YES, Timeout);
        for (int i = 0; i < 50; i++) RoundTrip(service, i % 2 == 0, OK);
        assert(mach_port_destruct(mach_task_self(), service, -1, 0) == KERN_SUCCESS);
        puts("Passed local Mach USB add/remove, malformed reply, timeout and retry checks.");
    }
}
