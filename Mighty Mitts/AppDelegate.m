//
//  AppDelegate.m
//  Mighty Mitts
//
//  Created by Phillip Tennen on 10/03/2024.
//  Modified to identify each half from its Bluetooth descriptor.
//

#import "AppDelegate.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import <UserNotifications/UserNotifications.h>
#import <os/log.h>

#define BATTERY_SERVICE [CBUUID UUIDWithString:@"180F"]
#define BATTERY_LEVEL [CBUUID UUIDWithString:@"2A19"]
#define USER_DESCRIPTION [CBUUID UUIDWithString:@"2901"]

#define POLL_INTERVAL_SECONDS 60
#define LAST_KEYBOARD_KEY @"LastKeyboardIdentifier"
#define LEFT_LAST_SEEN_KEY @"LeftLastSeen"
#define RIGHT_LAST_SEEN_KEY @"RightLastSeen"
#define NOTIFY_KEY @"NotifyOnDisconnect"
#define DROP_NOTIFICATION @"disconnected"
#define NOTIFY_LOW_KEY @"NotifyOnLowBattery"
// The lowest threshold already warned about, so each one alerts once per discharge
#define LEFT_WARNED_KEY @"LeftWarnedAt"
#define RIGHT_WARNED_KEY @"RightWarnedAt"
#define UNKNOWN_LEVEL (-1)

#define GOOD_PERCENT 70
#define MEDIUM_PERCENT 40
#define LOW_PERCENT 20
#define VERY_LOW_PERCENT 10
// Readings wobble by a few percent, so a half has to climb well clear before it can warn again
#define RECHARGED_PERCENT 30

// How long a half has to stay away before it is worth an alert, and how long after the Mac wakes
// to ignore drops, since sleeping cuts the connection too.
#ifndef DROP_GRACE_SECONDS
#define DROP_GRACE_SECONDS 30
#endif

typedef NS_ENUM(NSInteger, HalfState) { HalfUnknown, HalfConnected, HalfGone };

@interface AppDelegate () <CBCentralManagerDelegate, CBPeripheralDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate>
@property (nonatomic, strong) NSStatusItem *menuIcon;
@property (nonatomic, strong) NSTimer *updateTimer;
@property (nonatomic, strong) CBCentralManager *bluetoothManager;
@property (nonatomic, strong) CBPeripheral *keyboard;
// ZMK describes the peripheral (left) half's level as "Peripheral 0". The central (right) half's
// level has no description. Both stay nil until the descriptors have been read.
@property (nonatomic, strong) CBCharacteristic *leftLevel;
@property (nonatomic, strong) CBCharacteristic *rightLevel;
@property int leftPercent;
@property int rightPercent;
@property (nonatomic, strong) NSDate *lastReading;
@property BOOL leftWasConnected;
@property BOOL rightWasConnected;
@property (nonatomic, strong) NSTimer *dropTimer;
@property (nonatomic, strong) NSTimer *wakeTimer;
@property BOOL macAsleep;
@property BOOL notificationsBlocked;
@end

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.menuIcon = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    self.menuIcon.menu = [[NSMenu alloc] init];
    self.menuIcon.menu.delegate = self;
    [self forgetReadings];

    [[NSUserDefaults standardUserDefaults] registerDefaults:@{NOTIFY_KEY: @YES, NOTIFY_LOW_KEY: @YES}];
    [UNUserNotificationCenter currentNotificationCenter].delegate = self;
    if ([self notifyEnabled] || [self notifyLowEnabled]) [self askToNotify];
    NSNotificationCenter *workspace = [NSWorkspace sharedWorkspace].notificationCenter;
    [workspace addObserver:self selector:@selector(macWillSleep) name:NSWorkspaceWillSleepNotification object:nil];
    [workspace addObserver:self selector:@selector(macDidWake) name:NSWorkspaceDidWakeNotification object:nil];

    self.bluetoothManager = [[CBCentralManager alloc] initWithDelegate:self queue:nil];

    __weak AppDelegate *weakSelf = self;
    self.updateTimer = [NSTimer timerWithTimeInterval:POLL_INTERVAL_SECONDS repeats:YES block:^(NSTimer *timer) {
        [weakSelf refresh];
    }];
    // Common modes, so the timer also runs while the menu is open
    [[NSRunLoop mainRunLoop] addTimer:self.updateTimer forMode:NSRunLoopCommonModes];
}

