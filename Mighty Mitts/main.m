//
//  main.m
//  Mighty Mitts
//
//  Created by Phillip Tennen on 10/03/2024.
//

#import <Cocoa/Cocoa.h>
#import "AppDelegate.h"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // NSApplication does not retain its delegate, so keep a reference for the life of the app
        static AppDelegate *delegate;
        delegate = [[AppDelegate alloc] init];
        [NSApplication sharedApplication].delegate = delegate;
        [NSApp run];
    }
    return 0;
}
