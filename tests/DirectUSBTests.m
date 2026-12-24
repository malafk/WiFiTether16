// Exercise the daemon's actual UDP receive, retry and lease state machine.
// Do not open sockets, touch interfaces, install PF rules or change forwarding.
#import <Foundation/Foundation.h>
#include <assert.h>
#include <net/if_dl.h>
#include <net/if.h>
#include <sys/socket.h>
#include <unistd.h>
#include "../WiFiTetherDaemon/WTLeaseDelivery.h"

static dispatch_block_t pending;
static unsigned calls, failUntil, lastKind;
static uint8_t messageKind = 1;
static unsigned receiveIndex = 23;
static void After(dispatch_time_t when, dispatch_queue_t queue, dispatch_block_t block) {
    assert(when && queue && !pending);
    pending = [block copy];
}
static void Fire(void) {
    dispatch_block_t block = pending;
    pending = nil;
    assert(block);
    block();
}
static unsigned Index(const char *name) { assert(!strcmp(name, "en1")); return 23; }
static int CloseFD(int fd) { assert(fd == 42); return 0; }

static ssize_t Receive(int fd, struct msghdr *msg, int flags) {
    assert(fd == 42 && flags == MSG_DONTWAIT);
    struct sockaddr_in *addr = msg->msg_name;
    addr->sin_port = htons(68);
    struct cmsghdr *control = CMSG_FIRSTHDR(msg);
    control->cmsg_level = IPPROTO_IP;
    control->cmsg_type = IP_RECVIF;
    control->cmsg_len = CMSG_LEN(sizeof(struct sockaddr_dl));
    struct sockaddr_dl usb = {.sdl_index = receiveIndex};
    memcpy(CMSG_DATA(control), &usb, sizeof(usb));
    msg->msg_controllen = CMSG_SPACE(sizeof(usb));
    uint8_t request[300] = {1, 1, 6, 0, 4, 3, 2, 1, [28] = 2, 0, 0, 0, 0, 12,
        [236] = 99, 130, 83, 99, 53, 1, messageKind, 50, 4, 172, 20, 10, 18, 255};
    memcpy(msg->msg_iov->iov_base, request, sizeof(request));
    return sizeof(request);
}

WTLeaseDelivery WTDeliverLease(int fd, const char *usb, unsigned index, const uint8_t *reply, bool renewal) {
    assert(fd == 42 && Index(usb) == index && !renewal);
    lastKind = reply[242];
    if (++calls <= failUntil)
        return (WTLeaseDelivery){.error = ENETUNREACH, .linkStep = "open", .linkError = EPERM,
                                 .limitedError = ENETUNREACH, .subnetError = ENETUNREACH};
    return (WTLeaseDelivery){.path = WTEthernetClient, .linkStep = "sent"};
}
const char *WTDeliveryName(WTDeliveryPath path) { return path ? "USB Ethernet client" : "not sent"; }

// Use macOS's XPC headers instead of the private SDK declarations.
#define WIFITETHER16_XPCMINIMAL_H
#define dispatch_after After
#define if_nametoindex Index
#define close CloseFD
#define recvmsg Receive
#import "../WiFiTetherDaemon/WTDirectUSB.m"
#undef recvmsg
#undef close
#undef if_nametoindex
#undef dispatch_after

static WTDirectUSB *Session(unsigned failures) {
    assert(!pending);
    calls = 0;
    failUntil = failures;
    messageKind = 1;
    WTDirectUSB *usb = [[WTDirectUSB alloc] initWithQueue:dispatch_get_main_queue()
        logger:^(NSString *event) { assert([event hasPrefix:@"Direct USB DHCP"]); }];
    usb.usb = @"en1";
    [usb setValue:@42 forKey:@"socket"];
    [usb setValue:@23 forKey:@"index"];
    [usb setValue:@YES forKey:@"addressed"];
    [usb setValue:@(inet_addr("192.0.2.53")) forKey:@"dns"];
    [usb setValue:@(NSProcessInfo.processInfo.systemUptime + 30) forKey:@"deadline"];
    return usb;
}

int main(void) {
    @autoreleasepool {
        WTDirectUSB *usb = Session(2);
        receiveIndex = 12;
        [usb receiveLease];
        assert(!calls && [usb.diagnostics[@"DHCPOtherInterface"] intValue] == 1);
        receiveIndex = 23;
        [usb receiveLease];
        assert(calls == 1 && lastKind == WTOffer && !usb.socketError && !usb.active);
        assert([usb.diagnostics[@"DHCPDelivery"] containsString:@"limited=51"]);
        assert(![usb.diagnostics[@"DHCPOffers"] intValue]);
        Fire();
        Fire();
        assert(!pending && calls == 3 && [usb.diagnostics[@"DHCPOffers"] intValue] == 1);
        assert(!usb.lastSendError && [usb.diagnostics[@"DHCPRetries"] intValue] == 2);
        messageKind = 3;
        failUntil = 6;
        [usb receiveLease];
        Fire();
        Fire();
        assert(calls == 6 && !pending && !usb.socketError && usb.lastSendError);
        assert(![usb.diagnostics[@"DHCPACKs"] intValue] && ![[usb valueForKey:@"leased"] boolValue]);
        [usb receiveLease]; // client retransmission can still succeed
        assert(lastKind == WTAck && [usb.diagnostics[@"DHCPACKs"] intValue] == 1);
        assert([[usb valueForKey:@"leased"] boolValue] && !usb.active); // no verified forwarding yet

        usb = Session(1);
        [usb receiveLease];
        messageKind = 3;
        [usb receiveLease];
        Fire();
        assert(calls == 2 && lastKind == WTAck && ![usb.diagnostics[@"DHCPOffers"] intValue]);
        usb = Session(1);
        [usb receiveLease];
        usb.usb = nil; // no live interface to clean up
        [usb stop];
        Fire();
        assert(calls == 1);
        usb = Session(1);
        [usb receiveLease];
        [usb setValue:@0 forKey:@"deadline"];
        Fire();
        assert(calls == 1);
    }
    puts("Passed daemon receive, error 51 retries, lease gating, newer requests, stop and expiry checks.");
}
