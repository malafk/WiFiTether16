#import <Foundation/Foundation.h>

#if __has_include(<xpc/xpc.h>)
#include <xpc/xpc.h>
#else
#include "XPCMinimal.h"
#endif
#include <net/if.h>
#include <string.h>

#import "WTUSBConfiguration.h"

// Only a definitive refusal to start the service qualifies. Never fall back on
// a timeout: iOS may already be creating its own bridge.
static inline BOOL WTDirectCandidate(uint64_t command, xpc_object_t reply) {
    return command == 1001 && reply && xpc_get_type(reply) == XPC_TYPE_DICTIONARY &&
           xpc_dictionary_get_uint64(reply, "response") == 2000;
}

static inline xpc_object_t WTCreateUSBStartParameters(NSString *usb, NSString *wifi) {
    if (!usb.length || !wifi.length || [usb isEqualToString:wifi] ||
        usb.length >= IFNAMSIZ || wifi.length >= IFNAMSIZ ||
        [usb lengthOfBytesUsingEncoding:NSUTF8StringEncoding] != usb.length ||
        [wifi lengthOfBytesUsingEncoding:NSUTF8StringEncoding] != wifi.length) return NULL;
    xpc_object_t request = xpc_dictionary_create(NULL, NULL, 0);
    xpc_object_t interface = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_uint64(interface, "deviceType", 5);
    xpc_dictionary_set_string(interface, "interfaceName", usb.UTF8String);
    xpc_dictionary_set_uint64(interface, "natType", 500);
    xpc_dictionary_set_value(request, "interfaceParam", interface);
#if !OS_OBJECT_USE_OBJC
    xpc_release(interface);
#endif
    xpc_dictionary_set_uint64(request, "opMode", 201);
    xpc_dictionary_set_uint64(request, "bridgeType", 302);
    xpc_dictionary_set_string(request, "extName", wifi.UTF8String);
    return request;
}
