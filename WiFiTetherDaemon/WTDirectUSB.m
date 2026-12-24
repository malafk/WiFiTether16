#import "WTDirectUSB.h"
#import "WTPacketFilter.h"
#import "WTDirectRules.h"
#include "WTLeaseDelivery.h"
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if_dl.h>
#include <resolv.h>
#include <sys/ioctl.h>
#include <sys/sockio.h>
#include <sys/sysctl.h>
#include <unistd.h>

// Root-owned, volatile rollback state. No device identifiers or client data.
static NSString *const WTJournal = @"/var/run/com.mal.wifitether16.direct.plist";

static NSString *WTFailure(NSString *operation) {
    int code = errno;
    return [NSString stringWithFormat:@"%@: %s (%d)", operation, strerror(code), code];
}

static struct sockaddr_in WTEndpoint(uint32_t ip, uint16_t port) {
    return (struct sockaddr_in){.sin_len = sizeof(struct sockaddr_in), .sin_family = AF_INET,
                                .sin_port = htons(port), .sin_addr.s_addr = ip};
}

static int WTForwarding(void) {
    int value = -1;
    size_t size = sizeof(value);
    return sysctlbyname("net.inet.ip.forwarding", &value, &size, NULL, 0) ? -1 : value;
}

static BOOL WTSetForwarding(int enabled) {
    return sysctlbyname("net.inet.ip.forwarding", NULL, NULL, &enabled, sizeof(enabled)) == 0;
}

static uint32_t WTDNS(void) {
    struct __res_state state = {0};
    if (res_ninit(&state)) return 0;
    union res_sockaddr_union servers[3] = {0};
    int count = res_getservers(&state, servers, 3);
    uint32_t result = 0;
    for (int i = 0; i < count && i < 3; i++) {
        if (servers[i].sin.sin_family != AF_INET) continue;
        uint32_t addr = servers[i].sin.sin_addr.s_addr;
        if (addr && (ntohl(addr) >> 24) != 127) { result = addr; break; }
    }
    res_ndestroy(&state);
    return result;
}

// UDP connect only asks the kernel for its source address; no data is sent.
static BOOL WTPrimaryWiFi(uint32_t address) {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return NO;
    struct sockaddr_in target = WTEndpoint(inet_addr("192.0.2.1"), 443), local = {0};
    socklen_t size = sizeof(local);
    BOOL matches = !connect(fd, (struct sockaddr *)&target, sizeof(target)) &&
        !getsockname(fd, (struct sockaddr *)&local, &size) && local.sin_addr.s_addr == address;
    close(fd);
    return matches;
}

@interface WTDirectUSB () {
    int _socket;
    uint32_t _dns;
    unsigned int _index;
    NSTimeInterval _deadline;
    BOOL _raised, _addressed, _submitted, _forwarding, _leased, _journalWritten;
    NSUInteger _offers, _acks, _naks;
    NSUInteger _generation, _attempts, _retries, _sendFailures;
    NSUInteger _received, _offInterface, _invalid, _ignored;
}
@property(nonatomic) dispatch_queue_t queue;
@property(nonatomic, copy) void (^logger)(NSString *);
@property(nonatomic, copy) NSString *usb;
@property(nonatomic, copy) NSString *wifi;
@property(nonatomic, copy) NSString *stage;
@property(nonatomic, copy) NSString *socketError;
@property(nonatomic, copy) NSString *lastDelivery;
@property(nonatomic, copy) NSString *lastSendError;
@property(nonatomic) dispatch_source_t reader;
@end

@implementation WTDirectUSB
- (instancetype)initWithQueue:(dispatch_queue_t)queue logger:(void (^)(NSString *))logger {
    if ((self = [super init])) {
        _socket = -1;
        _queue = queue;
        _logger = [logger copy];
    }
    return self;
}

- (BOOL)active { return _leased && _forwarding; }

- (NSDictionary *)diagnostics {
    return @{@"Stage": self.stage ?: @"Idle", @"AddressAdded": @(_addressed),
             @"PFSubmitted": @(_submitted), @"ForwardingEnabled": @(_forwarding),
             @"DHCPReceived": @(_received), @"DHCPInvalidEnvelope": @(_invalid),
             @"DHCPOtherInterface": @(_offInterface), @"DHCPNoReplyNeeded": @(_ignored),
             @"DHCPOffers": @(_offers), @"DHCPACKs": @(_acks), @"DHCPNAKs": @(_naks),
             @"DHCPAttempts": @(_attempts), @"DHCPRetries": @(_retries), @"DHCPSendFailures": @(_sendFailures),
             @"DHCPDelivery": self.lastDelivery ?: @"not attempted",
             @"DHCPSendError": self.lastSendError ?: @"none",
             @"SocketError": self.socketError ?: @"none"};
}

