#pragma once
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <arpa/inet.h>

// One private /30 on the directly attached USB cable. No relay or LAN clients.
#define WT_USB_GATEWAY "172.20.10.17"
#define WT_USB_CLIENT  "172.20.10.18"
#define WT_USB_MASK    "255.255.255.252"
#define WT_USB_BCAST   "172.20.10.19"
#define WT_LEASE_SECONDS 120
#define WT_REPLY_SIZE 300

enum { WTOffer = 2, WTAck = 5, WTNak = 6 };

static inline uint8_t WTLeaseReply(const uint8_t *packet, size_t length, uint32_t dns,
                                   uint8_t out[WT_REPLY_SIZE]) {
    static const uint8_t cookie[] = {99, 130, 83, 99};
    static const uint8_t zero[6] = {0};
    if (!packet || length < 244 || !dns || packet[0] != 1 || packet[1] != 1 ||
        packet[2] != 6 || packet[3] || memcmp(packet + 24, zero, 4) ||
        (packet[28] & 1) || !memcmp(packet + 28, zero, 6) ||
        memcmp(packet + 236, cookie, 4)) return 0;

    const uint32_t gateway = inet_addr(WT_USB_GATEWAY), client = inet_addr(WT_USB_CLIENT);
    uint32_t requested = 0, server = 0, current = 0;
    memcpy(&current, packet + 12, 4);
    uint8_t kind = 0;
    int ended = 0;
    for (size_t i = 240; i < length;) {
        uint8_t key = packet[i++];
        if (key == 255) { ended = 1; break; }
        if (!key) continue;
        if (i >= length) return 0;
        uint8_t n = packet[i++];
        if (n > length - i) return 0;
        if (key == 53) {
            if (kind || n != 1 || (packet[i] != 1 && packet[i] != 3)) return 0;
            kind = packet[i];
        } else if (key == 54 || key == 50) {
            uint32_t *value = key == 54 ? &server : &requested;
            if (n != 4 || *value) return 0;
            memcpy(value, packet + i, 4);
            if (!*value) return 0;
        }
        i += n;
    }
    if (!ended || !kind || (server && server != gateway)) return 0;
    if (kind == 3 && ((!requested && !current) || (requested && current))) return 0;
    uint8_t type = kind == 1 ? WTOffer : (requested ?: current) == client ? WTAck : WTNak;

    memset(out, 0, WT_REPLY_SIZE);
    out[0] = 2; out[1] = 1; out[2] = 6;
    memcpy(out + 4, packet + 4, 4);     // transaction ID
    memcpy(out + 10, packet + 10, 2);   // flags
    memcpy(out + 28, packet + 28, 6);   // hardware address, never logged
    memcpy(out + 236, cookie, 4);
    uint8_t *p = out + 240;
    *p++ = 53; *p++ = 1; *p++ = type;
    *p++ = 54; *p++ = 4; memcpy(p, &gateway, 4); p += 4;
    if (type != WTNak) {
        memcpy(out + 16, &client, 4);
        uint32_t mask = inet_addr(WT_USB_MASK), lease = htonl(WT_LEASE_SECONDS);
        *p++ = 51; *p++ = 4; memcpy(p, &lease, 4); p += 4;
        *p++ = 1;  *p++ = 4; memcpy(p, &mask, 4); p += 4;
        *p++ = 3;  *p++ = 4; memcpy(p, &gateway, 4); p += 4;
        *p++ = 6;  *p++ = 4; memcpy(p, &dns, 4); p += 4;
    }
    *p = 255;
    return type;
}
