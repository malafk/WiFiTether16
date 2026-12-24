#import <Foundation/Foundation.h>

@interface WTUSBSharing : NSObject
@property(nonatomic, readonly) NSDictionary *diagnostics;
@property(nonatomic, readonly) BOOL ownsSession;
@property(nonatomic, readonly) BOOL directActive;
@property(nonatomic, readonly) NSString *directInterface;
- (void)recoverIfNeeded;
- (instancetype)initWithQueue:(dispatch_queue_t)queue logger:(void (^)(NSString *))logger;
- (void)updateWithWiFi:(NSString *)wifi bridgePresent:(BOOL)bridgePresent;
- (void)stop;
- (void)resetInterruptedRequest;
@end
