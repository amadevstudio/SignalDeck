#import "folders_panel.h"
#import "menu_internal.h"
#import "quota.h"
#import "design.h"
#import "dashboard_rows.h"
#import <QuartzCore/QuartzCore.h>
#include <libproc.h>
#include <math.h>
#define SD_APP_IDENTITY
#import "../audio/identity.h"

static NSCache<NSString *, NSImage *> *iconCache;

static NSCache<NSString *, NSImage *> *sharedIconCache(void) {
    if (!iconCache) {
        iconCache = [NSCache new];
        iconCache.countLimit = 48;
    }
    return iconCache;
}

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
        group.duration = SDContentReveal;
        group.timingFunction = ease;
        [layer addAnimation:group forKey:@"reveal"];
    } else {
        opacity.fromValue = @0.90;
        opacity.duration = SDHeadingFade;
        opacity.timingFunction = ease;
        [layer addAnimation:opacity forKey:@"reveal"];
    }
}

// Material, not appearance, determines native slider tint: the translucent
// Control Center-style panel uses white; the opaque settings-style window
// uses system blue. Reduce Transparency also makes the menu material opaque.
NSColor *sd_ui_slider_fill(BOOL translucent, BOOL reduceTransparency) {
    return translucent && !reduceTransparency ? NSColor.whiteColor : NSColor.systemBlueColor;
}

// Native system NSSlider: preserves macOS 26+ Liquid Glass refracting knob and
// physics while pumping Blood live during NSEventTrackingRunLoopMode.
@implementation SDSlider
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.sliderType = NSSliderTypeLinear;
        self.continuous = YES;
        self.trackFillColor = sd_ui_slider_fill(NO, NO);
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

@interface SDPanel ()
@property(nonatomic) BOOL shelfSectionPresent;
- (NSDragOperation)shelfDragging:(id<NSDraggingInfo>)sender;
- (BOOL)shelfPrepareDrop:(id<NSDraggingInfo>)sender;
- (BOOL)shelfPerformDrop:(id<NSDraggingInfo>)sender;
- (void)setShelfDragHighlighted:(BOOL)highlighted;
@end

// Both root types and the detached main-window sidebar share the same panel
// controller. No overlay NSView can swallow mouse clicks or child drag-outs.
#define SD_SHELF_ROOT_DESTINATION \
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender { return [self.shelfPanel shelfDragging:sender]; } \
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender { return [self.shelfPanel shelfDragging:sender]; } \
- (BOOL)wantsPeriodicDraggingUpdates { return NO; } \
- (void)draggingExited:(id<NSDraggingInfo>)sender { (void)sender; [self.shelfPanel setShelfDragHighlighted:NO]; } \
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender { return [self.shelfPanel shelfPrepareDrop:sender]; } \
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender { return [self.shelfPanel shelfPerformDrop:sender]; } \
- (void)concludeDragOperation:(id<NSDraggingInfo>)sender { (void)sender; [self.shelfPanel setShelfDragHighlighted:NO]; } \
- (void)draggingEnded:(id<NSDraggingInfo>)sender { (void)sender; [self.shelfPanel setShelfDragHighlighted:NO]; }

@interface SDShelfRailView : NSView <NSDraggingDestination>
@property(nonatomic, weak) SDPanel *shelfPanel;
@end
@implementation SDShelfRailView
SD_SHELF_ROOT_DESTINATION
@end

@implementation SDSurfaceView
SD_SHELF_ROOT_DESTINATION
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

