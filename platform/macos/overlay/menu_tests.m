#import <AVFoundation/AVFoundation.h>
#import "menu_internal.h"
#include <assert.h>
#include <math.h>
#include <string.h>

static void (*installedWake)(void) = NULL;
static int pumpCalls = 0;
void sd_job_set_wake(void (*cb)(void)) { installedWake = cb; }
void sd_blood_pump(uint64_t box_id) { (void)box_id; pumpCalls++; }

// Drag destination contract exercised through the real registered NSViews,
// without synthesizing system mouse events or touching the user's files.
@interface SDFakeShelfDrag : NSObject
@property NSPasteboard *draggingPasteboard;
@property id draggingSource;
@property NSDragOperation draggingSourceOperationMask;
@property NSPoint draggingLocation;
@end
@implementation SDFakeShelfDrag
@end
static NSView *shelfDestinationAt(NSView *root, NSPoint local) {
    NSPoint parent = root.superview ? [root convertPoint:local toView:root.superview] : local;
    for (NSView *hit = [root hitTest:parent]; hit; hit = hit.superview) {
        if ([hit.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]) return hit;
        if (hit == root) break;
    }
    return nil;
}
static BOOL shelfHighlighted(NSView *root) {
    for (CALayer *layer in root.layer.sublayers) if ([layer.name isEqual:@"SDShelfRootHighlight"]) return YES;
    return NO;
}
static NSPoint shelfCenter(NSView *root, NSView *child) {
    return [root convertPoint:NSMakePoint(NSMidX(child.bounds), NSMidY(child.bounds)) fromView:child];
}

#include "feature_tests.inc"

