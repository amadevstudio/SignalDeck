#import "menu_internal.h"
#import "../log.h"
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <objc/runtime.h>

static NSString *dockOrientation(void) {
    static NSString *cached;
    static NSTimeInterval cachedAt;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!cached || now - cachedAt > 2.0) {
        NSUserDefaults *dockDefaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.apple.dock"];
        NSString *ori = [dockDefaults stringForKey:@"orientation"];
        cached = ([ori isEqual:@"left"] || [ori isEqual:@"right"]) ? ori : @"bottom";
        cachedAt = now;
    }
    return cached;
}

// Fast pre-check before any AX calls: returns YES when mouse is inside the Dock strip
// for the actual Dock orientation (bottom/left/right), even when auto-hidden.
BOOL sd_dock_hit_strip_for_orientation(NSPoint mouse, NSRect screenFrame, NSRect visibleFrame, NSString *orientation) {
    if (!NSPointInRect(mouse, screenFrame)) return NO;
    CGFloat bottomGap = NSMinY(visibleFrame) - NSMinY(screenFrame);
    CGFloat leftGap = NSMinX(visibleFrame) - NSMinX(screenFrame);
    CGFloat rightGap = NSMaxX(screenFrame) - NSMaxX(visibleFrame);
    if (bottomGap > 4) return mouse.y <= NSMinY(visibleFrame) + 6;
    if (leftGap > 4) return mouse.x <= NSMinX(visibleFrame) + 6;
    if (rightGap > 4) return mouse.x >= NSMaxX(visibleFrame) - 6;
    // Auto-hide: check ONLY the edge where Dock actually lives.
    if ([orientation isEqual:@"left"]) return mouse.x <= NSMinX(screenFrame) + 110;
    if ([orientation isEqual:@"right"]) return mouse.x >= NSMaxX(screenFrame) - 110;
    return mouse.y <= NSMinY(screenFrame) + 110;
}

BOOL sd_dock_hit_strip(NSPoint mouse, NSRect screenFrame, NSRect visibleFrame) {
    return sd_dock_hit_strip_for_orientation(mouse, screenFrame, visibleFrame, dockOrientation());
}

BOOL sd_dock_strip_contains(NSPoint point) {
    for (NSScreen *screen in NSScreen.screens)
        if (NSPointInRect(point, screen.frame)) return sd_dock_hit_strip(point, screen.frame, screen.visibleFrame);
    return NO;
}

static const CGFloat kSDDockDefaultBottomGap = 10.0;
static const CGFloat kSDDockTooltipClearGap = 6.0;

NSPoint sd_dock_popup_origin_for_orientation_gap(NSRect iconFrame, NSSize popupSize, NSRect screenFrame, NSRect visibleFrame, NSString *orientation, CGFloat bottomGap) {
    CGFloat leftGap = NSMinX(visibleFrame) - NSMinX(screenFrame);
    CGFloat rightGap = NSMaxX(screenFrame) - NSMaxX(visibleFrame);
    BOOL isLeft = (leftGap > 4) || (leftGap <= 4 && rightGap <= 4 && [orientation isEqual:@"left"]);
    BOOL isRight = (rightGap > 4) || (leftGap <= 4 && rightGap <= 4 && [orientation isEqual:@"right"]);
    CGFloat x = 0, y = 0;
    if (isLeft) {
        x = NSMaxX(iconFrame) + 10;
        y = NSMidY(iconFrame) - popupSize.height / 2.0;
    } else if (isRight) {
        x = NSMinX(iconFrame) - popupSize.width - 10;
        y = NSMidY(iconFrame) - popupSize.height / 2.0;
    } else {
        x = NSMidX(iconFrame) - popupSize.width / 2.0;
        y = NSMaxY(iconFrame) + bottomGap;
    }
    CGFloat minX = NSMinX(screenFrame) + 8;
    CGFloat maxX = NSMaxX(screenFrame) - popupSize.width - 8;
    CGFloat minY = NSMinY(screenFrame) + 8;
    CGFloat maxY = NSMaxY(screenFrame) - popupSize.height - 28;
    if (x < minX) x = minX;
    if (x > maxX) x = maxX;
    if (y < minY) y = minY;
    if (y > maxY) y = maxY;
    return NSMakePoint(round(x), round(y));
}

