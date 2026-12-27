#import "menu_internal.h"
#include <assert.h>
#include <math.h>
#include <string.h>

static void (*installedWake)(void) = NULL;
static int pumpCalls = 0;
void sd_job_set_wake(void (*cb)(void)) { installedWake = cb; }
void sd_blood_pump(uint64_t box_id) { (void)box_id; pumpCalls++; }

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        SDPanel *a = [[SDPanel alloc] initCompact:NO], *b = [[SDPanel alloc] initCompact:YES];
        assert(a.tabs.count == 12 && b.tabs.count == 2);
        assert(a.refresh.bezelStyle == NSBezelStyleCircular);
        if (@available(macOS 26.0, *)) {
            assert([a.view isKindOfClass:SDSurfaceView.class]);
            assert(a.sidebarController != nil);
            assert(![a.selection isKindOfClass:NSGlassEffectView.class]);
            assert([b.view isKindOfClass:NSVisualEffectView.class]);
            assert(((NSVisualEffectView *)b.view).material == NSVisualEffectMaterialPopover);
            assert([b.navigation isKindOfClass:NSGlassEffectView.class]);
            assert(![b.selection isKindOfClass:NSGlassEffectView.class]);
            NSView *parent = b.tabs.firstObject.superview;
            while (parent && ![parent isKindOfClass:NSGlassEffectView.class]) parent = parent.superview;
            assert(parent == b.navigation);
        }
        assert(!a.scroll.automaticallyAdjustsContentInsets && !b.scroll.automaticallyAdjustsContentInsets);
        NSString *first = @"section\tDisplays\nslider\tbrightness\t4\t50\t1\t100\t1\tZQE-CBA\nslider\tnative\t1\t0\t0\t100\t1\tBuilt-in Display\n";
        [a render:first]; [b render:first];
        SDSlider *thumb = a.sliders.firstObject;
        assert(NSMaxX(b.tabs.firstObject.frame) < NSMinX(b.scroll.frame));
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
        NSSwitch *audioPin = [a.scroll.documentView subviews].lastObject;
        SDSlider *volSlider = a.sliders.firstObject;
        [a render:@"section\tAudio\nslider\tvolume\t75\t28\t0\t100\t1\tMacBook Pro Speakers\naction\tpinAudio\t0\t1\t1\tAudio in menu bar\n"];
        assert(audioPin == [a.scroll.documentView subviews].lastObject && audioPin.state == 1 && a.sliders.firstObject == volSlider);
        b.selected = 1;
        [b render:@"section\tAudio\nslider\tvolume\t75\t28\t0\t100\t1\tMacBook Pro Speakers\naction\tpinAudio\t0\t1\t1\tAudio in menu bar\n"];
        assert(![[b.scroll.documentView subviews].lastObject isKindOfClass:NSSwitch.class]);
        b.selected = 0;
        a.selected = 11; // Settings
        [a render:@"section\tSettings\naction\tfloating\t0\t0\t1\tKeep window on top\naction\tautostart\t0\t0\t1\tLaunch at login\n"];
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
        assert(installedWake != NULL);
        NSImage *brand = sd_ui_brand_status_icon();
        assert(brand != nil && brand.isTemplate && NSEqualSizes(brand.size, NSMakeSize(18, 18)));
        assert(sd_ui_main_item().button.image == brand);
        assert(sd_ui_menu_panel() == nil && sd_ui_small_panel() == nil);
        sd_menu_snapshot((const uint8_t *)first.UTF8String, strlen(first.UTF8String));
        for (int tick = 0; tick < 40 && !NSApp.active; tick++) sd_menu_wait(50, 0);
        sd_menu_wait(120, 0);
        assert([sd_ui_main_item().button sendAction:sd_ui_main_item().button.action to:sd_ui_main_item().button.target]);
        sd_menu_wait(160, 0);
        assert(sd_ui_window().visible && sd_ui_menu_panel().visible && [sd_ui_menu_panel() isKindOfClass:SDMenuPanel.class]);
        assert(!(sd_ui_menu_panel().styleMask & NSWindowStyleMaskTitled));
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
        sd_ui_close_menu_panel();
        assert(!sd_ui_menu_panel().visible && sd_ui_small_panel().sliders.count == 0 && sd_ui_small_panel().needsRender);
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
        assert(sd_ui_main_panel().tabs.count == 12);
        assert(NSContainsRect(sd_ui_main_panel().navigation.bounds, sd_ui_main_panel().tabs[0].frame));
        assert(NSContainsRect(sd_ui_main_panel().sidebarController.view.bounds, sd_ui_main_panel().tabs[0].frame));
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[2]]; // System
        assert(!sd_ui_main_panel().tabs[2].hidden);
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[11]]; // Settings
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
            "info\tStatus: Online\n"
            "section\tPorts\n"
            "info\t:3000 node\n"
            "section\tSettings\n"
            "action\thideDock\t0\t0\t1\tHide from Dock\n";
        sd_menu_snapshot((const uint8_t *)ext_snap, strlen(ext_snap));
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[3]]; // Network
        assert(sd_ui_main_panel().moduleSwitch.state == NSControlStateValueOn);
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[4]]; // Disks still off
        assert(sd_ui_main_panel().moduleSwitch.state == NSControlStateValueOff);
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[11]]; // Settings hides moduleSwitch
        assert(sd_ui_main_panel().moduleSwitch.hidden);
        sd_menu_snapshot((const uint8_t *)stage1_snap, strlen(stage1_snap));
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[2]];
        assert(sd_ui_main_panel().moduleSwitch.state == NSControlStateValueOn);
        [sd_ui_window() performClose:nil];
        assert(!sd_ui_window().visible && sd_ui_main_panel().sliders.count == 0);
        [sd_ui_main_panel() tab:sd_ui_main_panel().tabs[0]];
        sd_menu_raise();
        assert(sd_ui_window().visible && sd_ui_main_panel().sliders.count > 0);
        sd_menu_remove();
        assert(installedWake == NULL);
        puts("AppKit panels, Liquid Glass, native sliders and accessibility passed");
    }
}