- (BOOL)saveJournal {
    BOOL saved = [@{@"USB": self.usb, @"WiFi": self.wifi, @"Index": @(_index),
              @"Raised": @(_raised), @"Addressed": @(_addressed), @"Submitted": @(_submitted),
              @"Forwarding": @(_forwarding)} writeToFile:WTJournal atomically:YES];
    if (saved) _journalWritten = YES;
    return saved;
}

- (void)recoverIfNeeded {
    NSDictionary *state = [NSDictionary dictionaryWithContentsOfFile:WTJournal];
    if (!state) return;
    if (![state[@"USB"] isKindOfClass:NSString.class] || ![state[@"WiFi"] isKindOfClass:NSString.class] ||
        !WTNumberedInterface([state[@"USB"] UTF8String], "en") ||
        !WTNumberedInterface([state[@"WiFi"] UTF8String], "en")) return;
    _journalWritten = YES;
    self.usb = state[@"USB"];
    self.wifi = state[@"WiFi"];
    _index = [state[@"Index"] unsignedIntValue];
    _raised = [state[@"Raised"] boolValue];
    _addressed = [state[@"Addressed"] boolValue];
    _submitted = [state[@"Submitted"] boolValue];
    _forwarding = [state[@"Forwarding"] boolValue];
    self.logger(@"Recovering interrupted direct USB session.");
    [self stop];
}

- (NSString *)preflight {
    if (!_index || if_nametoindex(self.usb.UTF8String) != _index)
        return @"USB Ethernet disconnected.";
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list)) return WTFailure(@"Reading interfaces");
    NSString *problem = nil;
    uint32_t wifi = 0;
    BOOL found = NO;
    BOOL running = NO;
    for (struct ifaddrs *p = list; p; p = p->ifa_next) {
        if (!p->ifa_addr) continue;
        if (WTNumberedInterface(p->ifa_name, "bridge") && (p->ifa_flags & IFF_UP)) {
            problem = @"An existing network bridge is in use.";
            break;
        }
        if (p->ifa_addr->sa_family != AF_INET) continue;
        uint32_t ip = ((struct sockaddr_in *)p->ifa_addr)->sin_addr.s_addr;
        if (!strcmp(p->ifa_name, self.usb.UTF8String)) {
            if (!_addressed || ip != inet_addr(WT_USB_GATEWAY)) problem = @"USB already has another IPv4 address.";
            found = YES;
            running = (p->ifa_flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING);
        } else {
            if (!strcmp(p->ifa_name, self.wifi.UTF8String)) wifi = ip;
            if (WTNumberedInterface(p->ifa_name, "pdp_ip") && ip && (p->ifa_flags & IFF_UP))
                problem = @"Turn Cellular Data off before direct USB sharing.";
            if (WTNumberedInterface(p->ifa_name, "bridge"))
                problem = @"An existing network bridge is in use.";
            if (p->ifa_netmask && p->ifa_netmask->sa_family == AF_INET) {
                uint32_t mask = ((struct sockaddr_in *)p->ifa_netmask)->sin_addr.s_addr;
                if (mask && (ip & mask) == (inet_addr(WT_USB_GATEWAY) & mask))
                    problem = @"The direct USB subnet overlaps another network.";
            }
        }
        if (problem) break;
    }
    freeifaddrs(list);
    if (problem) return problem;
    if (_addressed && !found) return @"USB lost its IPv4 address.";
    if (_leased && !running) return @"USB Ethernet link is down.";
    if (!wifi || !WTPrimaryWiFi(wifi)) return @"Wi-Fi is not the primary IPv4 route. Check Wi-Fi and VPN.";
    return nil;
}

- (NSString *)installRules {
    if (!PFUserDeleteRules) return @"PF cleanup is unavailable.";
    PFUserRef user = PFUserCreate(kPFInternetSharing, kPFBase_v4, self.queue, NULL);
    if (!user) return @"Cannot open the sharing rules.";
    xpc_object_t current = PFUserCopyRules_S(user);
    BOOL empty = WTDirectRulesIdle(current) && WTForwarding() == 0;
    if (current) xpc_release(current);
    NSString *error = nil;
    PFRulesRef tx = empty ? PFUserBeginRules(user) : NULL;
    if (!empty) error = @"Existing or unreadable sharing rules. Direct USB stopped.";
    else if (!tx) error = @"Unable to start the direct USB rule transaction.";
    else {
        xpc_object_t pass = WTDirectRule(self.usb, NO);
        xpc_object_t nat = WTDirectRule(self.wifi, YES);
        if (!PFUserAddRule(user, tx, pass) || !PFUserAddRule(user, tx, nat)) {
            error = @"iOS rejected the USB pass or Wi-Fi NAT rule.";
        } else {
            _submitted = YES;
            if (![self saveJournal]) error = @"Could not save PF rollback state.";
        }
        if (error) PFUserClearRules(user, tx);
        else PFUserCommitRules(user, tx, NULL, NULL);
        xpc_release(pass);
        xpc_release(nat);
    }
    PFUserRelease(user, NULL);
    return error;
}

