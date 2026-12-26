#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <ServiceManagement/ServiceManagement.h>
#include <math.h>
#include "../log.h"
#define SD_APP_IDENTITY
#import "../audio/identity.h"

extern void sd_job_set_wake(void (*cb)(void)) __attribute__((weak));
extern void sd_blood_pump(uint64_t box_id) __attribute__((weak));

static NSMutableArray<NSString *> *events;
static NSStatusItem *item,*displayItem,*audioItem;
static __weak NSStatusBarButton *anchor;
static NSPanel *menuPanel;
static NSWindow *window;
static NSSplitViewController *splitController;
static NSString *snapshot;
static NSCache<NSString *, NSImage *> *iconCache;
static id globalClickMonitor, localClickMonitor;
static uint64_t activePumpBox = 0;
static BOOL pumpingBlood = NO;
static int32_t cachedHasGains = -1;

static BOOL motion(void) {
    return !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}

// Lightweight GPU-only entrance animation: opacity + subtle 5pt vertical settle.
// Never uses CATransition (avoids offscreen glass IOSurface snapshots).
static void revealContent(NSView *view, CGFloat offsetY) {
    if (!motion() || !view.window.visible) return;
    view.wantsLayer = YES;
    CALayer *layer = view.layer;
    if (!layer) return;
    [layer removeAnimationForKey:@"reveal"];
    CAMediaTimingFunction *ease = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
    CABasicAnimation *opacity = [CABasicAnimation animationWithKeyPath:@"opacity"];
    opacity.fromValue = @0.0;
    opacity.toValue = @1.0;
    if (offsetY != 0) {
        CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        slide.fromValue = @(offsetY);
        slide.toValue = @0.0;
        CAAnimationGroup *group = [CAAnimationGroup animation];
        group.animations = @[opacity, slide];
        group.duration = 0.18;
        group.timingFunction = ease;
        [layer addAnimation:group forKey:@"reveal"];
    } else {
        opacity.fromValue = @0.35;
        opacity.duration = 0.14;
        opacity.timingFunction = ease;
        [layer addAnimation:opacity forKey:@"reveal"];
    }
}

static void enqueue(NSString *event) {
    if (events.count < 64) {
        sd_logf("ui", "event %s", event.UTF8String);
        [events addObject:event];
    }
}

static void pumpBlood(void) {
    if (pumpingBlood || !sd_blood_pump || !activePumpBox) return;
    pumpingBlood = YES;
    @autoreleasepool { sd_blood_pump(activePumpBox); }
    pumpingBlood = NO;
}

static void sd_wake_runloop(void) {
    NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
        location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0
        context:nil subtype:0 data1:0 data2:0];
    [NSApp postEvent:wake atStart:YES];
}

static void closeMenuPanel(void);

// Borderless floating panel below the menu bar (no popover arrow/beak).
@interface SDMenuPanel : NSPanel
@end
@implementation SDMenuPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
- (void)cancelOperation:(id)sender { (void)sender; closeMenuPanel(); }
@end

static NSTimer *trackingPumpTimer;

static void stopTrackingPump(void) {
    if (trackingPumpTimer) {
        [trackingPumpTimer invalidate];
        trackingPumpTimer = nil;
    }
}

static void ensureTrackingPump(void) {
    if (trackingPumpTimer || !sd_blood_pump || !activePumpBox) return;
    trackingPumpTimer = [NSTimer timerWithTimeInterval:0.016 repeats:YES block:^(__unused NSTimer *t) {
        pumpBlood();
    }];
    [NSRunLoop.mainRunLoop addTimer:trackingPumpTimer forMode:NSEventTrackingRunLoopMode];
}

static void flushDeferredRenders(void);

// Native system NSSlider: preserves macOS 26+ Liquid Glass refracting knob and
// physics while pumping Blood live during NSEventTrackingRunLoopMode.
@interface SDSlider : NSSlider
@property(nonatomic) BOOL dragging;
@property NSTextField *percent;
@property NSTextField *waiting;
@end

@implementation SDSlider
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.sliderType = NSSliderTypeLinear;
        self.continuous = YES;
        self.trackFillColor = NSColor.labelColor;
        self.altIncrementValue = 1.0;
    }
    return self;
}
- (void)change:(double)value {
    if (!self.enabled) return;
    double next = round(fmin(self.maxValue, fmax(self.minValue, value)));
    if (self.doubleValue == next) return;
    self.doubleValue = next;
    [self sendAction:self.action to:self.target];
}
- (void)mouseDown:(NSEvent *)event {
    if (!self.enabled) return;
    self.dragging = YES;
    ensureTrackingPump();
    [super mouseDown:event];
    stopTrackingPump();
    self.dragging = NO;
    pumpBlood();
    flushDeferredRenders();
}
- (BOOL)accessibilityPerformIncrement { [self change:self.doubleValue + 1]; return self.enabled; }
- (BOOL)accessibilityPerformDecrement { [self change:self.doubleValue - 1]; return self.enabled; }
- (void)keyDown:(NSEvent *)event {
    switch (event.keyCode) {
        case 123: case 125: [self accessibilityPerformDecrement]; break;
        case 124: case 126: [self accessibilityPerformIncrement]; break;
        default: [super keyDown:event];
    }
}
@end

@interface SDSurfaceView : NSView
@end
@implementation SDSurfaceView
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        self.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
    }];
}
@end

@interface SDList : NSView
@end
@implementation SDList
- (BOOL)isFlipped { return YES; }
@end

@interface SDNavigationCell : NSButtonCell
@end
@implementation SDNavigationCell
- (void)drawInteriorWithFrame:(NSRect)frame inView:(NSView *)view {
    [super drawInteriorWithFrame:NSInsetRect(frame, 12, 0) inView:view];
}
@end

@interface SDTabCache : NSObject
@property SDList *body;
@property NSArray *structure;
@property NSMutableArray<SDSlider *> *sliders;
@property NSMutableArray<NSButton *> *outputs;
@property NSUInteger lines;
@end
@implementation SDTabCache
- (instancetype)init {
    if ((self = [super init])) {
        _body = [SDList new];
        _body.wantsLayer = YES;
        _sliders = [NSMutableArray new];
        _outputs = [NSMutableArray new];
    }
    return self;
}
@end