NSPoint sd_dock_popup_origin_for_orientation(NSRect iconFrame, NSSize popupSize, NSRect screenFrame, NSRect visibleFrame, NSString *orientation) {
    return sd_dock_popup_origin_for_orientation_gap(iconFrame, popupSize, screenFrame, visibleFrame, orientation, kSDDockDefaultBottomGap);
}

NSPoint sd_dock_popup_origin(NSRect iconFrame, NSSize popupSize, NSRect screenFrame, NSRect visibleFrame) {
    return sd_dock_popup_origin_for_orientation_gap(iconFrame, popupSize, screenFrame, visibleFrame, dockOrientation(), kSDDockTooltipClearGap);
}

@interface SDDockPreviewCard : NSView
@property(nonatomic) pid_t pid;
@property(nonatomic, copy) NSString *winTitle;
@property(nonatomic) NSUInteger winIndex;
@property(nonatomic, copy) void (^onActivate)(pid_t pid, NSString *title);
@property(nonatomic, copy) void (^onClose)(pid_t pid, NSString *title);
@end

@implementation SDDockPreviewCard
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 1, 1) xRadius:8 yRadius:8];
    [[NSColor.labelColor colorWithAlphaComponent:0.06] setFill];
    [bg fill];
}
- (void)mouseDown:(NSEvent *)event {
    (void)event;
    if (self.onActivate) self.onActivate(self.pid, self.winTitle);
}
@end

@interface SDDockPreviewPanel : NSPanel
@end
@implementation SDDockPreviewPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface SDDockPreviewController : NSObject
@property(nonatomic) BOOL enabled;
@property(nonatomic) CFMachPortRef eventTap;
@property(nonatomic) CFRunLoopSourceRef tapSource;
@property(nonatomic) NSTimeInterval lastCheck;
@property(nonatomic) pid_t pendingPid;
@property(nonatomic) NSRect pendingIconFrame;
@property(nonatomic) CGFloat pendingBottomGap;
@property(nonatomic) BOOL hoveringExternalTile;
@property(nonatomic) pid_t shownPid;
@property(nonatomic) SDDockPreviewPanel *panel;
@property(nonatomic) NSVisualEffectView *effectView;
@property(nonatomic) NSUInteger generation;
@end

@implementation SDDockPreviewController

+ (instancetype)shared {
    static SDDockPreviewController *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [SDDockPreviewController new]; });
    return inst;
}

- (void)ensurePanel {
    if (self.panel) return;
    SDDockPreviewPanel *p = [[SDDockPreviewPanel alloc] initWithContentRect:NSMakeRect(0, 0, 220, 156)
                                                                  styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                                    backing:NSBackingStoreBuffered defer:NO];
    p.opaque = NO;
    p.backgroundColor = NSColor.clearColor;
    p.level = NSStatusWindowLevel + 1;
    p.hasShadow = YES;
    p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
    NSVisualEffectView *v = [[NSVisualEffectView alloc] initWithFrame:p.contentView.bounds];
    v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    v.material = NSVisualEffectMaterialMenu;
    v.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    v.state = NSVisualEffectStateActive;
    v.wantsLayer = YES;
    v.layer.cornerRadius = 12;
    v.layer.masksToBounds = YES;
    [p.contentView addSubview:v];
    self.panel = p;
    self.effectView = v;
}

- (void)hideNow {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showPending) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideNow) object:nil];
    self.generation++;
    self.shownPid = 0;
    self.pendingPid = 0;
    [self.panel orderOut:nil];
}

