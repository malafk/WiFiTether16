#include "WTLeaseDelivery.h"
#include <errno.h>
#include <fcntl.h>
#include <net/if.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

#if __has_include(<net/bpf.h>) && !defined(WT_TEST_SDK_ABI)
#include <net/bpf.h>
#else
// The iOS SDK omits net/bpf.h. Only the Darwin ABIs used for transmitting
// DHCP on one Ethernet interface, with a reject-all receive filter.
struct bpf_insn { uint16_t code; uint8_t jt, jf; uint32_t k; };
struct bpf_program { unsigned int bf_len; struct bpf_insn *bf_insns; };
#define BIOCSETF  _IOW('B', 103, struct bpf_program)
#define BIOCGDLT  _IOR('B', 106, unsigned int)
#define BIOCGETIF _IOR('B', 107, struct ifreq)
#define BIOCSETIF _IOW('B', 108, struct ifreq)
#define DLT_EN10MB 1
#define BPF_RET 0x06
#endif

_Static_assert(sizeof(struct bpf_insn) == 8 && sizeof(struct bpf_program) == 16, "Darwin arm64 BPF ABI");

const char *WTDeliveryName(WTDeliveryPath path) {
    switch (path) {
        case WTEthernetBroadcast: return "USB Ethernet broadcast";
        case WTEthernetClient: return "USB Ethernet client";
        case WTUDPClient: return "USB UDP renewal";
        case WTUDPLimited: return "USB UDP limited broadcast";
        case WTUDPSubnet: return "USB UDP subnet broadcast";
        default: return "not sent";
    }
}

enum { WTUDPSize = 8 + WT_REPLY_SIZE, WTIPSize = 20 + WTUDPSize, WTFrameSize = 14 + WTIPSize };

static void Put16(uint8_t *p, uint16_t value) {
    p[0] = (uint8_t)(value >> 8);
    p[1] = (uint8_t)value;
}

// Sum network-order words without assuming alignment after the Ethernet header.
static uint16_t Checksum(const uint8_t *p, size_t length, uint32_t sum) {
    while (length >= 2) {
        sum += ((uint16_t)p[0] << 8) | p[1];
        p += 2;
        length -= 2;
    }
    if (length) sum += (uint16_t)p[0] << 8;
    while (sum >> 16) sum = (sum & 0xffff) + (sum >> 16);
    return (uint16_t)~sum;
}

static bool ValidReply(const uint8_t *reply) {
    const uint8_t empty[6] = {0};
    const uint32_t gateway = inet_addr(WT_USB_GATEWAY);
    if (!reply || reply[0] != 2 || reply[1] != 1 || reply[2] != 6 ||
        (reply[28] & 1) || !memcmp(reply + 28, empty, 6) ||
        memcmp(reply + 236, (uint8_t[]){99, 130, 83, 99, 53, 1}, 6) ||
        reply[243] != 54 || reply[244] != 4 || memcmp(reply + 245, &gateway, 4)) return false;
    uint8_t kind = reply[242];
    if (kind != WTOffer && kind != WTAck && kind != WTNak) return false;
    uint32_t address = kind == WTNak ? 0 : inet_addr(WT_USB_CLIENT);
    return memcmp(reply + 16, &address, 4) == 0;
}

// RFC 2131 section 4.1: a client that has no address cannot be assumed to
// answer ARP. Use the request's hardware address unless it needs broadcast.
// The Darwin Ethernet driver supplies the source MAC (BIOCSHDRCMPLT is off).
static void LeaseFrame(const uint8_t *reply, bool broadcast, uint8_t frame[WTFrameSize]) {
    memset(frame, 0, WTFrameSize);
    if (broadcast) memset(frame, 0xff, 6);
    else memcpy(frame, reply + 28, 6);
    Put16(frame + 12, 0x0800);
    uint8_t *ip = frame + 14, *udp = ip + 20;
    ip[0] = 0x45;
    Put16(ip + 2, WTIPSize);
    Put16(ip + 6, 0x4000); // this fixed 328-byte IPv4 datagram never fragments
    ip[8] = 64;
    ip[9] = IPPROTO_UDP;
    uint32_t src = inet_addr(WT_USB_GATEWAY);
    uint32_t dst = broadcast ? INADDR_BROADCAST : inet_addr(WT_USB_CLIENT);
    memcpy(ip + 12, &src, 4);
    memcpy(ip + 16, &dst, 4);
    Put16(ip + 10, Checksum(ip, 20, 0));
    Put16(udp, 67);
    Put16(udp + 2, 68);
    Put16(udp + 4, WTUDPSize);
    memcpy(udp + 8, reply, WT_REPLY_SIZE);
    uint16_t sum = Checksum(ip + 12, 8 + WTUDPSize, IPPROTO_UDP + WTUDPSize);
    Put16(udp + 6, sum ? sum : 0xffff);
}