#pragma mark - Display

- (NSString *)shortTextForPercent:(int)percent {
    // ZMK reports 0 for the left half when it loses contact with it
    return percent > 0 ? [NSString stringWithFormat:@"%d%%", percent] : @"--";
}

- (void)updateTitle {
    NSString *left = [self shortTextForPercent:self.leftPercent], *right = [self shortTextForPercent:self.rightPercent];
    NSDictionary *plain = @{NSFontAttributeName: [NSFont menuBarFontOfSize:0], NSForegroundColorAttributeName: NSColor.labelColor};
    NSMutableAttributedString *title = [[NSMutableAttributedString alloc]
        initWithString:[NSString stringWithFormat:@"L %@  R %@", left, right] attributes:plain];
    [title addAttribute:NSForegroundColorAttributeName value:[self colorForPercent:self.leftPercent]
                  range:NSMakeRange(2, left.length)];
    [title addAttribute:NSForegroundColorAttributeName value:[self colorForPercent:self.rightPercent]
                  range:NSMakeRange(title.length - right.length, right.length)];
    self.menuIcon.button.attributedTitle = title;
}

- (NSColor *)colorForPercent:(int)percent {
    if (percent <= 0) return NSColor.labelColor;
    if (percent <= LOW_PERCENT) return NSColor.systemRedColor;
    if (percent <= MEDIUM_PERCENT) return NSColor.systemOrangeColor;
    if (percent <= GOOD_PERCENT) return NSColor.systemYellowColor;
    return NSColor.systemGreenColor;
}

- (void)forgetReadings {
    self.leftLevel = nil;
    self.rightLevel = nil;
    self.leftPercent = UNKNOWN_LEVEL;
    self.rightPercent = UNKNOWN_LEVEL;
    self.lastReading = nil;
    [self updateTitle];
}

- (NSString *)describeHalf:(NSString *)name state:(HalfState)state percent:(int)percent lastSeen:(NSDate *)lastSeen {
    if (state == HalfUnknown) return [NSString stringWithFormat:@"%@: Checking", name];
    if (state == HalfConnected) {
        if (percent <= 0) return [NSString stringWithFormat:@"%@: Connected", name];
        return [NSString stringWithFormat:@"%@: Connected, %d%%", name, percent];
    }
    if (!lastSeen) return [NSString stringWithFormat:@"%@: Not connected", name];
    return [NSString stringWithFormat:@"%@: Not connected, last seen %@", name, [self describeAge:lastSeen]];
}

- (NSString *)describeAge:(NSDate *)date {
    if (-date.timeIntervalSinceNow < 60) return @"just now";
    NSRelativeDateTimeFormatter *formatter = [[NSRelativeDateTimeFormatter alloc] init];
    return [formatter localizedStringForDate:date relativeToDate:[NSDate date]];
}