@interface SDPanel : NSViewController
@property NSViewController *sidebarController;
@property NSMutableArray<NSButton *> *tabs;
@property NSInteger selected;
@property NSView *selection;
@property NSView *navigation;
@property NSMutableArray<NSButton *> *outputs;
@property NSScrollView *scroll;
@property NSTextField *heading;
@property NSButton *refresh;
@property NSMutableArray<SDSlider *> *sliders;
@property NSArray *structure;
@property NSMutableArray<SDTabCache *> *caches;
@property BOOL compact;
@property BOOL needsRender;
- (void)clearContent;
- (void)renderIfNeeded;
@end
static SDPanel *mainPanel, *smallPanel;

static void flushDeferredRenders(void) {
    if (window.visible) [mainPanel renderIfNeeded];
    if (menuPanel.visible) [smallPanel renderIfNeeded];
}

static NSImage *scaledIcon(NSImage *src) {
    if (!src) return nil;
    NSSize target = NSMakeSize(26, 26);
    NSImage *small = [NSImage imageWithSize:target flipped:NO drawingHandler:^BOOL(NSRect rect) {
        [src drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
        return YES;
    }];
    return small;
}

static NSImage *iconFor(NSString *op, pid_t pid) {
    if ([op isEqual:@"mix"]) {
        char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
        if (proc_pidpath(pid, path, sizeof(path)) > 0) {
            NSString *resolved = sd_owner_path(pid, @(path)) ?: @(path);
            if (!iconCache) {
                iconCache = [NSCache new];
                iconCache.countLimit = 16;
            }
            NSImage *cached = [iconCache objectForKey:resolved];
            if (cached) return cached;
            NSImage *raw = [NSWorkspace.sharedWorkspace iconForFile:resolved];
            NSImage *small = scaledIcon(raw);
            if (small) [iconCache setObject:small forKey:resolved];
            return small ?: raw;
        }
    }
    NSString *symbol = [op isEqual:@"volume"] ? @"speaker.wave.2" : [op isEqual:@"mix"] ? @"music.note" : [op isEqual:@"native"] ? @"laptopcomputer" : @"display";
    return [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
}

// Keep Liquid Glass on interactive navigation rail and active tab switcher.
static NSView *navigationSurface(NSRect frame, NSView *content) {
    NSView *surface;
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:frame];
        glass.cornerRadius = MIN(24, frame.size.width / 2);
        glass.contentView = content;
        if (@available(macOS 27.0, *)) glass.effectIsInteractive = YES;
        surface = glass;
    } else {
        NSVisualEffectView *sidebar = [[NSVisualEffectView alloc] initWithFrame:frame];
        sidebar.material = NSVisualEffectMaterialSidebar;
        sidebar.wantsLayer = YES;
        sidebar.layer.cornerRadius = 18;
        sidebar.layer.masksToBounds = YES;
        [sidebar addSubview:content];
        surface = sidebar;
    }
    return surface;
}

static NSButton *symbolButton(NSString *symbol, NSString *label, id target, SEL action) {
    NSButton *button = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]
                                          target:target action:action];
    button.accessibilityLabel = label;
    button.toolTip = label;
    button.bezelStyle = NSBezelStyleCircular;
    button.controlSize = NSControlSizeSmall;
    return button;
}

static NSRect menuPanelFrameForSize(NSSize size) {
    NSStatusBarButton *btn = anchor ?: item.button ?: displayItem.button ?: audioItem.button;
    NSWindow *btnWin = btn.window;
    NSScreen *screen = btnWin.screen ?: NSScreen.mainScreen;
    NSRect visible = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    CGFloat x = NSMidX(visible) - size.width / 2.0;
    CGFloat topY = NSMaxY(visible) - 6.0;
    if (btn && btnWin) {
        NSRect r = [btn convertRect:btn.bounds toView:nil];
        NSRect sr = [btnWin convertRectToScreen:r];
        x = round(NSMidX(sr) - size.width / 2.0);
        topY = round(NSMinY(sr) - 6.0);
    }
    CGFloat y = topY - size.height;
    CGFloat minX = NSMinX(visible) + 6.0;
    CGFloat maxX = NSMaxX(visible) - size.width - 6.0;
    if (x < minX) x = minX;
    if (x > maxX) x = maxX;
    CGFloat minY = NSMinY(visible) + 6.0;
    if (y < minY) y = minY;
    return NSMakeRect(x, y, size.width, size.height);
}

static void positionMenuPanel(NSSize size) {
    if (!menuPanel) return;
    NSRect frame = menuPanelFrameForSize(size);
    if (NSEqualRects(menuPanel.frame, frame)) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [menuPanel setFrame:frame display:YES];
    [CATransaction commit];
}