// The caller has already identified a single trusted USB device. Recheck its
// name, index and the DHCP socket's binding before each attempted delivery.
static int CheckUSB(int fd, const char *usb, unsigned index) {
    if (fd < 0 || !index || !usb || strnlen(usb, IFNAMSIZ) >= IFNAMSIZ ||
        strncmp(usb, "en", 2) || !usb[2] || strspn(usb + 2, "0123456789") != strlen(usb + 2) ||
        if_nametoindex(usb) != index) return ENXIO;
    unsigned bound = 0;
    socklen_t length = sizeof(bound);
    if (getsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &bound, &length)) return errno;
    return length == sizeof(bound) && bound == index ? 0 : ENXIO;
}

static int SendFrame(int socketFD, const char *usb, unsigned index,
                     const uint8_t *reply, bool broadcast, const char **step) {
    int fd = -1;
    *step = "open";
    for (int i = 0; i < 256; i++) {
        char device[32];
        snprintf(device, sizeof(device), "/dev/bpf%d", i);
        fd = open(device, O_RDWR | O_CLOEXEC | O_NONBLOCK);
        if (fd >= 0) break;
        if (errno != EBUSY) return errno;
    }
    if (fd < 0) return EBUSY;

    // Never receive traffic. Install the empty filter before attaching.
    struct bpf_insn reject = {.code = BPF_RET, .k = 0};
    struct bpf_program filter = {.bf_len = 1, .bf_insns = &reject};
    struct ifreq request = {0}, actual = {0};
    strlcpy(request.ifr_name, usb, sizeof(request.ifr_name));
    unsigned dlt = 0;
    int error = 0;
    *step = "filter";
    if (ioctl(fd, BIOCSETF, &filter)) { error = errno; goto done; }
    *step = "attach";
    if (ioctl(fd, BIOCSETIF, &request)) { error = errno; goto done; }
    *step = "interface";
    if (ioctl(fd, BIOCGETIF, &actual)) { error = errno; goto done; }
    if (strncmp(actual.ifr_name, usb, IFNAMSIZ)) { error = ENXIO; goto done; }
    *step = "link type";
    if (ioctl(fd, BIOCGDLT, &dlt)) { error = errno; goto done; }
    if (dlt != DLT_EN10MB) { error = EPROTONOSUPPORT; goto done; }
    *step = "binding";
    error = CheckUSB(socketFD, usb, index);
    if (error) goto done;
    uint8_t frame[WTFrameSize];
    LeaseFrame(reply, broadcast, frame);
    *step = "write";
    ssize_t n = write(fd, frame, sizeof(frame));
    if (n != sizeof(frame)) error = n < 0 ? errno : EIO;
    else *step = "sent";

done:
    close(fd);
    return error;
}

static int SendUDP(int socketFD, const char *usb, unsigned index,
                   const uint8_t *reply, uint32_t address) {
    int error = CheckUSB(socketFD, usb, index);
    if (error) return error;
    struct sockaddr_in dest = {.sin_len = sizeof(dest), .sin_family = AF_INET,
        .sin_port = htons(68), .sin_addr.s_addr = address};
    ssize_t n = sendto(socketFD, reply, WT_REPLY_SIZE, 0, (struct sockaddr *)&dest, sizeof(dest));
    return n == WT_REPLY_SIZE ? 0 : (n < 0 ? errno : EIO);
}

WTLeaseDelivery WTDeliverLease(int socketFD, const char *usb, unsigned index,
                               const uint8_t reply[WT_REPLY_SIZE], bool renewal) {
    WTLeaseDelivery result = {.linkStep = "validation"};
    if (!ValidReply(reply) || (renewal && reply[242] != WTAck)) {
        result.error = EINVAL;
        return result;
    }
    result.linkStep = "binding";
    result.error = CheckUSB(socketFD, usb, index);
    if (result.error) return result;

    if (renewal) {
        result.renewalError = SendUDP(socketFD, usb, index, reply, inet_addr(WT_USB_CLIENT));
        if (!result.renewalError) {
            result.linkStep = "not needed";
            result.path = WTUDPClient;
            return result;
        }
        if (result.renewalError == ENXIO) {
            result.error = ENXIO;
            return result;
        }
    }

    bool broadcast = reply[242] == WTNak || (!renewal && (reply[10] & 0x80));
    result.linkError = SendFrame(socketFD, usb, index, reply, broadcast, &result.linkStep);
    if (!result.linkError) {
        result.path = broadcast ? WTEthernetBroadcast : WTEthernetClient;
        return result;
    }
    // ENXIO while opening the device means BPF is unavailable, not that
    // the USB interface changed. Revalidate the socket in SendUDP below.
    if (result.linkError == ENXIO && strcmp(result.linkStep, "open")) {
        result.error = ENXIO;
        return result;
    }

    // Some iOS builds restrict BPF. Both alternatives stay on the original
    // IP_BOUND_IF socket; the /30 broadcast has a connected subnet route.
    result.limitedError = SendUDP(socketFD, usb, index, reply, INADDR_BROADCAST);
    if (!result.limitedError) result.path = WTUDPLimited;
    else if (result.limitedError == ENXIO) result.error = ENXIO;
    else {
        result.subnetError = SendUDP(socketFD, usb, index, reply, inet_addr(WT_USB_BCAST));
        if (!result.subnetError) result.path = WTUDPSubnet;
        else result.error = result.subnetError;
    }
    return result;
}