static AXUIElementRef findAXWindow(AXUIElementRef axApp, NSString *title) {
    CFTypeRef winsRef = NULL;
    if (AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute, &winsRef) != kAXErrorSuccess || !winsRef) return NULL;
    NSArray *wins = (__bridge_transfer NSArray *)winsRef;
    for (id obj in wins) {
        AXUIElementRef w = (__bridge AXUIElementRef)obj;
        CFTypeRef tRef = NULL;
        NSString *t = nil;
        if (AXUIElementCopyAttributeValue(w, kAXTitleAttribute, &tRef) == kAXErrorSuccess && tRef) {
            t = (__bridge_transfer NSString *)tRef;
        }
        if (!title.length || [t isEqual:title]) {
            CFRetain(w);
            return w;
        }
    }
    return NULL;
}

static void raiseAXWindow(pid_t pid, NSString *title) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if (!app) return;
    AXUIElementRef axApp = AXUIElementCreateApplication(pid);
    if (axApp) {
        AXUIElementRef w = findAXWindow(axApp, title);
        if (w) {
            AXUIElementSetAttributeValue(w, kAXMinimizedAttribute, kCFBooleanFalse);
            AXUIElementPerformAction(w, kAXRaiseAction);
            CFRelease(w);
        }
        CFRelease(axApp);
    }
    if (@available(macOS 14.0, *)) {
        [NSApp yieldActivationToApplication:app];
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [app activateWithOptions:NSApplicationActivateAllWindows | NSApplicationActivateIgnoringOtherApps];
#pragma clang diagnostic pop
}

static void closeAXWindow(pid_t pid, NSString *title) {
    AXUIElementRef axApp = AXUIElementCreateApplication(pid);
    if (!axApp) return;
    AXUIElementRef w = findAXWindow(axApp, title);
    if (w) {
        CFTypeRef closeRef = NULL;
        if (AXUIElementCopyAttributeValue(w, kAXCloseButtonAttribute, &closeRef) == kAXErrorSuccess && closeRef) {
            AXUIElementPerformAction((AXUIElementRef)closeRef, kAXPressAction);
            CFRelease(closeRef);
        }
        CFRelease(w);
    }
    CFRelease(axApp);
}

static char kDockCloseInfoKey;

- (void)closeButtonClicked:(NSButton *)sender {
    NSDictionary *info = objc_getAssociatedObject(sender, &kDockCloseInfoKey);
    if (!info) return;
    pid_t pid = (pid_t)[info[@"pid"] intValue];
    NSString *title = info[@"title"];
    closeAXWindow(pid, title);
    [self hideNow];
}

