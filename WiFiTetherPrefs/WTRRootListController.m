#import "WTRRootListController.h"

#import <CoreFoundation/CoreFoundation.h>
#import <Preferences/PSSpecifier.h>
#import <UIKit/UIKit.h>
#include <notify.h>

static NSString *const WTStatusPath = @"/var/mobile/Library/Preferences/com.mal.wifitether16.status.plist";
static NSString *const WTPackageVersion = @"0.2.2";
static const char *WTStatusNotification = "com.mal.wifitether16/StatusChanged";

static CFStringRef WTPreferencesDomain(void) {
    return CFSTR("com.mal.wifitether16");
}

static CFStringRef WTLegacyPreferencesDomain(void) {
    // Read the pre-0.2.2 domain once so existing users keep their enabled state.
    return CFSTR("com.matt.wifitether16");
}

@interface WTRHeaderView : UIView
@property(nonatomic, strong) UILabel *statusBadge;
- (void)updateWithState:(NSString *)state;
@end

@implementation WTRHeaderView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    UIImageView *iconView = [[UIImageView alloc] initWithFrame:CGRectZero];
    iconView.backgroundColor = [UIColor systemBlueColor];
    iconView.tintColor = [UIColor whiteColor];
    iconView.contentMode = UIViewContentModeCenter;
    iconView.layer.cornerRadius = 16.0;
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithPointSize:28.0
                                                         weight:UIImageSymbolWeightSemibold];
    iconView.image = [[UIImage systemImageNamed:@"personalhotspot"]
        imageWithConfiguration:configuration];
    iconView.tag = 100;
    [self addSubview:iconView];

    UILabel *titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    titleLabel.text = @"WiFi Tether 16";
    titleLabel.font = [UIFont systemFontOfSize:24.0 weight:UIFontWeightBold];
    titleLabel.textColor = [UIColor labelColor];
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.tag = 101;
    [self addSubview:titleLabel];

    UILabel *subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    subtitleLabel.text = @"Wi-Fi upstream for USB Personal Hotspot";
    subtitleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular];
    subtitleLabel.textColor = [UIColor secondaryLabelColor];
    subtitleLabel.textAlignment = NSTextAlignmentCenter;
    subtitleLabel.tag = 102;
    [self addSubview:subtitleLabel];

    UILabel *versionLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    versionLabel.text = [NSString stringWithFormat:@"v%@  •  Mal", WTPackageVersion];
    versionLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium];
    versionLabel.textColor = [UIColor tertiaryLabelColor];
    versionLabel.textAlignment = NSTextAlignmentCenter;
    versionLabel.tag = 103;
    [self addSubview:versionLabel];

    self.statusBadge = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusBadge.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
    self.statusBadge.textAlignment = NSTextAlignmentCenter;
    self.statusBadge.layer.cornerRadius = 10.0;
    self.statusBadge.layer.masksToBounds = YES;
    [self addSubview:self.statusBadge];
    [self updateWithState:@"Loading"];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    UIView *iconView = [self viewWithTag:100];
    iconView.frame = CGRectMake((width - 54.0) / 2.0, 16.0, 54.0, 54.0);
    [self viewWithTag:101].frame = CGRectMake(20.0, 76.0, width - 40.0, 30.0);
    [self viewWithTag:102].frame = CGRectMake(20.0, 106.0, width - 40.0, 20.0);
    [self viewWithTag:103].frame = CGRectMake(20.0, 127.0, width - 40.0, 17.0);

    CGSize badgeSize = [self.statusBadge sizeThatFits:CGSizeMake(width - 40.0, 24.0)];
    CGFloat badgeWidth = MIN(MAX(badgeSize.width + 20.0, 74.0), width - 40.0);
    self.statusBadge.frame = CGRectMake((width - badgeWidth) / 2.0, 149.0, badgeWidth, 21.0);
}

