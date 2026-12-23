#import "../WiFiTetherDaemon/WTUSBProtocol.h"

static void Require(BOOL condition, NSString *message) {
    if (!condition) {
        NSLog(@"FAIL %@", message);
        exit(1);
    }
}

int main(void) {
    @autoreleasepool {
        xpc_object_t request = WTCreateUSBStartParameters(@"en5", @"en0");
        xpc_object_t interface = xpc_dictionary_get_value(request, "interfaceParam");
        Require(strcmp(xpc_dictionary_get_string(interface, "interfaceName"), "en5") == 0,
                @"The USB interface must be the downstream.");
        Require(strcmp(xpc_dictionary_get_string(request, "extName"), "en0") == 0,
                @"The detected Wi-Fi interface must be the upstream.");
        Require(xpc_dictionary_get_uint64(interface, "deviceType") == 5 &&
                xpc_dictionary_get_uint64(interface, "natType") == 500 &&
                xpc_dictionary_get_uint64(request, "opMode") == 201 &&
                xpc_dictionary_get_uint64(request, "bridgeType") == 302,
                @"USB protocol modes must match Apple's plugin.");
        Require(WTCreateUSBStartParameters(@"en0", @"en0") == NULL, @"Reject the same interface.");
        Require(WTCreateUSBStartParameters(@"", @"en0") == NULL, @"Reject an empty USB name.");
        Require(WTCreateUSBStartParameters(@"en5", nil) == NULL, @"Reject missing Wi-Fi.");
        Require(WTCreateUSBStartParameters(@"en5", @"abcdefghijklmnop") == NULL, @"Reject long names.");

        WTUSBConfigurationReply reply = {0};
        reply.header.msgh_id = 30150;
        reply.header.msgh_size = sizeof(reply);
        reply.status = 1;
        Require(WTValidUSBConfigurationReply(&reply, 30050), @"Accept a successful add reply.");
        reply.header.msgh_id = 30151;
        Require(!WTValidUSBConfigurationReply(&reply, 30050), @"Reject a mismatched reply ID.");
        Require(WTValidUSBConfigurationReply(&reply, 30051), @"Accept a successful removal reply.");
        reply.header.msgh_size = 36;
        Require(!WTValidUSBConfigurationReply(&reply, 30051), @"Reject a missing operation result.");
        reply.header.msgh_size = sizeof(reply);
        reply.status = 0;
        Require(!WTValidUSBConfigurationReply(&reply, 30051), @"Reject a failed operation.");
        reply.status = 1;
        reply.returnCode = KERN_FAILURE;
        Require(!WTValidUSBConfigurationReply(&reply, 30051), @"Reject a MIG error.");
        reply.returnCode = KERN_SUCCESS;
        reply.header.msgh_bits = MACH_MSGH_BITS_COMPLEX;
        Require(!WTValidUSBConfigurationReply(&reply, 30051), @"Reject unexpected descriptors.");
        xpc_object_t refused = xpc_dictionary_create(NULL, NULL, 0);
        xpc_dictionary_set_uint64(refused, "response", 2000);
        Require(WTDirectCandidate(1001, refused), @"Issue #2 start rejection");
        Require(!WTDirectCandidate(1000, refused), @"No fallback on registration failure");
        Require(!WTDirectCandidate(1008, refused), @"No fallback after host registration");
        Require(!WTDirectCandidate(1001, NULL), @"No fallback on timeout");
        xpc_dictionary_set_uint64(refused, "response", 2001);
        Require(!WTDirectCandidate(1001, refused), @"Never race an accepted service");
        NSLog(@"Passed 19 USB request and reply checks.");
    }
}
