#import "menu_internal.h"
#import "quota.h"
#import <QuartzCore/QuartzCore.h>
#include <libproc.h>
#include <math.h>
#define SD_APP_IDENTITY
#import "../audio/identity.h"

static NSCache<NSString *, NSImage *> *iconCache;

void sd_ui_clear_icon_cache(void) {
    [iconCache removeAllObjects];
}

// Native 18x18pt monochrome hierarchical template glyph matching the Rotary
// Concentric app icon (auto-adapts to dark/light macOS menu bars and Retina scales).
NSImage *sd_ui_brand_status_icon(void) {
    static NSImage *glyph = nil;
    if (glyph) return glyph;
    glyph = [NSImage imageWithSize:NSMakeSize(18, 18) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
        CGPoint c = CGPointMake(NSMidX(rect), NSMidY(rect));
        CGFloat rOuter = 7.0, rInner = 4.0, stroke = 1.75;
        CGFloat aStart = M_PI_2;
        CGFloat aOuterEnd = aStart - 2.0 * M_PI * 0.64;
        CGFloat aInnerEnd = aStart - 2.0 * M_PI * 0.42;

        CGContextSetStrokeColorWithColor(ctx, [NSColor.blackColor colorWithAlphaComponent:0.30].CGColor);
        CGContextSetLineWidth(ctx, stroke);
        CGContextAddArc(ctx, c.x, c.y, rOuter, 0, M_PI * 2, 0);
        CGContextStrokePath(ctx);
        CGContextAddArc(ctx, c.x, c.y, rInner, 0, M_PI * 2, 0);
        CGContextStrokePath(ctx);

        CGContextSetStrokeColorWithColor(ctx, NSColor.blackColor.CGColor);
        CGContextSetFillColorWithColor(ctx, NSColor.blackColor.CGColor);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextAddArc(ctx, c.x, c.y, rOuter, aStart, aOuterEnd, 1);
        CGContextStrokePath(ctx);
        CGContextAddArc(ctx, c.x, c.y, rInner, aStart, aInnerEnd, 1);
        CGContextStrokePath(ctx);

        CGFloat cr = 1.45;
        CGContextFillEllipseInRect(ctx, CGRectMake(c.x - cr, c.y - cr, cr * 2, cr * 2));
        return YES;
    }];
    glyph.template = YES;
    glyph.accessibilityDescription = @"SignalDeck";
    return glyph;
}

// Lightweight GPU-only entrance animation: opacity + subtle 5pt vertical settle.
// Never uses CATransition (avoids offscreen glass IOSurface snapshots).
static void revealContent(NSView *view, CGFloat offsetY) {
    if (!sd_ui_motion() || !view.window.visible) return;
    view.wantsLayer = YES;
    CALayer *layer = view.layer;
    if (!layer) return;
    [layer removeAnimationForKey:@"reveal"];
    CAMediaTimingFunction *ease = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
    CABasicAnimation *opacity = [CABasicAnimation animationWithKeyPath:@"opacity"];
    opacity.fromValue = @0.90;
    opacity.toValue = @1.0;
    if (offsetY != 0) {
        CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        slide.fromValue = @(offsetY);
        slide.toValue = @0.0;
        CAAnimationGroup *group = [CAAnimationGroup animation];
        group.animations = @[opacity, slide];
        group.duration = 0.14;
        group.timingFunction = ease;
        [layer addAnimation:group forKey:@"reveal"];
    } else {
        opacity.fromValue = @0.90;
        opacity.duration = 0.12;
        opacity.timingFunction = ease;
        [layer addAnimation:opacity forKey:@"reveal"];
    }
}

// Native system NSSlider: preserves macOS 26+ Liquid Glass refracting knob and
// physics while pumping Blood live during NSEventTrackingRunLoopMode.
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
    sd_ui_ensure_tracking_pump();
    [super mouseDown:event];
    sd_ui_stop_tracking_pump();
    self.dragging = NO;
    sd_ui_pump_blood();
    sd_ui_flush_deferred_renders();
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

@implementation SDSurfaceView
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        self.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
    }];
}
@end

@implementation SDList
- (BOOL)isFlipped { return YES; }
@end

@implementation SDNavigationCell
- (void)drawInteriorWithFrame:(NSRect)frame inView:(NSView *)view {
    [super drawInteriorWithFrame:NSInsetRect(frame, 12, 0) inView:view];
}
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

