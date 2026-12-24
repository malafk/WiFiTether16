#pragma once
#import <Foundation/Foundation.h>
#include <mach/mach.h>
#include <mach/mig.h>
#include <mach/mig_errors.h>
#include <mach/ndr.h>
#include <stddef.h>

typedef struct {
    mach_msg_header_t header;
    NDR_record_t ndr;
    uint32_t offset;
    uint32_t count;
    char name[256];
} WTUSBConfigurationRequest;

typedef struct {
    mach_msg_header_t header;
    NDR_record_t ndr;
    kern_return_t returnCode;
    int32_t status;
} WTUSBConfigurationReply;

static inline BOOL WTValidUSBConfigurationReply(const WTUSBConfigurationReply *reply,
                                                mach_msg_id_t requestID) {
    return reply->header.msgh_remote_port == MACH_PORT_NULL &&
           !(reply->header.msgh_bits & MACH_MSGH_BITS_COMPLEX) &&
           reply->header.msgh_id == requestID + 100 &&
           reply->header.msgh_size == sizeof(*reply) &&
           reply->returnCode == KERN_SUCCESS && reply->status != 0;
}

_Static_assert(offsetof(WTUSBConfigurationRequest, name) == 40, "USBDeviceConfig request ABI");
_Static_assert(sizeof(WTUSBConfigurationReply) == 40, "USBDeviceConfig reply ABI");

// Borrow the calling thread's MIG reply port, exactly as a generated client
// does. An ordinary receive right caused EXC_GUARD/SEND_INVALID_REPLY on iOS 17.
// Keep the entire exchange synchronous on this thread. The caller owns service.
static inline NSString *WTUSBConfigurationCall(mach_port_t service, BOOL add, mach_msg_timeout_t timeout) {
    if (!MACH_PORT_VALID(service)) return @"USBDeviceConfig service port unavailable.";
    union {
        WTUSBConfigurationRequest request;
        WTUSBConfigurationReply reply;
        unsigned char storage[512];
    } msg = {0};
    static const char name[] = "AppleUSBEthernet";
    memcpy(msg.request.name, name, sizeof(name));
    msg.request.count = sizeof(name);
    msg.request.ndr = NDR_record;
    mach_msg_size_t size = offsetof(WTUSBConfigurationRequest, name) + ((sizeof(name) + 3) & ~3u);
    mach_msg_id_t requestID = add ? 30050 : 30051;
    mach_port_t reply = mig_get_reply_port();
    if (!MACH_PORT_VALID(reply)) return @"USBDeviceConfig MIG reply port unavailable.";
    msg.request.header = (mach_msg_header_t){
        .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE),
        .msgh_size = size, .msgh_remote_port = service, .msgh_local_port = reply, .msgh_id = requestID
    };
    mach_msg_return_t result = mach_msg(&msg.request.header,
        MACH_SEND_MSG | MACH_RCV_MSG | MACH_SEND_TIMEOUT | MACH_RCV_TIMEOUT,
        size, sizeof(msg), reply, timeout, MACH_PORT_NULL);
    if (result != MACH_MSG_SUCCESS) {
        // A late response must never be delivered to the thread's next RPC.
        mig_dealloc_reply_port(reply);
        return [NSString stringWithFormat:@"USBDeviceConfig %d transport error 0x%x", requestID, result];
    }
    if ((msg.reply.header.msgh_bits & MACH_MSGH_BITS_COMPLEX) ||
        msg.reply.header.msgh_remote_port != MACH_PORT_NULL ||
        msg.reply.header.msgh_id != requestID + 100 ||
        (msg.reply.header.msgh_size != sizeof(WTUSBConfigurationReply) &&
         msg.reply.header.msgh_size != sizeof(mig_reply_error_t))) {
        mach_msg_destroy(&msg.reply.header);
        mig_dealloc_reply_port(reply);
        return @"USBDeviceConfig returned an unexpected reply.";
    }
    mig_put_reply_port(reply);
    if (msg.reply.returnCode != KERN_SUCCESS)
        return [NSString stringWithFormat:@"USBDeviceConfig %d MIG error 0x%x", requestID, msg.reply.returnCode];
    if (!WTValidUSBConfigurationReply(&msg.reply, requestID))
        return [NSString stringWithFormat:@"USBDeviceConfig %d declined (size %u)", requestID,
                msg.reply.header.msgh_size];
    return nil;
}