static NSImage *scaledIconTo(NSImage *src, CGFloat size) {
    if (!src) return nil;
    NSSize target = NSMakeSize(size, size);
    return [NSImage imageWithSize:target flipped:NO drawingHandler:^BOOL(NSRect rect) {
        [src drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
        return YES;
    }];
}

static NSImage *rawBundleIcon(NSString *path) {
    // LaunchServices/NSWorkspace returns the enclosing parent app's icon for
    // nested helper bundles (e.g. ChatGPT.app/Contents/Resources/Spot.app).
    // Read the nested bundle's own CFBundleIconFile directly first.
    if ([path containsString:@".app/"] && [path.pathExtension.lowercaseString isEqual:@"app"]) {
        NSBundle *bundle = [NSBundle bundleWithPath:path];
        NSString *iconFile = [bundle objectForInfoDictionaryKey:@"CFBundleIconFile"];
        if ([iconFile isKindOfClass:NSString.class] && iconFile.length) {
            if (!iconFile.pathExtension.length) iconFile = [iconFile stringByAppendingPathExtension:@"icns"];
            NSURL *icns = [bundle.resourceURL URLByAppendingPathComponent:iconFile];
            NSImage *direct = [[NSImage alloc] initWithContentsOfURL:icns];
            if (direct) return direct;
        }
    }
    return [NSWorkspace.sharedWorkspace iconForFile:path];
}

static NSString *symbolForProcessPath(NSString *path, NSString *fallbackSymbol) {
    if ([path hasPrefix:@"/System/"] || [path hasPrefix:@"/usr/libexec/"] || [path hasPrefix:@"/sbin/"])
        return @"gearshape";
    if (path.length) return fallbackSymbol ?: @"terminal";
    return fallbackSymbol ?: @"app";
}

NSImage *sd_ui_icon_for_path_size(NSString *path, NSString *fallbackSymbol, CGFloat size) {
    if (path.length && [path.pathExtension.lowercaseString isEqual:@"app"]) {
        NSInteger px = (NSInteger)MAX(16, round(size));
        NSString *cacheKey = [NSString stringWithFormat:@"%@@%ld", path, (long)px];
        NSCache<NSString *, NSImage *> *cache = sharedIconCache();
        NSImage *cached = [cache objectForKey:cacheKey];
        if (cached) return cached;
        NSImage *raw = rawBundleIcon(path);
        NSImage *small = scaledIconTo(raw, (CGFloat)px);
        if (small) [cache setObject:small forKey:cacheKey];
        if (small || raw) return small ?: raw;
    }
    return [NSImage imageWithSystemSymbolName:symbolForProcessPath(path, fallbackSymbol) accessibilityDescription:nil];
}

NSImage *sd_ui_icon_for_path(NSString *path, NSString *fallbackSymbol) {
    return sd_ui_icon_for_path_size(path, fallbackSymbol, 26);
}

NSImage *sd_ui_icon_for_pid(pid_t pid, NSString *fallbackSymbol) {
    NSString *resolved = nil;
    if (pid > 0) {
        char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
        if (proc_pidpath(pid, path, sizeof(path)) > 0) {
            NSString *rawPath = @(path);
            resolved = sd_owner_path(pid, rawPath) ?: rawPath;
            if ([resolved.pathExtension.lowercaseString isEqual:@"app"])
                return sd_ui_icon_for_path(resolved, fallbackSymbol);
        }
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        if (app.bundleURL && [app.bundleURL.pathExtension.lowercaseString isEqual:@"app"])
            return sd_ui_icon_for_path(app.bundleURL.path, fallbackSymbol);
    }
    return [NSImage imageWithSystemSymbolName:symbolForProcessPath(resolved, fallbackSymbol) accessibilityDescription:nil];
}

static NSImage *iconFor(NSString *op, pid_t pid) {
    if ([op isEqual:@"mix"]) return sd_ui_icon_for_pid(pid, @"music.note");
    NSString *symbol = [op isEqual:@"volume"] ? @"speaker.wave.2" : [op isEqual:@"native"] ? @"laptopcomputer" : @"display";
    return [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
}

// Match the native menu outline; the window server provides the outer shadow.
@implementation SDPopupBackdrop
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.material = NSVisualEffectMaterialMenu;
        self.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        self.state = NSVisualEffectStateActive;
        self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        self.wantsLayer = YES;
        // AppKit composites the backdrop and shadow separately from the view layer.
        CGFloat radius=SDMenuRadius, inset=ceil(radius*1.6);
        NSSize size=NSMakeSize(2*inset+1,2*inset+1);
        NSImage *mask=[NSImage imageWithSize:size flipped:NO drawingHandler:^BOOL(NSRect rect) {
            CALayer *shape=[CALayer layer];
            shape.frame=rect;
            shape.backgroundColor=NSColor.blackColor.CGColor;
            shape.cornerRadius=radius;
            shape.cornerCurve=kCACornerCurveContinuous;
            [shape renderInContext:NSGraphicsContext.currentContext.CGContext];
            return YES;
        }];
        mask.capInsets=NSEdgeInsetsMake(inset,inset,inset,inset);
        self.layer.cornerCurve=kCACornerCurveContinuous;
        mask.resizingMode=NSImageResizingModeStretch;
        self.maskImage=mask;
        self.layer.cornerRadius = radius;
        self.layer.masksToBounds = YES;
        [self refreshOutline];
    }
    return self;
}
- (void)refreshOutline {
    if (!self.layer) return;
    CGFloat scale = self.window.backingScaleFactor ?: (NSScreen.mainScreen.backingScaleFactor ?: 1);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.borderWidth = 1.0 / MAX(1.0, scale);
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        self.layer.borderColor = NSColor.separatorColor.CGColor;
    }];
    [CATransaction commit];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self refreshOutline];
}
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    [self refreshOutline];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self refreshOutline];
}
@end

