#pragma once
#import <Foundation/Foundation.h>

@class NSImage;
typedef NSDictionary<NSString *, NSImage *> SDIcons;   // bundle ID -> menu bar icon
typedef NSDictionary<NSString *, NSString *> SDBadges; // app path or name -> Dock badge

// What the icons need from the folders feature. SDFoldersCoordinator is the live one.
@protocol SDLiveIconsHost <NSObject>
- (NSSet<NSString *> *)liveBundleIDs; // running apps shown in menu bar folders with live icons
- (BOOL)showsBadges;
- (void)showIcons:(SDIcons *)icons badges:(SDBadges *)badges; // nil badges: not read this time
@end

// Reads the menu bar and the disk. Capturing blocks, so it happens off the main thread; `done` runs on it.
@protocol SDIconSource <NSObject>
- (BOOL)canCapture;
- (void)capture:(NSSet<NSString *> *)bundleIDs badges:(BOOL)badges done:(void (^)(SDIcons *icons, SDBadges *badges))done;
- (void)watch:(NSSet<NSString *> *)bundleIDs changed:(void (^)(NSString *bundleID))changed; // replaces the previous watch
- (NSImage *)templateForApp:(NSString *)path;
- (SDIcons *)savedIcons:(NSSet<NSString *> *)bundleIDs;
- (void)saveIcons:(SDIcons *)icons;
@end

// Keeps menu bar icons current: groups changes into batches, retries icons that are not
// ready yet, and drops answers that arrive too late. Main thread only.
@interface SDLiveIcons : NSObject
@property(nonatomic, copy) void (^after)(NSTimeInterval delay, dispatch_block_t block); // the clock
- (instancetype)initWithHost:(id<SDLiveIconsHost>)host source:(id<SDIconSource>)source;

- (NSImage *)iconForBundle:(NSString *)bundleID appPath:(NSString *)path; // captured, else the app's own template
- (BOOL)hasCaptured:(NSSet<NSString *> *)bundleIDs; // a template does not count
- (BOOL)keepOnly:(NSSet<NSString *> *)bundleIDs;    // YES when icons were restored from disk

- (void)changed:(NSString *)bundleID;
- (void)revealed:(NSSet<NSString *> *)bundleIDs; // hidden items are visible, but only for a moment
- (void)prefetch:(NSString *)bundleID;           // captured without showing it

- (void)capture:(NSSet<NSString *> *)bundleIDs done:(void (^)(SDIcons *icons, SDBadges *badges))done;
- (void)accept:(SDIcons *)icons badges:(SDBadges *)badges; // remembers and shows

- (void)watch:(NSSet<NSString *> *)bundleIDs;
// Watches apps that may have just started and captures what they show. `ready` runs once every icon
// is known or three attempts are over, unless a newer call or `supersede` came first.
- (void)follow:(NSSet<NSString *> *)bundleIDs ready:(void (^)(void))ready;
- (void)warmUp:(NSSet<NSString *> *)bundleIDs ready:(void (^)(void))ready; // the same without watching
- (void)supersede;
- (void)stop;
@end