- (void)updateWithState:(NSString *)state {
    NSString *displayState = state.length ? state : @"Unavailable";
    UIColor *color = [UIColor secondaryLabelColor];
    if ([displayState hasPrefix:@"Active"]) {
        displayState = @"Active · Wi-Fi → USB";
        color = [UIColor systemGreenColor];
    } else if ([displayState hasPrefix:@"Ready"]) {
        displayState = @"Ready";
        color = [UIColor systemBlueColor];
    } else if ([displayState containsString:@"Error"] ||
               [displayState containsString:@"failed"] ||
               [displayState containsString:@"Failed"]) {
        color = [UIColor systemRedColor];
    } else if ([displayState hasPrefix:@"Waiting"] ||
               [displayState hasPrefix:@"Verifying"] ||
               [displayState hasPrefix:@"Starting"]) {
        color = [UIColor systemOrangeColor];
    }

    self.statusBadge.text = displayState;
    self.statusBadge.textColor = color;
    self.statusBadge.backgroundColor = [color colorWithAlphaComponent:0.13];
    [self setNeedsLayout];
}

@end

@interface WTRRootListController ()
@property(nonatomic, strong) NSTimer *statusTimer;
@property(nonatomic, strong) NSDictionary *latestStatus;
@property(nonatomic, strong) WTRHeaderView *tetherHeader;
@property(nonatomic) int statusNotificationToken;
@end

@implementation WTRRootListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"WiFi Tether 16";
    self.view.tintColor = [UIColor systemBlueColor];
    self.statusNotificationToken = NOTIFY_TOKEN_INVALID;

    self.tetherHeader = [[WTRHeaderView alloc]
        initWithFrame:CGRectMake(0.0, 0.0, CGRectGetWidth(self.view.bounds), 180.0)];
    self.tetherHeader.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.table.tableHeaderView = self.tetherHeader;

    __weak typeof(self) weakSelf = self;
    int token = NOTIFY_TOKEN_INVALID;
    uint32_t result = notify_register_dispatch(WTStatusNotification, &token,
                                                dispatch_get_main_queue(), ^(int notificationToken) {
        (void)notificationToken;
        [weakSelf refreshStatus];
    });
    if (result == NOTIFY_STATUS_OK) self.statusNotificationToken = token;
}

- (NSArray *)specifiers {
    if (!_specifiers) _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    return _specifiers;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshStatus];
    [self.statusTimer invalidate];
    self.statusTimer = [NSTimer scheduledTimerWithTimeInterval:2.0
                                                       target:self
                                                     selector:@selector(refreshStatus)
                                                     userInfo:nil
                                                      repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [self.statusTimer invalidate];
    self.statusTimer = nil;
    [super viewWillDisappear:animated];
}

- (void)dealloc {
    [self.statusTimer invalidate];
    if (self.statusNotificationToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(self.statusNotificationToken);
    }
}

- (NSDictionary *)status {
    if (!self.latestStatus) {
        self.latestStatus = [NSDictionary dictionaryWithContentsOfFile:WTStatusPath] ?: @{};
    }
    return self.latestStatus;
}

- (NSNumber *)enabledValue:(PSSpecifier *)specifier {
    (void)specifier;
    CFPreferencesSynchronize(WTPreferencesDomain(), kCFPreferencesCurrentUser,
                             kCFPreferencesAnyHost);
    CFPropertyListRef stored = CFPreferencesCopyValue(CFSTR("Enabled"),
                                                       WTPreferencesDomain(),
                                                       kCFPreferencesCurrentUser,
                                                       kCFPreferencesAnyHost);
    if (!stored) {
        CFPreferencesSynchronize(WTLegacyPreferencesDomain(), kCFPreferencesCurrentUser,
                                 kCFPreferencesAnyHost);
        stored = CFPreferencesCopyValue(CFSTR("Enabled"),
                                        WTLegacyPreferencesDomain(),
                                        kCFPreferencesCurrentUser,
                                        kCFPreferencesAnyHost);
        if (stored) {
            CFPreferencesSetValue(CFSTR("Enabled"), stored, WTPreferencesDomain(),
                                  kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
            CFPreferencesSynchronize(WTPreferencesDomain(), kCFPreferencesCurrentUser,
                                     kCFPreferencesAnyHost);
        }
    }
    id value = CFBridgingRelease(stored);
    return [value respondsToSelector:@selector(boolValue)] ? @([value boolValue]) : @NO;
}

- (void)setEnabledValue:(NSNumber *)value specifier:(PSSpecifier *)specifier {
    (void)specifier;
    NSNumber *enabled = @([value boolValue]);
    CFPreferencesSetValue(CFSTR("Enabled"), (__bridge CFPropertyListRef)enabled,
                          WTPreferencesDomain(), kCFPreferencesCurrentUser,
                          kCFPreferencesAnyHost);
    CFPreferencesSynchronize(WTPreferencesDomain(), kCFPreferencesCurrentUser,
                             kCFPreferencesAnyHost);
    notify_post("com.mal.wifitether16/Reload");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self refreshStatus]; });
}