@implementation SDPanel
- (instancetype)initCompact:(BOOL)compact {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _compact = compact;
        _needsRender = YES;
        CGFloat w = compact ? 458 : 476, h = compact ? 164 : 356;
        CGFloat rail = compact ? 48 : 176, left = compact ? 68 : 14;
        NSRect bounds = NSMakeRect(0, 0, w, h);
        NSView *surface;
        NSView *nav;
        CGFloat navHeight;
        if (compact) {
            // Menu bar panel keeps standard BehindWindow popover vibrancy + Liquid Glass rail.
            NSVisualEffectView *background = [[NSVisualEffectView alloc] initWithFrame:bounds];
            background.material = NSVisualEffectMaterialPopover;
            background.blendingMode = NSVisualEffectBlendingModeBehindWindow;
            background.state = NSVisualEffectStateActive;
            background.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            background.wantsLayer = YES;
            background.layer.cornerRadius = 18;
            background.layer.masksToBounds = YES;
            surface = background;
            self.view = background;
            NSRect frame = NSMakeRect(10, h - 146, rail, 136);
            navHeight = frame.size.height;
            nav = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, rail, navHeight)];
            NSView *glass = navigationSurface(frame, nav);
            glass.autoresizingMask = NSViewMinYMargin;
            [surface addSubview:glass];
            _navigation = glass;
        } else {
            // Main window: pure opaque content pane on the right, paired with native
            // NSSplitViewController sidebar on the left (1-to-1 with Finder on macOS 26/27).
            SDSurfaceView *root = [[SDSurfaceView alloc] initWithFrame:bounds];
            root.wantsLayer = YES;
            root.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            surface = root;
            self.view = root;
            _sidebarController = [[NSViewController alloc] initWithNibName:nil bundle:nil];
            NSView *sideRoot = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, rail, h)];
            sideRoot.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            _sidebarController.view = sideRoot;
            navHeight = 144;
            nav = [[NSView alloc] initWithFrame:NSMakeRect(0, h - 196, rail, navHeight)];
            nav.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
            [sideRoot addSubview:nav];
            _navigation = nav;
        }
        _outputs = [NSMutableArray new];
        _selection = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, compact ? rail - 10 : rail - 24, 38)];
        _selection.wantsLayer = YES;
        _selection.layer.cornerRadius = 19;
        _selection.layer.backgroundColor = NSColor.controlAccentColor.CGColor;
        [_selection setAccessibilityElement:NO];
        [nav addSubview:_selection];
        _tabs = [NSMutableArray new];
        NSArray *labels = @[@"Displays", @"Audio", @"Settings"];
        NSArray *symbols = @[@"display", @"speaker.wave.2", @"gearshape"];
        for (NSInteger i = 0; i < 3; i++) {
            BOOL open = compact && i == 2;
            NSString *title = open ? @"Open settings" : labels[i];
            NSButton *button = [NSButton buttonWithTitle:compact ? @"" : [@"  " stringByAppendingString:title]
                image:[NSImage imageWithSystemSymbolName:symbols[i] accessibilityDescription:nil]
                target:self action:open ? @selector(open:) : @selector(tab:)];
            if (!compact) {
                NSImage *image = button.image;
                NSString *label = button.title;
                button.cell = [[SDNavigationCell alloc] initTextCell:label];
                button.image = image;
                button.target = self;
                button.action = @selector(tab:);
            }
            button.frame = NSMakeRect(compact ? 5 : 12, navHeight - (compact ? 48 : 50) - i * 43, rail - (compact ? 10 : 24), 38);
            button.bordered = NO;
            button.imagePosition = compact ? NSImageOnly : NSImageLeft;
            button.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
            button.alignment = compact ? NSTextAlignmentCenter : NSTextAlignmentLeft;
            button.imageHugsTitle = YES;
            button.accessibilityLabel = title;
            button.toolTip = title;
            button.tag = i;
            button.identifier = title;
            button.wantsLayer = YES;
            button.layer.cornerRadius = 19;
            if (!open) [_tabs addObject:button];
            [nav addSubview:button];
        }
        _heading = [NSTextField labelWithString:@"Displays"];
        _heading.wantsLayer = YES;
        _heading.font = [NSFont systemFontOfSize:compact ? 14 : 20 weight:NSFontWeightSemibold];
        _heading.frame = NSMakeRect(left + 10, h - (compact ? 31 : 46), 200, compact ? 21 : 28);
        _heading.autoresizingMask = NSViewMinYMargin;
        [surface addSubview:_heading];
        _refresh = symbolButton(@"arrow.clockwise", @"Refresh displays", self, @selector(performCommand:));
        _refresh.frame = NSMakeRect(w - (compact ? 36 : 42), h - (compact ? 33 : 44), 24, 24);
        _refresh.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
        [surface addSubview:_refresh];
        [self highlight];
        _caches = [NSMutableArray arrayWithCapacity:3];
        for (NSInteger i = 0; i < (compact ? 2 : 3); i++) [_caches addObject:[SDTabCache new]];
        _scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(left, compact ? 8 : 14, w - left - (compact ? 10 : 14), h - (compact ? 52 : 72))];
        _scroll.automaticallyAdjustsContentInsets = NO;
        _scroll.contentInsets = NSEdgeInsetsZero;
        _scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        _scroll.wantsLayer = YES;
        _scroll.drawsBackground = NO;
        _scroll.hasVerticalScroller = YES;
        _scroll.autohidesScrollers = YES;
        _scroll.documentView = _caches[0].body;
        [surface addSubview:_scroll];
        _sliders = _caches[0].sliders;
        _outputs = _caches[0].outputs;
    }
    return self;
}
- (SDTabCache *)activeCache {
    return self.caches[self.selected];
}
- (void)syncActiveCache {
    SDTabCache *c = [self activeCache];
    if (self.scroll.documentView != c.body) self.scroll.documentView = c.body;
    self.sliders = c.sliders;
    self.outputs = c.outputs;
    self.structure = c.structure;
}
- (void)clearContent {
    self.needsRender = YES;
    for (SDTabCache *c in self.caches) {
        c.structure = nil;
        c.lines = 0;
        [c.sliders removeAllObjects];
        [c.outputs removeAllObjects];
        c.body.subviews = @[];
    }
    [self syncActiveCache];
}
- (void)renderIfNeeded {
    if (self.needsRender && snapshot) [self render:snapshot];
}
- (void)open:(id)sender {
    (void)sender;
    closeMenuPanel();
    [mainPanel tab:mainPanel.tabs[2]];
    enqueue(@"open\t0\t0");
}
- (void)highlightAnimated:(BOOL)animated {
    NSRect destination = self.tabs[self.selected].frame;
    if (animated && motion() && self.view.window.visible) {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.22;
            ctx.allowsImplicitAnimation = YES;
            ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
            self.selection.animator.frame = destination;
        } completionHandler:nil];
    } else {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.selection.frame = destination;
        [CATransaction commit];
    }
    self.heading.stringValue = self.tabs[self.selected].identifier;
    self.refresh.hidden = self.selected != 0 || self.navigation.hidden;
    for (NSButton *button in self.tabs) {
        BOOL active = button.tag == self.selected;
        button.accessibilitySelected = active;
        button.contentTintColor = active ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor;
    }
}
- (void)highlight { [self highlightAnimated:YES]; }
- (void)tab:(NSButton *)sender {
    @autoreleasepool {
        BOOL changed = self.selected != sender.tag;
        if (!changed && self.structure) return;
        self.selected = sender.tag;
        // Finish all synchronous view/data work and 1-frame height snap before
        // kicking off GPU animations so frame 1 starts cleanly at full refresh rate.
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [self syncActiveCache];
        self.needsRender = YES;
        if (snapshot) [self render:snapshot];
        else if ([self activeCache].structure) [self resizeRows:[self activeCache].lines];
        [self.scroll.documentView scrollPoint:NSZeroPoint];
        [CATransaction commit];
        [self highlightAnimated:changed];
        if (changed) {
            revealContent(self.heading, 0);
            revealContent([self activeCache].body, 5.0);
        }
        if (self.selected == 1) enqueue(@"audio\t0\t0");
    }
}
- (void)mode:(NSPopUpButton *)sender {
    if (sender.indexOfSelectedItem != sender.tag) {
        enqueue(sender.identifier);
        [sender selectItemAtIndex:sender.tag];
    }
}
- (void)resizeRows:(NSUInteger)count {
    // Menu bar panel sizes dynamically in 1 frame with top edge anchored.
    // Main app window is user-resizable and never overrides the user's window size.
    if (self.compact) {
        CGFloat h = MAX(164, 52 + MIN(count, 5) * 58);
        NSSize size = NSMakeSize(self.navigation.hidden ? 400 : 458, h);
        if (menuPanel && self == smallPanel) {
            positionMenuPanel(size);
        } else if (!NSEqualSizes(self.view.frame.size, size)) {
            [self.view setFrameSize:size];
        }
    }
    [self layoutPanel];
}
- (void)viewDidLayout {
    [super viewDidLayout];
    [self layoutPanel];
}
- (void)layoutOutputsInCache:(SDTabCache *)cache width:(CGFloat)width {
    NSUInteger count = cache.outputs.count;
    if (!count) return;
    CGFloat w = count == 1 ? width - 16 : floor((width - 24) / 2);
    for (NSUInteger i = 0; i < count; i++) {
        NSButton *choice = cache.outputs[i];
        NSRect f = choice.frame;
        f.origin.x = 8 + (i % 2) * (w + 8);
        f.size.width = w;
        choice.frame = f;
    }
}
- (void)layoutPanel {
    CGFloat h = NSHeight(self.view.bounds);
    CGFloat w = NSWidth(self.view.bounds);
    if (!self.scroll || h <= 80 || w <= 80) return;
    BOOL compact = self.compact;
    if (compact) {
        [self.navigation setFrameOrigin:NSMakePoint(10, h - 146)];
    } else if (self.sidebarController) {
        CGFloat sh = NSHeight(self.sidebarController.view.bounds);
        if (sh > 160) [self.navigation setFrameOrigin:NSMakePoint(0, sh - 196)];
    }
    CGFloat left = compact ? (self.navigation.hidden ? 10 : 68) : 14;
    CGFloat rightPad = compact ? 10 : 14;
    CGFloat scrollW = MAX(120, w - left - rightPad);
    [self.scroll setFrame:NSMakeRect(left, compact ? 8 : 14, scrollW, h - (compact ? 52 : 72))];
    [self.heading setFrameOrigin:NSMakePoint(left + 10, h - (compact ? 31 : 46))];
    [self.refresh setFrameOrigin:NSMakePoint(w - (compact ? 36 : 42), h - (compact ? 33 : 44))];
    CGFloat bodyW = MAX(100, scrollW - 6);
    for (SDTabCache *c in self.caches) {
        if (c.body && fabs(NSWidth(c.body.frame) - bodyW) > 0.5) {
            NSRect f = c.body.frame;
            f.size.width = bodyW;
            c.body.frame = f;
            [self layoutOutputsInCache:c width:bodyW];
        }
    }
}
- (void)preference:(NSControl *)control {
    NSInteger value = [control isKindOfClass:NSSwitch.class] ? [(NSSwitch *)control state] : [(NSSegmentedControl *)control selectedSegment];
    enqueue([NSString stringWithFormat:@"%@\t0\t%ld", control.identifier, (long)value]);
}
- (void)performCommand:(NSButton *)button { enqueue(button.identifier); }
- (void)adjust:(SDSlider *)slider {
    NSEventType type = NSApp.currentEvent.type;
    BOOL ended = NO;
    if (type == NSEventTypeLeftMouseDown || type == NSEventTypeLeftMouseDragged) {
        slider.dragging = YES;
        ensureTrackingPump();
    } else if (type == NSEventTypeLeftMouseUp) {
        stopTrackingPump();
        slider.dragging = NO;
        ended = YES;
    }
    // Never mutate slider.doubleValue inside its own tracking action: macOS 26+
    // Liquid Glass knob tracking fights external value writes and lags behind cursor.
    NSInteger val = lround(slider.doubleValue);
    slider.percent.stringValue = [NSString stringWithFormat:@"%ld%%", (long)val];
    NSString *prefix = [slider.identifier stringByAppendingString:@"\t"];
    if ([events.lastObject hasPrefix:prefix]) [events removeLastObject];
    enqueue([prefix stringByAppendingFormat:@"%ld", (long)val]);
    pumpBlood();
    if (ended) flushDeferredRenders();
}
static BOOL isPreferenceOp(NSString *op) {
    return [op isEqual:@"appearance"] || [op isEqual:@"floating"] || [op isEqual:@"autostart"] || [op hasPrefix:@"pin"];
}

