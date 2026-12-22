//
//  AppDelegate.m
//  Mighty Mitts
//
//  Created by Phillip Tennen on 10/03/2024.
//  Modified to identify each half from its Bluetooth descriptor.
//

#import "AppDelegate.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import <os/log.h>

#define BATTERY_SERVICE [CBUUID UUIDWithString:@"180F"]
#define BATTERY_LEVEL [CBUUID UUIDWithString:@"2A19"]
#define USER_DESCRIPTION [CBUUID UUIDWithString:@"2901"]

#define POLL_INTERVAL_SECONDS 60
#define LAST_KEYBOARD_KEY @"LastKeyboardIdentifier"
#define UNKNOWN_LEVEL (-1)

@interface AppDelegate () <CBCentralManagerDelegate, CBPeripheralDelegate, NSMenuDelegate>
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
@end

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.menuIcon = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    self.menuIcon.menu = [[NSMenu alloc] init];
    self.menuIcon.menu.delegate = self;
    [self forgetReadings];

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
    self.menuIcon.button.title = [NSString stringWithFormat:@"L %@  R %@",
                                  [self shortTextForPercent:self.leftPercent],
                                  [self shortTextForPercent:self.rightPercent]];
}

- (void)forgetReadings {
    self.leftLevel = nil;
    self.rightLevel = nil;
    self.leftPercent = UNKNOWN_LEVEL;
    self.rightPercent = UNKNOWN_LEVEL;
    self.lastReading = nil;
    [self updateTitle];
}

- (NSString *)describeHalf:(NSString *)name percent:(int)percent {
    if (percent == UNKNOWN_LEVEL) return [NSString stringWithFormat:@"%@: no reading yet", name];
    if (percent == 0) return [NSString stringWithFormat:@"%@: asleep, off or disconnected", name];
    return [NSString stringWithFormat:@"%@: %d%%", name, percent];
}

- (void)addInfo:(NSString *)text toMenu:(NSMenu *)menu {
    [menu addItemWithTitle:text action:nil keyEquivalent:@""].enabled = NO;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];

    if (self.bluetoothManager.state == CBManagerStateUnauthorized) {
        [self addInfo:@"Allow Bluetooth in System Settings > Privacy & Security" toMenu:menu];
    } else if (self.bluetoothManager.state != CBManagerStatePoweredOn) {
        [self addInfo:@"Bluetooth is off" toMenu:menu];
    } else if (self.keyboard && self.keyboard.state != CBPeripheralStateConnected) {
        [self addInfo:@"Waiting for the keyboard" toMenu:menu];
    } else {
        [self addInfo:[self describeHalf:@"Left" percent:self.leftPercent] toMenu:menu];
        [self addInfo:[self describeHalf:@"Right" percent:self.rightPercent] toMenu:menu];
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
    [menu addItemWithTitle:@"Refresh Now" action:@selector(refresh) keyEquivalent:@"r"].target = self;
    [menu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"].target = NSApp;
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
    self.keyboard = keyboard;
    keyboard.delegate = self;
    [[NSUserDefaults standardUserDefaults] setObject:keyboard.identifier.UUIDString forKey:LAST_KEYBOARD_KEY];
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
    }
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    if (peripheral != self.keyboard) return;
    [self forgetReadings];
    [self refresh];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if (peripheral != self.keyboard) return;
    os_log(OS_LOG_DEFAULT, "Keyboard disconnected");
    [self forgetReadings];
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
    } else if (level == self.rightLevel) {
        self.rightPercent = percent;
    } else {
        return;
    }
    os_log(OS_LOG_DEFAULT, "%{public}s battery %{public}d%%", level == self.leftLevel ? "Left" : "Right", percent);
    self.lastReading = [NSDate date];
    [self updateTitle];
}

@end
