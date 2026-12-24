#pragma once
#include "WTLease.h"
#include <stdbool.h>

// Only for the server's own fixed-size, single-client USB lease replies.
// No host identity or packet data goes into the diagnostic record.
typedef enum {
    WTDeliveryFailed, WTEthernetBroadcast, WTEthernetClient,
    WTUDPClient, WTUDPLimited, WTUDPSubnet
} WTDeliveryPath;

typedef struct {
    WTDeliveryPath path;
    const char *linkStep;
    int linkError;
    int limitedError;
    int subnetError;
    int renewalError;
    int error;
} WTLeaseDelivery;

WTLeaseDelivery WTDeliverLease(int socketFD, const char *usb, unsigned index,
                               const uint8_t reply[WT_REPLY_SIZE], bool renewal);

const char *WTDeliveryName(WTDeliveryPath path);
