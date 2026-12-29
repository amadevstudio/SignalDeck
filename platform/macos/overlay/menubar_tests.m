#import "menubar_folders.h"
#import <ApplicationServices/ApplicationServices.h>
#include <assert.h>

@interface SDTestStatusTarget : NSObject
@property(nonatomic) BOOL clicked;
- (void)ping:(id)sender;
@end
@implementation SDTestStatusTarget
- (void)ping:(id)sender { (void)sender; self.clicked = YES; }
@end

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];

        assert(sd_service_menu(@"",nil)==nil);
        SDServiceMenuCache *cache=[SDServiceMenuCache new];
        NSMenu *source=[NSMenu new];
        [source addItemWithTitle:@"First" action:NULL keyEquivalent:@""];
        [cache store:source bundle:@"test" pid:123];
        assert([[cache menuFor:@"test" pid:123].itemArray.firstObject.title isEqual:@"First"]);
        assert(![cache menuFor:@"other" pid:123]);
        NSMenu *second=[NSMenu new];
        [cache store:second bundle:@"test" pid:124];
        [cache keepBundles:[NSSet setWithObject:@"test"]];
        assert([cache menuFor:@"test" pid:123]==source);
        assert([cache menuFor:@"test" pid:124]==second);
        [cache store:nil bundle:@"test" pid:124];
        assert(![cache menuFor:@"test" pid:124]);
        assert([cache menuFor:@"test" pid:123]==source);
        [cache keepBundles:[NSSet set]];
        // An expired tile must never fall back to another instance.
        assert(!sd_menubar_open_item(NSBundle.mainBundle.bundleIdentifier ?: @"", INT_MAX));
        assert(![cache menuFor:@"test" pid:123]);
        [cache store:source bundle:@"test" pid:123];
        [cache keepBundles:[NSSet set]];
        assert(![cache menuFor:@"test" pid:123]);
        // Verify sd_status_tile_from_image: centered mono, edge-clipped rejection, blank, colored.
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGBitmapInfo bmi = (CGBitmapInfo)kCGImageAlphaPremultipliedLast;
        {
            // Centered white circle on black -> template glyph, not clipped.
            CGContextRef c = CGBitmapContextCreate(NULL, 64, 48, 8, 256, cs, bmi);
            CGContextSetRGBFillColor(c, 0, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, 0, 64, 48));
            CGContextSetRGBFillColor(c, 1, 1, 1, 1); CGContextFillEllipseInRect(c, CGRectMake(20, 12, 24, 24));
            CGImageRef img = CGBitmapContextCreateImage(c);
            BOOL clipped = YES;
            NSImage *tile = sd_status_tile_from_image(img, NSMakeSize(32, 24), &clipped);
            assert(tile && !clipped && tile.isTemplate);
            CGImageRelease(img); CGContextRelease(c);
        }
        {
            // White circle touching right edge (clipped ChatGPT regression) -> nil, clipped=YES.
            CGContextRef c = CGBitmapContextCreate(NULL, 64, 48, 8, 256, cs, bmi);
            CGContextSetRGBFillColor(c, 0, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, 0, 64, 48));
            CGContextSetRGBFillColor(c, 1, 1, 1, 1); CGContextFillEllipseInRect(c, CGRectMake(48, 12, 24, 24));
            CGImageRef img = CGBitmapContextCreateImage(c);
            BOOL clipped = NO;
            NSImage *tile = sd_status_tile_from_image(img, NSMakeSize(32, 24), &clipped);
            assert(!tile && clipped);
            CGImageRelease(img); CGContextRelease(c);
        }
        {
            // Blank black capture -> nil, not clipped.
            CGContextRef c = CGBitmapContextCreate(NULL, 64, 48, 8, 256, cs, bmi);
            CGContextSetRGBFillColor(c, 0, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, 0, 64, 48));
            CGImageRef img = CGBitmapContextCreateImage(c);
            BOOL clipped = YES;
            assert(!sd_status_tile_from_image(img, NSMakeSize(32, 24), &clipped) && !clipped);
            CGImageRelease(img); CGContextRelease(c);
        }
        {
            // Centered red circle on black -> non-template (preserves color).
            CGContextRef c = CGBitmapContextCreate(NULL, 64, 48, 8, 256, cs, bmi);
            CGContextSetRGBFillColor(c, 0, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, 0, 64, 48));
            CGContextSetRGBFillColor(c, 1, 0, 0, 1); CGContextFillEllipseInRect(c, CGRectMake(20, 12, 24, 24));
            CGImageRef img = CGBitmapContextCreateImage(c);
            BOOL clipped = YES;
            NSImage *tile = sd_status_tile_from_image(img, NSMakeSize(32, 24), &clipped);
            assert(tile && !clipped && !tile.isTemplate);
            CGImageRelease(img); CGContextRelease(c);
        }
        CGColorSpaceRelease(cs);

        // Verify pure Command-drag helpers: threshold, hit-testing, and deferred drop.
        assert(!sd_cmd_drag_meets_threshold(CGPointMake(100, 12), CGPointMake(108, 12)));
        assert(sd_cmd_drag_meets_threshold(CGPointMake(100, 12), CGPointMake(112, 12)));
        NSDictionary *frames = @{
            @"ai": [NSValue valueWithRect:NSMakeRect(1000, 1042, 32, 30)],
            @"base": [NSValue valueWithRect:NSMakeRect(1040, 1042, 32, 30)],
        };
        assert([sd_folder_id_at_point(frames, NSMakePoint(1016, 1056)) isEqual:@"ai"]);
        assert([sd_folder_id_at_point(frames, NSMakePoint(997, 1056)) isEqual:@"ai"]); // within 4pt X tolerance
        assert(!sd_folder_id_at_point(frames, NSMakePoint(900, 1056)));

        __block NSString *droppedFID = nil;
        __block NSString *droppedBID = nil;
        SDCmdDragState *drag = [SDCmdDragState new];
        drag.onDrop = ^(NSString *fid, NSString *bid, NSString *name, NSString *path) {
            (void)name; (void)path;
            droppedFID = fid;
            droppedBID = bid;
        };
        // Case 1: AX resolves before mouseUp -> immediate drop.
        NSUInteger t1 = [drag beginAtPoint:CGPointMake(800, 12)];
        [drag resolveToken:t1 bundleID:@"com.example.one" name:@"One" path:@"/Applications/One.app"];
        assert([drag endAtPoint:CGPointMake(1016, 12) targetFolderID:@"ai"]);
        assert([droppedFID isEqual:@"ai"] && [droppedBID isEqual:@"com.example.one"]);

        // Case 2: mouseUp arrives BEFORE AX reply -> deferred drop fires when AX resolves!
        droppedFID = nil; droppedBID = nil;
        NSUInteger t2 = [drag beginAtPoint:CGPointMake(800, 12)];
        assert([drag endAtPoint:CGPointMake(1050, 12) targetFolderID:@"base"]);
        assert(!droppedFID);
        [drag resolveToken:t2 bundleID:@"com.example.two" name:@"Two" path:@"/Applications/Two.app"];
        assert([droppedFID isEqual:@"base"] && [droppedBID isEqual:@"com.example.two"]);

        // Case 3: Stale token ignored; short drag (< 12pt) rejected.
        droppedFID = nil; droppedBID = nil;
        NSUInteger t3 = [drag beginAtPoint:CGPointMake(800, 12)];
        assert(![drag endAtPoint:CGPointMake(805, 12) targetFolderID:@"ai"]);
        [drag resolveToken:t3 bundleID:@"com.example.stale" name:@"Stale" path:@""];
        assert(!droppedFID);

        // Pure allowed-list helpers for WillLaunch & LSUIElement/Helper apps.
        {
            NSSet *running = [NSSet setWithArray:@[@"com.apple.Finder", @"com.anthropic.claudefordesktop"]];
            NSSet *pending = [NSSet setWithArray:@[@"com.example.new-utility"]];
            NSSet *hidden = [NSSet setWithArray:@[@"com.anthropic.claudefordesktop"]];
            NSArray *allowed = sd_menubar_build_allowed_bundles(running, pending, hidden, @"local.signaldeck.app");
            NSSet *allowedSet = [NSSet setWithArray:allowed];
            assert([allowedSet containsObject:@"com.apple.Finder"]);
            assert([allowedSet containsObject:@"com.example.new-utility"]); // WillLaunch included before running
            assert(![allowedSet containsObject:@"com.anthropic.claudefordesktop"]); // hidden excluded
            assert([allowedSet containsObject:@"local.signaldeck.app"]);
            assert([allowedSet containsObject:@"com.apple.controlcenter"]);
            assert([allowedSet containsObject:@"com.apple.TextInputMenuAgent"]);
            assert([allowedSet containsObject:@"com.apple.MenuBarAgent"]);

            // Refresh triggers only for new non-hidden, non-allowed bundleIDs.
            assert(sd_menubar_needs_allowed_refresh([NSSet setWithObject:@"com.example.helper"], hidden, allowedSet));
            assert(!sd_menubar_needs_allowed_refresh([NSSet setWithObject:@"com.anthropic.claudefordesktop"], hidden, allowedSet));
            assert(!sd_menubar_needs_allowed_refresh([NSSet setWithObject:@"com.apple.Finder"], hidden, allowedSet));
            assert(!sd_menubar_needs_allowed_refresh([NSSet set], hidden, allowedSet));
        }

        // Dynamic menu policy: never close & teleport an already-opened native menu.
        assert(sd_service_menu_keep_native(YES, YES));
        assert(!sd_service_menu_keep_native(YES, NO));
        assert(!sd_service_menu_keep_native(NO, YES));
        assert(!sd_service_menu_keep_native(NO, NO));

        // Multi-instance labels & TrayIconTemplate fallback.
        assert([sd_instance_label_for_pid(0, @"Claude", 0, 1) isEqual:@"Claude"]);
        assert([sd_instance_label_for_pid(0, @"Claude", 1, 2) isEqual:@"Claude #2"]);
        if ([NSFileManager.defaultManager fileExistsAtPath:@"/Applications/Claude.app/Contents/Resources/TrayIconTemplate.png"]) {
            NSImage *tray = sd_bundle_tray_template_icon(@"/Applications/Claude.app");
            assert(tray && tray.isTemplate);
        }

        BOOL hider = sd_menubar_hider_supported();
        printf("menubar hider supported (macOS 27+): %d\n", hider);
        assert(sd_menubar_apply_hidden_bundles([NSSet set]) == YES);

        if (AXIsProcessTrusted()) {
            // Test AXExtrasMenuBar discovery + AXPress on our own fixture NSStatusItem only.
            NSStatusItem *item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
            item.button.title = @"SDT";
            SDTestStatusTarget *target = [SDTestStatusTarget new];
            item.button.target = target;
            item.button.action = @selector(ping:);
            BOOL opened = NO;
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1.5];
            while (!opened && deadline.timeIntervalSinceNow > 0) {
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
                opened = sd_menubar_open_item(@"", getpid());
            }
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
            [NSStatusBar.systemStatusBar removeStatusItem:item];
            if (opened) {
                printf("AXPress own NSStatusItem: opened=%d clicked=%d\n", opened, target.clicked);
                assert(target.clicked);
            } else {
                // On macOS 27 an active MBAssessmentModeAssertion from another app
                // hides unbundled test binaries from AXExtrasMenuBar.
                puts("AXPress own NSStatusItem skipped (suppressed by active menu bar assessment mode)");
            }

            NSArray *running = sd_menubar_running_items();
            printf("running menu bar apps discovered: %lu\n", (unsigned long)running.count);
        } else {
            puts("AX not granted; skipped live AXPress check");
        }

        // Persistent disk cache for Live icons preserves template vs color mode & rejects bad IDs
        NSURL *iconTmp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        NSImage *tmplImg = [NSImage imageWithSize:NSMakeSize(22, 22) flipped:NO drawingHandler:^BOOL(NSRect r) {
            [NSColor.blackColor setFill];
            NSRectFill(NSInsetRect(r, 4, 4));
            return YES;
        }];
        tmplImg.template = YES;
        NSImage *colorImg = [NSImage imageWithSize:NSMakeSize(22, 22) flipped:NO drawingHandler:^BOOL(NSRect r) {
            [NSColor.orangeColor setFill];
            NSRectFill(r);
            return YES;
        }];
        colorImg.template = NO;
        assert(sd_save_cached_menubar_icon(@"com.example.tmpl", tmplImg, iconTmp));
        assert(sd_save_cached_menubar_icon(@"com.example.color", colorImg, iconTmp));
        assert(!sd_save_cached_menubar_icon(@"../escape", colorImg, iconTmp));
        assert(!sd_save_cached_menubar_icon(@"", colorImg, iconTmp));
        NSDictionary *loadedIcons = sd_load_cached_menubar_icons([NSSet setWithArray:@[@"com.example.tmpl", @"com.example.color", @"com.example.missing"]], iconTmp);
        assert(loadedIcons.count == 2);
        NSImage *lTmpl = loadedIcons[@"com.example.tmpl"];
        NSImage *lColor = loadedIcons[@"com.example.color"];
        assert(lTmpl && lTmpl.isTemplate);
        assert(lColor && !lColor.isTemplate);
        // Updating template <-> color replaces the previous variant cleanly
        assert(sd_save_cached_menubar_icon(@"com.example.tmpl", colorImg, iconTmp));
        NSDictionary *reloadedIcons = sd_load_cached_menubar_icons([NSSet setWithObject:@"com.example.tmpl"], iconTmp);
        assert(reloadedIcons[@"com.example.tmpl"] && !((NSImage *)reloadedIcons[@"com.example.tmpl"]).isTemplate);
        // Verify SD_ICON_CACHE_DIR isolates tests from the real user icon_cache directory
        setenv("SD_ICON_CACHE_DIR", iconTmp.path.UTF8String, 1);
        assert([sd_default_icon_cache_directory().path isEqual:iconTmp.path]);
        unsetenv("SD_ICON_CACHE_DIR");
        [NSFileManager.defaultManager removeItemAtURL:iconTmp error:nil];

        sd_menubar_restore_all();
        puts("menubar_tests: ok");
    }
    return 0;
}
