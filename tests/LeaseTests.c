#include "../WiFiTetherDaemon/WTLease.h"
#include <assert.h>
#include <stdio.h>

static uint32_t word(const uint8_t *p) {
    uint32_t value;
    memcpy(&value, p, 4);
    return value;
}

int main(void) {
    uint8_t packet[300] = {1, 1, 6, 0, 12, 34, 56, 78, [28] = 2,
                           [236] = 99, 130, 83, 99, 53, 1, 1, 255};
    uint8_t reply[WT_REPLY_SIZE];
    uint32_t dns = inet_addr("192.0.2.53"), ip = inet_addr(WT_USB_CLIENT);
    for (size_t n = 0; n < 244; n++) assert(!WTLeaseReply(packet, n, dns, reply));
    assert(WTLeaseReply(packet, sizeof(packet), dns, reply) == WTOffer);
    assert(reply[0] == 2 && word(reply + 4) == word(packet + 4));
    assert(word(reply + 16) == ip && !memcmp(reply + 28, packet + 28, 6));
    assert(reply[242] == WTOffer && word(reply + 245) == inet_addr(WT_USB_GATEWAY));
    assert(ntohl(word(reply + 251)) == WT_LEASE_SECONDS);
    assert(word(reply + 257) == inet_addr(WT_USB_MASK));
    assert(word(reply + 263) == inet_addr(WT_USB_GATEWAY));
    assert(word(reply + 269) == dns && reply[273] == 255);
    assert(!WTLeaseReply(packet, 244, 0, reply));

    packet[242] = 3;
    assert(!WTLeaseReply(packet, 244, dns, reply));
    memcpy(packet + 12, &ip, 4);
    assert(WTLeaseReply(packet, 244, dns, reply) == WTAck); // renewal
    memset(packet + 12, 0, 4);
    uint8_t options[] = {50, 4, 172, 20, 10, 18, 54, 4, 172, 20, 10, 17, 255};
    memcpy(packet + 243, options, sizeof(options));
    assert(WTLeaseReply(packet, sizeof(packet), dns, reply) == WTAck);
    assert(reply[242] == WTAck && word(reply + 16) == ip);
    packet[248] = 2;
    assert(WTLeaseReply(packet, sizeof(packet), dns, reply) == WTNak); // stale Apple lease
    assert(!word(reply + 16) && reply[249] == 255);
    packet[254] = 1;
    assert(!WTLeaseReply(packet, sizeof(packet), dns, reply)); // different DHCP server
    packet[254] = 17;
    packet[24] = 1;
    assert(!WTLeaseReply(packet, sizeof(packet), dns, reply)); // relay
    packet[24] = 0;
    packet[244] = 250;
    assert(!WTLeaseReply(packet, sizeof(packet), dns, reply));
    packet[244] = 4;
    for (size_t i = 0; i < sizeof(packet); ++i) {
        uint8_t saved = packet[i];
        for (unsigned int x = 0; x <= 255; ++x) {
            packet[i] = x;
            WTLeaseReply(packet, sizeof(packet), dns, reply);
        }
        packet[i] = saved;
    }
    puts("Passed USB DHCP offer, ACK, renewal, NAK, malformed and truncated packet checks.");
}