- (BOOL)checkRulesRemoving:(BOOL)remove {
    PFUserRef user = PFUserCreate(kPFInternetSharing, kPFBase_v4, self.queue, NULL);
    if (!user) return NO;
    xpc_object_t rules = PFUserCopyRules_S(user);
    BOOL match = WTDirectRulesMatch(rules, self.usb, self.wifi);
    if (match && remove && PFUserDeleteRules) PFUserDeleteRules(user, NULL, NULL);
    if (rules) xpc_release(rules);
    PFUserRelease(user, NULL);
    return match;
}

- (void)deliverLease:(NSData *)packet renewal:(BOOL)renewal generation:(NSUInteger)generation
              attempt:(NSUInteger)attempt {
    if (_socket < 0 || !_addressed || generation != _generation ||
        NSProcessInfo.processInfo.systemUptime >= _deadline) return;
    const uint8_t *reply = packet.bytes;
    uint8_t type = reply[242];
    NSString *kind = type == WTOffer ? @"OFFER" : type == WTAck ? @"ACK" : @"NAK";
    WTLeaseDelivery sent = WTDeliverLease(_socket, self.usb.UTF8String, _index, reply, renewal);
    _attempts++;
    if (attempt > 1) _retries++;
    if (sent.error) _sendFailures++;
    NSString *summary = [NSString stringWithFormat:
        @"%@ via %s on %@/%u (attempt %lu, broadcastFlag=%d, link=%s:%d, UDP renewal=%d limited=%d subnet=%d, result=%d)",
        kind, WTDeliveryName(sent.path), self.usb, _index, (unsigned long)attempt, !!(reply[10] & 0x80),
        sent.linkStep, sent.linkError, sent.renewalError, sent.limitedError, sent.subnetError, sent.error];
    self.lastDelivery = summary;
    self.logger([@"Direct USB DHCP " stringByAppendingString:summary]);
    if (sent.error) {
        self.lastSendError = [NSString stringWithFormat:@"USB DHCP %@: %s (%d)", kind,
                              strerror(sent.error), sent.error];
        // Keep the listener open for Windows retransmissions. Retry brief link
        // setup races, but never answer an old request after a new one or stop.
        if (attempt < 3 && sent.error != ENXIO && sent.error != EINVAL) {
            __weak typeof(self) weakSelf = self;
            dispatch_time_t when = dispatch_time(DISPATCH_TIME_NOW, (attempt == 1 ? 250 : 750) * NSEC_PER_MSEC);
            dispatch_after(when, self.queue, ^{
                [weakSelf deliverLease:packet renewal:renewal generation:generation attempt:attempt + 1];
            });
        }
        return;
    }
    self.lastSendError = nil;
    if (type == WTOffer) _offers++;
    else if (type == WTNak) _naks++;
    else {
        _acks++;
        _leased = YES;
        _deadline = NSProcessInfo.processInfo.systemUptime + WT_LEASE_SECONDS;
    }
}

- (void)receiveLease {
    uint8_t bytes[1500], reply[WT_REPLY_SIZE];
    union { struct cmsghdr align; uint8_t bytes[256]; } control;
    struct sockaddr_in source = {0};
    struct iovec iov = {.iov_base = bytes, .iov_len = sizeof(bytes)};
    struct msghdr msg = {.msg_name = &source, .msg_namelen = sizeof(source),
        .msg_iov = &iov, .msg_iovlen = 1, .msg_control = control.bytes, .msg_controllen = sizeof(control)};
    ssize_t n = recvmsg(_socket, &msg, MSG_DONTWAIT);
    if (n < 0) {
        if (errno != EAGAIN && errno != EINTR) self.socketError = WTFailure(@"DHCP receive");
        return;
    }
    _received++;
    if ((msg.msg_flags & (MSG_TRUNC | MSG_CTRUNC)) || source.sin_port != htons(68)) {
        _invalid++;
        return;
    }
    BOOL onUSB = NO;
    for (struct cmsghdr *c = CMSG_FIRSTHDR(&msg); c; c = CMSG_NXTHDR(&msg, c)) {
        if (c->cmsg_level == IPPROTO_IP && c->cmsg_type == IP_RECVIF &&
            c->cmsg_len >= CMSG_LEN(offsetof(struct sockaddr_dl, sdl_data))) {
            onUSB = ((struct sockaddr_dl *)CMSG_DATA(c))->sdl_index == _index;
        }
    }
    if (!onUSB || if_nametoindex(self.usb.UTF8String) != _index) {
        _offInterface++;
        return;
    }
    uint8_t type = WTLeaseReply(bytes, (size_t)n, _dns, reply);
    if (!type) { _ignored++; return; }
    uint32_t client = inet_addr(WT_USB_CLIENT);
    BOOL renewal = type == WTAck && source.sin_addr.s_addr == client && !memcmp(bytes + 12, &client, 4);
    [self deliverLease:[NSData dataWithBytes:reply length:sizeof(reply)] renewal:renewal
            generation:++_generation attempt:1];
}