- (void)addInfo:(NSString *)text toMenu:(NSMenu *)menu {
    [menu addItemWithTitle:text action:nil keyEquivalent:@""].enabled = NO;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    [self checkNotificationsAllowed];

    if (self.bluetoothManager.state == CBManagerStateUnauthorized) {
        [self addInfo:@"Allow Bluetooth in System Settings > Privacy & Security" toMenu:menu];
    } else if (self.bluetoothManager.state != CBManagerStatePoweredOn) {
        [self addInfo:@"Bluetooth is off" toMenu:menu];
    } else if (!self.keyboard) {
        [self addInfo:@"No keyboard chosen" toMenu:menu];
    } else {
        [self addInfo:[self describeHalf:@"Left" state:[self leftState] percent:self.leftPercent
                                lastSeen:[self lastSeen:LEFT_LAST_SEEN_KEY]] toMenu:menu];
        [self addInfo:[self describeHalf:@"Right" state:[self rightState] percent:self.rightPercent
                                lastSeen:[self lastSeen:RIGHT_LAST_SEEN_KEY]] toMenu:menu];
        if (self.lastReading) {
            NSString *time = [NSDateFormatter localizedStringFromDate:self.lastReading
                                                            dateStyle:NSDateFormatterNoStyle
                                                            timeStyle:NSDateFormatterMediumStyle];
            [self addInfo:[@"Last reading: " stringByAppendingString:time] toMenu:menu];
        }
    }

    [menu addItem:[NSMenuItem separatorItem]];
    for (CBPeripheral *candidate in [self connectedKeyboards]) {
        NSMenuItem *item = [menu addItemWithTitle:candidate.name ?: @"Unnamed device"
                                           action:@selector(keyboardClicked:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = candidate;
        item.state = [candidate.identifier isEqual:self.keyboard.identifier] ? NSControlStateValueOn : NSControlStateValueOff;
    }
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *notify = [menu addItemWithTitle:@"Notify When a Half Disconnects"
                                         action:@selector(toggleNotify) keyEquivalent:@""];
    notify.target = self;
    notify.state = [self notifyEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    NSMenuItem *notifyLow = [menu addItemWithTitle:@"Notify When a Battery Is Low"
                                            action:@selector(toggleNotifyLow) keyEquivalent:@""];
    notifyLow.target = self;
    notifyLow.state = [self notifyLowEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    if (([self notifyEnabled] || [self notifyLowEnabled]) && self.notificationsBlocked) {
        [self addInfo:@"Allow it in System Settings > Notifications" toMenu:menu];
    }
    [menu addItemWithTitle:@"Refresh Now" action:@selector(refresh) keyEquivalent:@"r"].target = self;
    [menu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"].target = NSApp;
}

#pragma mark - Connected halves

- (BOOL)keyboardConnected {
    return self.keyboard.state == CBPeripheralStateConnected;
}

- (HalfState)rightState {
    return [self keyboardConnected] ? HalfConnected : HalfGone;
}

- (HalfState)leftState {
    // The left half is only visible through the right one
    if (![self keyboardConnected]) return HalfGone;
    if (self.leftPercent == UNKNOWN_LEVEL) return HalfUnknown;
    return self.leftPercent > 0 ? HalfConnected : HalfGone;
}

- (NSDate *)lastSeen:(NSString *)key {
    return [[NSUserDefaults standardUserDefaults] objectForKey:key];
}

- (void)markSeen:(NSString *)key {
    [[NSUserDefaults standardUserDefaults] setObject:[NSDate date] forKey:key];
}

// Call after anything that can change which halves are connected
- (void)updateHalves {
    HalfState left = [self leftState], right = [self rightState];
    BOOL dropped = (left == HalfGone && self.leftWasConnected) || (right == HalfGone && self.rightWasConnected);
    // A half that has just gone was here until now, so that counts as seen too
    if (left == HalfConnected || (left == HalfGone && self.leftWasConnected)) [self markSeen:LEFT_LAST_SEEN_KEY];
    if (right == HalfConnected || (right == HalfGone && self.rightWasConnected)) [self markSeen:RIGHT_LAST_SEEN_KEY];
    if (left != HalfUnknown) self.leftWasConnected = left == HalfConnected;
    self.rightWasConnected = right == HalfConnected;

    if (left == HalfConnected && right == HalfConnected) {
        [self cancelDropAlert];
        [self withdrawNotification:DROP_NOTIFICATION];
    } else if (dropped && !self.macAsleep && !self.dropTimer) {
        __weak AppDelegate *weakSelf = self;
        self.dropTimer = [NSTimer timerWithTimeInterval:DROP_GRACE_SECONDS repeats:NO block:^(NSTimer *timer) {
            [weakSelf dropTimerFired];
        }];
        [[NSRunLoop mainRunLoop] addTimer:self.dropTimer forMode:NSRunLoopCommonModes];
    }
}

- (void)cancelDropAlert {
    [self.dropTimer invalidate];
    self.dropTimer = nil;
}

// The connection ended for a reason that says nothing about the keyboard
- (void)forgetHalves {
    [self cancelDropAlert];
    self.leftWasConnected = NO;
    self.rightWasConnected = NO;
}

- (void)macWillSleep {
    self.macAsleep = YES;
    [self.wakeTimer invalidate];
    [self cancelDropAlert];
}

- (void)macDidWake {
    __weak AppDelegate *weakSelf = self;
    [self.wakeTimer invalidate];
    self.wakeTimer = [NSTimer timerWithTimeInterval:DROP_GRACE_SECONDS repeats:NO block:^(NSTimer *timer) {
        weakSelf.macAsleep = NO;
    }];
    [[NSRunLoop mainRunLoop] addTimer:self.wakeTimer forMode:NSRunLoopCommonModes];
}

#pragma mark - Notifications

- (BOOL)notifyEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:NOTIFY_KEY];
}

- (void)toggleNotify {
    BOOL enabled = ![self notifyEnabled];
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:NOTIFY_KEY];
    if (enabled) [self askToNotify];
}

- (BOOL)notifyLowEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:NOTIFY_LOW_KEY];
}