// Isolated native slider render fixture. No preferences, menu installation,
// or display/audio commands are used; each appearance is set on this view only.
static void checkSliderTrack(void) {
    assert([sd_ui_slider_fill(YES, NO) isEqual:NSColor.whiteColor]);
    assert([sd_ui_slider_fill(NO, NO) isEqual:NSColor.systemBlueColor]);
    assert([sd_ui_slider_fill(YES, YES) isEqual:NSColor.systemBlueColor]);
    assert([sd_ui_slider_fill(NO, YES) isEqual:NSColor.systemBlueColor]);
    for (NSAppearanceName name in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
        BOOL dark = [name isEqual:NSAppearanceNameDarkAqua];
        for (NSNumber *material in @[@YES,@NO]) {
            BOOL translucent=material.boolValue;
            NSView *fixture = [[NSView alloc] initWithFrame:NSMakeRect(0,0,320,56)];
            fixture.appearance = [NSAppearance appearanceNamed:name];
            fixture.wantsLayer = YES;
            fixture.layer.backgroundColor = [NSColor colorWithWhite:dark ? .22 : .82 alpha:1].CGColor;
            SDSlider *slider = [[SDSlider alloc] initWithFrame:NSMakeRect(18,14,284,28)];
            slider.minValue=0;
            slider.maxValue=100;
            slider.doubleValue=50;
            slider.trackFillColor=sd_ui_slider_fill(translucent, NO);
            [fixture addSubview:slider];
            assert([slider isKindOfClass:NSSlider.class] && slider.continuous && slider.subviews.count==0);
            NSBitmapImageRep *rep=[fixture bitmapImageRepForCachingDisplayInRect:fixture.bounds];
            assert(rep);
            [fixture cacheDisplayInRect:fixture.bounds toBitmapImageRep:rep];
            if (@available(macOS 26.0, *)) {
                NSInteger y = rep.pixelsHigh/2;
                NSColor *filled = [[rep colorAtX:rep.pixelsWide/4 y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                NSColor *empty = [[rep colorAtX:rep.pixelsWide*3/4 y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                NSColor *knob = [[rep colorAtX:rep.pixelsWide/2 y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                assert(filled && empty && knob);
                if (translucent) {
                    assert(filled.redComponent>.85 && filled.greenComponent>.85 && filled.blueComponent>.85);
                    assert(filled.redComponent-empty.redComponent>.12);
                } else {
                    assert(filled.blueComponent>.70 && filled.blueComponent-filled.redComponent>.30);
                }
                assert(knob.redComponent>.85 && knob.greenComponent>.85 && knob.blueComponent>.85);
            }
            NSData *png=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            assert(png.length>0);
            if ([NSProcessInfo.processInfo.arguments containsObject:@"--slider-fixture"]) {
                NSString *file=[NSString stringWithFormat:@"build/slider-%@-%@.png",translucent?@"translucent":@"opaque",dark?@"dark":@"light"];
                assert([png writeToFile:file atomically:YES]);
            }
        }
    }
}

#include "folder_popup_tests.inc"
int main(void) {
    @autoreleasepool {
        NSString *testIconCache = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"sd-icon-cache-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        setenv("SD_ICON_CACHE_DIR", testIconCache.UTF8String, 1);
        [NSApplication sharedApplication];
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--folders"]) { folderChecks(); return 0; }
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--dashboard-fixture"]) { dashboardChecks(); return 0; }
        NSView *bodyFixture=[NSView new];
        NSArray *busy=@[@"profile",@"fixture",@"Antigravity",@"Default",@"",@"Gemini · week|100|50|Resets 31 Dec 19:32|ok",@"loading"];
        assert(sd_ui_add_dynamic_row(bodyFixture,busy,0,350,nil,NULL));
        BOOL loading=NO;
        for (NSView *v in bodyFixture.subviews.firstObject.subviews)
            if ([v.identifier isEqual:@"usageLoading"] && v.accessibilityLabel.length) loading=YES;
        assert(loading);
        BOOL wholePercent=NO;
        for (NSView *v in bodyFixture.subviews.firstObject.subviews)
            if ([v isKindOfClass:NSTextField.class] && [[(NSTextField *)v stringValue] containsString:@"100%"])
                wholePercent=NSWidth(v.frame)>=v.fittingSize.width;
        assert(wholePercent);
        NSView *passive=[NSView new];
        NSArray *claude=@[@"profile",@".claude",@"Claude",@"Default",@"/fixture",@"Usage unavailable",@"ready"];
        assert(sd_ui_add_dynamic_row(passive,claude,0,350,nil,NULL));
        BOOL claudeRefresh=NO;
        for (NSView *v in passive.subviews.firstObject.subviews) {
            claudeRefresh |= [v.identifier hasPrefix:@"refreshUsage"];
            assert(![v.identifier isEqual:@"usageLoading"]);
        }
        assert(claudeRefresh);
        checkSliderTrack();
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--slider-fixture"]) {
            puts("Native material-based slider fixtures passed (light and dark)");
            return 0;
        }
        SDPanel *a = [[SDPanel alloc] initCompact:NO], *b = [[SDPanel alloc] initCompact:YES];
        NSImage *mask=((NSVisualEffectView *)b.view).maskImage;
        assert(mask && mask.capInsets.left==mask.capInsets.bottom);
        assert(!sd_ui_menu_panel_should_close_on_resign(100.0, 100.10));
        assert(sd_ui_menu_panel_should_close_on_resign(100.0, 100.35));
        assert(a.tabs.count == 13 && b.tabs.count == 11);
        assert(a.refresh.bezelStyle == NSBezelStyleCircular);
        if (@available(macOS 26.0, *)) {
            assert([a.view isKindOfClass:SDSurfaceView.class]);
            assert(a.sidebarController != nil);
            assert(![a.selection isKindOfClass:NSGlassEffectView.class]);
            assert([b.view isKindOfClass:NSVisualEffectView.class]);
            assert(((NSVisualEffectView *)b.view).material == NSVisualEffectMaterialMenu);
            assert([b.navigation isKindOfClass:NSGlassEffectView.class]);
            assert([b.tabs.firstObject isDescendantOf:b.navigation]);
        }
        assert(!a.scroll.automaticallyAdjustsContentInsets && !b.scroll.automaticallyAdjustsContentInsets);
        NSString *first = @"section\tDisplays\nslider\tbrightness\t4\t50\t1\t100\t1\tZQE-CBA\nslider\tnative\t1\t0\t0\t100\t1\tBuilt-in Display\n";
        // A profile with a cache timestamp has eight fields, like a slider.
        [a render:@"section\tDisplays\nprofile\tfixture\tClaude\tWork\t/fixture\tSession|97|50|Tomorrow|ok\tstale\tLast updated today\n"];
        assert(a.sliders.count==0);
        [a render:first]; [b render:first];
        SDSlider *thumb = a.sliders.firstObject;
        assert([thumb.trackFillColor isEqual:sd_ui_slider_fill(NO, NO)]);
        assert([b.sliders.firstObject.trackFillColor isEqual:sd_ui_slider_fill(YES, NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency)]);
        assert(NSMaxX(b.navigation.frame)<NSMinX(b.scroll.frame));
        assert(!b.tabs[0].hidden && b.tabs[1].hidden);
        [b render:@"section\tDisplays\nsection\tAudio\nslider\tvolume\t75\t38\t0\t100\t1\tVolume\n"];
        assert(!b.tabs[1].hidden);
        [b.tabs[1] sendAction:b.tabs[1].action to:b.tabs[1].target];
        [b render:@"section\tAudio\nslider\tvolume\t75\t38\t0\t100\t1\tVolume\n"];
        assert(b.selected==1 && !b.heading.hidden && b.sliders.firstObject.intValue==38);
        assert(NSContainsRect(b.view.bounds,b.navigation.frame));
        assert(b.view.layer.cornerRadius==13 && [b.view.layer.cornerCurve isEqual:kCACornerCurveContinuous]);
        assert(b.view.layer.borderWidth>0 && b.view.layer.borderWidth<=1 && b.view.layer.borderColor);
        NSBitmapImageRep *maskBitmap=[NSBitmapImageRep imageRepWithData:mask.TIFFRepresentation];
        assert([maskBitmap colorAtX:0 y:0].alphaComponent==0);
        assert([maskBitmap colorAtX:maskBitmap.pixelsWide/2 y:maskBitmap.pixelsHigh/2].alphaComponent==1);
        b.view.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        assert(b.view.layer.borderColor);
        b.view.appearance=nil;
        [b render:first];
        assert([[a.scroll.documentView subviews] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id v, NSDictionary *bindings) {
            (void)bindings; return [v isKindOfClass:NSPopUpButton.class];
        }]].count == 1);
        assert([a.sliders.lastObject.identifier isEqualToString:@"brightness\t1"] && a.sliders.lastObject.minValue == 0);
        assert([thumb isKindOfClass:NSSlider.class]);
        assert(thumb.subviews.count == 0);
        assert(thumb.continuous && thumb.accessibilityLabel.length && thumb.trackFillColor);
        assert(thumb.doubleValue == 50);
        [thumb accessibilityPerformIncrement];
        assert(thumb.doubleValue == 51);
        NSString *next = [first stringByReplacingOccurrencesOfString:@"50" withString:@"51"];
        [a render:next]; [b render:next];
        assert(a.sliders.firstObject == thumb && b.sliders.firstObject.doubleValue == 51);
        NSString *zero = [first stringByReplacingOccurrencesOfString:@"50" withString:@"0"];
        [a render:zero];
        assert(a.sliders.firstObject == thumb && thumb.doubleValue == 1 && [thumb.percent.stringValue isEqualToString:@"0%"]);
        [a render:next];
        thumb.dragging = YES;
        [a render:[next stringByAppendingString:@"slider\tbrightness\t2\t61\t1\t100\t1\tDisplay\n"]];
        assert(a.sliders.firstObject == thumb && a.needsRender);
        thumb.dragging = NO;
        sd_ui_set_snapshot([next stringByAppendingString:@"slider\tbrightness\t2\t61\t1\t100\t1\tDisplay\n"]);
        [a renderIfNeeded];
        assert(a.sliders.count == 3 && !a.needsRender);
        sd_ui_set_snapshot(nil);
        NSString *failure = @"section\tDisplays\nslider\tbrightness\t4\t-1\t1\t100\t0\tZQE-CBA\nslider\tbrightness\t2\t61\t1\t100\t1\tDisplay\n";
        [a render:failure];
        assert(a.sliders.firstObject.hidden && !a.sliders.firstObject.waiting.hidden);
        assert(a.sliders.lastObject.enabled && a.sliders.lastObject.integerValue == 61);
        SDSlider *working = a.sliders.lastObject;
        [a render:[failure stringByReplacingOccurrencesOfString:@"brightness\t4" withString:@"checking\t4"]];
        assert(!a.sliders.firstObject.waiting.hidden && a.sliders.lastObject == working);
        a.selected = 1;
        [a render:@"section\tAudio\nslider\tvolume\t75\t28\t0\t100\t1\tMacBook Pro Speakers\naction\tpinAudio\t0\t0\t1\tAudio in menu bar\n"];
        BOOL fits = NO;
        for (NSView *view in [a.scroll.documentView subviews]) {
            if ([view isKindOfClass:NSTextField.class] && [view.toolTip isEqual:@"MacBook Pro Speakers"])
                fits = view.fittingSize.width <= view.frame.size.width;
        }
        assert(fits);
        assert(a.pinButton && !a.pinButton.hidden);
        SDSlider *volSlider = a.sliders.firstObject;
        [a render:@"section\tAudio\nslider\tvolume\t75\t28\t0\t100\t1\tMacBook Pro Speakers\naction\tpinAudio\t0\t1\t1\tAudio in menu bar\n"];
        assert(a.sliders.firstObject == volSlider);
        b.selected = 1;
        [b render:@"section\tAudio\nslider\tvolume\t75\t28\t0\t100\t1\tMacBook Pro Speakers\naction\tpinAudio\t0\t1\t1\tAudio in menu bar\n"];
        assert(![[b.scroll.documentView subviews].lastObject isKindOfClass:NSSwitch.class]);
        b.selected = 0;
        a.selected = 12; // Settings
        for (NSNumber *interval in @[@500,@2000,@7500,@60000]) {
            [a render:[NSString stringWithFormat:@"section\tSettings\naction\ttelemetryInterval\t0\t%@\t1\tRefresh interval\n",interval]];
            NSPopUpButton *picker=nil;
            for (NSView *v in a.scroll.documentView.subviews)
                if ([v.identifier isEqual:@"telemetryInterval"] && [v isKindOfClass:NSPopUpButton.class]) picker=(NSPopUpButton *)v;
            assert(picker && picker.selectedTag==interval.integerValue && [picker.menu itemWithTag:60000] && [picker.menu itemWithTag:500]);
        }
        [a render:@"section\tSettings\naction\tfloating\t0\t0\t1\tKeep window on top\naction\tautostart\t0\t0\t1\tLaunch at login\n"];
        assert(a.pinButton.hidden);
        NSSwitch *toggle = [a.scroll.documentView subviews].lastObject;
        assert([toggle isKindOfClass:NSSwitch.class] && [toggle.identifier isEqualToString:@"autostart"]);
        [a render:@"section\tSettings\naction\tfloating\t0\t1\t1\tKeep window on top\naction\tautostart\t0\t1\t1\tLaunch at login\n"];
        assert(toggle == [a.scroll.documentView subviews].lastObject && toggle.state == 1);

        NSString *suite = NSUUID.UUID.UUIDString;
        NSUserDefaults *store = [[NSUserDefaults alloc] initWithSuiteName:suite];
        sd_save_gain(store, @"one.player", 41);
        sd_save_gain(store, @"two.player", 0);
        store = [[NSUserDefaults alloc] initWithSuiteName:suite];
        assert(sd_saved_gain(store, @"one.player") == 41 && sd_saved_gain(store, @"two.player") == 0);
        sd_save_gain(store, @"one.player", 100);
        assert(sd_saved_gain(store, @"one.player") == -1 && sd_saved_gain(store, nil) == -1);
        [store removePersistentDomainForName:suite];

        assert(sd_menu_install() == 0);
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--login"]) {
            assert(!sd_ui_window().visible && sd_ui_main_item());
            assert(!sd_ui_window().restorable);
            // A timer or Apple event can enqueue Quit while AppKit is blocked.
            uint8_t bytes[128];
            sd_menu_wait(600,0);
            [NSTimer scheduledTimerWithTimeInterval:1 repeats:NO block:^(NSTimer *t){ installedWake(); }];
            while (sd_menu_poll(bytes,sizeof(bytes))>0) {}
            [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:NO block:^(NSTimer *t){
                [NSApp.delegate applicationShouldTerminate:NSApp];
            }];
            NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:0.5];
            while (sd_menu_poll(bytes,sizeof(bytes))<=0 && deadline.timeIntervalSinceNow>0)
                sd_menu_wait(-1,0);
            assert(deadline.timeIntervalSinceNow>0 && !strcmp((char *)bytes,"quit\t0\t0"));
            sd_menu_raise();
            assert(sd_ui_window().visible);
            sd_menu_remove();
            return 0;
        }
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--close-test"]) {
            [sd_ui_window() performClose:nil];
            assert(!sd_ui_window() && !sd_ui_main_panel());
            sd_menu_raise();
            assert(sd_ui_window().visible);
            sd_menu_remove();
            return 0;
        }
        featureChecks();
        NSMenuItem *settings=[NSApp.mainMenu.itemArray.firstObject.submenu itemWithTitle:@"Settings…"];
        assert(settings.target && [settings.target respondsToSelector:settings.action]);
        NSMenu *statusMenu = sd_ui_status_context_menu();
        assert(statusMenu.numberOfItems == 4 && statusMenu.itemArray[2].isSeparatorItem);
        assert([statusMenu.itemArray[0].title isEqual:@"Settings…"] && statusMenu.itemArray[0].image);
        assert([statusMenu.itemArray[1].title isEqual:@"Folders…"] && statusMenu.itemArray[1].image);
        assert([statusMenu.itemArray[3].title isEqual:@"Quit SignalDeck"] && statusMenu.itemArray[3].image);
        for (NSMenuItem *entry in @[statusMenu.itemArray[0], statusMenu.itemArray[1], statusMenu.itemArray[3]])
            assert(entry.target && [entry.target respondsToSelector:entry.action]);
        for (NSNumber *kind in @[@(NSEventTypeLeftMouseDown), @(NSEventTypeRightMouseDown), @(NSEventTypeLeftMouseUp), @(NSEventTypeRightMouseUp)]) {
            for (NSNumber *mod in @[@0,@(NSEventModifierFlagControl)]) {
                NSEvent *event=[NSEvent mouseEventWithType:kind.unsignedIntegerValue location:NSZeroPoint
                    modifierFlags:mod.unsignedIntegerValue timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:1 pressure:1];
                BOOL expected = kind.unsignedIntegerValue == NSEventTypeRightMouseDown || kind.unsignedIntegerValue == NSEventTypeRightMouseUp || mod.unsignedIntegerValue != 0;
                assert(sd_ui_status_context_click(event) == expected);
            }
        }
        assert(!sd_ui_status_context_click(nil));
        assert(installedWake != NULL);
        NSImage *brand = sd_ui_brand_status_icon();
        assert(brand != nil && brand.isTemplate && NSEqualSizes(brand.size, NSMakeSize(18, 18)));
        assert(sd_ui_main_item().button.image == brand);
        NSStatusBarButton *statusButton=sd_ui_main_item().button;
        assert(!sd_ui_main_item().menu && !statusButton.menu);
        assert(sd_ui_status_item_for_button(statusButton)==sd_ui_main_item());
        assert(!sd_ui_status_item_for_button(nil));
        NSPoint inside=[statusButton convertPoint:NSMakePoint(NSMidX(statusButton.bounds),NSMidY(statusButton.bounds)) toView:nil];
        NSEvent *(^click)(NSEventType,NSEventModifierFlags,NSPoint)=^NSEvent *(NSEventType type,NSEventModifierFlags flags,NSPoint point) {
            return [NSEvent mouseEventWithType:type location:point modifierFlags:flags timestamp:0 windowNumber:statusButton.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
        };
        assert(!sd_ui_route_status_context_event(click(NSEventTypeLeftMouseDown,0,inside),NO));
        assert(!sd_ui_route_status_context_event(click(NSEventTypeLeftMouseUp,0,inside),NO));
        for (int i=0;i<20;i++) {
            assert(sd_ui_route_status_context_event(click(NSEventTypeRightMouseDown,0,inside),NO));
            assert(sd_ui_route_status_context_event(click(NSEventTypeRightMouseUp,0,inside),NO));
            assert(!sd_ui_route_status_context_event(click(NSEventTypeLeftMouseDown,0,inside),NO));
            assert(!sd_ui_route_status_context_event(click(NSEventTypeLeftMouseUp,0,inside),NO));
        }
        assert(sd_ui_route_status_context_event(click(NSEventTypeLeftMouseDown,NSEventModifierFlagControl,inside),NO));
        // Control can be released before mouse-up; still consume the original press.
        assert(sd_ui_route_status_context_event(click(NSEventTypeLeftMouseUp,0,inside),NO));
        assert(sd_ui_route_status_context_event(click(NSEventTypeRightMouseDown,0,inside),NO));
        assert(sd_ui_route_status_context_event(click(NSEventTypeRightMouseUp,0,NSMakePoint(-1000,-1000)),NO));
        assert(!sd_ui_route_status_context_event(click(NSEventTypeLeftMouseDown,0,inside),NO));
        assert(sd_ui_menu_panel() == nil && sd_ui_small_panel() == nil);
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--context-anchor"]) {
            // Live AppKit tracking fixture, not a physical pointer injection.
            // The menu must be attached to exactly the clicked status item,
            // then detach after native tracking ends; left click must remain free.
            sd_ui_set_pins(YES,YES);
            for (NSStatusItem *clicked in @[sd_ui_main_item(),sd_ui_audio_item()]) {
                __block BOOL began=NO, anchored=NO;
                id monitor=[NSNotificationCenter.defaultCenter addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
                    NSMenu *opened=note.object;
                    if (opened.numberOfItems!=statusMenu.numberOfItems || ![opened.itemArray.firstObject.title isEqual:@"Settings…"]) return;
                    began=YES;
                    anchored=(clicked.menu==opened && sd_ui_status_item_for_button(clicked.button)==clicked);
                    NSTimer *dismiss=[NSTimer timerWithTimeInterval:0.15 repeats:NO block:^(NSTimer *t){ [opened cancelTracking]; }];
                    [NSRunLoop.currentRunLoop addTimer:dismiss forMode:NSRunLoopCommonModes];
                    [NSRunLoop.currentRunLoop addTimer:dismiss forMode:NSEventTrackingRunLoopMode];
                }];
                NSPoint point=[clicked.button convertPoint:NSMakePoint(NSMidX(clicked.button.bounds),NSMidY(clicked.button.bounds)) toView:nil];
                for (NSNumber *type in @[@(NSEventTypeRightMouseDown),@(NSEventTypeRightMouseUp)]) {
                    NSEvent *event=[NSEvent mouseEventWithType:type.unsignedIntegerValue location:point modifierFlags:0 timestamp:0 windowNumber:clicked.button.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
                    [NSApp sendEvent:event];
                }
                NSDate *end=[NSDate dateWithTimeIntervalSinceNow:3];
                while ((!began || clicked.menu) && end.timeIntervalSinceNow>0) sd_menu_wait(100,0);
                [NSNotificationCenter.defaultCenter removeObserver:monitor];
                assert(began && anchored && !clicked.menu && !sd_ui_menu_panel().visible);
                assert(clicked.button.target && clicked.button.action==@selector(statusClick:));
            }
            sd_menu_remove();
            puts("Live native context menu attached to main and pinned status item, detached after close");
            return 0;
        }
        sd_menu_snapshot((const uint8_t *)first.UTF8String, strlen(first.UTF8String));
        for (int tick = 0; tick < 40 && !NSApp.active; tick++) sd_menu_wait(50, 0);
        sd_menu_wait(120, 0);
        assert([sd_ui_main_item().button sendAction:sd_ui_main_item().button.action to:sd_ui_main_item().button.target]);
        sd_menu_wait(160, 0);
        assert(sd_ui_window().visible && sd_ui_menu_panel().visible && [sd_ui_menu_panel() isKindOfClass:SDMenuPanel.class]);
        assert(!(sd_ui_menu_panel().styleMask & NSWindowStyleMaskTitled));
        assert(sd_ui_menu_panel().hasShadow && !sd_ui_menu_panel().opaque);
        assert(sd_ui_small_panel().tabs.count == 11);
        for (NSView *child in sd_ui_small_panel().tabs.firstObject.superview.subviews)
            assert(![child.identifier isEqual:@"Open settings"] && ![child.identifier isEqual:@"Settings"]);
        assert(NSHeight(sd_ui_small_panel().navigation.frame) == 12 + 38);

        [sd_ui_small_panel().sliders.firstObject accessibilityPerformIncrement];
        uint8_t command[128];
        assert(sd_menu_poll(command, sizeof(command)) == 1 && !strcmp((char *)command, "brightness\t4\t51"));
        sd_menu_snapshot((const uint8_t *)next.UTF8String, strlen(next.UTF8String));
        assert(sd_ui_main_panel().sliders.firstObject.intValue == 51 && sd_ui_small_panel().sliders.firstObject.intValue == 51);
        NSString *many = [next stringByAppendingString:@"section\tAudio\naction\toutput\t75\t1\t1\tSpeakers\naction\toutput\t87\t0\t1\tDisplay\nslider\tvolume\t75\t43\t0\t100\t1\tSpeakers\nslider\tmix\t99\t100\t0\t100\t1\tChrome\nslider\tmix\t77\t95\t0\t100\t1\tHex\n"];
        sd_menu_snapshot((const uint8_t *)many.UTF8String, strlen(many.UTF8String));
        assert(sd_ui_window().styleMask & NSWindowStyleMaskResizable);
        NSRect resized = sd_ui_window().frame;
        resized.size.width += 100;
        resized.size.height += 60;
        CGFloat sliderWidthBefore = NSWidth(sd_ui_main_panel().sliders.firstObject.frame);
        [sd_ui_window() setFrame:resized display:YES];
        [sd_ui_main_panel() layoutPanel];
        assert(NSWidth(sd_ui_main_panel().sliders.firstObject.frame) > sliderWidthBefore + 80);
        CGFloat mainHeight = NSHeight(sd_ui_window().frame);
        CGFloat barTop = NSMaxY(sd_ui_menu_panel().frame);
        CGFloat displaysBarHeight = 0, audioBarHeight = 0;
        for (int i = 0; i < 6; i++) {
            [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[i % 4]];
            [sd_ui_small_panel() tab:sd_ui_small_panel().tabs[1 - i % 2]];
            while (sd_menu_poll(command, sizeof(command)) > 0) {}
            sd_menu_wait(40, 0);
            NSView *root = sd_ui_small_panel().view;
            assert(NSHeight(sd_ui_window().frame) == mainHeight);
            assert(fabs(NSMaxY(sd_ui_menu_panel().frame) - barTop) <= 1.0);
            if (sd_ui_small_panel().selected == 0) displaysBarHeight = NSHeight(sd_ui_menu_panel().frame);
            else audioBarHeight = NSHeight(sd_ui_menu_panel().frame);
            assert(NSContainsRect(root.bounds, sd_ui_small_panel().heading.frame));
            assert(NSContainsRect(root.bounds, sd_ui_small_panel().navigation.frame));
            assert(NSMaxY(sd_ui_small_panel().scroll.frame) <= NSMinY(sd_ui_small_panel().heading.frame));
            assert(NSHeight(root.visibleRect) >= NSHeight(root.bounds) - 1);
            if (i % 2 == 0) assert(sd_ui_small_panel().outputs.count == 2 && sd_ui_small_panel().outputs.firstObject.state == NSControlStateValueOn);
            if (i % 2 == 0) assert(sd_ui_small_panel().outputs.firstObject.bezelStyle == NSBezelStylePush);
        }
        assert(audioBarHeight > displaysBarHeight);
        SDSlider *reused=sd_ui_small_panel().sliders.firstObject;
        sd_ui_close_menu_panel();
        NSStatusBarButton *again=sd_ui_main_item().button;
        [again sendAction:again.action to:again.target];
        assert(sd_ui_small_panel().sliders.firstObject && sd_ui_small_panel().sliders.firstObject != reused);
        sd_ui_close_menu_panel();
        assert(!sd_ui_menu_panel().visible && sd_ui_small_panel().needsRender);
        sd_ui_set_pins(YES, YES);
        assert(sd_ui_display_item() && sd_ui_audio_item() && sd_ui_main_item());
        [sd_ui_audio_item().button sendAction:sd_ui_audio_item().button.action to:sd_ui_audio_item().button.target];
        assert(sd_ui_small_panel().selected == 1 && sd_ui_menu_panel().visible);
        assert(sd_ui_small_panel().navigation.hidden && NSMinX(sd_ui_small_panel().scroll.frame) < 16);
        sd_ui_close_menu_panel();
        [sd_ui_display_item().button sendAction:sd_ui_display_item().button.action to:sd_ui_display_item().button.target];
        assert(sd_ui_small_panel().selected == 0 && sd_ui_small_panel().navigation.hidden && sd_ui_small_panel().outputs.count == 0);
        assert(sd_ui_small_panel().refresh.hidden);
        sd_ui_close_menu_panel();
        sd_ui_set_main_icon(NO);
        assert(!sd_ui_main_item() && sd_ui_display_item() && sd_ui_audio_item());
        [sd_ui_audio_item().button sendAction:sd_ui_audio_item().button.action to:sd_ui_audio_item().button.target];
        assert(sd_ui_small_panel().selected == 1 && sd_ui_menu_panel().visible);
        sd_ui_close_menu_panel();
        sd_ui_set_main_icon(YES);
        assert(sd_ui_main_item());
        [sd_ui_main_item().button sendAction:sd_ui_main_item().button.action to:sd_ui_main_item().button.target];
        assert(!sd_ui_small_panel().navigation.hidden && NSMinX(sd_ui_small_panel().scroll.frame) > 50);
        sd_ui_close_menu_panel();
        sd_ui_set_pins(NO, NO);
        assert(!sd_ui_display_item() && !sd_ui_audio_item() && sd_ui_main_item());
        // Stage 1: System metrics/sparklines, Permissions block, Hide from Dock, and dynamic tab hiding
        const char *stage1_snap =
            "section\tDisplays\n"
            "slider\tbrightness\t4\t60\t1\t100\t1\tExt Display\n"
            "section\tAudio\n"
            "action\toutput\t75\t1\t1\tSpeakers\n"
            "section\tSystem\n"
            "metric\tCPU Total\t25.0% (8P/2E)\t25\n"
            "spark\tCPU History\t10.0,20.0,30.0\n"
            "info\tCompressed: 1.2 GB  Swap: 0.0 GB\n"
            "section\tSettings\n"
            "action\thideDock\t0\t0\t1\tHide from Dock\n"
            "action\tmoduleToggle\t2\t1\t1\tSystem\n"
            "perm\t0\tOn demand\t0\tSystem Audio Recording\n"
            "perm\t1\tNot requested\t0\tCamera\n"
            "perm\t2\tNot granted\t0\tAccessibility\n"
            "perm\t3\tNot granted\t0\tScreen Recording\n";
        sd_menu_snapshot((const uint8_t *)stage1_snap, strlen(stage1_snap));
        assert(sd_ui_main_panel().tabs.count == 13);
        assert([sd_ui_main_panel().tabs[11].identifier isEqual:@"Folders"]);
        assert(NSContainsRect(sd_ui_main_panel().navigation.bounds, sd_ui_main_panel().tabs[0].frame));
        assert(NSContainsRect(sd_ui_main_panel().sidebarController.view.bounds, sd_ui_main_panel().tabs[0].frame));
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[2]]; // System
        assert(!sd_ui_main_panel().tabs[2].hidden);
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[12]]; // Settings
        BOOL foundOpenSettings = NO, foundRequestAccess = NO, foundHideDock = NO;
        for (NSView *v in sd_ui_main_panel().scroll.documentView.subviews) {
            if ([v isKindOfClass:NSSwitch.class] && [v.identifier isEqual:@"hideDock"]) foundHideDock = YES;
            for (NSView *sub in v.subviews) {
                if ([sub isKindOfClass:NSButton.class] && [((NSButton *)sub).title isEqual:@"Open System Settings"]) foundOpenSettings = YES;
                if ([sub isKindOfClass:NSButton.class] && [((NSButton *)sub).title isEqual:@"Request Access"]) foundRequestAccess = YES;
            }
        }
        assert(foundOpenSettings && foundRequestAccess && foundHideDock);
        const char *no_sys_snap =
            "section\tDisplays\n"
            "slider\tbrightness\t4\t60\t1\t100\t1\tExt Display\n"
            "section\tAudio\n"
            "action\toutput\t75\t1\t1\tSpeakers\n"
            "section\tSettings\n"
            "action\thideDock\t0\t0\t1\tHide from Dock\n";
        sd_menu_snapshot((const uint8_t *)no_sys_snap, strlen(no_sys_snap));
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[2]]; // System is disabled
        assert(!sd_ui_main_panel().tabs[2].hidden);
        assert(!sd_ui_main_panel().moduleSwitch.hidden && sd_ui_main_panel().moduleSwitch.state == NSControlStateValueOff);
        // Enabling Network & Ports turns their top-right switches ON
        const char *ext_snap =
            "section\tDisplays\n"
            "slider\tbrightness\t4\t60\t1\t100\t1\tExt Display\n"
            "section\tAudio\n"
            "action\toutput\t75\t1\t1\tSpeakers\n"
            "section\tSystem\n"
            "info\tCPU ok\n"
            "section\tNetwork\n"
            "tiles\tIP\t10.0.0.1\tnetwork\tVPN\tActive\tlock.shield\tInterface\ten0\twifi\n"
            "section\tPorts\n"
            "port\t3000\t900001\tnode\tproject\n"
            "port\t3001\t900003\tnode\ttest2\n"
            "port\t3002\t900004\tnode\ttest3\n"
            "port\t3003\t900005\tnode\ttest4\n"
            "port\t3004\t900006\tnode\ttest5\n"
            "port\t5010\t900002\trapportd\t/\n"
            "section\tSettings\n"
            "action\thideDock\t0\t0\t1\tHide from Dock\n";
        sd_menu_snapshot((const uint8_t *)ext_snap, strlen(ext_snap));
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[3]]; // Network
        assert(sd_ui_main_panel().moduleSwitch.state == NSControlStateValueOn);
        for (NSString *name in @[@"Network",@"Ports"]) {
            BOOL pinned=sd_ui_section_pinned(name);
            sd_ui_set_section_pinned(name, YES);
            NSStatusBarButton *button=sd_ui_section_item(name).button;
            assert(button && sd_ui_status_window(button.window));
            [button sendAction:button.action to:button.target];
            assert(sd_ui_menu_panel().visible);
            if ([name isEqual:@"Network"]) {
                SDPanel *single=sd_ui_small_panel();
                assert(NSHeight(single.scroll.bounds)>=NSHeight(single.scroll.documentView.frame)-1);
            } else {
                SDPanel *single=sd_ui_small_panel();
                NSView *body=single.scroll.documentView;
                NSButton *disclosure=nil;
                for (NSView *v in body.subviews) if ([v.identifier hasPrefix:@"toggleSystemPorts"]) disclosure=(NSButton *)v;
                assert(disclosure);
                [disclosure sendAction:disclosure.action to:disclosure.target];
                assert(NSContainsRect(body.visibleRect,body.subviews.lastObject.frame));
                if (NSHeight(NSScreen.mainScreen.visibleFrame)>=700)
                    assert(NSContainsRect(body.visibleRect,body.subviews.firstObject.frame));
                for (NSView *v in body.subviews) if ([v.identifier hasPrefix:@"toggleSystemPorts"]) disclosure=(NSButton *)v;
                [disclosure sendAction:disclosure.action to:disclosure.target];
            }
            [button sendAction:button.action to:button.target];
            assert(!sd_ui_menu_panel().visible);
            sd_ui_set_section_pinned(name, pinned);
        }
        NSView *networkBody=sd_ui_main_panel().scroll.documentView;
        assert(!dashboardFind(networkBody,@"dashboardDetails\tnetwork-connection"));
        assert(dashboardHasText(networkBody,@"Country · IPinfo") && dashboardHasText(networkBody,@"Operator · IPinfo"));
        assert(dashboardFind(networkBody,@"lookupNetwork"));
        NSString *longProvider=@"Example international communications and telecommunications provider, with a long display name";
        NSArray *identityRows=@[@[@"kv",@"Public IP · utun4",@"2001:db8:1234:5678:1234:5678:1234:5678"],@[@"kv",@"Operator · IPinfo",longProvider],@[@"lookupNetwork",@"Check again via IPinfo",@"1"]];
        NSArray *identityCards=sd_dashboard_rows(@"Network",identityRows);
        assert(identityCards.count==1 && [identityCards[0][3] isEqual:identityRows]);
        CGFloat identityHeight=sd_ui_dynamic_row_height(identityCards[0]);
        SDList *identityBody=[[SDList alloc] initWithFrame:NSMakeRect(0,0,310,identityHeight)];
        assert(sd_ui_add_dynamic_row(identityBody,identityCards[0],0,310,nil,NULL));
        assert(dashboardHasText(identityBody,longProvider) && dashboardFind(identityBody,@"lookupNetwork"));
        BOOL wraps=NO;
        for (NSView *row in identityBody.subviews.firstObject.subviews) for (NSView *field in row.subviews)
            if ([field isKindOfClass:NSTextField.class] && [((NSTextField *)field).stringValue isEqual:longProvider]) {
                NSTextField *textField=(NSTextField *)field;
                wraps=textField.maximumNumberOfLines==0 && textField.selectable && NSHeight(textField.frame)>20 && NSWidth(textField.frame)>120;
                CGFloat fitted=[textField.cell cellSizeForBounds:textField.bounds].height;
                assert(fitted>20 && fitted<=NSHeight(textField.frame)+1);
                assert(NSMinY(row.subviews.firstObject.frame)==NSMinY(textField.frame));
                // The exact same row uses one line automatically when space allows.
                [row setFrameSize:NSMakeSize(800,NSHeight(row.frame))];
                [row layoutSubtreeIfNeeded];
                assert(textField.maximumNumberOfLines==1);
                [row setFrameSize:NSMakeSize(270,NSHeight(row.frame))];
            }
        assert(wraps);
        dashboardAssertBounds(identityBody);
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[5]];
        NSButton *sysBtn=nil;
        for (NSView *v in sd_ui_main_panel().scroll.documentView.subviews)
            if ([v.identifier hasPrefix:@"toggleSystemPorts"]) sysBtn=(NSButton *)v;
        assert(sysBtn);
        [sysBtn sendAction:sysBtn.action to:sysBtn.target];
        NSView *systemCard=nil;
        for (NSView *v in sd_ui_main_panel().scroll.documentView.subviews) {
            if ([v.identifier hasPrefix:@"toggleSystemPorts"]) sysBtn=(NSButton *)v;
            for (NSView *sub in v.subviews)
                if ([sub isKindOfClass:NSTextField.class] && [[(NSTextField *)sub stringValue] isEqual:@"rapportd"]) systemCard=v;
        }
        assert(systemCard && NSMinY(systemCard.frame)>NSMaxY(sysBtn.frame) && NSMinX(systemCard.frame)>10);
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[4]]; // Disks still off
        assert(sd_ui_main_panel().moduleSwitch.state == NSControlStateValueOff);
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[11]]; // Folders hides moduleSwitch & pinButton
        assert(sd_ui_main_panel().moduleSwitch.hidden && sd_ui_main_panel().pinButton.hidden);
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[12]]; // Settings hides moduleSwitch
        assert(sd_ui_main_panel().moduleSwitch.hidden);
        sd_menu_snapshot((const uint8_t *)stage1_snap, strlen(stage1_snap));
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[2]];
        assert(sd_ui_main_panel().moduleSwitch.state == NSControlStateValueOn);
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[0]];
        SDSlider *retained=sd_ui_main_panel().caches[0].sliders.firstObject;
        [sd_ui_window() performClose:nil];
        assert(!sd_ui_window() && !sd_ui_main_panel());
        sd_menu_raise();
        assert(sd_ui_window().visible && sd_ui_main_panel().sliders.count > 0);
        assert(sd_ui_main_panel().sliders.firstObject!=retained);
        assert([NSApp sendAction:statusMenu.itemArray[0].action to:statusMenu.itemArray[0].target from:statusMenu.itemArray[0]]);
        assert([sd_ui_main_panel().heading.stringValue isEqual:@"Settings"]);
        while (sd_menu_poll(command, sizeof(command)) > 0) {}
        assert([NSApp sendAction:statusMenu.itemArray.lastObject.action to:statusMenu.itemArray.lastObject.target from:statusMenu.itemArray.lastObject]);
        assert(sd_menu_poll(command, sizeof(command)) == 1 && !strcmp((char *)command,"quit\t0\t0"));
        const char *onlyAudio = "section\tAudio\ninfo\tSpeakers\nsection\tSettings\n";
        sd_menu_snapshot((const uint8_t *)onlyAudio,strlen(onlyAudio));
        sd_ui_set_pins(YES, YES);
        NSStatusBarButton *pin = sd_ui_display_item().button;
        [pin sendAction:pin.action to:pin.target];
        assert(!sd_ui_menu_panel().visible || [sd_ui_small_panel().heading.stringValue isEqual:@"Displays"]);
        sd_ui_close_menu_panel();
        NSStatusBarButton *bar = sd_ui_main_item().button;
        assert(bar.trackingAreas.count > 0);
        [bar sendAction:bar.action to:bar.target];
        assert(sd_ui_menu_panel().visible);
        [bar sendAction:bar.action to:bar.target];
        assert(!sd_ui_menu_panel().visible);
        assert(sd_ui_dynamic_row_height(@[@"perm",@"1",@"Not requested",@"0",@"Camera"]) >= 110);
        assert(sd_ui_dynamic_row_height(@[@"cameraPreview",@"1"]) >= 180);
        assert([bar.target respondsToSelector:@selector(mouseEntered:)]);
        BOOL tracksDrag=NO;
        for (NSTrackingArea *tracking in bar.trackingAreas)
            if (tracking.owner==bar.target && (tracking.options & NSTrackingEnabledDuringMouseDrag)) tracksDrag=YES;
        assert(tracksDrag);
        [b render:@"section\tDisplays\nslider\tnative\t1\t24\t0\t100\t1\tBuilt-in Retina Display\n"];
        BOOL wrapped=NO;
        for (NSView *v in b.scroll.documentView.subviews)
            if ([v.toolTip isEqual:@"Built-in Retina Display"]) wrapped=[(NSTextField *)v maximumNumberOfLines]==2;
        assert(wrapped);
        SDPanel *camera=[[SDPanel alloc] initCompact:YES];
        camera.selected=9;
        [camera render:@"section\tCamera\nperm\t1\tNot requested\t0\tCamera\n"];
        for (NSView *card in camera.scroll.documentView.subviews) for (NSView *sub in card.subviews) {
            if (![sub isKindOfClass:NSTextField.class]) continue;
            NSTextField *field=(id)sub;
            assert(field.font.pointSize>=12 && NSContainsRect(card.bounds,field.frame));
            assert([field.cell cellSizeForBounds:field.bounds].height<=NSHeight(field.frame)+1);
        }
        const char *shelf="section\tShelf\nshelfdrop\t0\nsection\tSettings\n";
        sd_ui_set_shelf_pinned(YES);
        sd_menu_snapshot((const uint8_t *)shelf,strlen(shelf));
        sd_ui_show_shelf_for_drag(NO,YES);
        assert(!sd_ui_menu_panel().visible);
        sd_ui_show_shelf_for_drag(YES,NO);
        assert(!sd_ui_menu_panel().visible);
        sd_ui_show_shelf_for_drag(YES,YES);
        while(sd_menu_poll(command,sizeof command)>0){}
        assert(sd_ui_menu_panel().visible && sd_ui_small_panel().navigation.hidden);
        assert([sd_ui_small_panel().heading.stringValue isEqual:@"Shelf"]);
        assert([sd_ui_small_panel().view.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        sd_ui_close_menu_panel();
        assert(![sd_ui_small_panel().view.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        sd_ui_set_shelf_pinned(NO);
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSArray *original=[defaults arrayForKey:@"SDShelfPaths"];
        [defaults setObject:@[] forKey:@"SDShelfPaths"];
        NSView *emptyShelf=[[NSView alloc] initWithFrame:NSMakeRect(0,0,380,250)];
        sd_ui_add_dynamic_row(emptyShelf,@[@"shelfdrop",@"0"],0,380,nil,NULL);
        assert(sd_ui_dynamic_row_height(@[@"shelfdrop",@"0"]) >= 240);
        NSView *drop=emptyShelf.subviews.firstObject;
        assert(![drop.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        sd_ui_layout_shelf_drop(emptyShelf,420);
        assert(NSHeight(drop.frame)>=400 && NSHeight(emptyShelf.frame)>=420);
        for (NSView *child in drop.subviews) assert(NSContainsRect(drop.bounds,child.frame));
        sd_ui_layout_shelf_drop(emptyShelf,250);
        assert(NSHeight(drop.frame)>=230 && NSHeight(drop.frame)<270);
        SDPanel *shelfMain=[[SDPanel alloc] initCompact:NO];
        shelfMain.selected=8;
        [shelfMain render:@"section\tShelf\nshelfdrop\t0\n"];
        [shelfMain.view setFrameSize:NSMakeSize(660,500)];
        [shelfMain layoutPanel];
        NSView *mainDrop=nil;
        for (NSView *v in shelfMain.scroll.documentView.subviews)
            if (v.class==NSClassFromString(@"SDShelfDropView")) mainDrop=v;
        assert(mainDrop && NSHeight(mainDrop.frame)>=NSHeight(shelfMain.scroll.contentView.bounds)-16);
        SDPanel *shelfMenu=[[SDPanel alloc] initCompact:YES];
        shelfMenu.selected=8;
        [shelfMenu render:@"section\tDisplays\nsection\tAudio\nsection\tSystem\nsection\tNetwork\nsection\tDisks\nsection\tPorts\nsection\tAI Agents\nsection\tQuick Toggles\nsection\tShelf\nshelfdrop\t0\nsection\tCamera\nsection\tDock Preview\n"];
        NSView *menuDrop=nil;
        for (NSView *v in shelfMenu.scroll.documentView.subviews)
            if (v.class==NSClassFromString(@"SDShelfDropView")) menuDrop=v;
        assert(menuDrop && NSHeight(menuDrop.frame)>=NSHeight(shelfMenu.scroll.contentView.bounds)-16);
        NSArray *files=@[@"/tmp/one.txt",@"/tmp/two.txt"];
        [defaults setObject:files forKey:@"SDShelfPaths"];
        NSView *body=[[NSView alloc] initWithFrame:NSMakeRect(0,0,380,250)];
        sd_ui_add_dynamic_row(body,@[@"shelfdrop",@"2"],0,380,nil,NULL);
        CGFloat height=sd_ui_dynamic_row_height(@[@"shelfdrop",@"2"]);
        if (original) [defaults setObject:original forKey:@"SDShelfPaths"]; else [defaults removeObjectForKey:@"SDShelfPaths"];
        assert(height<200);
        sd_ui_layout_shelf_drop(body,420);
        NSView *populatedDrop=nil;
        for (NSView *v in body.subviews) if (v.class==NSClassFromString(@"SDShelfDropView")) populatedDrop=v;
        assert(populatedDrop && NSHeight(populatedDrop.frame)>=400);

        // Live Activities Quick Toggle balanced row states (locked by folders, shown, hidden).
        assert(sd_ui_dynamic_row_height(@[@"liveActivitiesToggle",@"0",@"0"]) == 62);
        NSView *laLocked=[[NSView alloc] initWithFrame:NSMakeRect(0,0,380,96)];
        assert(sd_ui_add_dynamic_row(laLocked,@[@"liveActivitiesToggle",@"1",@"0"],0,380,nil,NULL));
        NSButton *lockedBtn=nil;
        for (NSView *card in laLocked.subviews)
            for (NSView *sub in card.subviews)
                if ([sub isKindOfClass:NSButton.class]) lockedBtn=(NSButton *)sub;
        assert(lockedBtn && !lockedBtn.enabled && [lockedBtn.accessibilityValue isEqual:@"Hidden by folders"]);

        NSView *laShown=[[NSView alloc] initWithFrame:NSMakeRect(0,0,380,96)];
        assert(sd_ui_add_dynamic_row(laShown,@[@"liveActivitiesToggle",@"0",@"0"],0,380,nil,NULL));
        NSButton *shownBtn=nil;
        for (NSView *card in laShown.subviews)
            for (NSView *sub in card.subviews)
                if ([sub isKindOfClass:NSButton.class]) shownBtn=(NSButton *)sub;
        assert(shownBtn && shownBtn.enabled && [shownBtn.accessibilityValue isEqual:@"Shown"]);

        NSView *laHidden=[[NSView alloc] initWithFrame:NSMakeRect(0,0,380,96)];
        assert(sd_ui_add_dynamic_row(laHidden,@[@"liveActivitiesToggle",@"0",@"1"],0,380,nil,NULL));
        NSButton *hiddenBtn=nil;
        for (NSView *card in laHidden.subviews)
            for (NSView *sub in card.subviews)
                if ([sub isKindOfClass:NSButton.class]) hiddenBtn=(NSButton *)sub;
        assert(hiddenBtn && hiddenBtn.enabled && [hiddenBtn.accessibilityValue isEqual:@"Hidden"]);

        assert([sd_camera_gravity() isEqual:AVLayerVideoGravityResizeAspectFill]);
        assert(sd_permission_wait(-1,YES)==1000 && sd_permission_wait(5,YES)==5 && sd_permission_wait(-1,NO)==-1);
        assert([sd_shelf_remaining(files,@[files[0]],NSDragOperationNone) isEqual:files]);
        assert([sd_shelf_remaining(files,@[files[0]],NSDragOperationMove) isEqual:@[files[1]]]);
        assert(!sd_shelf_remaining(files,files,NSDragOperationCopy).count);
        NSUInteger sources=0;
        NSDraggingSession *fakeSession = (NSDraggingSession *)NSNull.null;
        for (NSView *item in body.subviews) {
            for (NSView *candidate in [item.subviews arrayByAddingObject:item]) {
                if (![candidate conformsToProtocol:@protocol(NSDraggingSource)]) continue;
                sources++;
                id<NSDraggingSource> src = (id<NSDraggingSource>)candidate;
                assert([src draggingSession:fakeSession sourceOperationMaskForDraggingContext:NSDraggingContextOutsideApplication] == NSDragOperationCopy);
                assert([src draggingSession:fakeSession sourceOperationMaskForDraggingContext:NSDraggingContextWithinApplication] == NSDragOperationNone);
            }
        }
        assert(sources==3);

        // Whole-root drop operation including heading, rail, blank and actual
        // file card. The existing card must remain a source, never shadow the
        // enclosing destination. Fixture paths live only in a unique temp dir.
        NSString *temp = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert([NSFileManager.defaultManager createDirectoryAtPath:temp withIntermediateDirectories:YES attributes:nil error:nil]);
        NSString *newFile = [temp stringByAppendingPathComponent:@"one.txt"];
        NSString *otherFile = [temp stringByAppendingPathComponent:@"two.txt"];
        assert([NSFileManager.defaultManager createFileAtPath:newFile contents:NSData.data attributes:nil]);
        assert([NSFileManager.defaultManager createFileAtPath:otherFile contents:NSData.data attributes:nil]);
        [defaults setObject:@[] forKey:@"SDShelfPaths"];
        const char *shelfWhole="section\tDisplays\nsection\tShelf\nshelfdrop\t0\nsection\tSettings\n";
        sd_menu_snapshot((const uint8_t *)shelfWhole,strlen(shelfWhole));
        SDPanel *activeMain = sd_ui_main_panel();
        [activeMain tab:activeMain.tabs[8]];
        sd_menu_raise();
        NSView *contentRoot = activeMain.view;
        NSView *railRoot = activeMain.sidebarController.view;
        assert([contentRoot.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        assert([railRoot.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        NSPoint headingPoint = shelfCenter(contentRoot, activeMain.heading);
        NSPoint railPoint = shelfCenter(railRoot, activeMain.tabs[8]);
        assert(shelfDestinationAt(contentRoot, headingPoint) == contentRoot);
        assert(shelfDestinationAt(railRoot, railPoint) == railRoot);
        assert(shelfDestinationAt(contentRoot, NSMakePoint(2, 2)) == contentRoot);
        NSPoint tabHit = [railRoot convertPoint:railPoint toView:railRoot.superview];
        assert([railRoot hitTest:tabHit] == activeMain.tabs[8]); // no hover overlay steals clicks
        SDFakeShelfDrag *drag = [SDFakeShelfDrag new];
        drag.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
        drag.draggingSourceOperationMask = NSDragOperationCopy | NSDragOperationMove;
        assert(([drag.draggingPasteboard writeObjects:@[[NSURL fileURLWithPath:newFile], [NSURL fileURLWithPath:newFile]]]));
        id<NSDraggingInfo> sender = (id<NSDraggingInfo>)drag;
        drag.draggingLocation = [contentRoot convertPoint:headingPoint toView:nil];
        id<NSDraggingDestination> dst = (id<NSDraggingDestination>)shelfDestinationAt(contentRoot, headingPoint);
        assert([dst draggingEntered:sender] == NSDragOperationCopy);
        assert(shelfHighlighted(contentRoot) && shelfHighlighted(railRoot));
        assert([dst prepareForDragOperation:sender] && [dst performDragOperation:sender]);
        assert(!shelfHighlighted(contentRoot) && !shelfHighlighted(railRoot));
        assert([[defaults arrayForKey:@"SDShelfPaths"] isEqual:@[newFile.stringByStandardizingPath]]);
        [activeMain render:[NSString stringWithUTF8String:shelfWhole]];
        NSView *actualCard = nil;
        for (NSView *parent in activeMain.scroll.documentView.subviews)
            for (NSView *child in parent.subviews)
                if ([child conformsToProtocol:@protocol(NSDraggingSource)] && child.toolTip.length) actualCard = child;
        assert(actualCard);
        assert(![actualCard.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        NSPoint cardPoint = shelfCenter(contentRoot, actualCard);
        assert(shelfDestinationAt(contentRoot, cardPoint) == contentRoot);
        assert([[actualCard hitTest:[actualCard convertPoint:NSMakePoint(NSMidX(actualCard.bounds),NSMidY(actualCard.bounds)) toView:actualCard.superview]] isEqual:actualCard]);
        [drag.draggingPasteboard clearContents];
        assert([drag.draggingPasteboard writeObjects:@[[NSURL fileURLWithPath:otherFile]]]);
        drag.draggingLocation = [contentRoot convertPoint:cardPoint toView:nil];
        dst = (id<NSDraggingDestination>)shelfDestinationAt(contentRoot, cardPoint);
        assert([dst draggingEntered:sender] == NSDragOperationCopy && [dst performDragOperation:sender]);
        assert([defaults arrayForKey:@"SDShelfPaths"].count == 2);
        // Existing Shelf local source never receives or stages its own drag.
        drag.draggingSource = actualCard;
        assert([dst draggingEntered:sender] == NSDragOperationNone && ![dst performDragOperation:sender]);
        drag.draggingSource = nil;
        drag.draggingSourceOperationMask = NSDragOperationMove;
        assert([dst draggingEntered:sender] == NSDragOperationNone && ![dst performDragOperation:sender]);
        drag.draggingSourceOperationMask = NSDragOperationCopy;
        [drag.draggingPasteboard clearContents];
        assert([drag.draggingPasteboard writeObjects:@[[NSURL URLWithString:@"https://example.com/file"]]]);
        assert([dst draggingEntered:sender] == NSDragOperationNone && ![dst performDragOperation:sender]);
        [drag.draggingPasteboard clearContents];
        assert([drag.draggingPasteboard writeObjects:@[[NSURL fileURLWithPath:[temp stringByAppendingPathComponent:@"missing"]]]]);
        assert(![dst performDragOperation:sender]); // syntactically valid but nonexistent
        [drag.draggingPasteboard clearContents];
        assert([drag.draggingPasteboard writeObjects:@[[NSURL fileURLWithPath:newFile]]]);
        id<NSDraggingDestination> railDrop = (id<NSDraggingDestination>)shelfDestinationAt(railRoot,railPoint);
        assert([railDrop draggingEntered:sender] == NSDragOperationCopy);
        [railDrop draggingExited:sender];
        assert(!shelfHighlighted(contentRoot) && !shelfHighlighted(railRoot));
        assert([railDrop performDragOperation:sender]);
        assert([defaults arrayForKey:@"SDShelfPaths"].count == 2); // duplicate ignored
        [activeMain tab:activeMain.tabs[0]];
        assert(![contentRoot.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        assert(![railRoot.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        assert(![railDrop performDragOperation:sender]);

        // General popover opens Shelf with its own rail; root covers both rail
        // and heading while a populated card still supports source drag-out.
        sd_ui_show_shelf_for_drag(NO,YES);
        assert(!sd_ui_menu_panel().visible);
        sd_ui_show_shelf_for_drag(YES,NO);
        assert(!sd_ui_menu_panel().visible);
        sd_ui_show_shelf_for_drag(YES,YES);
        assert(sd_ui_menu_panel().visible && !sd_ui_small_panel().navigation.hidden);
        SDPanel *wholeMenu = sd_ui_small_panel();
        NSView *menuRoot = wholeMenu.view;
        assert([wholeMenu.heading.stringValue isEqual:@"Shelf"]);
        assert([menuRoot.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        NSPoint menuHeading = shelfCenter(menuRoot, wholeMenu.heading);
        NSPoint menuRail = shelfCenter(menuRoot, wholeMenu.tabs[8]);
        assert(shelfDestinationAt(menuRoot, menuHeading) == menuRoot);
        assert(shelfDestinationAt(menuRoot, menuRail) == menuRoot);
        id<NSDraggingDestination> menuDst = (id<NSDraggingDestination>)menuRoot;
        assert([menuDst draggingEntered:sender] == NSDragOperationCopy && shelfHighlighted(menuRoot));
        sd_ui_close_menu_panel();
        assert(!shelfHighlighted(menuRoot));
        assert(![menuRoot.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        assert(![menuDst performDragOperation:sender]);

        [activeMain tab:activeMain.tabs[8]];
        assert([contentRoot.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        [activeMain render:@"section\tDisplays\n"]; // Shelf disabled in snapshot
        assert(![contentRoot.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        assert(![railRoot.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        assert(![(id<NSDraggingDestination>)contentRoot performDragOperation:sender]);
        [drag.draggingPasteboard releaseGlobally];
        if (original) [defaults setObject:original forKey:@"SDShelfPaths"]; else [defaults removeObjectForKey:@"SDShelfPaths"];
        [NSFileManager.defaultManager removeItemAtPath:temp error:nil];
        sd_refresh_panels();
        SDPanel *cam=[[SDPanel alloc] initCompact:NO];
        cam.selected=9;
        [cam render:@"section\tCamera\ncameraPreview\t1\n"];
        SDTabCache *cached=cam.caches[9];
        assert(cached.body.subviews.count);
        NSPopUpButton *cameraPicker=nil;
        for (NSView *v in cached.body.subviews)
            if ([v.identifier isEqual:@"cameraDevice"]) cameraPicker=(NSPopUpButton *)v;
        assert(cameraPicker && cameraPicker.numberOfItems>=1);
        assert([cameraPicker.itemArray.firstObject.representedObject isEqual:@""]);
        assert(cameraPicker.accessibilityLabel.length && cameraPicker.action);
        SDPanel *otherCam=[[SDPanel alloc] initCompact:YES];
        otherCam.selected=9;
        [otherCam render:@"section\tCamera\ncameraPreview\t1\n"];
        NSPopUpButton *secondPicker=nil;
        for (NSView *v in otherCam.caches[9].body.subviews)
            if ([v.identifier isEqual:@"cameraDevice"]) secondPicker=(NSPopUpButton *)v;
        assert(secondPicker && [cameraPicker.selectedItem.representedObject isEqual:secondPicker.selectedItem.representedObject]);
        NSString *savedCamera=[defaults stringForKey:@"SDCameraDeviceID"];
        if (cameraPicker.numberOfItems>1) {
            [cameraPicker selectItemAtIndex:1];
            NSString *choice=cameraPicker.selectedItem.representedObject;
            assert([cameraPicker sendAction:cameraPicker.action to:cameraPicker.target]);
            assert([secondPicker.selectedItem.representedObject isEqual:choice]);
            assert([sd_camera_picker(NSZeroRect).selectedItem.representedObject isEqual:choice]);
            [secondPicker selectItemAtIndex:0];
            assert([secondPicker sendAction:secondPicker.action to:secondPicker.target]);
            assert(cameraPicker.indexOfSelectedItem==0);
        }
        // A disconnected choice falls back to a camera that works and is kept for its return.
        NSArray *both=@[@"built-in",@"usb"];
        assert([sd_camera_order(@"usb",@"built-in",both) isEqual:(@[@"usb",@"built-in"])]);
        assert([sd_camera_order(@"gone",@"built-in",both) isEqual:both]);
        assert([sd_camera_order(@"",@"usb",both) isEqual:(@[@"usb",@"built-in"])]);
        assert([sd_camera_order(@"gone",nil,both) isEqual:both]);
        assert(!sd_camera_order(@"gone",@"gone",@[]).count);
        NSMutableArray *tried=[NSMutableArray new];
        assert([sd_camera_first_working(both,^BOOL(NSString *uid) { [tried addObject:uid]; return [uid isEqual:@"usb"]; }) isEqual:@"usb"]);
        assert([tried isEqual:both]);
        assert(!sd_camera_first_working(both,^BOOL(NSString *uid) { return NO; }));
        [defaults setObject:@"unplugged-fixture" forKey:@"SDCameraDeviceID"];
        NSPopUpButton *missing=sd_camera_picker(NSZeroRect);
        if (missing.numberOfItems>1) {
            assert(missing.indexOfSelectedItem>0 && missing.toolTip.length);
            assert(![missing.selectedItem.representedObject isEqual:@"unplugged-fixture"]);
        }
        assert([[defaults stringForKey:@"SDCameraDeviceID"] isEqual:@"unplugged-fixture"]);
        if (savedCamera) [defaults setObject:savedCamera forKey:@"SDCameraDeviceID"];
        else [defaults removeObjectForKey:@"SDCameraDeviceID"];
        [cam tab:cam.tabs[0]];
        assert(!cached.body.subviews.count);
        // Dock Preview pure geometry helpers (standard + auto-hide bottom/left/right)
        NSRect sf = NSMakeRect(0, 0, 1440, 900);
        NSRect vfBottom = NSMakeRect(0, 64, 1440, 811);
        NSRect vfAuto = NSMakeRect(0, 0, 1440, 875);
        assert(sd_dock_hit_strip_for_orientation(NSMakePoint(400, 30), sf, vfBottom, @"bottom"));
        assert(!sd_dock_hit_strip_for_orientation(NSMakePoint(400, 300), sf, vfBottom, @"bottom"));
        assert(sd_dock_hit_strip_for_orientation(NSMakePoint(400, 80), sf, vfAuto, @"bottom"));
        assert(!sd_dock_hit_strip_for_orientation(NSMakePoint(20, 400), sf, vfAuto, @"bottom"));
        assert(sd_dock_hit_strip_for_orientation(NSMakePoint(20, 400), sf, vfAuto, @"left"));
        assert(!sd_dock_hit_strip_for_orientation(NSMakePoint(1420, 400), sf, vfAuto, @"left"));
        assert(sd_dock_hit_strip_for_orientation(NSMakePoint(1420, 400), sf, vfAuto, @"right"));
        NSPoint pop = sd_dock_popup_origin_for_orientation(NSMakeRect(10, 8, 48, 48), NSMakeSize(220, 160), sf, vfBottom, @"bottom");
        assert(pop.x >= 8 && pop.y == 66);
        NSPoint popGap = sd_dock_popup_origin_for_orientation_gap(NSMakeRect(10, 8, 48, 48), NSMakeSize(220, 160), sf, vfBottom, @"bottom", 28.0);
        assert(popGap.x >= 8 && popGap.y == 84);
        NSPoint popLeft = sd_dock_popup_origin_for_orientation(NSMakeRect(8, 300, 48, 48), NSMakeSize(220, 160), sf, vfAuto, @"left");
        assert(popLeft.x == 66);
        NSPoint popRight = sd_dock_popup_origin_for_orientation(NSMakeRect(1384, 300, 48, 48), NSMakeSize(220, 160), sf, vfAuto, @"right");
        assert(popRight.x == 1154);
        sd_menu_remove();
        assert(installedWake == NULL);
        // Canonical section registry shared by panel_view.m and menu.m
        assert(sd_ui_sections(NO).count == 11);
        assert(sd_ui_sections(YES).count == 13);
        assert([sd_ui_section_symbol(@"Displays") isEqual:@"display"]);
        assert([sd_ui_section_symbol(@"Folders") isEqual:@"folder"]);
        assert([sd_ui_section_symbol(@"Settings") isEqual:@"gearshape"]);
        assert(sd_ui_section_symbol(@"Missing") == nil);

        // (a) sd_ui_icon_for_path_size returns real non-template folder icon for /Applications
        NSImage *appsIcon = sd_ui_icon_for_path_size(@"/Applications", @"app", 64);
        assert(appsIcon && !appsIcon.isTemplate && appsIcon.size.width >= 32);

        // (b) sd_shelf_drag_paths ignores private folder-item drags even with a valid file URL
        NSPasteboard *folderPB = [NSPasteboard pasteboardWithUniqueName];
        [folderPB clearContents];
        NSPasteboardItem *folderItem = [NSPasteboardItem new];
        [folderItem setString:@"{}" forType:@"local.signaldeck.folder-item"];
        [folderItem setString:[NSURL fileURLWithPath:@"/Applications"].absoluteString forType:NSPasteboardTypeFileURL];
        [folderPB writeObjects:@[folderItem]];
        SDFakeShelfDrag *folderDrag = [SDFakeShelfDrag new];
        folderDrag.draggingPasteboard = folderPB;
        assert(sd_shelf_drag_paths((id<NSDraggingInfo>)folderDrag, NO).count == 0);
        [folderPB releaseGlobally];

        // (c) Dock folder tiles allow Link/Copy/Delete (never Move) outside and Move inside
        Class tileCls = NSClassFromString(@"SDFolderTileButton");
        assert(tileCls);
        id dockTile = [[tileCls alloc] initWithFrame:NSMakeRect(0, 0, 64, 64)];
        [dockTile setValue:@YES forKey:@"isDockTile"];
        id<NSDraggingSource> dragSrc = (id<NSDraggingSource>)dockTile;
        id dummySession = [NSObject new];
        NSDragOperation outsideOps = [dragSrc draggingSession:dummySession sourceOperationMaskForDraggingContext:NSDraggingContextOutsideApplication];
        assert(outsideOps == (NSDragOperationLink | NSDragOperationCopy | NSDragOperationDelete));
        assert((outsideOps & NSDragOperationMove) == 0);
        NSDragOperation insideOps = [dragSrc draggingSession:dummySession sourceOperationMaskForDraggingContext:NSDraggingContextWithinApplication];
        assert(insideOps == NSDragOperationMove);

        puts("AppKit panels, Liquid Glass, native sliders and accessibility passed");
    }
}
