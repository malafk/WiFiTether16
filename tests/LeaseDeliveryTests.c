// Exercise the production sender with no real sockets, BPF descriptors or USB traffic.
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <net/if.h>
#include <stdarg.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>
#include "../WiFiTetherDaemon/WTLeaseDelivery.h"

static unsigned TestIndex(const char *);
static int TestBound(int, int, int, void *, socklen_t *);
static int TestOpen(const char *, int, ...);
static int TestIoctl(int, unsigned long, ...);
static ssize_t TestWrite(int, const void *, size_t);
static int TestClose(int);
static ssize_t TestSend(int, const void *, size_t, int, const struct sockaddr *, socklen_t);
#define if_nametoindex TestIndex
#define getsockopt TestBound
#define open TestOpen
#define ioctl TestIoctl
#define write TestWrite
#define close TestClose
#define sendto TestSend
#include "../WiFiTetherDaemon/WTLeaseDelivery.c"
#undef if_nametoindex
#undef getsockopt
#undef open
#undef ioctl
#undef write
#undef close
#undef sendto

static struct {
    unsigned index, bound, opens, closes, writes, phase, sends, busy, dlt;
    int openError, writeError, limitedError, subnetError, renewalError;
    bool shortWrite, detach, wrongDevice, filterDenied;
    uint8_t ethernet[342];
    uint32_t dest[3];
} io;

static void Reset(void) {
    memset(&io, 0, sizeof(io));
    io.index = io.bound = 23;
    io.dlt = DLT_EN10MB;
}

static unsigned TestIndex(const char *name) {
    assert(!strcmp(name, "en1"));
    return io.index;
}

static int TestBound(int fd, int level, int opt, void *value, socklen_t *len) {
    assert(fd == 42 && level == IPPROTO_IP && opt == IP_BOUND_IF && *len == sizeof(unsigned));
    memcpy(value, &io.bound, *len);
    return 0;
}

static int TestOpen(const char *dev, int flags, ...) {
    assert(flags & O_NONBLOCK);
    assert(!strcmp(dev, io.opens ? "/dev/bpf1" : "/dev/bpf0"));
    if (io.opens++ < io.busy) { errno = EBUSY; return -1; }
    if (io.openError) { errno = io.openError; return -1; }
    return 73;
}

static int TestIoctl(int fd, unsigned long op, ...) {
    assert(fd == 73);
    va_list args;
    va_start(args, op);
    int error = 0;
    switch (io.phase++) {
        case 0: {
            assert(op == BIOCSETF);
            struct bpf_program *p = va_arg(args, struct bpf_program *);
            assert(p->bf_len == 1 && p->bf_insns[0].code == BPF_RET && !p->bf_insns[0].k);
            if (io.filterDenied) error = EPERM;
            break;
        }
        case 1: {
            assert(op == BIOCSETIF);
            struct ifreq *r = va_arg(args, struct ifreq *);
            assert(!strcmp(r->ifr_name, "en1"));
            break;
        }
        case 2: {
            assert(op == BIOCGETIF);
            struct ifreq *r = va_arg(args, struct ifreq *);
            strlcpy(r->ifr_name, io.wrongDevice ? "en0" : "en1", sizeof(r->ifr_name));
            break;
        }
        case 3:
            assert(op == BIOCGDLT);
            *va_arg(args, unsigned *) = io.dlt;
            if (io.detach) io.index = 24;
            break;
        default: assert(0);
    }
    va_end(args);
    errno = error;
    return error ? -1 : 0;
}

static ssize_t TestWrite(int fd, const void *src, size_t size) {
    assert(fd == 73 && io.phase == 4 && !io.closes && size == sizeof(io.ethernet));
    io.writes++;
    memcpy(io.ethernet, src, size);
    if (io.writeError) { errno = io.writeError; return -1; }
    return size - io.shortWrite;
}

static int TestClose(int fd) {
    assert(fd == 73 && !io.closes);
    io.closes++;
    errno = EBADF; // must not overwrite the original failure
    return 0;
}