- (void)toggleNotifyLow {
    BOOL enabled = ![self notifyLowEnabled];
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:NOTIFY_LOW_KEY];
    if (enabled) [self askToNotify];
}

- (void)checkBattery:(int)percent ofHalf:(NSString *)name warnedKey:(NSString *)key {
    if (percent <= 0) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *identifier = [@"low-" stringByAppendingString:name];
    if (percent >= RECHARGED_PERCENT) {
        if (![defaults objectForKey:key]) return;
        [defaults removeObjectForKey:key];
        [self withdrawNotification:identifier];
        return;
    }
    if (percent > LOW_PERCENT || ![self notifyLowEnabled]) return;
    NSInteger threshold = percent <= VERY_LOW_PERCENT ? VERY_LOW_PERCENT : LOW_PERCENT;
    NSInteger warned = [defaults integerForKey:key]; // 0 when it hasn't warned
    if (warned && warned <= threshold) return;
    [defaults setInteger:threshold forKey:key];
    [self notifyTitle:[NSString stringWithFormat:@"%@ half at %d%%", name, percent]
                 body:threshold == VERY_LOW_PERCENT ? @"Charge it now." : @"Charge it soon." identifier:identifier];
}

- (void)askToNotify {
    [[UNUserNotificationCenter currentNotificationCenter]
        requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                      completionHandler:^(BOOL granted, NSError *error) {
        os_log(OS_LOG_DEFAULT, "Notifications allowed: %{public}d %{public}@", granted, error);
        dispatch_async(dispatch_get_main_queue(), ^{ self.notificationsBlocked = !granted; });
    }];
}

// The answer arrives too late for the menu being opened, so a change in System Settings shows the next time
- (void)checkNotificationsAllowed {
    [[UNUserNotificationCenter currentNotificationCenter]
        getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        BOOL blocked = settings.authorizationStatus == UNAuthorizationStatusDenied;
        dispatch_async(dispatch_get_main_queue(), ^{ self.notificationsBlocked = blocked; });
    }];
}

- (void)dropTimerFired {
    self.dropTimer = nil;
    if (![self notifyEnabled]) return;
    if ([self rightState] == HalfGone) {
        [self notifyTitle:@"Keyboard disconnected"
                     body:@"The right half may be asleep, switched off or out of range. The left half connects through it."
               identifier:DROP_NOTIFICATION];
    } else if ([self leftState] == HalfGone) {
        [self notifyTitle:@"Left half disconnected" body:@"It may be asleep, switched off or out of range."
               identifier:DROP_NOTIFICATION];
    }
}