- (NSString *)stateValue:(PSSpecifier *)specifier {
    (void)specifier;
    return [self status][@"State"] ?: @"Monitor unavailable";
}

- (NSString *)wifiValue:(PSSpecifier *)specifier {
    (void)specifier;
    NSDictionary *status = [self status];
    NSString *interface = status[@"UplinkInterface"] ?: @"—";
    NSString *address = status[@"UplinkAddress"] ?: @"—";
    return [interface isEqualToString:@"—"] ? @"Not connected" :
        [NSString stringWithFormat:@"%@ · %@", interface, address];
}

- (NSString *)usbValue:(PSSpecifier *)specifier {
    (void)specifier;
    NSDictionary *status = [self status];
    NSString *interface = status[@"DownstreamInterface"] ?: @"—";
    NSString *address = status[@"DownstreamAddress"] ?: @"—";
    return [interface isEqualToString:@"—"] ? @"Not detected" :
        [NSString stringWithFormat:@"%@ · %@", interface, address];
}

- (NSString *)routeValue:(PSSpecifier *)specifier {
    (void)specifier;
    NSString *interface = [self status][@"RouteInterface"] ?: @"—";
    return [interface isEqualToString:@"—"] ? @"Not active" :
        [NSString stringWithFormat:@"%@ · verified", interface];
}

- (NSString *)interceptValue:(PSSpecifier *)specifier {
    (void)specifier;
    return [self status][@"LastIntercept"] ?: @"No route change yet";
}

- (NSString *)messageValue:(PSSpecifier *)specifier {
    (void)specifier;
    NSDictionary *status = [self status];
    return status[@"LastError"] ?: status[@"Message"] ?: @"No status available";
}

- (NSString *)versionValue:(PSSpecifier *)specifier {
    (void)specifier;
    return WTPackageVersion;
}

- (NSString *)developerValue:(PSSpecifier *)specifier {
    (void)specifier;
    return @"Mal";
}

- (NSString *)compatibilityValue:(PSSpecifier *)specifier {
    (void)specifier;
    return @"iOS 16 · Dopamine";
}

- (NSString *)engineValue:(PSSpecifier *)specifier {
    (void)specifier;
    return @"Verified PacketFilter rewrite";
}

- (void)refreshStatus {
    self.latestStatus = [NSDictionary dictionaryWithContentsOfFile:WTStatusPath] ?: @{};
    [self.tetherHeader updateWithState:self.latestStatus[@"State"]];
    for (NSString *identifier in @[@"state", @"wifi", @"usb", @"route",
                                      @"intercept", @"message"]) {
        PSSpecifier *specifier = [self specifierForID:identifier];
        if (specifier) [self reloadSpecifier:specifier animated:NO];
    }
}

- (void)refreshNow {
    CFPreferencesSynchronize(WTPreferencesDomain(), kCFPreferencesCurrentUser,
                             kCFPreferencesAnyHost);
    notify_post("com.mal.wifitether16/Reload");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self refreshStatus]; });
}

- (void)copyDiagnostics {
    NSDictionary *status = [self status];
    NSArray<NSString *> *keys = @[@"State", @"UplinkInterface", @"UplinkAddress",
                                  @"DownstreamInterface", @"DownstreamAddress",
                                  @"RouteInterface", @"RuleCount", @"LastIntercept",
                                  @"Message", @"Timestamp"];
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObjects:
        @"WiFi Tether 16 diagnostics", [NSString stringWithFormat:@"Version: %@", WTPackageVersion],
        @"Device target: iOS 16 / Dopamine rootless", nil];
    for (NSString *key in keys) {
        id value = status[key];
        if (value) [lines addObject:[NSString stringWithFormat:@"%@: %@", key, value]];
    }
    [UIPasteboard generalPasteboard].string = [lines componentsJoinedByString:@"\n"];

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Diagnostics Copied"
                                                                    message:@"Live routing details were copied to the clipboard."
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Done"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