- (void)showCardsForPid:(pid_t)pid iconFrame:(NSRect)iconFrame items:(NSArray<NSDictionary *> *)items {
    if (!items.count) { [self hideNow]; return; }
    [self ensurePanel];
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    BOOL compact = [ud boolForKey:@"SDDockPreviewCompact"];
    BOOL showClose = [ud objectForKey:@"SDDockPreviewShowClose"] ? [ud boolForKey:@"SDDockPreviewShowClose"] : YES;
    CGFloat thumbH = compact ? 88 : 124, cardH = compact ? 116 : 152, gap = 8, pad = 8;
    NSUInteger count = MIN(items.count, (NSUInteger)5);
    NSMutableArray<NSNumber *> *cardWidths = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSNumber *> *thumbWidths = [NSMutableArray arrayWithCapacity:count];
    CGFloat totalW = pad * 2 + (count > 1 ? (count - 1) * gap : 0);
    for (NSUInteger i = 0; i < count; i++) {
        NSImage *img = items[i][@"image"];
        CGFloat aspect = (img && img.size.height > 0) ? (img.size.width / img.size.height) : 1.6;
        CGFloat tw = round(thumbH * aspect);
        if (tw < 96) tw = 96;
        if (tw > 248) tw = 248;
        CGFloat cw = tw + 12;
        [thumbWidths addObject:@(tw)];
        [cardWidths addObject:@(cw)];
        totalW += cw;
    }
    CGFloat totalH = pad * 2 + cardH;

    NSScreen *screen = NSScreen.mainScreen;
    for (NSScreen *s in NSScreen.screens) {
        if (NSPointInRect(NSMakePoint(NSMidX(iconFrame), NSMidY(iconFrame)), s.frame)) { screen = s; break; }
    }
    CGFloat gapToAnchor = (self.pendingBottomGap > 0) ? self.pendingBottomGap : kSDDockTooltipClearGap;
    NSPoint origin = sd_dock_popup_origin_for_orientation_gap(iconFrame, NSMakeSize(totalW, totalH), screen.frame, screen.visibleFrame, dockOrientation(), gapToAnchor);
    [self.panel setFrame:NSMakeRect(origin.x, origin.y, totalW, totalH) display:NO];
    self.effectView.subviews = @[];

    __weak SDDockPreviewController *weakSelf = self;
    CGFloat x = pad;
    for (NSUInteger i = 0; i < count; i++) {
        NSDictionary *info = items[i];
        NSString *title = info[@"title"] ?: @"Window";
        NSImage *img = info[@"image"];
        CGFloat cw = cardWidths[i].doubleValue;
        CGFloat tw = thumbWidths[i].doubleValue;
        SDDockPreviewCard *card = [[SDDockPreviewCard alloc] initWithFrame:NSMakeRect(x, pad, cw, cardH)];
        x += cw + gap;
        card.pid = pid;
        card.winTitle = title;
        card.onActivate = ^(pid_t p, NSString *t) {
            raiseAXWindow(p, t);
            [weakSelf hideNow];
        };

        NSImageView *iv = [NSImageView imageViewWithImage:img ?: [NSImage imageWithSystemSymbolName:@"macwindow" accessibilityDescription:nil]];
        iv.imageScaling = img ? NSImageScaleProportionallyUpOrDown : NSImageScaleProportionallyDown;
        iv.frame = NSMakeRect(floor((cw - tw) / 2.0), 24, tw, thumbH);
        iv.wantsLayer = YES;
        iv.layer.cornerRadius = 6;
        iv.layer.masksToBounds = YES;
        [card addSubview:iv];

        NSTextField *lbl = [NSTextField labelWithString:title];
        lbl.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
        lbl.lineBreakMode = NSLineBreakByTruncatingTail;
        lbl.frame = NSMakeRect(8, 5, MAX(40, cw - 34), 15);
        [card addSubview:lbl];

        if (showClose) {
            NSButton *closeBtn = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:@"Close window"]
                                                    target:self action:@selector(closeButtonClicked:)];
            closeBtn.bordered = NO;
            closeBtn.contentTintColor = NSColor.secondaryLabelColor;
            objc_setAssociatedObject(closeBtn, &kDockCloseInfoKey, @{@"pid": @(pid), @"title": title}, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            closeBtn.frame = NSMakeRect(cw - 22, 4, 18, 18);
            [card addSubview:closeBtn];
        }

        [self.effectView addSubview:card];
    }
    self.shownPid = pid;
    [self.panel orderFrontRegardless];
}

