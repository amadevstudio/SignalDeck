#import "menu.m"
#include <assert.h>

static void (*installedWake)(void) = NULL;
static int pumpCalls = 0;
void sd_job_set_wake(void (*cb)(void)) { installedWake = cb; }
void sd_blood_pump(uint64_t box_id) { (void)box_id; pumpCalls++; }

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        SDPanel *a = [[SDPanel alloc] initCompact:NO], *b = [[SDPanel alloc] initCompact:YES];
        assert(a.tabs.count == 3 && b.tabs.count == 2);
        assert(a.refresh.bezelStyle == NSBezelStyleCircular);
        if (@available(macOS 26.0, *)) {
            // Main window: opaque content surface + separate sidebar VC for native NSSplitViewController.
            assert([a.view isKindOfClass:SDSurfaceView.class]);
            assert(a.sidebarController != nil);
            assert(![a.selection isKindOfClass:NSGlassEffectView.class]);
            // Menu bar panel: BehindWindow popover vibrancy + Liquid Glass rail.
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
        // Only the external monitor gets Hardware/Software mode popup; built-in native does not.
        assert([[a.scroll.documentView subviews] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id v, NSDictionary *bindings) {
            (void)bindings; return [v isKindOfClass:NSPopUpButton.class];
        }]].count == 1);
        assert([a.sliders.lastObject.identifier isEqualToString:@"brightness\t1"] && a.sliders.lastObject.minValue == 0);
        // Native macOS NSSlider (no custom fake glass lens subviews).
        assert([thumb isKindOfClass:NSSlider.class]);
        assert(thumb.subviews.count == 0);
        assert(thumb.continuous && thumb.accessibilityLabel.length && thumb.trackFillColor);
        assert(thumb.doubleValue == 50);
        [thumb accessibilityPerformIncrement];
        assert(thumb.doubleValue == 51);
        NSString *next = [first stringByReplacingOccurrencesOfString:@"50" withString:@"51"];
        [a render:next]; [b render:next];
        assert(a.sliders.firstObject == thumb && b.sliders.firstObject.doubleValue == 51);
        // Built-in display reporting 0% must clamp slider cleanly while displaying 0%.
        NSString *zero = [first stringByReplacingOccurrencesOfString:@"50" withString:@"0"];
        [a render:zero];
        assert(a.sliders.firstObject == thumb && thumb.doubleValue == 1 && [thumb.percent.stringValue isEqualToString:@"0%"]);
        [a render:next];
        thumb.dragging = YES;
        [a render:[next stringByAppendingString:@"slider\tbrightness\t2\t61\t1\t100\t1\tDisplay\n"]];
        assert(a.sliders.firstObject == thumb && a.needsRender);
        thumb.dragging = NO;
        // Deferred structural update applies cleanly as soon as drag ends.
        snapshot = [next stringByAppendingString:@"slider\tbrightness\t2\t61\t1\t100\t1\tDisplay\n"];
        [a renderIfNeeded];
        assert(a.sliders.count == 3 && !a.needsRender);
        snapshot = nil;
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
        a.selected = 2;
        [a render:@"section\tSettings\naction\tfloating\t0\t0\t1\tKeep window on top\naction\tautostart\t0\t0\t1\tLaunch at login\n"];
        NSSwitch *toggle = [a.scroll.documentView subviews].lastObject;
        assert([toggle isKindOfClass:NSSwitch.class] && [toggle.identifier isEqualToString:@"autostart"]);
        [a render:@"section\tSettings\naction\tfloating\t0\t1\t1\tKeep window on top\naction\tautostart\t0\t1\t1\tLaunch at login\n"];
        assert(toggle == [a.scroll.documentView subviews].lastObject && toggle.state == 1);
        NSString *suite = NSUUID.UUID.UUIDString;
        NSUserDefaults *store = [[NSUserDefaults alloc] initWithSuiteName:suite];
        saveGain(store, @"one.player", 41);
        saveGain(store, @"two.player", 0);
        store = [[NSUserDefaults alloc] initWithSuiteName:suite];
        assert(savedGain(store, @"one.player") == 41 && savedGain(store, @"two.player") == 0);
        saveGain(store, @"one.player", 100);
        assert(savedGain(store, @"one.player") == -1 && savedGain(store, nil) == -1);
        [store removePersistentDomainForName:suite];

        assert(sd_menu_install() == 0);
        assert(installedWake != NULL);
        // Menu panel is lazy-allocated (not created at launch before opening).
        assert(menuPanel == nil && smallPanel == nil);
        sd_menu_snapshot((const uint8_t *)first.UTF8String, strlen(first.UTF8String));
        for (int tick = 0; tick < 40 && !NSApp.active; tick++) sd_menu_wait(50, 0);
        sd_menu_wait(120, 0);
        assert([item.button sendAction:item.button.action to:item.button.target]);
        sd_menu_wait(160, 0);
        assert(window.visible && menuPanel.visible && [menuPanel isKindOfClass:SDMenuPanel.class]);
        assert(!(menuPanel.styleMask & NSWindowStyleMaskTitled));
        [smallPanel.sliders.firstObject accessibilityPerformIncrement];
        uint8_t command[128];
        assert(sd_menu_poll(command, sizeof(command)) == 1 && !strcmp((char *)command, "brightness\t4\t51"));
        sd_menu_snapshot((const uint8_t *)next.UTF8String, strlen(next.UTF8String));
        assert(mainPanel.sliders.firstObject.intValue == 51 && smallPanel.sliders.firstObject.intValue == 51);
        NSString *many = [next stringByAppendingString:@"section\tAudio\naction\toutput\t75\t1\t1\tSpeakers\naction\toutput\t87\t0\t1\tDisplay\nslider\tvolume\t75\t43\t0\t100\t1\tSpeakers\nslider\tmix\t99\t100\t0\t100\t1\tChrome\nslider\tmix\t77\t95\t0\t100\t1\tHex\n"];
        sd_menu_snapshot((const uint8_t *)many.UTF8String, strlen(many.UTF8String));
        assert(window.styleMask & NSWindowStyleMaskResizable);
        NSRect resized = window.frame;
        resized.size.width += 100;
        resized.size.height += 60;
        CGFloat sliderWidthBefore = NSWidth(mainPanel.sliders.firstObject.frame);
        [window setFrame:resized display:YES];
        [mainPanel layoutPanel];
        assert(NSWidth(mainPanel.sliders.firstObject.frame) > sliderWidthBefore + 80);
        CGFloat mainHeight = NSHeight(window.frame);
        CGFloat barTop = NSMaxY(menuPanel.frame);
        CGFloat displaysBarHeight = 0, audioBarHeight = 0;
        for (int i = 0; i < 6; i++) {
            [mainPanel tab:mainPanel.tabs[i % 3]];
            [smallPanel tab:smallPanel.tabs[1 - i % 2]];
            while (sd_menu_poll(command, sizeof(command)) > 0) {}
            sd_menu_wait(40, 0);
            NSView *root = smallPanel.view;
            assert(NSHeight(window.frame) == mainHeight);
            assert(fabs(NSMaxY(menuPanel.frame) - barTop) <= 1.0);
            if (smallPanel.selected == 0) displaysBarHeight = NSHeight(menuPanel.frame);
            else audioBarHeight = NSHeight(menuPanel.frame);
            assert(NSContainsRect(root.bounds, smallPanel.heading.frame));
            assert(NSContainsRect(root.bounds, smallPanel.navigation.frame));
            assert(NSMaxY(smallPanel.scroll.frame) <= NSMinY(smallPanel.heading.frame));
            assert(NSHeight(root.visibleRect) >= NSHeight(root.bounds) - 1);
            if (i % 2 == 0) assert(smallPanel.outputs.count == 2 && smallPanel.outputs.firstObject.state == NSControlStateValueOn);
            if (i % 2 == 0) assert(smallPanel.outputs.firstObject.bezelStyle == NSBezelStylePush);
        }
        assert(audioBarHeight > displaysBarHeight);
        closeMenuPanel();
        assert(!menuPanel.visible && smallPanel.sliders.count == 0 && smallPanel.needsRender);
        setPins(YES, YES);
        assert(displayItem && audioItem && item);
        [audioItem.button sendAction:audioItem.button.action to:audioItem.button.target];
        assert(smallPanel.selected == 1 && menuPanel.visible);
        assert(smallPanel.navigation.hidden && NSMinX(smallPanel.scroll.frame) < 16);
        closeMenuPanel();
        [displayItem.button sendAction:displayItem.button.action to:displayItem.button.target];
        assert(smallPanel.selected == 0 && smallPanel.navigation.hidden && smallPanel.outputs.count == 0);
        assert(smallPanel.refresh.hidden);
        closeMenuPanel();
        item = statusIcon(item, NO, @"slider.horizontal.3", @"SignalDeck");
        assert(!item && displayItem && audioItem);
        [audioItem.button sendAction:audioItem.button.action to:audioItem.button.target];
        assert(smallPanel.selected == 1 && menuPanel.visible);
        closeMenuPanel();
        item = statusIcon(item, YES, @"slider.horizontal.3", @"SignalDeck");
        assert(item);
        [item.button sendAction:item.button.action to:item.button.target];
        assert(!smallPanel.navigation.hidden && NSMinX(smallPanel.scroll.frame) > 50);
        closeMenuPanel();
        setPins(NO, NO);
        assert(!displayItem && !audioItem && item);
        [window performClose:nil];
        assert(!window.visible && mainPanel.sliders.count == 0);
        [mainPanel tab:mainPanel.tabs[0]];
        sd_menu_raise();
        assert(window.visible && mainPanel.sliders.count > 0);
        sd_menu_remove();
        assert(installedWake == NULL);
        puts("AppKit panels, Liquid Glass, native sliders and accessibility passed");
    }
}