- (NSString *)startOnUSB:(NSString *)usb wifi:(NSString *)wifi {
    if (!WTNumberedInterface(usb.UTF8String, "en") || !WTNumberedInterface(wifi.UTF8String, "en") ||
        [usb isEqual:wifi]) return @"Invalid USB/Wi-Fi pair.";
    if ([[NSFileManager defaultManager] fileExistsAtPath:WTJournal])
        return @"Direct USB cleanup is pending. Restart the daemon.";
    self.usb = usb;
    self.wifi = wifi;
    _index = if_nametoindex(usb.UTF8String);
    NSString *problem = [self preflight];
    if (problem) return problem;
    if (WTForwarding() != 0) return @"IPv4 forwarding is already in use or unavailable.";
    PFUserRef user = PFUserCreate(kPFInternetSharing, kPFBase_v4, self.queue, NULL);
    if (!user) return @"Cannot read existing sharing rules.";
    xpc_object_t rules = PFUserCopyRules_S(user);
    BOOL idle = WTDirectRulesIdle(rules);
    if (rules) xpc_release(rules);
    PFUserRelease(user, NULL);
    if (!idle) return @"Another service is using the sharing rules.";
    _dns = WTDNS();
    if (!_dns) return @"No usable IPv4 DNS server on Wi-Fi.";
    _socket = socket(AF_INET, SOCK_DGRAM, 0);
    if (_socket < 0) return WTFailure(@"USB socket");
    int yes = 1;
    struct sockaddr_in local = WTEndpoint(INADDR_ANY, 67);
    if (setsockopt(_socket, IPPROTO_IP, IP_BOUND_IF, &_index, sizeof(_index)) ||
        setsockopt(_socket, IPPROTO_IP, IP_RECVIF, &yes, sizeof(yes)) ||
        setsockopt(_socket, SOL_SOCKET, SO_BROADCAST, &yes, sizeof(yes)) ||
        fcntl(_socket, F_SETFL, O_NONBLOCK) ||
        bind(_socket, (struct sockaddr *)&local, sizeof(local))) return WTFailure(@"Binding USB DHCP");

    struct ifreq flags = {0};
    strlcpy(flags.ifr_name, usb.UTF8String, sizeof(flags.ifr_name));
    if (ioctl(_socket, SIOCGIFFLAGS, &flags)) return WTFailure(@"USB flags");
    if (!(flags.ifr_flags & IFF_UP)) {
        _raised = YES;
        if (![self saveJournal]) return @"Could not save link rollback state.";
        flags.ifr_flags |= IFF_UP;
        if (ioctl(_socket, SIOCSIFFLAGS, &flags)) return WTFailure(@"Bringing USB up");
    }

    struct ifaliasreq alias = {0};
    strlcpy(alias.ifra_name, usb.UTF8String, sizeof(alias.ifra_name));
    struct sockaddr_in address = WTEndpoint(inet_addr(WT_USB_GATEWAY), 0);
    struct sockaddr_in mask = WTEndpoint(inet_addr(WT_USB_MASK), 0);
    struct sockaddr_in broadcast = WTEndpoint(inet_addr(WT_USB_BCAST), 0);
    memcpy(&alias.ifra_addr, &address, sizeof(address));
    memcpy(&alias.ifra_mask, &mask, sizeof(mask));
    memcpy(&alias.ifra_broadaddr, &broadcast, sizeof(broadcast));
    _addressed = YES;
    if (![self saveJournal]) return @"Could not save address rollback state.";
    if (ioctl(_socket, SIOCAIFADDR, &alias)) {
        _addressed = NO;
        return WTFailure(@"USB IPv4 address");
    }
    self.reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, _socket, 0, self.queue);
    if (!self.reader) return @"Could not start USB DHCP listener.";
    __weak typeof(self) weakSelf = self;
    int fd = _socket;
    dispatch_source_set_event_handler(self.reader, ^{ [weakSelf receiveLease]; });
    dispatch_source_set_cancel_handler(self.reader, ^{ close(fd); });
    dispatch_resume(self.reader);
    self.stage = @"Waiting for USB DHCP";
    _deadline = NSProcessInfo.processInfo.systemUptime + 30;
    return nil;
}