- (void)showPending {
    pid_t pid = self.pendingPid;
    NSRect iconFrame = self.pendingIconFrame;
    if (!pid || !self.enabled) return;
    NSUInteger ticket = ++self.generation;
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];

    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *content, NSError *error) {
        if (error || !content) {
            sd_logf("dock", "SCShareableContent err=%s", error ? error.localizedDescription.UTF8String : "nil");
            dispatch_async(dispatch_get_main_queue(), ^{
                if (ticket != self.generation) return;
                [self hideNow];
            });
            return;
        }
        NSMutableArray<SCWindow *> *matched = [NSMutableArray new];
        for (SCWindow *w in content.windows) {
            if (w.owningApplication.processID == pid && w.windowLayer == 0 && w.frame.size.width > 80 && w.frame.size.height > 60) {
                [matched addObject:w];
                if (matched.count >= 5) break;
            }
        }
        if (!matched.count) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (ticket != self.generation) return;
                [self hideNow];
            });
            return;
        }
        NSMutableArray<NSDictionary *> *results = [NSMutableArray arrayWithCapacity:matched.count];
        for (SCWindow *w in matched) {
            [results addObject:[@{@"title": w.title.length ? w.title : (app.localizedName ?: @"Window")} mutableCopy]];
        }
        dispatch_group_t grp = dispatch_group_create();
        for (NSUInteger i = 0; i < matched.count; i++) {
            SCWindow *w = matched[i];
            SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:w];
            SCStreamConfiguration *cfg = [SCStreamConfiguration new];
            double aspect = (w.frame.size.height > 1) ? (w.frame.size.width / w.frame.size.height) : 1.6;
            size_t capH = 248;
            size_t capW = (size_t)round((double)capH * aspect);
            if (capW < 192) capW = 192;
            if (capW > 496) capW = 496;
            cfg.width = capW;
            cfg.height = capH;
            cfg.showsCursor = NO;
            dispatch_group_enter(grp);
            [SCScreenshotManager captureImageWithFilter:filter configuration:cfg completionHandler:^(CGImageRef sample, NSError *capErr) {
                if (!capErr && sample) {
                    NSImage *thumb = [[NSImage alloc] initWithCGImage:sample size:NSMakeSize((CGFloat)capW / 2.0, (CGFloat)capH / 2.0)];
                    ((NSMutableDictionary *)results[i])[@"image"] = thumb;
                }
                dispatch_group_leave(grp);
            }];
        }
        dispatch_group_notify(grp, dispatch_get_main_queue(), ^{
            if (ticket != self.generation) return;
            NSMutableArray<NSDictionary *> *available = [NSMutableArray new];
            for (NSDictionary *item in results) if (item[@"image"]) [available addObject:item];
            if (!available.count) [self hideNow];
            else [self showCardsForPid:pid iconFrame:iconFrame items:available];
        });
    }];
}

