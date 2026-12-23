#import <Foundation/Foundation.h>

// Owned by WTUSBSharing. All operations and socket callbacks use its serial queue.
@interface WTDirectUSB : NSObject
@property(nonatomic, readonly) BOOL active;
@property(nonatomic, readonly) NSDictionary *diagnostics;
@property(nonatomic, readonly) NSString *stage;
- (instancetype)initWithQueue:(dispatch_queue_t)queue logger:(void (^)(NSString *))logger;
- (NSString *)startOnUSB:(NSString *)usb wifi:(NSString *)wifi;
- (NSString *)poll;
- (void)stop;
- (void)recoverIfNeeded;
@end