- (void)render:(NSString *)data {
    @autoreleasepool {
    if (!data) return;
    [self syncActiveCache];
    SDTabCache *cache = [self activeCache];
    self.needsRender = NO;
    NSString *section = self.tabs[self.selected].identifier;
    NSMutableArray *rows = [NSMutableArray array], *shape = [NSMutableArray array];
    BOOL visible = NO;
    for (NSString *line in [data componentsSeparatedByString:@"\n"]) {
        NSArray<NSString *> *p = [line componentsSeparatedByString:@"\t"];
        if (p.count == 2) { visible = [p[1] isEqual:section]; continue; }
        if (!visible || (p.count != 6 && p.count != 8)) continue;
        if ([p[1] isEqual:@"probe"]) {
            self.refresh.identifier = @"probe\t0\t0";
            self.refresh.enabled = p[4].boolValue;
            continue;
        }
        if (self.compact && [p[1] hasPrefix:@"pin"]) continue;
        [rows addObject:p];
        NSString *operation = [p[1] isEqual:@"checking"] ? @"brightness" : p[1];
        if (isPreferenceOp(p[1]) && p.count == 6) [shape addObject:@[operation, p[5]]];
        else [shape addObject:p.count == 6 ? p : @[operation, p[2], p[7]]];
    }
    BOOL rebuild = ![shape isEqual:cache.structure];
    if (rebuild) {
        for (SDSlider *slider in cache.sliders) if (slider.dragging) { self.needsRender = YES; return; }
        cache.structure = shape;
        self.structure = shape;
        [cache.sliders removeAllObjects];
        [cache.outputs removeAllObjects];
        NSView *body = cache.body;
        body.subviews = @[];
        NSUInteger outputCount = 0;
        for (NSArray *row in rows) if ([row[1] isEqual:@"output"]) outputCount++;
        NSUInteger lines = rows.count - outputCount / 2;
        cache.lines = lines;
        [self resizeRows:lines];
        CGFloat stride = self.compact ? 58 : 66;
        CGFloat width = self.scroll.frame.size.width - 6;
        body.frame = NSMakeRect(0, 0, width, lines * stride);
        if (lines * stride <= NSHeight(self.scroll.bounds) + 1) [body scrollPoint:NSZeroPoint];
        if (!rows.count) {
            NSTextField *empty = [NSTextField labelWithString:@"Looking for devices…"];
            empty.frame = NSMakeRect(0, 16, width, 20);
            empty.alignment = NSTextAlignmentCenter;
            empty.textColor = NSColor.secondaryLabelColor;
            empty.autoresizingMask = NSViewWidthSizable;
            [body addSubview:empty];
        }
        CGFloat y = (stride - 58) / 2;
        for (NSArray<NSString *> *p in rows) {
            if ([p[1] isEqual:@"output"]) {
                NSUInteger index = self.outputs.count;
                CGFloat w = outputCount == 1 ? width - 16 : floor((width - 24) / 2);
                NSButton *choice = [NSButton buttonWithTitle:p[5] target:self action:@selector(performCommand:)];
                choice.identifier = [NSString stringWithFormat:@"select\t%@\t0", p[2]];
                choice.toolTip = p[5];
                choice.lineBreakMode = NSLineBreakByTruncatingTail;
                choice.bezelStyle = NSBezelStylePush;
                choice.controlSize = self.compact ? NSControlSizeSmall : NSControlSizeRegular;
                choice.state = p[3].boolValue ? NSControlStateValueOn : NSControlStateValueOff;
                choice.accessibilitySelected = p[3].boolValue;
                if (p[3].boolValue) {
                    choice.image = [NSImage imageWithSystemSymbolName:@"checkmark" accessibilityDescription:@"Current output"];
                    choice.imagePosition = NSImageLeft;
                }
                CGFloat height = choice.fittingSize.height;
                choice.frame = NSMakeRect(8 + (index % 2) * (w + 8), y + round((58 - height) / 2), w, height);
                [body addSubview:choice];
                [self.outputs addObject:choice];
                if (index % 2 == 1 || index + 1 == outputCount) y += stride;
                continue;
            }
            BOOL pref = isPreferenceOp(p[1]);
            if (y >= stride) {
                CGFloat inset = pref ? 10 : 48;
                NSBox *rule = [[NSBox alloc] initWithFrame:NSMakeRect(inset, y - (stride - 58) / 2 - 1, width - inset - 6, 1)];
                rule.boxType = NSBoxSeparator;
                rule.autoresizingMask = NSViewWidthSizable;
                [body addSubview:rule];
            }
            if (pref) {
                BOOL isAppearance = [p[1] isEqual:@"appearance"];
                NSTextField *label = [NSTextField labelWithString:p[5]];
                label.frame = NSMakeRect(10, y + 19, MAX(80, width - (isAppearance ? 238 : 70)), 20);
                label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
                label.autoresizingMask = NSViewWidthSizable;
                [body addSubview:label];
                NSControl *control;
                if (isAppearance) {
                    NSSegmentedControl *choice = [NSSegmentedControl segmentedControlWithLabels:@[@"System", @"Light", @"Dark"]
                        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(preference:)];
                    choice.frame = NSMakeRect(width - 216, y + 14, 210, 30);
                    choice.selectedSegment = p[3].integerValue;
                    control = choice;
                } else {
                    NSSwitch *toggle = [NSSwitch new];
                    [toggle sizeToFit];
                    [toggle setFrameOrigin:NSMakePoint(width - toggle.frame.size.width - 10, y + (58 - toggle.frame.size.height) / 2)];
                    toggle.state = p[3].integerValue;
                    toggle.target = self;
                    toggle.action = @selector(preference:);
                    control = toggle;
                }
                control.autoresizingMask = NSViewMinXMargin;
                control.identifier = p[1];
                control.accessibilityLabel = p[5];
                [body addSubview:control];
            } else if (p.count == 6) {
                NSButton *button = [NSButton buttonWithTitle:p[5] target:self action:@selector(performCommand:)];
                button.identifier = [NSString stringWithFormat:@"%@\t%@\t%@", p[1], p[2], p[3]];
                button.enabled = p[4].boolValue;
                button.bezelStyle = NSBezelStylePush;
                button.controlSize = self.compact ? NSControlSizeSmall : NSControlSizeRegular;
                button.imagePosition = NSImageLeft;
                NSString *symbol = @{@"restore": @"arrow.uturn.backward", @"select": @"speaker.wave.2", @"probe": @"arrow.clockwise", @"xdr": @"sun.max", @"quit": @"power"}[p[1]];
                if (symbol) button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
                [button sizeToFit];
                [button setFrameOrigin:NSMakePoint(width - 6 - NSWidth(button.frame), y + round((58 - NSHeight(button.frame)) / 2))];
                button.autoresizingMask = NSViewMinXMargin;
                [body addSubview:button];
            } else {
                BOOL hasMode = [p[1] isEqual:@"checking"] || [p[1] isEqual:@"brightness"] || [p[1] isEqual:@"dim"];
                BOOL display = hasMode || [p[1] isEqual:@"native"];
                CGFloat start = self.compact ? 151 : (display ? 172 : 224);
                if (hasMode) {
                    NSPopUpButton *mode = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(42, y + 29, 94, 22) pullsDown:NO];
                    [mode addItemsWithTitles:@[@"Hardware", @"Software"]];
                    mode.controlSize = NSControlSizeSmall;
                    [mode sizeToFit];
                    [mode setFrameOrigin:NSMakePoint(43, y + 27)];
                    mode.tag = [p[1] isEqual:@"dim"];
                    [mode selectItemAtIndex:mode.tag];
                    mode.target = self;
                    mode.action = @selector(mode:);
                    mode.accessibilityLabel = [p[7] stringByAppendingString:@" brightness mode"];
                    mode.identifier = [NSString stringWithFormat:@"mode\t%@\t%ld", p[2], (long)mode.tag];
                    [body addSubview:mode];
                }
                NSImageView *icon = [NSImageView imageViewWithImage:iconFor(p[1], p[2].intValue)];
                icon.frame = NSMakeRect(9, y + 16, 26, 26);
                if (![p[1] isEqual:@"mix"]) {
                    icon.contentTintColor = NSColor.secondaryLabelColor;
                    icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:18 weight:NSFontWeightMedium];
                }
                [body addSubview:icon];
                NSTextField *label = [NSTextField labelWithString:p[7]];
                label.frame = NSMakeRect(46, y + (hasMode ? 9 : 19), start - 52, 20);
                label.lineBreakMode = NSLineBreakByTruncatingTail;
                label.font = [NSFont systemFontOfSize:self.compact ? 13 : 14 weight:NSFontWeightSemibold];
                if (self.compact && !display && label.fittingSize.width > label.frame.size.width) {
                    label.maximumNumberOfLines = 2;
                    label.lineBreakMode = NSLineBreakByWordWrapping;
                    label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
                    label.frame = NSMakeRect(46, y + 13, start - 52, 34);
                }
                label.toolTip = p[7];
                [body addSubview:label];
                SDSlider *slider = [[SDSlider alloc] initWithFrame:NSMakeRect(start, y + 16, width - start - 54, 26)];
                slider.autoresizingMask = NSViewWidthSizable;
                slider.minValue = p[4].doubleValue;
                slider.maxValue = p[5].doubleValue;
                slider.target = self;
                slider.action = @selector(adjust:);
                NSString *operation = ([p[1] isEqual:@"checking"] || [p[1] isEqual:@"native"]) ? @"brightness" : p[1];
                slider.identifier = [NSString stringWithFormat:@"%@\t%@", operation, p[2]];
                slider.accessibilityLabel = p[7];
                slider.percent = [NSTextField labelWithString:@""];
                slider.percent.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
                slider.percent.alignment = NSTextAlignmentRight;
                slider.percent.frame = NSMakeRect(width - 52, y + 19, 46, 20);
                slider.percent.autoresizingMask = NSViewMinXMargin;
                if (display) {
                    NSTextField *waiting = [NSTextField labelWithString:@"Reconnecting…"];
                    waiting.frame = NSMakeRect(start, y + 19, width - start - 8, 20);
                    waiting.alignment = NSTextAlignmentRight;
                    waiting.textColor = NSColor.secondaryLabelColor;
                    waiting.autoresizingMask = NSViewWidthSizable;
                    slider.waiting = waiting;
                    [body addSubview:waiting];
                }
                [body addSubview:slider.percent];
                [body addSubview:slider];
                [self.sliders addObject:slider];
            }
            y += stride;
        }
    } else {
        [self resizeRows:cache.lines];
    }
    if (!rebuild) {
        for (NSView *control in [cache.body subviews]) {
            if (!control.identifier) continue;
            for (NSArray *row in rows) if (isPreferenceOp(row[1]) && [control.identifier isEqual:row[1]]) {
                NSInteger value = [row[3] integerValue];
                if ([control isKindOfClass:NSSwitch.class] && [(NSSwitch *)control state] != value)
                    [(NSSwitch *)control setState:value];
                if ([control isKindOfClass:NSSegmentedControl.class] && [(NSSegmentedControl *)control selectedSegment] != value)
                    [(NSSegmentedControl *)control setSelectedSegment:value];
            }
        }
    }
    NSUInteger i = 0;
    for (NSArray<NSString *> *p in rows) if (p.count == 8) {
        SDSlider *slider = cache.sliders[i++];
        if (slider.dragging) continue;
        slider.enabled = p[6].boolValue;
        BOOL unavailable = slider.waiting && !slider.enabled;
        slider.hidden = unavailable;
        slider.percent.hidden = unavailable;
        slider.waiting.hidden = !unavailable;
        double clamped = fmin(slider.maxValue, fmax(slider.minValue, p[3].doubleValue));
        if (rebuild || slider.doubleValue != clamped) slider.doubleValue = clamped;
        NSString *text = p[3].intValue < 0 ? @"—" : [p[3] stringByAppendingString:@"%"];
        if (![slider.percent.stringValue isEqualToString:text]) slider.percent.stringValue = text;
    }
    }
}
@end