@interface SDMenuBackdrop : SDPopupBackdrop <NSDraggingDestination>
@property(nonatomic, weak) SDPanel *shelfPanel;

@end

@implementation SDMenuBackdrop
SD_SHELF_ROOT_DESTINATION
@end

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

static BOOL isSliderRow(NSArray<NSString *> *row) {
    return row.count == 8 && [row[0] isEqual:@"slider"];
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
            SDMenuBackdrop *background = [[SDMenuBackdrop alloc] initWithFrame:bounds];
            background.shelfPanel = self;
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
            root.shelfPanel = self;
            root.wantsLayer = YES;
            root.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            surface = root;
            self.view = root;
            _sidebarController = [[NSViewController alloc] initWithNibName:nil bundle:nil];
            SDShelfRailView *sideRoot = [[SDShelfRailView alloc] initWithFrame:NSMakeRect(0, 0, rail, h)];
            sideRoot.shelfPanel = self;
            sideRoot.wantsLayer = YES;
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
        NSArray *labels = compact
            ? @[@"Displays", @"Audio", @"System", @"Network", @"Disks", @"Ports", @"AI Agents", @"Quick Toggles", @"Shelf", @"Camera", @"Dock Preview"]
            : @[@"Displays", @"Audio", @"System", @"Network", @"Disks", @"Ports", @"AI Agents", @"Quick Toggles", @"Shelf", @"Camera", @"Dock Preview", @"Folders", @"Settings"];
        NSArray *symbols = compact
            ? @[@"display", @"speaker.wave.2", @"cpu", @"network", @"internaldrive", @"dot.radiowaves.left.and.right", @"sparkles", @"switch.2", @"tray", @"video", @"dock.rectangle"]
            : @[@"display", @"speaker.wave.2", @"cpu", @"network", @"internaldrive", @"dot.radiowaves.left.and.right", @"sparkles", @"switch.2", @"tray", @"video", @"dock.rectangle", @"folder", @"gearshape"];
        NSInteger tabCount = (NSInteger)labels.count;
        for (NSInteger i = 0; i < tabCount; i++) {
            NSString *title = labels[i];
            NSString *sym = symbols[i];
            NSButton *button = [NSButton buttonWithTitle:compact ? @"" : [@"  " stringByAppendingString:title]
                image:[NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil]
                target:self action:@selector(tab:)];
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
            button.hidden = compact && i >= 2;
            [_tabs addObject:button];
            [nav addSubview:button];
        }
        if (compact) {
            NSInteger desiredH = 12 + 2 * 38;
            nav.frame = NSMakeRect(0, 0, rail, desiredH);
            _navigation.frame = NSMakeRect(10, h - desiredH - 10, rail, desiredH);
            for (NSInteger i = 0; i < 2; i++) {
                NSRect bf = _tabs[i].frame;
                bf.origin.y = desiredH - 40 - i * 38;
                _tabs[i].frame = bf;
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
        [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self
            selector:@selector(refreshSliderTrackColors:)
            name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self
        name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
}
- (void)refreshSliderTrackColors:(NSNotification *)note {
    (void)note;
    if (![NSThread isMainThread]) {
        [self performSelectorOnMainThread:@selector(refreshSliderTrackColors:) withObject:nil waitUntilDone:NO];
        return;
    }
    NSColor *fill=sd_ui_slider_fill(self.compact, NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency);
    for (SDTabCache *cache in self.caches)
        for (SDSlider *slider in cache.sliders)
            if (![slider.trackFillColor isEqual:fill]) slider.trackFillColor=fill;
}
- (NSArray<NSView *> *)shelfRoots {
    return self.sidebarController ? @[self.view, self.sidebarController.view] : @[self.view];
}
- (BOOL)shelfDropActive {
    NSWindow *window = self.view.window;
    return self.shelfSectionPresent && self.selected >= 0 &&
           self.selected < (NSInteger)self.tabs.count &&
           [self.tabs[self.selected].identifier isEqual:@"Shelf"] &&
           window.visible && !window.miniaturized && !self.view.hidden;
}
- (void)setShelfDragHighlighted:(BOOL)highlighted {
    highlighted = highlighted && [self shelfDropActive];
    for (NSView *root in [self shelfRoots]) {
        CALayer *overlay = nil;
        for (CALayer *layer in root.layer.sublayers) {
            if ([layer.name isEqual:@"SDShelfRootHighlight"]) { overlay = layer; break; }
        }
        if (!highlighted) { [overlay removeFromSuperlayer]; continue; }
        if (overlay) continue;
        root.wantsLayer = YES;
        overlay = [CALayer layer];
        overlay.name = @"SDShelfRootHighlight";
        overlay.frame = root.layer.bounds;
        overlay.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
        overlay.zPosition = 1000;
        overlay.cornerRadius = self.compact ? root.layer.cornerRadius : 8;
        overlay.borderWidth = 2;
        [root.effectiveAppearance performAsCurrentDrawingAppearance:^{
            overlay.borderColor = NSColor.controlAccentColor.CGColor;
            overlay.backgroundColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.08].CGColor;
        }];
        [root.layer addSublayer:overlay];
    }
}
- (void)cancelShelfDrop {
    [self setShelfDragHighlighted:NO];
    for (NSView *root in [self shelfRoots])
        if ([root.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]) [root unregisterDraggedTypes];
}
- (void)syncShelfDropRegistration {
    if (![self shelfDropActive]) { [self cancelShelfDrop]; return; }
    for (NSView *root in [self shelfRoots])
        if (![root.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL])
            [root registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
}
- (BOOL)shelfPrepareDrop:(id<NSDraggingInfo>)sender {
    return [self shelfDropActive] && sd_shelf_drag_paths(sender, NO).count > 0;
}
- (NSDragOperation)shelfDragging:(id<NSDraggingInfo>)sender {
    BOOL valid = [self shelfPrepareDrop:sender];
    [self setShelfDragHighlighted:valid];
    return valid ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)shelfPerformDrop:(id<NSDraggingInfo>)sender {
    [self setShelfDragHighlighted:NO];
    if (![self shelfDropActive]) return NO;
    return sd_shelf_stage_paths(sd_shelf_drag_paths(sender, YES));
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
    self.shelfSectionPresent = NO;
    [self cancelShelfDrop];
    self.needsRender = YES;
    for (SDTabCache *c in self.caches) {
        c.structure = nil;
        c.measuredHeight=0;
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
        move.duration=SDSelectionMove;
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
        if (changed) {
            [self cancelShelfDrop];
            [self releaseCamera];
        }
        self.selected = sender.tag;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.needsRender = YES;
        NSString *snap = sd_ui_snapshot();
        self.switching = YES;
        if (snap) [self render:snap];
        else { [self syncActiveCache]; if ([self activeCache].structure) [self resizeRows]; }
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
- (void)resizeRows {
    if (self.compact) {
        CGFloat measured=self.activeCache.measuredHeight;
        CGFloat h=56+MIN(688,MAX(58,measured));
        if (!self.navigation.hidden) h=MAX(h,NSHeight(self.navigation.frame)+20);
        NSScreen *screen=self.view.window.screen ?: NSScreen.mainScreen;
        if (screen) h=MIN(h,NSHeight(screen.visibleFrame)-16);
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
    CGFloat bottom=compact ? (self.activeCache.measuredHeight>0 ? 12 : 8) : 14;
    [self.scroll setFrame:NSMakeRect(left,bottom,scrollW,h-bottom-(compact ? 44 : 58))];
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
    sd_ui_layout_shelf_drop(self.activeCache.body, NSHeight(self.scroll.contentView.bounds));
}
- (void)toggleActiveModule:(NSSwitch *)sw {
    if (self.selected >= 0 && self.selected < 11) {
        if ([self.tabs[self.selected].identifier isEqual:@"Shelf"] && sw.state == NSControlStateValueOff) {
            self.shelfSectionPresent = NO;
            [self cancelShelfDrop];
        }
        sd_ui_enqueue([NSString stringWithFormat:@"moduleToggle\t%ld\t%ld", (long)self.selected, (long)sw.state]);
        sd_ui_pump_blood();
    }
}
- (void)telemetryIntervalChanged:(NSPopUpButton *)control {
    NSInteger ms = control.selectedTag;
    sd_ui_enqueue([NSString stringWithFormat:@"telemetryInterval\t0\t%ld", (long)ms]);
}
- (void)toggleSectionPin:(NSButton *)sender {
    (void)sender;
    NSString *sec = self.tabs[self.selected].identifier;
    if ([sec isEqual:@"Settings"] || [sec isEqual:@"Folders"]) return;
    BOOL next = !sd_ui_section_pinned(sec);
    sd_ui_set_section_pinned(sec, next);
    [self syncPinButtonForSection:sec];
}
- (void)syncPinButtonForSection:(NSString *)secName {
    if (!self.pinButton) return;
    BOOL isSettings = [secName isEqual:@"Settings"] || [secName isEqual:@"Folders"];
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

static BOOL isSystemPortProcess(NSString *execPath, NSString *proc) {
    NSSet *daemons = [NSSet setWithArray:@[@"rapportd", @"mDNSResponder", @"sharingd", @"AirPlayXPCHelper",
        @"ControlCenter", @"identityservicesd", @"symptomsd", @"netbiosd", @"configd", @"launchd",
        @"apsd", @"remotepairingd", @"usbmuxd", @"kdc", @"smbd"]];
    if ([daemons containsObject:proc]) return YES;
    if ([execPath hasPrefix:@"/System/"] || [execPath hasPrefix:@"/usr/libexec/"]) return YES;
    return NO;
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
    if ([cmd isEqual:@"checkUpdates"]) { sd_check_release(); return; }
    if ([cmd isEqual:@"lookupNetwork"]) { sd_lookup_network_owner(); return; }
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
    if ([cmd hasPrefix:@"dockPreviewDelay\t"]) {
        NSInteger val = [button isKindOfClass:NSPopUpButton.class] ? ((NSPopUpButton *)button).selectedTag : 180;
        [NSUserDefaults.standardUserDefaults setInteger:val forKey:@"SDDockPreviewDelayMs"];
        self.needsRender = YES;
        return;
    }
    if ([cmd hasPrefix:@"dockPreviewSize\t"]) {
        NSInteger val = [button isKindOfClass:NSPopUpButton.class] ? ((NSPopUpButton *)button).selectedTag : 0;
        [NSUserDefaults.standardUserDefaults setBool:(val == 1) forKey:@"SDDockPreviewCompact"];
        self.needsRender = YES;
        return;
    }
    if ([cmd hasPrefix:@"dockPreviewCloseBtn\t"]) {
        BOOL on = [button isKindOfClass:NSSwitch.class] ? (((NSSwitch *)button).state == NSControlStateValueOn) : YES;
        [NSUserDefaults.standardUserDefaults setBool:on forKey:@"SDDockPreviewShowClose"];
        self.needsRender = YES;
        return;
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
    BOOL system=[cmd hasPrefix:@"toggleSystemPorts\t"];
    if (system || [cmd hasPrefix:@"toggleHiddenPorts\t"]) {
        BOOL *expanded=system ? &gShowSystemPorts : &gHiddenPortsExpanded;
        *expanded=!*expanded;
        sd_refresh_panels();
        if (*expanded) {
            NSView *body=self.scroll.documentView;
            NSRect group=NSZeroRect;
            for (NSView *row in body.subviews) {
                if ([row.identifier isEqual:cmd]) group=row.frame;
                else if (!NSIsEmptyRect(group)) {
                    if (![row.identifier isEqual:@"nestedPort"]) break;
                    NSRect next=NSUnionRect(group,row.frame);
                    if (NSHeight(next)>NSHeight(body.visibleRect)-12) break;
                    group=next;
                }
            }
            if (!NSIsEmptyRect(group)) [body scrollRectToVisible:NSInsetRect(group,0,-6)];
        }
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

        NSArray<NSString *> *lines = [data componentsSeparatedByString:@"\n"];
        self.shelfSectionPresent = [lines containsObject:@"section\tShelf"];
        self.needsRender = NO;
        // Always keep all 12 sidebar tabs visible in the main window so each section
        // can be opened directly and toggled on/off with its own top-right switch.
        if (!self.compact && self.moduleSwitch) {
            NSString *secName = self.tabs[self.selected].identifier;
            BOOL isSettings = [secName isEqual:@"Settings"] || [secName isEqual:@"Folders"];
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
            for (NSString *line in lines) {
                NSArray<NSString *> *parts = [line componentsSeparatedByString:@"\t"];
                if (parts.count == 2 && [parts[0] isEqual:@"section"]) [present addObject:parts[1]];
            }
            if (present.count > 0) {
                NSInteger vis = 0;
                for (NSButton *b in self.tabs) if ([present containsObject:b.identifier]) vis++;
                CGFloat desiredH = 12 + vis * 38;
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
        [self syncShelfDropRegistration];
        [self syncActiveCache];
        SDTabCache *cache = [self activeCache];
        NSString *section = self.tabs[self.selected].identifier;
        if (!self.compact && [section isEqual:@"Folders"]) {
            NSView *body = cache.body;
            NSSize avail = self.scroll.contentSize;
            NSRect full = NSMakeRect(0, 0, MAX(320, avail.width), MAX(320, avail.height));
            body.frame = full;
            NSView *embedded = sd_folders_embedded_view(full);
            if (embedded.superview != body) {
                body.subviews = @[];
                embedded.frame = full;
                [body addSubview:embedded];
            } else {
                embedded.frame = full;
                if (![cache.structure isEqual:@[@[@"folders_embedded"]]]) sd_folders_reload_embedded();
            }
            cache.structure = @[@[@"folders_embedded"]];
            self.structure = cache.structure;
            return;
        }
        NSMutableArray *rows = [NSMutableArray array], *shape = [NSMutableArray array];
        BOOL visible = NO;
        for (NSString *line in lines) {
            NSArray<NSString *> *p = [line componentsSeparatedByString:@"\t"];
            if (p.count == 2 && [p[0] isEqual:@"section"]) { visible = [p[1] isEqual:section]; continue; }
            if (!visible) continue;
            // Pin-to-menu-bar is now unified in the header button for every section.
            if (p.count == 6 && ([p[1] isEqual:@"pinDisplays"] || [p[1] isEqual:@"pinAudio"] || [p[1] isEqual:@"pinSystem"])) continue;
            if ([p[0] isEqual:@"cameraPreview"] && p.count==2) {
                [rows addObject:p]; [shape addObject:p]; continue;
            }
            if ([p[0] isEqual:@"dockWindows"]) {
                NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
                NSInteger delayMs = [ud objectForKey:@"SDDockPreviewDelayMs"] ? [ud integerForKey:@"SDDockPreviewDelayMs"] : 180;
                BOOL compactSz = [ud boolForKey:@"SDDockPreviewCompact"];
                BOOL showClose = [ud objectForKey:@"SDDockPreviewShowClose"] ? [ud boolForKey:@"SDDockPreviewShowClose"] : YES;
                NSArray *sr = @[@"dockPreviewSettings",
                                [NSString stringWithFormat:@"%ld", (long)delayMs],
                                compactSz ? @"1" : @"0",
                                showClose ? @"1" : @"0"];
                [rows addObject:sr]; [shape addObject:sr];
                continue;
            }
            if (p.count==6 && [p[1] isEqual:@"addProfile"]) {
                static NSDateFormatter *rfmt;
                static dispatch_once_t rfmtOnce;
                dispatch_once(&rfmtOnce, ^{
                    rfmt = [NSDateFormatter new];
                    [rfmt setLocalizedDateFormatFromTemplate:@"MMMdjm"];
                });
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
                    NSString *state=sd_usage_loading(profile[@"id"]) ? @"loading" :
                        (windows.count && status.length ? @"stale" : @"ready");
                    NSArray *row=@[@"profile",profile[@"id"],profile[@"provider"],profile[@"name"],profile[@"path"],usageText,state,status ?: @""];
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
                if ([section isEqual:@"Network"]) {
                    NSArray *details=sd_network_owner_rows(p);
                    [rows addObjectsFromArray:details];
                    [shape addObjectsFromArray:details];
                }
                continue;
            }
            if ([p[0] isEqual:@"cores"] && p.count >= 4) {
                [rows addObject:p];
                [shape addObject:p];
                continue;
            }
            if ([p[0] isEqual:@"pillbar"] && p.count >= 5) {
                [rows addObject:p];
                [shape addObject:p.count >= 6 ? @[@"pillbar", p[1], p[2], p[3], @"icon"] : @[@"pillbar", p[1], p[2], p[3]]];
                continue;
            }
            if ([p[0] isEqual:@"kvbadge"] && p.count >= 5) {
                [rows addObject:p];
                [shape addObject:@[@"kvbadge", p[1], p[2], p[3]]];
                continue;
            }
            if ([p[0] isEqual:@"kv"] && p.count >= 3) {
                [rows addObject:p];
                [shape addObject:p.count >= 4 ? @[@"kv", p[1], p[2], @"icon"] : @[@"kv", p[1], p[2]]];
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
                [shape addObject:p];
                continue;
            }
            if ([p[0] isEqual:@"port"] && p.count >= 5) {
                [rows addObject:p];
                continue;
            }
            if ([p[0] isEqual:@"perm"] && p.count >= 5) {
                [rows addObject:p];
                [shape addObject:@[@"perm", p[1], p[2]]];
                continue;
            }
            if (p.count==6 && [p[1] isEqual:@"checkUpdates"]) {
                NSArray *release=sd_release_row();
                [rows addObject:release]; [shape addObject:release];
                continue;
            }
            if (p.count != 6 && p.count != 8) continue;
            if ([p[1] isEqual:@"probe"]) {
                self.refresh.identifier = @"probe\t0\t0";
                self.refresh.enabled = p[4].boolValue;
                continue;
            }
            if (self.compact && [p[1] hasPrefix:@"pin"]) continue;
            [rows addObject:p];
            NSString *operation = [p[1] isEqual:@"checking"] ? @"brightness" : p[1];
            if (isPreferenceOp(p[1]) && ![p[1] isEqual:@"telemetryInterval"] && p.count == 6) [shape addObject:@[operation, p[2], p[5]]];
            else [shape addObject:p.count == 6 ? p : @[operation, p[2], p[7]]];
        }
        // Group ports by app/project; collapse system daemons and hidden ports by default.
        if ([section isEqual:@"Ports"]) {
            NSSet<NSString *> *hiddenSet = hiddenPortsSet();
            NSMutableArray *userRaw = [NSMutableArray array];
            NSMutableArray *sysRaw = [NSMutableArray array];
            NSMutableArray *hiddenRaw = [NSMutableArray array];
            NSMutableArray *nonPortRows = [NSMutableArray array];
            NSMutableDictionary *owners=[NSMutableDictionary dictionary];
            for (NSArray<NSString *> *r in rows) {
                if ([r[0] isEqual:@"port"] && r.count >= 5) {
                    NSString *key = [NSString stringWithFormat:@"%@:%@", r[3], r[1]];
                    if (!owners[r[2]]) {
                        char path[PROC_PIDPATHINFO_MAXSIZE]={0};
                        if (proc_pidpath(r[2].intValue,path,sizeof(path))>0)
                            owners[r[2]]=[NSString stringWithUTF8String:path] ?: @"";
                        else owners[r[2]]=@"";
                    }
                    NSArray *listener=[[r subarrayWithRange:NSMakeRange(0,5)] arrayByAddingObject:sd_application(owners[r[2]]) ?: @""];
                    if ([hiddenSet containsObject:key]) {
                        [hiddenRaw addObject:listener];
                    } else if (isSystemPortProcess(owners[r[2]], r[3])) {
                        [sysRaw addObject:listener];
                    } else {
                        [userRaw addObject:listener];
                    }
                } else {
                    [nonPortRows addObject:r];
                }
            }
            NSArray *userGroups = sd_group_ports(userRaw, @"visible");
            NSArray *sysGroups = sd_group_ports(sysRaw, @"system");
            NSArray *hiddenGroups = sd_group_ports(hiddenRaw, @"hidden");
            [rows removeAllObjects];
            [rows addObjectsFromArray:userGroups];

            if (sysGroups.count > 0) {
                [rows addObject:@[@"systemPortsToggle", [NSString stringWithFormat:@"%lu", (unsigned long)sysRaw.count], gShowSystemPorts ? @"1" : @"0"]];
                if (gShowSystemPorts) [rows addObjectsFromArray:sysGroups];
            }
            if (hiddenGroups.count > 0) {
                [rows addObject:@[@"hiddenPortsToggle", [NSString stringWithFormat:@"%lu", (unsigned long)hiddenRaw.count], gHiddenPortsExpanded ? @"1" : @"0"]];
                if (gHiddenPortsExpanded) [rows addObjectsFromArray:hiddenGroups];
            }
            [rows addObjectsFromArray:nonPortRows];
            [shape addObjectsFromArray:rows];
        }
        if (sd_dashboard_is_section(section)) {
            rows=[sd_dashboard_rows(section,rows) mutableCopy];
            shape=[rows mutableCopy];
        }
        BOOL rebuild = ![shape isEqual:cache.structure];
        if (rebuild && sd_dashboard_is_section(section) && sd_update_dashboard(cache.body,cache.structure,rows)) {
            cache.structure=shape;
            self.structure=shape;
            rebuild=NO;
        }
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
            CGFloat stride = self.compact ? 58 : 66;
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
            BOOL measured=self.compact || [section isEqual:@"Ports"] || sd_dashboard_is_section(section);
            CGFloat bodyHeight=MAX(stride,totalH+(measured ? 4 : 16));
            cache.measuredHeight=measured ? bodyHeight : 0;
            [self resizeRows];
            CGFloat width=self.scroll.frame.size.width-6;
            body.frame=NSMakeRect(0,0,width,bodyHeight);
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
                BOOL release=[p[0] isEqual:@"release"];
                BOOL pref = release || isPreferenceOp(p[1]);
                if (y >= stride && ![p[1] isEqual:@"speedtest"] && ![p[1] isEqual:@"refreshPorts"] && ![p[1] isEqual:@"addProfile"]) {
                    CGFloat inset = pref ? 10 : 48;
                    NSBox *rule = [[NSBox alloc] initWithFrame:NSMakeRect(inset, y - (stride - 58) / 2 - 1, width - inset - 6, 1)];
                    rule.boxType = NSBoxSeparator;
                    rule.autoresizingMask = NSViewWidthSizable;
                    [body addSubview:rule];
                }
                if (release) {
                    NSButton *button=[NSButton buttonWithTitle:p[2] target:self action:@selector(performCommand:)];
                    button.identifier=@"checkUpdates";
                    button.enabled=p[3].boolValue;
                    button.toolTip=@"Check stable releases on GitHub";
                    [button sizeToFit];
                    [button setFrameOrigin:NSMakePoint(width-6-NSWidth(button.frame),y+round((58-NSHeight(button.frame))/2))];
                    button.autoresizingMask=NSViewMinXMargin;
                    NSTextField *label=[NSTextField labelWithString:p[1]];
                    label.frame=NSMakeRect(10,y+19,MAX(60,NSMinX(button.frame)-18),20);
                    label.font=[NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
                    label.autoresizingMask=NSViewWidthSizable;
                    [body addSubview:label]; [body addSubview:button];
                } else if (pref) {
                    BOOL isAppearance = [p[1] isEqual:@"appearance"];
                    NSTextField *label = [NSTextField labelWithString:p[5]];
                    label.frame = NSMakeRect(10, y + 19, MAX(80, width - (isAppearance ? 238 : [p[1] isEqual:@"telemetryInterval"] ? 130 : 70)), 20);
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
                        NSPopUpButton *choice=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(width-112,y+16,106,26) pullsDown:NO];
                        NSNumber *ms=@(p[3].integerValue);
                        NSMutableArray *steps=[@[@500,@1000,@2000,@5000,@10000,@15000,@30000,@60000] mutableCopy];
                        if (![steps containsObject:ms]) [steps addObject:ms];
                        for (NSNumber *step in [steps sortedArrayUsingSelector:@selector(compare:)]) {
                            [choice addItemWithTitle:[NSString localizedStringWithFormat:@"%g s",step.doubleValue/1000]];
                            choice.lastItem.tag=step.integerValue;
                        }
                        [choice selectItemWithTag:ms.integerValue];
                        choice.target=self;
                        choice.action=@selector(telemetryIntervalChanged:);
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
                } else if (isSliderRow(p)) {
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
                    slider.trackFillColor = sd_ui_slider_fill(self.compact, NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency);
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
            if ([section isEqual:@"Shelf"])
                sd_ui_layout_shelf_drop(body, NSHeight(self.scroll.contentView.bounds));
        } else {
            [self resizeRows];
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
        for (NSArray<NSString *> *p in rows) if (isSliderRow(p)) {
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