static NSImage *scaledIcon(NSImage *src) {
    if (!src) return nil;
    NSSize target = NSMakeSize(26, 26);
    return [NSImage imageWithSize:target flipped:NO drawingHandler:^BOOL(NSRect rect) {
        [src drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
        return YES;
    }];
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

// Keep Liquid Glass on interactive navigation rail in the menu bar panel.
static NSView *navigationSurface(NSRect frame, NSView *content) {
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:frame];
        glass.cornerRadius = MIN(24, frame.size.width / 2);
        glass.contentView = content;
        if (@available(macOS 27.0, *)) glass.effectIsInteractive = YES;
        return glass;
    }
    NSVisualEffectView *sidebar = [[NSVisualEffectView alloc] initWithFrame:frame];
    sidebar.material = NSVisualEffectMaterialSidebar;
    sidebar.wantsLayer = YES;
    sidebar.layer.cornerRadius = 18;
    sidebar.layer.masksToBounds = YES;
    [sidebar addSubview:content];
    return sidebar;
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

static BOOL isPreferenceOp(NSString *op) {
    return [op isEqual:@"appearance"] || [op isEqual:@"floating"] || [op isEqual:@"autostart"] ||
           [op isEqual:@"hideDock"] || [op isEqual:@"moduleToggle"] || [op isEqual:@"telemetryInterval"] ||
           [op hasPrefix:@"pin"];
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
            NSVisualEffectView *background = [[NSVisualEffectView alloc] initWithFrame:bounds];
            background.material = NSVisualEffectMaterialMenu;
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
            SDSurfaceView *root = [[SDSurfaceView alloc] initWithFrame:bounds];
            root.wantsLayer = YES;
            root.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            surface = root;
            self.view = root;
            _sidebarController = [[NSViewController alloc] initWithNibName:nil bundle:nil];
            NSView *sideRoot = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, rail, h)];
            sideRoot.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            _sidebarController.view = sideRoot;
            navHeight = 190;
            nav = [[NSView alloc] initWithFrame:NSMakeRect(0, h - 242, rail, navHeight)];
            nav.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
            [sideRoot addSubview:nav];
            _navigation = nav;
        }
        _outputs = [NSMutableArray new];
        _selection = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, compact ? rail - 10 : rail - 24, 38)];
        _selection.wantsLayer = YES;
        _selection.layer.cornerRadius = 19;
        [_selection.effectiveAppearance performAsCurrentDrawingAppearance:^{
            _selection.layer.backgroundColor = NSColor.controlAccentColor.CGColor;
        }];
        _selection.layer.zPosition = -1;
        [_selection setAccessibilityElement:NO];
        [nav addSubview:_selection];
        _tabs = [NSMutableArray new];
        NSArray *labels = @[@"Displays", @"Audio", @"System", @"Network", @"Disks", @"Ports", @"AI Agents", @"Quick Toggles", @"Shelf", @"Camera", @"Dock Preview", @"Settings"];
        NSArray *symbols = @[@"display", @"speaker.wave.2", @"cpu", @"network", @"internaldrive", @"dot.radiowaves.left.and.right", @"sparkles", @"switch.2", @"tray", @"video", @"dock.rectangle", @"gearshape"];
        NSInteger tabCount = (NSInteger)labels.count;
        for (NSInteger i = 0; i < tabCount; i++) {
            BOOL open = compact && i == tabCount - 1;
            NSString *title = open ? @"Open settings" : labels[i];
            NSString *sym = open ? @"gearshape" : symbols[i];
            NSButton *button = [NSButton buttonWithTitle:compact ? @"" : [@"  " stringByAppendingString:title]
                image:[NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil]
                target:self action:open ? @selector(open:) : @selector(tab:)];
            if (!compact) {
                NSImage *image = button.image;
                NSString *label = button.title;
                button.cell = [[SDNavigationCell alloc] initTextCell:label];
                button.image = image;
                button.target = self;
                button.action = @selector(tab:);
            }
            NSInteger visibleIdx = i;
            button.frame = NSMakeRect(compact ? 5 : 12, navHeight - (compact ? 44 : 50) - visibleIdx * (compact ? 38 : 43), rail - (compact ? 10 : 24), compact ? 34 : 38);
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
            button.layer.cornerRadius = compact ? 17 : 19;
            button.layer.zPosition = 1;
            button.hidden = compact && !open && i >= 2;
            if (!open) [_tabs addObject:button];
            [nav addSubview:button];
        }
        if (compact) {
            NSInteger desiredH = 12 + 3 * 38;
            nav.frame = NSMakeRect(0, 0, rail, desiredH);
            _navigation.frame = NSMakeRect(10, h - desiredH - 10, rail, desiredH);
            for (NSInteger i = 0; i < 2; i++) {
                NSRect bf = _tabs[i].frame;
                bf.origin.y = desiredH - 40 - i * 38;
                _tabs[i].frame = bf;
            }
            NSView *gear = nav.subviews.lastObject;
            if ([gear isKindOfClass:NSButton.class] && [gear.identifier isEqual:@"Open settings"]) {
                NSRect gf = gear.frame;
                gf.origin.y = 6;
                gear.frame = gf;
            }
        } else {
            NSInteger desiredH = 14 + tabCount * 43;
            NSRect nf = nav.frame;
            nf.size.height = desiredH;
            nf.origin.y = h - desiredH - 52;
            nav.frame = nf;
            for (NSInteger i = 0; i < tabCount; i++) {
                NSRect bf = _tabs[i].frame;
                bf.origin.y = desiredH - 50 - i * 43;
                _tabs[i].frame = bf;
            }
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
        if (!compact) {
            _moduleSwitch = [NSSwitch new];
            [_moduleSwitch sizeToFit];
            _moduleSwitch.frame = NSMakeRect(w - 48 - NSWidth(_moduleSwitch.frame), h - 42, NSWidth(_moduleSwitch.frame), NSHeight(_moduleSwitch.frame));
            _moduleSwitch.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
            _moduleSwitch.target = self;
            _moduleSwitch.action = @selector(toggleActiveModule:);
            _moduleSwitch.toolTip = @"Enable or disable this section";
            [surface addSubview:_moduleSwitch];
            _pinButton = symbolButton(@"pin", @"Pin to menu bar", self, @selector(toggleSectionPin:));
            _pinButton.frame = NSMakeRect(w - 48 - NSWidth(_moduleSwitch.frame) - 34, h - 44, 26, 26);
            _pinButton.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
            [surface addSubview:_pinButton];
        }
        [self highlightAnimated:YES];
        _caches = [NSMutableArray arrayWithCapacity:_tabs.count];
        for (NSUInteger i = 0; i < _tabs.count; i++) [_caches addObject:[SDTabCache new]];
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
- (void)releaseCamera {
    if (![self.tabs[self.selected].identifier isEqual:@"Camera"]) return;
    SDTabCache *cache=[self activeCache];
    cache.body.subviews=@[];
    cache.structure=nil;
    self.structure=nil;
    self.needsRender=YES;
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
    NSString *snap = sd_ui_snapshot();
    if (self.needsRender && snap) [self render:snap];
}
- (void)open:(id)sender {
    (void)sender;
    sd_ui_open_settings();
}
- (void)highlightAnimated:(BOOL)animated {
    NSRect destination = self.tabs[self.selected].frame;
    CALayer *layer=self.selection.layer;
    CGPoint origin=(layer.presentationLayer ?: layer).position;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.selection.frame=destination;
    [CATransaction commit];
    [layer removeAnimationForKey:@"section"];
    if (animated && sd_ui_motion() && self.view.window.visible && !CGPointEqualToPoint(origin,layer.position)) {
        CABasicAnimation *move=[CABasicAnimation animationWithKeyPath:@"position"];
        move.fromValue=[NSValue valueWithPoint:origin];
        move.duration=.16;
        move.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [layer addAnimation:move forKey:@"section"];
    }
    self.heading.stringValue = self.tabs[self.selected].identifier;
    self.refresh.hidden = self.selected != 0 || self.navigation.hidden;
    for (NSButton *button in self.tabs) {
        BOOL active = button.tag == self.selected;
        button.accessibilitySelected = active;
        button.contentTintColor = active ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor;
    }
}
- (void)tab:(NSButton *)sender {
    @autoreleasepool {
        BOOL changed = self.selected != sender.tag;
        if (!changed && self.structure && !self.needsRender) return;
        if (changed) [self releaseCamera];
        self.selected = sender.tag;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.needsRender = YES;
        NSString *snap = sd_ui_snapshot();
        self.switching = YES;
        if (snap) [self render:snap];
        else { [self syncActiveCache]; if ([self activeCache].structure) [self resizeRows:[self activeCache].lines]; }
        self.switching = NO;
        [self.scroll.documentView scrollPoint:NSZeroPoint];
        [CATransaction commit];
        [self highlightAnimated:changed];
        if (changed && !self.compact && ![self.heading.layer animationForKey:@"reveal"]) {
            revealContent(self.heading, 0);
            revealContent([self activeCache].body, 3.0);
        }
        if (self.selected == 1) sd_ui_enqueue(@"audio\t0\t0");
        sd_ui_pump_blood();
    }
}
- (void)mode:(NSPopUpButton *)sender {
    if (sender.indexOfSelectedItem != sender.tag) {
        sd_ui_enqueue(sender.identifier);
        [sender selectItemAtIndex:sender.tag];
    }
}
- (void)resizeRows:(NSUInteger)count {
    if (self.compact) {
        CGFloat minH = self.navigation.hidden ? 164 : MAX(164, NSHeight(self.navigation.bounds) + 20);
        CGFloat h = MAX(minH, 52 + (self.navigation.hidden ? MIN(count,5) : 4) * 58);
        NSSize size = NSMakeSize(self.navigation.hidden ? 400 : 458, h);
        if (sd_ui_menu_panel() && self == sd_ui_small_panel()) {
            sd_ui_position_menu_panel(size);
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
        [self.navigation setFrameOrigin:NSMakePoint(10, h - NSHeight(self.navigation.bounds) - 10)];
    } else if (self.sidebarController) {
        CGFloat sh = NSHeight(self.sidebarController.view.bounds);
        CGFloat nh = NSHeight(self.navigation.bounds);
        if (sh > 160) [self.navigation setFrameOrigin:NSMakePoint(0, sh - nh - 52)];
    }
    CGFloat left = compact ? (self.navigation.hidden ? 10 : 68) : 14;
    CGFloat rightPad = compact ? 10 : 14;
    CGFloat scrollW = MAX(120, w - left - rightPad);
    [self.scroll setFrame:NSMakeRect(left, compact ? 8 : 14, scrollW, h - (compact ? 52 : 72))];
    [self.heading setFrameOrigin:NSMakePoint(left + 10, h - (compact ? 31 : 46))];
    [self.refresh setFrameOrigin:NSMakePoint(w - (compact ? 36 : 42), h - (compact ? 33 : 44))];
    if (self.moduleSwitch) {
        [self.moduleSwitch setFrameOrigin:NSMakePoint(w - 48 - NSWidth(self.moduleSwitch.frame), h - 42)];
    }
    if (self.pinButton) {
        [self.pinButton setFrameOrigin:NSMakePoint(w - 48 - NSWidth(self.moduleSwitch.frame) - 34, h - 44)];
    }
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
- (void)toggleActiveModule:(NSSwitch *)sw {
    if (self.selected >= 0 && self.selected < 11) {
        sd_ui_enqueue([NSString stringWithFormat:@"moduleToggle\t%ld\t%ld", (long)self.selected, (long)sw.state]);
        sd_ui_pump_blood();
    }
}
- (void)telemetryIntervalChanged:(NSSegmentedControl *)control {
    NSInteger ms = control.selectedSegment == 0 ? 1000 : (control.selectedSegment == 1 ? 2000 : 5000);
    sd_ui_enqueue([NSString stringWithFormat:@"telemetryInterval\t0\t%ld", (long)ms]);
}
- (void)toggleSectionPin:(NSButton *)sender {
    (void)sender;
    NSString *sec = self.tabs[self.selected].identifier;
    if ([sec isEqual:@"Settings"]) return;
    BOOL next = !sd_ui_section_pinned(sec);
    sd_ui_set_section_pinned(sec, next);
    [self syncPinButtonForSection:sec];
}
- (void)syncPinButtonForSection:(NSString *)secName {
    if (!self.pinButton) return;
    BOOL isSettings = [secName isEqual:@"Settings"];
    self.pinButton.hidden = isSettings;
    if (isSettings) return;
    BOOL pinned = sd_ui_section_pinned(secName);
    self.pinButton.image = [NSImage imageWithSystemSymbolName:pinned ? @"pin.fill" : @"pin" accessibilityDescription:@"Pin to menu bar"];
    self.pinButton.contentTintColor = pinned ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
    self.pinButton.toolTip = pinned ? @"Remove from menu bar" : @"Pin to menu bar";
}
- (void)preference:(NSControl *)control {
    NSInteger value = [control isKindOfClass:NSSwitch.class] ? [(NSSwitch *)control state] : [(NSSegmentedControl *)control selectedSegment];
    if ([control.identifier isEqual:@"appearance"]) { sd_change_theme(value); return; }
    if ([control.identifier isEqual:@"pinShelf"]) { sd_ui_set_shelf_pinned(value != 0); return; }
    if ([control.identifier containsString:@"\t"]) {
        sd_ui_enqueue([NSString stringWithFormat:@"%@\t%ld", control.identifier, (long)value]);
    } else {
        sd_ui_enqueue([NSString stringWithFormat:@"%@\t0\t%ld", control.identifier, (long)value]);
    }
}
static BOOL gHiddenPortsExpanded = NO;
static BOOL gShowSystemPorts = NO;

static BOOL isSystemPortProcess(pid_t pid, NSString *proc) {
    NSSet *daemons = [NSSet setWithArray:@[@"rapportd", @"mDNSResponder", @"sharingd", @"AirPlayXPCHelper",
        @"ControlCenter", @"identityservicesd", @"symptomsd", @"netbiosd", @"configd", @"launchd",
        @"apsd", @"remotepairingd", @"usbmuxd", @"kdc", @"smbd"]];
    if ([daemons containsObject:proc]) return YES;
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSString *execPath = app.executableURL.path;
    if ([execPath hasPrefix:@"/System/"] || [execPath hasPrefix:@"/usr/libexec/"]) return YES;
    return NO;
}

static NSArray *groupPortRows(NSArray *rawRows, NSString *stateTag) {
    NSMutableArray *order = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableDictionary *> *groups = [NSMutableDictionary dictionary];
    for (NSArray<NSString *> *r in rawRows) {
        NSString *port = r[1], *pid = r[2], *proc = r[3], *proj = r[4];
        NSString *gkey = [NSString stringWithFormat:@"%@|%@", proc, proj];
        NSMutableDictionary *g = groups[gkey];
        if (!g) {
            g = [@{@"proc": proc, @"proj": proj, @"pids": [NSMutableOrderedSet orderedSet], @"ports": [NSMutableOrderedSet orderedSet]} mutableCopy];
            groups[gkey] = g;
            [order addObject:gkey];
        }
        [g[@"pids"] addObject:pid];
        [g[@"ports"] addObject:port];
    }
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:order.count];
    for (NSString *gkey in order) {
        NSMutableDictionary *g = groups[gkey];
        NSString *pidsCSV = [[g[@"pids"] array] componentsJoinedByString:@","];
        NSString *portsCSV = [[g[@"ports"] array] componentsJoinedByString:@","];
        [out addObject:@[@"portGroup", g[@"proc"], g[@"proj"], pidsCSV, portsCSV, stateTag]];
    }
    return out;
}

static NSMutableSet<NSString *> *hiddenPortsSet(void) {
    NSArray *arr = [NSUserDefaults.standardUserDefaults stringArrayForKey:@"SDHiddenPorts"];
    return [NSMutableSet setWithArray:arr ?: @[]];
}

static void saveHiddenPortsSet(NSSet<NSString *> *set) {
    [NSUserDefaults.standardUserDefaults setObject:set.allObjects forKey:@"SDHiddenPorts"];
}

- (void)performCommand:(NSButton *)button {
    NSString *cmd = button.identifier;
    if ([cmd hasPrefix:@"shelfOpen\t"]) {
        NSArray<NSString *> *parts = [cmd componentsSeparatedByString:@"\t"];
        if (parts.count == 3) {
            [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:parts[1]]];
            return;
        }
    }
    if ([cmd hasPrefix:@"shelfRemove\t"]) {
        NSArray<NSString *> *parts = [cmd componentsSeparatedByString:@"\t"];
        if (parts.count == 3) {
            NSMutableArray *arr = [[NSUserDefaults.standardUserDefaults stringArrayForKey:@"SDShelfPaths"] mutableCopy] ?: [NSMutableArray new];
            [arr removeObject:parts[1]];
            [NSUserDefaults.standardUserDefaults setObject:arr forKey:@"SDShelfPaths"];
            sd_refresh_panels();
            return;
        }
    }
    if ([cmd hasPrefix:@"shelfClear\t"]) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SDShelfPaths"];
        sd_refresh_panels();
        return;
    }
    if ([cmd hasPrefix:@"requestPermission\t"]) {
        NSArray<NSString *> *parts = [cmd componentsSeparatedByString:@"\t"];
        if (parts.count == 3) {
            sd_perm_request(parts[1].intValue);
            sd_ui_pump_blood();
            return;
        }
    }
    if ([cmd hasPrefix:@"openPermission\t"]) {
        NSArray<NSString *> *parts = [cmd componentsSeparatedByString:@"\t"];
        if (parts.count == 3) {
            sd_perm_open_settings(parts[1].intValue);
            return;
        }
    }
    if ([cmd hasPrefix:@"appearanceToggle\t"]) {
        NSInteger mode = sd_system_theme_mode();
        NSInteger next = (mode + 1) % 3; // Auto (0) -> Light (1) -> Dark (2) -> Auto (0)
        sd_change_theme(next);
        return;
    }
    if ([cmd hasPrefix:@"hidePort\t"] || [cmd hasPrefix:@"unhidePort\t"]) {
        NSArray<NSString *> *parts = [cmd componentsSeparatedByString:@"\t"];
        if (parts.count == 3) {
            NSMutableSet<NSString *> *hidden = hiddenPortsSet();
            if ([parts[0] isEqual:@"hidePort"]) [hidden addObject:parts[1]];
            else [hidden removeObject:parts[1]];
            saveHiddenPortsSet(hidden);
            sd_refresh_panels();
            return;
        }
    }
    if ([cmd hasPrefix:@"toggleHiddenPorts\t"]) {
        gHiddenPortsExpanded = !gHiddenPortsExpanded;
        sd_refresh_panels();
        return;
    }
    if ([cmd hasPrefix:@"toggleSystemPorts\t"]) {
        gShowSystemPorts = !gShowSystemPorts;
        sd_refresh_panels();
        return;
    }
    if ([cmd hasPrefix:@"hidePortGroup\t"] || [cmd hasPrefix:@"unhidePortGroup\t"]) {
        BOOL hide = [cmd hasPrefix:@"hidePortGroup\t"];
        NSArray<NSString *> *parts = [cmd componentsSeparatedByString:@"\t"];
        if (parts.count == 3) {
            NSMutableSet<NSString *> *hidden = hiddenPortsSet();
            for (NSString *k in [parts[1] componentsSeparatedByString:@","]) {
                if (!k.length) continue;
                if (hide) [hidden addObject:k]; else [hidden removeObject:k];
            }
            saveHiddenPortsSet(hidden);
            sd_refresh_panels();
            return;
        }
    }
    if ([cmd hasPrefix:@"killPort\t"]) {
        NSArray<NSString *> *parts = [cmd componentsSeparatedByString:@"\t"];
        if (parts.count == 3) {
            NSAlert *alert = [NSAlert new];
            alert.messageText = @"Stop listening process?";
            alert.informativeText = [NSString stringWithFormat:@"Terminate PID %@ and close its port?", parts[1]];
            [alert addButtonWithTitle:@"Stop Process"];
            [alert addButtonWithTitle:@"Cancel"];
            alert.alertStyle = NSAlertStyleWarning;
            if ([alert runModal] == NSAlertFirstButtonReturn) {
                sd_ui_enqueue([NSString stringWithFormat:@"killPort\t%@\t1", parts[1]]);
            }
            return;
        }
    }
    if ([cmd hasPrefix:@"relaunchApp\t"]) {
        NSString *bundlePath = NSBundle.mainBundle.bundlePath;
        if (bundlePath.length) {
            NSTask *task = [NSTask new];
            task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
            task.arguments = @[@"-c", @"sleep 0.35; open \"$1\"", @"_", bundlePath];
            [task launchAndReturnError:NULL];
            [NSApp terminate:nil];
        }
        return;
    }
    if ([cmd hasPrefix:@"openPort\t"]) {
        NSArray<NSString *> *parts = [cmd componentsSeparatedByString:@"\t"];
        if (parts.count == 3 && parts[1].intValue > 0) {
            NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://localhost:%d", parts[1].intValue]];
            if (url) [NSWorkspace.sharedWorkspace openURL:url];
            return;
        }
    }
    if ([cmd hasPrefix:@"focusApp\t"]) {
        NSArray<NSString *> *parts = [cmd componentsSeparatedByString:@"\t"];
        if (parts.count == 3) {
            pid_t pid = (pid_t)parts[1].intValue;
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
            if (app) [app activateWithOptions:NSApplicationActivateAllWindows];
            return;
        }
    }
    if ([cmd hasPrefix:@"ejectDisk\t"]) {
        NSArray<NSString *> *parts = [cmd componentsSeparatedByString:@"\t"];
        if (parts.count == 3 && parts[1].length > 1) {
            NSError *err = nil;
            BOOL ok = [NSWorkspace.sharedWorkspace unmountAndEjectDeviceAtURL:[NSURL fileURLWithPath:parts[1]] error:&err];
            if (!ok && err) {
                NSAlert *alert = [NSAlert new];
                alert.messageText = @"Couldn’t eject disk";
                alert.informativeText = err.localizedDescription;
                [alert runModal];
            }
            sd_refresh_panels();
            return;
        }
    }
    if ([cmd hasPrefix:@"addProfile\t"] || [cmd hasPrefix:@"removeProfile\t"] || [cmd hasPrefix:@"showProfile\t"] || [cmd hasPrefix:@"refreshUsage\t"]) {
        sd_manage_profile(cmd);
        return;
    }
    sd_ui_enqueue(cmd);
    sd_ui_pump_blood();
}
- (void)adjust:(SDSlider *)slider {
    NSEventType type = NSApp.currentEvent.type;
    BOOL ended = NO;
    if (type == NSEventTypeLeftMouseDown || type == NSEventTypeLeftMouseDragged) {
        slider.dragging = YES;
        sd_ui_ensure_tracking_pump();
    } else if (type == NSEventTypeLeftMouseUp) {
        sd_ui_stop_tracking_pump();
        slider.dragging = NO;
        ended = YES;
    }
    // Never mutate slider.doubleValue inside its own tracking action: macOS 26+
    // Liquid Glass knob tracking fights external value writes and lags behind cursor.
    NSInteger val = lround(slider.doubleValue);
    slider.percent.stringValue = [NSString stringWithFormat:@"%ld%%", (long)val];
    NSString *prefix = [slider.identifier stringByAppendingString:@"\t"];
    sd_ui_enqueue_coalesced(prefix, [prefix stringByAppendingFormat:@"%ld", (long)val]);
    sd_ui_pump_blood();
    if (ended) sd_ui_flush_deferred_renders();
}
- (void)render:(NSString *)data {
    @autoreleasepool {
        if (!data) return;

        self.needsRender = NO;
        // Always keep all 12 sidebar tabs visible in the main window so each section
        // can be opened directly and toggled on/off with its own top-right switch.
        if (!self.compact && self.moduleSwitch) {
            NSString *secName = self.tabs[self.selected].identifier;
            BOOL isSettings = [secName isEqual:@"Settings"];
            self.moduleSwitch.hidden = isSettings;
            if (!isSettings) {
                NSString *marker = [NSString stringWithFormat:@"section\t%@\n", secName];
                BOOL enabled = [data containsString:marker];
                if (self.moduleSwitch.state != (enabled ? NSControlStateValueOn : NSControlStateValueOff)) {
                    self.moduleSwitch.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
                }
            }
            [self syncPinButtonForSection:secName];

        } else if (self.compact && !self.navigation.hidden) {
            NSMutableSet<NSString *> *present = [NSMutableSet set];
            for (NSString *line in [data componentsSeparatedByString:@"\n"]) {
                NSArray<NSString *> *parts = [line componentsSeparatedByString:@"\t"];
                if (parts.count == 2 && [parts[0] isEqual:@"section"]) [present addObject:parts[1]];
            }
            if (present.count > 0) {
                NSInteger vis = 0;
                for (NSButton *b in self.tabs) if ([present containsObject:b.identifier]) vis++;
                CGFloat desiredH = 12 + (vis + 1) * 38;
                NSView *inner = self.tabs.firstObject.superview;
                if (inner) {
                    NSRect ir = inner.frame;
                    ir.size.height = desiredH;
                    inner.frame = ir;
                }
                NSRect nr = self.navigation.frame;
                nr.size.height = desiredH;
                nr.origin.y = NSHeight(self.view.bounds) - desiredH - 10;
                self.navigation.frame = nr;
                CGFloat ry = desiredH - 40;
                for (NSButton *b in self.tabs) {
                    BOOL on = [present containsObject:b.identifier];
                    b.hidden = !on;
                    if (on) {
                        NSRect bf = b.frame;
                        bf.origin.y = ry;
                        b.frame = bf;
                        ry -= 38;
                    }
                }
                for (NSView *sv in inner.subviews) {
                    if ([sv isKindOfClass:NSButton.class] && [sv.identifier isEqual:@"Open settings"]) {
                        NSRect gf = sv.frame;
                        gf.origin.y = 6;
                        sv.frame = gf;
                    }
                }
                if (self.tabs[self.selected].hidden) {
                    [self releaseCamera];
                    for (NSInteger i = 0; i < (NSInteger)self.tabs.count; i++) {
                        if (!self.tabs[i].hidden) { self.selected = i; break; }
                    }
                }

            }
        }
        if (![self.heading.stringValue isEqual:self.tabs[self.selected].identifier] && !self.switching)
            [self highlightAnimated:NO];
        [self syncActiveCache];
        SDTabCache *cache = [self activeCache];
        NSString *section = self.tabs[self.selected].identifier;
        NSMutableArray *rows = [NSMutableArray array], *shape = [NSMutableArray array];
        BOOL visible = NO;
        for (NSString *line in [data componentsSeparatedByString:@"\n"]) {
            NSArray<NSString *> *p = [line componentsSeparatedByString:@"\t"];
            if (p.count == 2 && [p[0] isEqual:@"section"]) { visible = [p[1] isEqual:section]; continue; }
            if (!visible) continue;
            // Pin-to-menu-bar is now unified in the header button for every section.
            if (p.count == 6 && ([p[1] isEqual:@"pinDisplays"] || [p[1] isEqual:@"pinAudio"] || [p[1] isEqual:@"pinSystem"])) continue;
            if ([p[0] isEqual:@"cameraPreview"] && p.count==2) {
                [rows addObject:p]; [shape addObject:p]; continue;
            }
            if ([p[0] isEqual:@"dockWindows"]) {
                CFArrayRef winList = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
                if (winList) {
                    NSArray *wins = (__bridge_transfer NSArray *)winList;
                    NSUInteger added = 0;
                    for (NSDictionary *w in wins) {
                        if ([w[(id)kCGWindowLayer] intValue] != 0) continue;
                        NSString *owner = w[(id)kCGWindowOwnerName] ?: @"";
                        if (!owner.length || [owner isEqual:@"Window Server"] || [owner isEqual:@"SignalDeck"]) continue;
                        pid_t pid = [w[(id)kCGWindowOwnerPID] intValue];
                        NSString *title = w[(id)kCGWindowName] ?: @"";
                        NSArray *wr = @[@"dockWin", [NSString stringWithFormat:@"%d", pid], owner, title.length ? title : owner];
                        [rows addObject:wr]; [shape addObject:wr];
                        if (++added >= 12) break;
                    }
                }
                continue;
            }
            if (p.count==6 && [p[1] isEqual:@"addProfile"]) {
                NSDateFormatter *rfmt = [NSDateFormatter new];
                [rfmt setLocalizedDateFormatFromTemplate:@"MMMdjm"];
                NSDate *now = NSDate.date;
                for (NSDictionary *profile in sd_profiles(NSUserDefaults.standardUserDefaults,YES)) {
                    NSString *status = nil;
                    NSArray<SDQuotaWindow *> *windows = sd_usage_windows(profile, &status);
                    NSString *usageText = @"";
                    if (windows.count > 0) {
                        NSMutableArray *encoded = [NSMutableArray new];
                        for (SDQuotaWindow *w in windows) {
                            double pace = sd_pace_remaining_percent(w, now);
                            NSString *resetStr = w.reset ? [NSString stringWithFormat:@"Resets %@", [rfmt stringFromDate:w.reset]] : @"";
                            [encoded addObject:[NSString stringWithFormat:@"%@|%.1f|%.1f|%@|ok", w.name, w.remaining, pace, resetStr]];
                        }
                        usageText = [encoded componentsJoinedByString:@"\n"];
                    } else {
                        usageText = status ?: @"Checking usage...";
                    }
                    NSArray *row=@[@"profile",profile[@"id"],profile[@"provider"],profile[@"name"],profile[@"path"],usageText];
                    [rows addObject:row]; [shape addObject:row];
                }
            }
            if ([p[0] isEqual:@"togglegrid"] && p.count >= 9) {
                [rows addObject:p];
                [shape addObject:@[p, self.view.effectiveAppearance.name, @(sd_system_theme_mode())]];
                continue;
            }
            if ([p[0] isEqual:@"shelfdrop"] && p.count>=2) {
                NSUInteger sc = [NSUserDefaults.standardUserDefaults stringArrayForKey:@"SDShelfPaths"].count;
                [rows addObject:p];
                [shape addObject:@[@"shelfdrop", @(sc),[NSUserDefaults.standardUserDefaults stringArrayForKey:@"SDShelfPaths"] ?: @[]]];
                continue;
            }
            if ([p[0] isEqual:@"tiles"] && p.count >= 10) {
                [rows addObject:p];
                [shape addObject:@[@"tiles", p[2], p[5], p[8]]];
                continue;
            }
            if ([p[0] isEqual:@"cores"] && p.count >= 4) {
                [rows addObject:p];
                [shape addObject:@[@"cores", p[3]]];
                continue;
            }
            if ([p[0] isEqual:@"pillbar"] && p.count >= 5) {
                [rows addObject:p];
                [shape addObject:@[@"pillbar", p[1], p[2], p[3]]];
                continue;
            }
            if ([p[0] isEqual:@"kvbadge"] && p.count >= 5) {
                [rows addObject:p];
                [shape addObject:@[@"kvbadge", p[1], p[2], p[3]]];
                continue;
            }
            if ([p[0] isEqual:@"kv"] && p.count >= 3) {
                [rows addObject:p];
                [shape addObject:@[@"kv", p[1], p[2]]];
                if ([section isEqual:@"Disks"] && [p[1] isEqual:@"Read / Write (total)"]) {
                    NSURL *rootURL = [NSURL fileURLWithPath:@"/"];
                    NSDictionary *vals = [rootURL resourceValuesForKeys:@[NSURLVolumeAvailableCapacityForImportantUsageKey, NSURLVolumeAvailableCapacityKey] error:nil];
                    long long imp = [vals[NSURLVolumeAvailableCapacityForImportantUsageKey] longLongValue];
                    long long avail = [vals[NSURLVolumeAvailableCapacityKey] longLongValue];
                    if (imp > avail) {
                        double pgb = (double)(imp - avail) / (1024.0 * 1024.0 * 1024.0);
                        NSString *ps = [NSString stringWithFormat:@"%.1f GB", pgb];
                        [rows addObject:@[@"kv", @"Purgeable", ps]];
                        [shape addObject:@[@"kv", @"Purgeable", ps]];
                    }
                }
                continue;
            }
            if ([p[0] isEqual:@"eject"] && p.count >= 3) {
                [rows addObject:p];
                [shape addObject:@[@"eject", p[1], p[2]]];
                continue;
            }
            if ([p[0] isEqual:@"info"] && p.count >= 2) {
                [rows addObject:p];
                [shape addObject:@[@"info", p[1]]];
                continue;
            }
            if ([p[0] isEqual:@"metric"] && p.count >= 4) {
                [rows addObject:p];
                [shape addObject:@[@"metric", p[1], p[2]]];
                continue;
            }
            if ([p[0] isEqual:@"spark"] && p.count >= 3) {
                [rows addObject:p];
                [shape addObject:@[@"spark", p[1], p[2]]];
                continue;
            }
            if ([p[0] isEqual:@"port"] && p.count >= 5) {
                [rows addObject:p];
                [shape addObject:@[@"port", p[1], p[2], p[3]]];
                continue;
            }
            if ([p[0] isEqual:@"perm"] && p.count >= 5) {
                [rows addObject:p];
                [shape addObject:@[@"perm", p[1], p[2]]];
                continue;
            }
            if (p.count != 6 && p.count != 8) continue;
            if ([p[1] isEqual:@"probe"]) {
                self.refresh.identifier = @"probe\t0\t0";
                self.refresh.enabled = p[4].boolValue;
                continue;
            }
            if ([p[1] isEqual:@"telemetryInterval"]) {
                const char *logEnv = getenv("SD_LOG");
                if (!logEnv || strcmp(logEnv, "1") != 0) continue;
            }
            if (self.compact && [p[1] hasPrefix:@"pin"]) continue;
            [rows addObject:p];
            NSString *operation = [p[1] isEqual:@"checking"] ? @"brightness" : p[1];
            if (isPreferenceOp(p[1]) && p.count == 6) [shape addObject:@[operation, p[2], p[5]]];
            else [shape addObject:p.count == 6 ? p : @[operation, p[2], p[7]]];
        }
        // Group ports by app/project; collapse system daemons and hidden ports by default.
        if ([section isEqual:@"Ports"]) {
            NSSet<NSString *> *hiddenSet = hiddenPortsSet();
            NSMutableArray *userRaw = [NSMutableArray array];
            NSMutableArray *sysRaw = [NSMutableArray array];
            NSMutableArray *hiddenRaw = [NSMutableArray array];
            NSMutableArray *nonPortRows = [NSMutableArray array];
            for (NSArray<NSString *> *r in rows) {
                if ([r[0] isEqual:@"port"] && r.count >= 5) {
                    NSString *key = [NSString stringWithFormat:@"%@:%@", r[3], r[1]];
                    if ([hiddenSet containsObject:key]) {
                        [hiddenRaw addObject:r];
                    } else if (isSystemPortProcess((pid_t)r[2].intValue, r[3])) {
                        [sysRaw addObject:r];
                    } else {
                        [userRaw addObject:r];
                    }
                } else {
                    [nonPortRows addObject:r];
                }
            }
            NSArray *userGroups = groupPortRows(userRaw, @"visible");
            NSArray *sysGroups = groupPortRows(sysRaw, @"system");
            NSArray *hiddenGroups = groupPortRows(hiddenRaw, @"hidden");
            [rows removeAllObjects];
            [rows addObjectsFromArray:userGroups];
            if (gShowSystemPorts) [rows addObjectsFromArray:sysGroups];
            [rows addObjectsFromArray:nonPortRows];
            if (sysGroups.count > 0) {
                [rows addObject:@[@"systemPortsToggle", [NSString stringWithFormat:@"%lu", (unsigned long)sysRaw.count], gShowSystemPorts ? @"1" : @"0"]];
            }
            if (hiddenGroups.count > 0) {
                [rows addObject:@[@"hiddenPortsToggle", [NSString stringWithFormat:@"%lu", (unsigned long)hiddenRaw.count], gHiddenPortsExpanded ? @"1" : @"0"]];
                if (gHiddenPortsExpanded) [rows addObjectsFromArray:hiddenGroups];
            }
            [shape addObject:@[@"hiddenState", [NSString stringWithFormat:@"%lu:%d:%lu:%d", (unsigned long)hiddenRaw.count, gHiddenPortsExpanded, (unsigned long)sysRaw.count, gShowSystemPorts]]];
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
            if ([section isEqual:@"Camera"] && [[rows.firstObject firstObject] isEqual:@"cameraPreview"]) lines=4;
            if ([section isEqual:@"Shelf"]) lines=MIN(5,MAX(2,1+[NSUserDefaults.standardUserDefaults stringArrayForKey:@"SDShelfPaths"].count));
            cache.lines = lines;
            [self resizeRows:lines];
            CGFloat stride = self.compact ? 58 : 66;
            CGFloat width = self.scroll.frame.size.width - 6;
            CGFloat totalH = 0;
            NSUInteger outSeen = 0;
            for (NSArray<NSString *> *p in rows) {
                CGFloat dh = sd_ui_dynamic_row_height(p);
                if (dh > 0) { totalH += dh; }
                else if ([p[1] isEqual:@"output"]) {
                    if (outSeen % 2 == 0) totalH += stride;
                    outSeen++;
                } else {
                    totalH += stride;
                }
            }
            if (totalH < lines * stride && outSeen == 0 && rows.count > 0 && sd_ui_dynamic_row_height(rows[0]) <= 0) {
                totalH = lines * stride;
            }
            body.frame = NSMakeRect(0, 0, width, MAX(stride, totalH + 16));
            if (totalH <= NSHeight(self.scroll.bounds) + 1) [body scrollPoint:NSZeroPoint];
            if (!rows.count) {
                BOOL isOff = self.compact || (self.moduleSwitch && !self.moduleSwitch.hidden && self.moduleSwitch.state == NSControlStateValueOff);
                NSString *emptyText = isOff
                    ? [NSString stringWithFormat:@"%@ is off. Enable it in SignalDeck.", section]
                    : @"Looking for devices…";
                NSTextField *empty = [NSTextField labelWithString:emptyText];
                empty.frame = NSMakeRect(0, 16, width, 20);
                empty.alignment = NSTextAlignmentCenter;
                empty.textColor = NSColor.secondaryLabelColor;
                empty.autoresizingMask = NSViewWidthSizable;
                [body addSubview:empty];
            }
            CGFloat y = (rows.count > 0 && sd_ui_dynamic_row_height(rows[0]) > 0) ? 0 : (stride - 58) / 2;
            for (NSArray<NSString *> *p in rows) {
                CGFloat dh = sd_ui_dynamic_row_height(p);
                if (dh > 0 && sd_ui_add_dynamic_row(body, p, y, width, self, @selector(performCommand:))) {
                    y += dh;
                    continue;
                }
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
                if (y >= stride && ![p[1] isEqual:@"speedtest"] && ![p[1] isEqual:@"refreshPorts"] && ![p[1] isEqual:@"addProfile"]) {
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
                        NSSegmentedControl *choice = [NSSegmentedControl segmentedControlWithLabels:@[@"Auto", @"Light", @"Dark"]
                            trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(preference:)];
                        choice.frame = NSMakeRect(width - 216, y + 14, 210, 30);
                        choice.selectedSegment = p[3].integerValue;
                        control = choice;
                    } else if ([p[1] isEqual:@"telemetryInterval"]) {
                        NSSegmentedControl *choice = [NSSegmentedControl segmentedControlWithLabels:@[@"1s", @"2s", @"5s"]
                            trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(telemetryIntervalChanged:)];
                        choice.frame = NSMakeRect(width - 170, y + 14, 160, 30);
                        NSInteger ms = p[3].integerValue;
                        choice.selectedSegment = ms <= 1000 ? 0 : (ms <= 2000 ? 1 : 2);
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
                    control.identifier = [p[1] isEqual:@"moduleToggle"] ? [NSString stringWithFormat:@"moduleToggle\t%@", p[2]] : p[1];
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
                    if (!hasMode && label.fittingSize.width > label.frame.size.width) {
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