static void removeDismissMonitors(void) {
    if (globalClickMonitor) { [NSEvent removeMonitor:globalClickMonitor]; globalClickMonitor = nil; }
    if (localClickMonitor) { [NSEvent removeMonitor:localClickMonitor]; localClickMonitor = nil; }
}

static void closeMenuPanel(void) {
    stopTrackingPump();
    removeDismissMonitors();
    if (!menuPanel || !menuPanel.visible) return;
    [menuPanel orderOut:nil];
    [smallPanel clearContent];
}

static void ensureMenuPanel(void) {
    if (menuPanel) return;
    smallPanel = [[SDPanel alloc] initCompact:YES];
    menuPanel = [[SDMenuPanel alloc] initWithContentRect:smallPanel.view.frame
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    menuPanel.releasedWhenClosed = NO;
    menuPanel.opaque = NO;
    menuPanel.backgroundColor = NSColor.clearColor;
    menuPanel.hasShadow = YES;
    menuPanel.level = NSPopUpMenuWindowLevel;
    menuPanel.hidesOnDeactivate = NO;
    menuPanel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
        NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
    menuPanel.contentViewController = smallPanel;
}

static BOOL isStatusButtonWindow(NSWindow *win) {
    return win && (win == item.button.window || win == displayItem.button.window || win == audioItem.button.window);
}

static void installDismissMonitors(void) {
    removeDismissMonitors();
    NSEventMask mask = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown;
    globalClickMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:^(__unused NSEvent *e) {
        closeMenuPanel();
    }];
    localClickMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *e) {
        if (e.window != menuPanel && !isStatusButtonWindow(e.window)) closeMenuPanel();
        return e;
    }];
}