- (NSString *)poll {
    if (self.socketError) return self.socketError;
    NSString *problem = [self preflight];
    if (problem) return problem;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now >= _deadline) {
        if (_leased) return @"USB lease expired.";
        if (self.lastSendError) return [self.lastSendError stringByAppendingString:@". Copy Diagnostics."];
        if (_offers) return @"USB DHCP offer sent but no lease was accepted within 30 seconds.";
        if (_received) return @"USB DHCP received packets but no usable lease request. Copy Diagnostics.";
        return @"No USB DHCP packets within 30 seconds. Check the adapter is set to automatic IPv4.";
    }
    if (!_leased) return nil;
    if (!_submitted) {
        self.stage = @"Verifying direct Wi-Fi route";
        return [self installRules];
    }
    if (![self checkRulesRemoving:NO]) return @"Direct Wi-Fi rules did not verify or changed.";
    if (!_forwarding) {
        if (WTForwarding() != 0) return @"Another service changed forwarding.";
        _forwarding = YES;
        if (![self saveJournal] || !WTSetForwarding(1)) {
            _forwarding = NO;
            return WTFailure(@"Enabling IPv4 forwarding");
        }
    }
    if (WTForwarding() != 1) return @"IPv4 forwarding did not stay enabled.";
    self.stage = @"Direct USB active";
    return nil;
}

- (BOOL)appleBridgePresent {
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list)) return NO;
    BOOL found = NO;
    for (struct ifaddrs *p = list; p; p = p->ifa_next) {
        if (p->ifa_addr && p->ifa_addr->sa_family == AF_INET &&
            WTNumberedInterface(p->ifa_name, "bridge") && (p->ifa_flags & IFF_UP) &&
            ((struct sockaddr_in *)p->ifa_addr)->sin_addr.s_addr == inet_addr("172.20.10.1")) {
            found = YES;
            break;
        }
    }
    freeifaddrs(list);
    return found;
}

- (void)stop {
    _generation++;
    if (self.reader) {
        dispatch_source_cancel(self.reader);
        self.reader = nil;
    } else if (_socket >= 0) close(_socket);
    _socket = -1;
    if (!self.usb) return;

    BOOL clean = YES;
    BOOL sharingTakenOver = [self appleBridgePresent];
    if (_forwarding && !sharingTakenOver && WTForwarding() != 0 && !WTSetForwarding(0)) {
        self.logger(WTFailure(@"Restoring forwarding"));
        clean = NO;
    }
    if (_submitted && ![self checkRulesRemoving:YES])
        self.logger(@"Direct rule pair missing or changed; left the live rules untouched.");
    if (_index && _index == if_nametoindex(self.usb.UTF8String) && (_addressed || _raised)) {
        int fd = socket(AF_INET, SOCK_DGRAM, 0);
        struct ifreq req = {0};
        strlcpy(req.ifr_name, self.usb.UTF8String, sizeof(req.ifr_name));
        struct sockaddr_in address = WTEndpoint(inet_addr(WT_USB_GATEWAY), 0);
        memcpy(&req.ifr_addr, &address, sizeof(address));
        if (_addressed && ioctl(fd, SIOCDIFADDR, &req) && errno != EADDRNOTAVAIL && errno != ENXIO) {
            self.logger(WTFailure(@"Removing USB IPv4 address"));
            clean = NO;
        }
        // Never bring down an interface that another service has since addressed.
        if (_raised && !sharingTakenOver && ioctl(fd, SIOCGIFADDR, &req) < 0 && errno == EADDRNOTAVAIL &&
            !ioctl(fd, SIOCGIFFLAGS, &req)) {
            req.ifr_flags &= ~IFF_UP;
            if (ioctl(fd, SIOCSIFFLAGS, &req)) self.logger(WTFailure(@"Restoring USB flags"));
        }
        if (fd >= 0) close(fd);
    }
    if (clean && _journalWritten)
        [[NSFileManager defaultManager] removeItemAtPath:WTJournal error:nil];
    self.usb = nil;
    _leased = _raised = _addressed = _submitted = _forwarding = NO;
}
@end