- (void)handleMouseMoved {
    if (!self.enabled) return;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now - self.lastCheck < 0.05) return;
    self.lastCheck = now;

    NSPoint mouse = NSEvent.mouseLocation;
    if (self.panel.visible && NSPointInRect(mouse, NSInsetRect(self.panel.frame, -12, -12))) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideNow) object:nil];
        return;
    }

    NSScreen *screen = nil;
    for (NSScreen *s in NSScreen.screens) {
        if (NSPointInRect(mouse, s.frame)) { screen = s; break; }
    }
    if (!screen || !sd_dock_hit_strip(mouse, screen.frame, screen.visibleFrame)) {
        if (self.hoveringExternalTile) return;
        if (self.shownPid || self.pendingPid) {
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showPending) object:nil];
            [self performSelector:@selector(hideNow) withObject:nil afterDelay:0.22];
        }
        return;
    }

    NSRunningApplication *dockApp = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"].firstObject;
    if (!dockApp) return;
    AXUIElementRef dockAX = AXUIElementCreateApplication(dockApp.processIdentifier);
    if (!dockAX) return;
    // AX coordinates use top-left origin of the primary screen.
    CGFloat primaryH = NSScreen.screens.firstObject.frame.size.height;
    float axX = (float)mouse.x;
    float axY = (float)(primaryH - mouse.y);
    AXUIElementRef hit = NULL;
    AXError err = AXUIElementCopyElementAtPosition(dockAX, axX, axY, &hit);
    CFRelease(dockAX);
    if (err != kAXErrorSuccess || !hit) return;

    CFTypeRef subroleRef = NULL, roleRef = NULL;
    NSString *subrole = nil, *role = nil;
    if (AXUIElementCopyAttributeValue(hit, kAXSubroleAttribute, &subroleRef) == kAXErrorSuccess && subroleRef) {
        subrole = (__bridge_transfer NSString *)subroleRef;
    }
    if (AXUIElementCopyAttributeValue(hit, kAXRoleAttribute, &roleRef) == kAXErrorSuccess && roleRef) {
        role = (__bridge_transfer NSString *)roleRef;
    }
    if (![subrole isEqual:@"AXApplicationDockItem"] && ![role isEqual:@"AXDockItem"]) {
        CFRelease(hit);
        if (self.shownPid || self.pendingPid) {
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showPending) object:nil];
            [self performSelector:@selector(hideNow) withObject:nil afterDelay:0.22];
        }
        return;
    }

    CFTypeRef urlRef = NULL, titleRef = NULL;
    NSURL *appURL = nil;
    NSString *dockTitle = nil;
    if (AXUIElementCopyAttributeValue(hit, kAXURLAttribute, &urlRef) == kAXErrorSuccess && urlRef) {
        id val = (__bridge_transfer id)urlRef;
        appURL = [val isKindOfClass:NSURL.class] ? val : ([val isKindOfClass:NSString.class] ? [NSURL URLWithString:val] : nil);
    }
    if (AXUIElementCopyAttributeValue(hit, kAXTitleAttribute, &titleRef) == kAXErrorSuccess && titleRef) {
        dockTitle = (__bridge_transfer NSString *)titleRef;
    }
    NSRect iconFrame = NSMakeRect(mouse.x - 24, mouse.y - 24, 48, 48);
    CFTypeRef posRef = NULL, sizeRef = NULL;
    if (AXUIElementCopyAttributeValue(hit, kAXPositionAttribute, &posRef) == kAXErrorSuccess && posRef &&
        AXUIElementCopyAttributeValue(hit, kAXSizeAttribute, &sizeRef) == kAXErrorSuccess && sizeRef) {
        CGPoint p = CGPointZero; CGSize sz = CGSizeZero;
        if (AXValueGetValue((AXValueRef)posRef, kAXValueCGPointType, &p) &&
            AXValueGetValue((AXValueRef)sizeRef, kAXValueCGSizeType, &sz)) {
            iconFrame = NSMakeRect(p.x, primaryH - p.y - sz.height, sz.width, sz.height);
        }
    }
    if (posRef) CFRelease(posRef);
    if (sizeRef) CFRelease(sizeRef);
    CFRelease(hit);

    if (!appURL && !dockTitle.length) return;
    pid_t matchedPid = 0;
    NSString *targetPath = appURL.path.stringByStandardizingPath;
    for (NSRunningApplication *ra in NSWorkspace.sharedWorkspace.runningApplications) {
        NSString *raPath = ra.bundleURL.path.stringByStandardizingPath;
        if (targetPath.length && raPath.length && [raPath isEqual:targetPath]) {
            matchedPid = ra.processIdentifier;
            break;
        }
        if (dockTitle.length && [ra.localizedName isEqual:dockTitle]) {
            matchedPid = ra.processIdentifier;
            break;
        }
    }
    sd_logf("dock", "hover role=%s sub=%s title=%s url=%s matched=%d",
            role.UTF8String ?: "", subrole.UTF8String ?: "", dockTitle.UTF8String ?: "", targetPath.UTF8String ?: "", matchedPid);
    if (!matchedPid) {
        if (self.shownPid || self.pendingPid) {
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showPending) object:nil];
            [self performSelector:@selector(hideNow) withObject:nil afterDelay:0.15];
        }
        return;
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideNow) object:nil];
    if (matchedPid == self.shownPid) return;
    if (matchedPid == self.pendingPid) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showPending) object:nil];
    self.pendingPid = matchedPid;
    self.pendingIconFrame = iconFrame;
    self.pendingBottomGap = kSDDockTooltipClearGap;
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    NSInteger delayMs = [ud objectForKey:@"SDDockPreviewDelayMs"] ? [ud integerForKey:@"SDDockPreviewDelayMs"] : 180;
    if (delayMs < 0) delayMs = 0;
    if (delayMs > 1000) delayMs = 1000;
    [self performSelector:@selector(showPending) withObject:nil afterDelay:(NSTimeInterval)delayMs / 1000.0];
}