void sd_menu_raise(void) {
    [mainPanel renderIfNeeded];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
    if (mainPanel.selected == 1) enqueue(@"audio\t0\t0");
}

@interface SDTarget : NSObject <NSApplicationDelegate, NSWindowDelegate>
@end
static SDTarget *target;
@implementation SDTarget
- (void)toggle:(id)sender {
    if (menuPanel.visible) {
        BOOL same = (anchor == sender);
        closeMenuPanel();
        if (same) return;
    }
    ensureMenuPanel();
    anchor = sender;
    BOOL single = sender != item.button;
    if (smallPanel.navigation.hidden != single) {
        smallPanel.navigation.hidden = single;
        [smallPanel clearContent];
    }
    NSInteger section = single ? (sender == audioItem.button ? 1 : 0) : smallPanel.selected;
    [smallPanel tab:smallPanel.tabs[section]];
    [smallPanel renderIfNeeded];
    positionMenuPanel(menuPanel.frame.size);
    if (motion()) {
        menuPanel.alphaValue = 0.0;
        [menuPanel orderFrontRegardless];
        [menuPanel makeKeyWindow];
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.14;
            ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
            menuPanel.animator.alphaValue = 1.0;
        } completionHandler:nil];
    } else {
        menuPanel.alphaValue = 1.0;
        [menuPanel orderFrontRegardless];
        [menuPanel makeKeyWindow];
    }
    installDismissMonitors();
    if (smallPanel.selected == 1) enqueue(@"audio\t0\t0");
}
- (void)windowWillClose:(NSNotification *)note {
    if (note.object == window) [mainPanel clearContent];
}
- (void)windowDidResignKey:(NSNotification *)note {
    if (note.object == menuPanel && !NSApp.active) closeMenuPanel();
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    (void)app; (void)visible;
    sd_menu_raise();
    return NO;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    (void)app;
    enqueue(@"quit\t0\t0");
    return NSTerminateCancel;
}
- (void)changed:(NSNotification *)note {
    (void)note;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refresh) object:nil];
    [self performSelector:@selector(refresh) withObject:nil afterDelay:0.65];
}
- (void)refresh { enqueue(@"refresh\t0\t0"); }
- (void)sleep:(NSNotification *)note { (void)note; closeMenuPanel(); enqueue(@"sleep\t0\t0"); }
@end

