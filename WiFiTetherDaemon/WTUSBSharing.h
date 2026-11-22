#import <Foundation/Foundation.h>

@interface WTUSBSharing : NSObject
@property(nonatomic, readonly) NSDictionary *diagnostics;
@property(nonatomic, readonly) BOOL ownsSession;
- (instancetype)initWithQueue:(dispatch_queue_t)queue logger:(void (^)(NSString *))logger;
- (void)updateWithWiFi:(NSString *)wifi bridgePresent:(BOOL)bridgePresent;
- (void)stop;
@end