@end

static CGEventRef dockEventTapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    SDDockPreviewController *ctrl = (__bridge SDDockPreviewController *)refcon;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (ctrl.eventTap) CGEventTapEnable(ctrl.eventTap, true);
        return event;
    }
    if (type == kCGEventMouseMoved) {
        [ctrl handleMouseMoved];
    }
    return event;
}

void sd_dock_preview_show_for_pid(pid_t pid, NSRect anchorRect) {
    if (pid <= 0 || NSIsEmptyRect(anchorRect)) return;
    if (!AXIsProcessTrusted() || !CGPreflightScreenCaptureAccess()) return;
    SDDockPreviewController *ctrl = [SDDockPreviewController shared];
    if (!ctrl.enabled) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:ctrl selector:@selector(hideNow) object:nil];
    if (ctrl.shownPid == pid && ctrl.panel.visible) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:ctrl selector:@selector(showPending) object:nil];
    ctrl.hoveringExternalTile = YES;
    ctrl.pendingPid = pid;
    ctrl.pendingIconFrame = anchorRect;
    ctrl.pendingBottomGap = 10.0;
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    NSInteger delayMs = [ud objectForKey:@"SDDockPreviewDelayMs"] ? [ud integerForKey:@"SDDockPreviewDelayMs"] : 180;
    delayMs = MAX(0, MIN(1000, delayMs));
    [ctrl performSelector:@selector(showPending) withObject:nil afterDelay:(NSTimeInterval)delayMs / 1000.0];
}

void sd_dock_preview_hide_soon(void) {
    SDDockPreviewController *ctrl = [SDDockPreviewController shared];
    ctrl.hoveringExternalTile = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:ctrl selector:@selector(showPending) object:nil];
    ctrl.pendingPid = 0;
    if (ctrl.shownPid || ctrl.panel.visible) {
        [NSObject cancelPreviousPerformRequestsWithTarget:ctrl selector:@selector(hideNow) object:nil];
        [ctrl performSelector:@selector(hideNow) withObject:nil afterDelay:0.18];
    }
}

void sd_dock_preview_set_enabled(BOOL enabled) {
    SDDockPreviewController *ctrl = [SDDockPreviewController shared];
    BOOL ax = AXIsProcessTrusted();
    BOOL sc = CGPreflightScreenCaptureAccess();
    BOOL active = enabled && ax && sc;
    if (active == ctrl.enabled) return;
    sd_logf("dock", "set_enabled req=%d ax=%d screen=%d active=%d", enabled, ax, sc, active);
    ctrl.enabled = active;
    if (!active) {
        if (ctrl.tapSource) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), ctrl.tapSource, kCFRunLoopCommonModes);
            CFRelease(ctrl.tapSource);
            ctrl.tapSource = NULL;
        }
        if (ctrl.eventTap) {
            CFMachPortInvalidate(ctrl.eventTap);
            CFRelease(ctrl.eventTap);
            ctrl.eventTap = NULL;
        }
        [ctrl hideNow];
        return;
    }
    CGEventMask mask = CGEventMaskBit(kCGEventMouseMoved);
    CFMachPortRef tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly,
                                         mask, dockEventTapCallback, (__bridge void *)ctrl);
    if (!tap) {
        sd_logf("dock", "CGEventTapCreate failed");
        ctrl.enabled = NO;
        return;
    }
    CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), src, kCFRunLoopCommonModes);
    CGEventTapEnable(tap, true);
    ctrl.eventTap = tap;
    ctrl.tapSource = src;
    sd_logf("dock", "CGEventTap installed ok");
}