- (void)notifyTitle:(NSString *)title body:(NSString *)body identifier:(NSString *)identifier {
    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = title;
    content.body = body;
    content.sound = [UNNotificationSound defaultSound];
    UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:identifier content:content trigger:nil];
    [[UNUserNotificationCenter currentNotificationCenter] addNotificationRequest:request withCompletionHandler:^(NSError *error) {
        os_log(OS_LOG_DEFAULT, "Notified: %{public}@ %{public}@", title, error);
    }];
}

- (void)withdrawNotification:(NSString *)identifier {
    [[UNUserNotificationCenter currentNotificationCenter] removeDeliveredNotificationsWithIdentifiers:@[identifier]];
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound);
}

#pragma mark - Choosing a keyboard

- (NSArray<CBPeripheral *> *)connectedKeyboards {
    if (self.bluetoothManager.state != CBManagerStatePoweredOn) return @[];
    return [self.bluetoothManager retrieveConnectedPeripheralsWithServices:@[BATTERY_SERVICE]];
}

- (void)keyboardClicked:(NSMenuItem *)sender {
    [self selectKeyboard:sender.representedObject];
}

- (void)selectKeyboard:(CBPeripheral *)keyboard {
    if (self.keyboard && ![self.keyboard.identifier isEqual:keyboard.identifier]) {
        [self.bluetoothManager cancelPeripheralConnection:self.keyboard];
    }
    [self forgetReadings];
    [self forgetHalves];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (![[defaults stringForKey:LAST_KEYBOARD_KEY] isEqual:keyboard.identifier.UUIDString]) {
        [defaults removeObjectForKey:LEFT_LAST_SEEN_KEY];
        [defaults removeObjectForKey:RIGHT_LAST_SEEN_KEY];
        [defaults removeObjectForKey:LEFT_WARNED_KEY];
        [defaults removeObjectForKey:RIGHT_WARNED_KEY];
    }
    self.keyboard = keyboard;
    keyboard.delegate = self;
    [defaults setObject:keyboard.identifier.UUIDString forKey:LAST_KEYBOARD_KEY];
    os_log(OS_LOG_DEFAULT, "Selected keyboard %{public}@", keyboard.name);
    // The Mac is already connected, but each app needs its own connection to read values.
    // This request does not time out, so it also covers a keyboard that is asleep.
    [self.bluetoothManager connectPeripheral:keyboard options:nil];
}

- (void)selectKeyboardAutomatically {
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:LAST_KEYBOARD_KEY];
    NSUUID *identifier = saved ? [[NSUUID alloc] initWithUUIDString:saved] : nil;
    if (identifier) {
        CBPeripheral *known = [self.bluetoothManager retrievePeripheralsWithIdentifiers:@[identifier]].firstObject;
        if (known) {
            [self selectKeyboard:known];
            return;
        }
    }
    NSArray<CBPeripheral *> *connected = [self connectedKeyboards];
    if (connected.count == 1) [self selectKeyboard:connected.firstObject];
}

#pragma mark - Reading

