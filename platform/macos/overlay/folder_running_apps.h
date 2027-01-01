#pragma once
#import <AppKit/AppKit.h>

@protocol SDRunningAppsObserver <NSObject>
- (void)appsLaunched:(NSArray<NSRunningApplication *> *)apps;
- (void)appsTerminated:(NSArray<NSRunningApplication *> *)apps;
@end

// Running apps, without those that are quitting. Every launch and exit is reported once,
// also for menu bar apps, which macOS sends no notification about. Main thread only.
@interface SDRunningApps : NSObject
@property(nonatomic, weak) id<SDRunningAppsObserver> observer;
- (void)start;
- (void)stop;
- (NSSet<NSString *> *)bundleIDs;
- (NSSet<NSString *> *)paths; // standardized
- (NSArray<NSRunningApplication *> *)instancesOf:(NSString *)bundleID;
- (void)listChanged:(NSDictionary<NSKeyValueChangeKey, id> *)change; // observed NSWorkspace.runningApplications
@end