static NSStatusItem *statusIcon(NSStatusItem *current, BOOL show, NSString *symbol, NSString *label) {
    if (current && !show) {
        if (anchor == current.button) closeMenuPanel();
        [NSStatusBar.systemStatusBar removeStatusItem:current];
        return nil;
    }
    if (!show || current) return current;
    NSStatusItem *result = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    result.button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label];
    result.button.toolTip = label;
    result.button.target = target;
    result.button.action = @selector(toggle:);
    return result;
}
static void setPins(BOOL displays, BOOL audio) {
    displayItem = statusIcon(displayItem, displays, @"display", @"SignalDeck Displays");
    audioItem = statusIcon(audioItem, audio, @"speaker.wave.2", @"SignalDeck Audio");
}
static NSString *const gainsKey = @"SDAppGains";
static NSString *gainKey(pid_t pid) {
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (!sd_allowed(pid, getpid()) || proc_pidpath(pid, path, sizeof(path)) <= 0) return nil;
    NSString *root = sd_owner_path(pid, @(path));
    if (!root.length) return nil;
    NSString *identifier = [NSBundle bundleWithPath:root].bundleIdentifier;
    return identifier.length ? identifier : nil;
}
static NSInteger savedGain(NSUserDefaults *store, NSString *key) {
    if (!key.length) return -1;
    NSNumber *value = [store dictionaryForKey:gainsKey][key];
    return [value isKindOfClass:NSNumber.class] && value.integerValue >= 0 && value.integerValue < 100 ? value.integerValue : -1;
}
static void saveGain(NSUserDefaults *store, NSString *key, NSInteger value) {
    if (!key.length || value < 0 || value > 100) return;
    NSMutableDictionary *gains = [[store dictionaryForKey:gainsKey] mutableCopy] ?: [NSMutableDictionary new];
    if (value == 100) [gains removeObjectForKey:key];
    else gains[key] = @(value);
    [store setObject:gains forKey:gainsKey];
    if (store == NSUserDefaults.standardUserDefaults) {
        cachedHasGains = gains.count > 0 ? 1 : 0;
        sd_logf("gain", "save %s=%ld total=%lu", key.UTF8String, (long)value, (unsigned long)gains.count);
    }
}
int32_t sd_menu_gain(int32_t pid) {
    return (int32_t)savedGain(NSUserDefaults.standardUserDefaults, gainKey(pid));
}
int32_t sd_menu_has_gains(void) {
    if (cachedHasGains < 0) {
        cachedHasGains = [NSUserDefaults.standardUserDefaults dictionaryForKey:gainsKey].count > 0 ? 1 : 0;
    }
    return cachedHasGains;
}
void sd_menu_save_gain(int32_t pid, int32_t value) {
    saveGain(NSUserDefaults.standardUserDefaults, gainKey(pid), value);
}
void sd_menu_clear_gains(void) {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:gainsKey];
    cachedHasGains = 0;
}
int32_t sd_menu_pinned(int32_t section) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (section == 2) {
        return [defaults objectForKey:@"SDShowMainIcon"] ? [defaults boolForKey:@"SDShowMainIcon"] : YES;
    }
    return [defaults boolForKey:section ? @"SDPinAudio" : @"SDPinDisplays"];
}
void sd_menu_pin(int32_t displays, int32_t audio) {
    [NSUserDefaults.standardUserDefaults setBool:displays forKey:@"SDPinDisplays"];
    [NSUserDefaults.standardUserDefaults setBool:audio forKey:@"SDPinAudio"];
    setPins(displays, audio);
}
void sd_menu_pin_main(int32_t show) {
    [NSUserDefaults.standardUserDefaults setBool:show != 0 forKey:@"SDShowMainIcon"];
    item = statusIcon(item, show != 0, @"slider.horizontal.3", @"SignalDeck");
}
int32_t sd_menu_appearance(void) {
    NSInteger value = [NSUserDefaults.standardUserDefaults integerForKey:@"SDTheme"];
    return value >= 0 && value <= 2 ? (int32_t)value : 0;
}
int32_t sd_menu_floating(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"SDKeepOnTop"];
}
int32_t sd_menu_autostart(void) {
    return SMAppService.mainAppService.status == SMAppServiceStatusEnabled ? 1 : 0;
}
int32_t sd_menu_set_autostart(int32_t enabled) {
    @autoreleasepool {
        SMAppService *service = SMAppService.mainAppService;
        NSError *error = nil;
        if (enabled) [service registerAndReturnError:&error];
        else [service unregisterAndReturnError:&error];
        return service.status == SMAppServiceStatusEnabled ? 1 : 0;
    }
}
static void applyPreferences(int32_t theme, int32_t floating) {
    NSApp.appearance = theme == 0 ? nil : [NSAppearance appearanceNamed:theme == 1 ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua];
    window.level = floating ? NSFloatingWindowLevel : NSNormalWindowLevel;
    // Refresh opaque window background & accent pill CGColor after appearance change.
    mainPanel.view.needsDisplay = YES;
    [mainPanel.view.effectiveAppearance performAsCurrentDrawingAppearance:^{
        if (mainPanel.selection.layer) mainPanel.selection.layer.backgroundColor = NSColor.controlAccentColor.CGColor;
    }];
    [smallPanel.view.effectiveAppearance performAsCurrentDrawingAppearance:^{
        if (smallPanel.selection.layer) smallPanel.selection.layer.backgroundColor = NSColor.controlAccentColor.CGColor;
    }];
}
void sd_menu_preferences(int32_t theme, int32_t floating) {
    [NSUserDefaults.standardUserDefaults setInteger:theme forKey:@"SDTheme"];
    [NSUserDefaults.standardUserDefaults setBool:floating forKey:@"SDKeepOnTop"];
    applyPreferences(theme, floating);
}
int32_t sd_menu_install(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        events = [NSMutableArray new];
        cachedHasGains = -1;
        target = [SDTarget new];
        NSApp.delegate = target;
        NSMenu *bar = [NSMenu new], *menu = [NSMenu new];
        NSMenuItem *root = [bar addItemWithTitle:@"SignalDeck" action:nil keyEquivalent:@""];
        root.submenu = menu;
        NSMenuItem *settings = [menu addItemWithTitle:@"Settings…" action:@selector(open:) keyEquivalent:@","];
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];
        [menu addItemWithTitle:@"Quit SignalDeck" action:@selector(terminate:) keyEquivalent:@"q"];
        NSApp.mainMenu = bar;
        [NSApp finishLaunching];
        mainPanel = [[SDPanel alloc] initCompact:NO];
        settings.target = mainPanel;
        splitController = [NSSplitViewController new];
        NSSplitViewItem *sideItem = [NSSplitViewItem sidebarWithViewController:mainPanel.sidebarController];
        sideItem.minimumThickness = 176;
        sideItem.maximumThickness = 176;
        sideItem.canCollapse = NO;
        NSSplitViewItem *contentItem = [NSSplitViewItem splitViewItemWithViewController:mainPanel];
        contentItem.minimumThickness = 360;
        [splitController addSplitViewItem:sideItem];
        [splitController addSplitViewItem:contentItem];
        window = [NSWindow windowWithContentViewController:splitController];
        window.delegate = target;
        window.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView;
        window.minSize = NSMakeSize(536, 220);
        [window setContentSize:NSMakeSize(652, 356)];
        window.titleVisibility = NSWindowTitleHidden;
        window.titlebarAppearsTransparent = YES;
        window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
        applyPreferences(sd_menu_appearance(), sd_menu_floating());
        window.releasedWhenClosed = NO;
        window.title = @"SignalDeck";
        [window center];
        item = statusIcon(nil, sd_menu_pinned(2), @"slider.horizontal.3", @"SignalDeck");
        setPins(sd_menu_pinned(0), sd_menu_pinned(1));
        if (sd_job_set_wake) sd_job_set_wake(sd_wake_runloop);
        [NSNotificationCenter.defaultCenter addObserver:target selector:@selector(changed:) name:NSApplicationDidChangeScreenParametersNotification object:nil];
        NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
        for (NSString *name in @[NSWorkspaceDidWakeNotification, NSWorkspaceScreensDidWakeNotification])
            [workspace addObserver:target selector:@selector(changed:) name:name object:nil];
        for (NSString *name in @[NSWorkspaceWillSleepNotification, NSWorkspaceScreensDidSleepNotification])
            [workspace addObserver:target selector:@selector(sleep:) name:name object:nil];
        sd_menu_raise();
        return 0;
    }
}
void sd_menu_wait(int32_t ms, uint64_t pump_box) {
    activePumpBox = pump_box;
    @autoreleasepool {
        NSDate *end = ms < 0 ? NSDate.distantFuture : [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
        while (!events.count) {
            BOOL stop = NO;
            @autoreleasepool {
                NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:end inMode:NSDefaultRunLoopMode dequeue:YES];
                if (!event || event.type == NSEventTypeApplicationDefined) {
                    stop = YES;
                } else {
                    [NSApp sendEvent:event];
                }
            }
            if (stop || (ms >= 0 && end.timeIntervalSinceNow <= 0)) break;
        }
    }
    activePumpBox = 0;
}
int32_t sd_menu_audio_visible(void) {
    return (window.visible && mainPanel.selected == 1) || (menuPanel.visible && smallPanel.selected == 1);
}
void sd_menu_snapshot(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:bytes length:n encoding:NSUTF8StringEncoding];
        if (!s || [s isEqualToString:snapshot]) return;
        snapshot = s;
        if (window.visible) [mainPanel render:s];
        else mainPanel.needsRender = YES;
        if (menuPanel.visible) [smallPanel render:s];
        else if (smallPanel) smallPanel.needsRender = YES;
    }
}
int32_t sd_menu_poll(uint8_t *out, size_t cap) {
    @autoreleasepool {
        if (!events.count) return 0;
        NSString *event = events.firstObject;
        [events removeObjectAtIndex:0];
        const char *s = event.UTF8String;
        if (!s || strlen(s) >= cap) return -1;
        memcpy(out, s, strlen(s) + 1);
        return 1;
    }
}
void sd_menu_remove(void) {
    if (sd_job_set_wake) sd_job_set_wake(NULL);
    [NSNotificationCenter.defaultCenter removeObserver:target];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:target];
    closeMenuPanel();
    setPins(NO, NO);
    item = statusIcon(item, NO, @"slider.horizontal.3", @"SignalDeck");
    [window orderOut:nil];
    [mainPanel clearContent];
    [iconCache removeAllObjects];
    snapshot = nil;
    splitController = nil;
    smallPanel = nil;
    menuPanel = nil;
}