- (void)refresh {
    if (self.bluetoothManager.state != CBManagerStatePoweredOn) return;
    if (!self.keyboard) {
        [self selectKeyboardAutomatically];
    } else if (self.keyboard.state == CBPeripheralStateDisconnected) {
        [self.bluetoothManager connectPeripheral:self.keyboard options:nil];
    } else if (self.keyboard.state == CBPeripheralStateConnected) {
        if (self.leftLevel && self.rightLevel) {
            [self.keyboard readValueForCharacteristic:self.leftLevel];
            [self.keyboard readValueForCharacteristic:self.rightLevel];
        } else {
            [self.keyboard discoverServices:@[BATTERY_SERVICE]];
        }
    }
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    os_log(OS_LOG_DEFAULT, "Bluetooth state %{public}ld", (long)central.state);
    if (central.state == CBManagerStatePoweredOn) {
        [self selectKeyboardAutomatically];
    } else {
        self.keyboard = nil;
        [self forgetReadings];
        [self forgetHalves];
    }
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    if (peripheral != self.keyboard) return;
    [self forgetReadings];
    [self updateHalves];
    [self refresh];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if (peripheral != self.keyboard) return;
    os_log(OS_LOG_DEFAULT, "Keyboard disconnected");
    [self forgetReadings];
    [self updateHalves];
    [central connectPeripheral:peripheral options:nil];
}

- (void)peripheral:(CBPeripheral *)peripheral didModifyServices:(NSArray<CBService *> *)invalidatedServices {
    [self forgetReadings];
    [self refresh];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (error) os_log_error(OS_LOG_DEFAULT, "Finding services failed: %{public}@", error);
    for (CBService *service in peripheral.services) {
        if ([service.UUID isEqual:BATTERY_SERVICE]) {
            [peripheral discoverCharacteristics:@[BATTERY_LEVEL] forService:service];
        }
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    if (error) os_log_error(OS_LOG_DEFAULT, "Finding battery levels failed: %{public}@", error);
    for (CBCharacteristic *level in service.characteristics) {
        if ([level.UUID isEqual:BATTERY_LEVEL]) [peripheral discoverDescriptorsForCharacteristic:level];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverDescriptorsForCharacteristic:(CBCharacteristic *)level error:(NSError *)error {
    if (error) {
        // Without descriptors the half is unknown. Show no reading rather than guess.
        os_log_error(OS_LOG_DEFAULT, "Finding descriptors failed: %{public}@", error);
        return;
    }
    for (CBDescriptor *descriptor in level.descriptors) {
        if ([descriptor.UUID isEqual:USER_DESCRIPTION]) {
            [peripheral readValueForDescriptor:descriptor];
            return;
        }
    }
    os_log(OS_LOG_DEFAULT, "Right half: level with no description");
    self.rightLevel = level;
    [self startReading:level from:peripheral];
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForDescriptor:(CBDescriptor *)descriptor error:(NSError *)error {
    NSString *text = [descriptor.value isKindOfClass:[NSString class]] ? descriptor.value : nil;
    if (error || ![text hasPrefix:@"Peripheral 0"]) {
        os_log_error(OS_LOG_DEFAULT, "Unexpected description %{public}@ %{public}@", descriptor.value, error);
        return;
    }
    os_log(OS_LOG_DEFAULT, "Left half: level described as %{public}@", text);
    self.leftLevel = descriptor.characteristic;
    [self startReading:self.leftLevel from:peripheral];
}

- (void)startReading:(CBCharacteristic *)level from:(CBPeripheral *)peripheral {
    [peripheral readValueForCharacteristic:level];
    [peripheral setNotifyValue:YES forCharacteristic:level];
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)level error:(NSError *)error {
    if (error || level.value.length < 1) {
        os_log_error(OS_LOG_DEFAULT, "Reading a level failed: %{public}@", error);
        return;
    }
    int percent = ((const uint8_t *)level.value.bytes)[0];
    if (level == self.leftLevel) {
        self.leftPercent = percent;
        [self checkBattery:percent ofHalf:@"Left" warnedKey:LEFT_WARNED_KEY];
    } else if (level == self.rightLevel) {
        self.rightPercent = percent;
        [self checkBattery:percent ofHalf:@"Right" warnedKey:RIGHT_WARNED_KEY];
    } else {
        return;
    }
    os_log(OS_LOG_DEFAULT, "%{public}s battery %{public}d%%", level == self.leftLevel ? "Left" : "Right", percent);
    self.lastReading = [NSDate date];
    [self updateTitle];
    [self updateHalves];
}

@end