static ssize_t TestSend(int fd, const void *data, size_t len, int flags,
                        const struct sockaddr *target, socklen_t size) {
    const struct sockaddr_in *addr = (const struct sockaddr_in *)target;
    assert(!flags && fd == 42 && io.index == 23 && io.bound == 23);
    assert(data && len == 300 && size == sizeof(*addr) && addr->sin_len == size);
    assert(addr->sin_family == AF_INET && ntohs(addr->sin_port) == 68 && io.sends < 3);
    uint32_t dst = io.dest[io.sends++] = addr->sin_addr.s_addr;
    assert(dst == INADDR_BROADCAST || dst == inet_addr("172.20.10.19") || dst == inet_addr("172.20.10.18"));
    int error = dst == INADDR_BROADCAST ? io.limitedError :
                dst == inet_addr("172.20.10.19") ? io.subnetError : io.renewalError;
    if (error) { errno = error; return -1; }
    return len;
}

// Validate the full network-order checksum, including the transmitted checksum.
static void VerifySum(const uint8_t *bytes, size_t length) {
    uint32_t sum = 0;
    for (size_t i = 0; i < length; i += 2) {
        uint16_t word;
        memcpy(&word, bytes + i, 2);
        sum += ntohs(word);
        if (sum > 65535) sum -= 65535;
    }
    assert(sum == 65535);
}

static void VerifyFrame(const uint8_t *reply, bool broadcast) {
    assert(io.writes == 1 && io.closes == 1);
    const uint8_t *eth = io.ethernet, *ip = eth + 14, *udp = ip + 20;
    const uint8_t all[] = {255, 255, 255, 255, 255, 255}, empty[6] = {0};
    assert(!memcmp(eth, broadcast ? all : reply + 28, 6));
    assert(!memcmp(eth + 6, empty, 6)); // Darwin inserts the interface's own address
    assert(eth[12] == 8 && !eth[13] && ip[0] == 0x45 && ip[2] == 1 && ip[3] == 72);
    assert(ip[8] == 64 && ip[9] == 17);
    assert(!memcmp(ip + 12, (uint8_t[]){172, 20, 10, 17}, 4));
    assert(!memcmp(ip + 16, broadcast ? all : (uint8_t[]){172, 20, 10, 18}, 4));
    assert(!memcmp(udp, (uint8_t[]){0, 67, 0, 68, 1, 52}, 6) && (udp[6] || udp[7]));
    assert(!memcmp(udp + 8, reply, 300));
    VerifySum(ip, 20);
    uint8_t pseudo[320] = {[9] = 17, 1, 52};
    memcpy(pseudo, ip + 12, 8);
    memcpy(pseudo + 12, udp, 308);
    VerifySum(pseudo, sizeof(pseudo));
}

// Optional offline fixture: run with --pcap file.pcap, then tcpdump -nvv -r file.pcap
static void EmitFrame(void) {
    uint32_t record[] = {0, 0, 342, 342};
    assert(fwrite(record, sizeof(record), 1, stdout) == 1);
    assert(fwrite(io.ethernet, 342, 1, stdout) == 1);
}

int main(int argc, char **argv) {
    bool pcap = argc == 3 && !strcmp(argv[1], "--pcap");
    if (pcap) {
        assert(freopen(argv[2], "wbx", stdout));
        uint32_t header[] = {0xa1b2c3d4, 0x00040002, 0, 0, 65535, 1};
        assert(fwrite(header, sizeof(header), 1, stdout) == 1);
    }
    uint8_t packet[300] = {1, 1, 6, 0, 12, 34, 56, 78, [28] = 2, 4, 6, 8, 10, 12,
                           [236] = 99, 130, 83, 99, 53, 1, 1, 255};
    uint8_t reply[300];
    uint32_t dns = inet_addr("192.0.2.53");
    WTLeaseDelivery result;
    // Issue #2: en1/23, trusted host, one packet, no usable limited-broadcast route.
    assert(ENETUNREACH == 51);
    for (unsigned i = 0; i < 3; i++) {
        packet[242] = i ? 3 : 1;
        if (i) memcpy(packet + 243, (uint8_t[]){50, 4, 172, 20, 10, i == 1 ? 18 : 2, 255}, 7);
        for (int flag = 0; flag <= 1; flag++) {
            packet[10] = flag ? 0x80 : 0;
            Reset();
            io.busy = 1;
            io.limitedError = io.subnetError = ENETUNREACH;
            assert(WTLeaseReply(packet, 300, dns, reply) == (i == 0 ? WTOffer : i == 1 ? WTAck : WTNak));
            bool broadcast = flag || i == 2;
            result = WTDeliverLease(42, "en1", 23, reply, false);
            assert(!result.error && result.path == (broadcast ? WTEthernetBroadcast : WTEthernetClient));
            assert(!io.sends && io.opens == 2);
            VerifyFrame(reply, broadcast);
            if (pcap) EmitFrame();
        }
    }
    if (pcap) return 0;
    packet[248] = 18;
    assert(WTLeaseReply(packet, 300, dns, reply) == WTAck);
    Reset();
    io.openError = EPERM;
    io.limitedError = ENETUNREACH;
    result = WTDeliverLease(42, "en1", 23, reply, false);
    assert(result.linkError == EPERM && !strcmp(result.linkStep, "open"));
    assert(result.limitedError == 51 && !result.error && result.path == WTUDPSubnet);
    assert(io.sends == 2 && io.dest[0] == INADDR_BROADCAST && io.dest[1] == inet_addr("172.20.10.19"));
    Reset();
    io.openError = ENXIO;
    result = WTDeliverLease(42, "en1", 23, reply, false);
    assert(result.linkError == ENXIO && result.path == WTUDPLimited && io.sends == 1);
    Reset();
    io.writeError = EAGAIN;
    io.limitedError = io.subnetError = ENETUNREACH;
    result = WTDeliverLease(42, "en1", 23, reply, false);
    assert(!result.path && result.error == 51 && result.linkError == EAGAIN);
    assert(!strcmp(result.linkStep, "write") && io.writes == 1 && io.closes == 1 && io.sends == 2);
    Reset();
    io.shortWrite = true;
    result = WTDeliverLease(42, "en1", 23, reply, false);
    assert(result.linkError == EIO && result.path == WTUDPLimited && io.closes == 1 && io.sends == 1);
    Reset();
    io.dlt = 12;
    result = WTDeliverLease(42, "en1", 23, reply, false);
    assert(result.linkError == EPROTONOSUPPORT && !io.writes && io.closes == 1);
    Reset();
    io.filterDenied = true;
    result = WTDeliverLease(42, "en1", 23, reply, false);
    assert(result.linkError == EPERM && io.phase == 1 && !io.writes && io.closes == 1);
    Reset();
    result = WTDeliverLease(42, "en1", 23, reply, true);
    assert(result.path == WTUDPClient && io.sends == 1 && io.dest[0] == inet_addr(WT_USB_CLIENT) && !io.opens);
    Reset();
    io.renewalError = ENETUNREACH;
    result = WTDeliverLease(42, "en1", 23, reply, true);
    assert(result.path == WTEthernetClient && io.sends == 1 && result.renewalError == 51);
    VerifyFrame(reply, false);
    for (int i = 0; i < 4; ++i) {
        Reset();
        if (!i) io.index = 24;
        if (i == 1) io.bound = 24;
        if (i == 2) io.detach = true;
        if (i == 3) io.wrongDevice = true;
        result = WTDeliverLease(42, "en1", 23, reply, false);
        assert(result.error == ENXIO && !io.writes && !io.sends && io.opens == io.closes);
    }
    Reset();
    for (size_t i = 0; i < 300; i++) {
        uint8_t saved = reply[i];
        if (i != 0 && i != 16 && i != 28 && i != 236 && i != 242 && i != 245) continue;
        reply[i] ^= 1;
        assert(WTDeliverLease(42, "en1", 23, reply, false).error == EINVAL);
        reply[i] = saved;
    }
    assert(!io.opens && !io.sends);
    puts("Passed offline USB Ethernet checksums, DHCP destinations, error 51, fallbacks and disconnect checks.");
}
