#import "menu_internal.h"
#import "quota.h"
#import "design.h"
#import "chart_hover.h"

@interface SDQuotaBarView : NSView
@property(nonatomic) double remaining;
@property(nonatomic) double pace; // -1 if unknown
@property(nonatomic) NSColor *fillColor;
@end

@implementation SDQuotaBarView
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSRect b = self.bounds;
    CGFloat barH = 7.0;
    CGFloat by = floor((NSHeight(b) - barH) / 2.0);
    NSRect trackRect = NSMakeRect(0, by, NSWidth(b), barH);
    CGFloat r = barH / 2.0;
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:trackRect xRadius:r yRadius:r];
    [[NSColor.labelColor colorWithAlphaComponent:0.10] setFill];
    [track fill];
    double pct = MAX(0.0, MIN(100.0, self.remaining)) / 100.0;
    CGFloat fw = MAX(pct > 0 ? barH : 0, NSWidth(b) * pct);
    if (fw > 0.5) {
        NSBezierPath *fill = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, by, fw, barH) xRadius:r yRadius:r];
        [(self.fillColor ?: NSColor.systemGreenColor) setFill];
        [fill fill];
    }
    if (self.pace >= 0.0 && self.pace <= 100.0) {
        CGFloat px = round(NSWidth(b) * (self.pace / 100.0));
        if (px < 1) px = 1;
        if (px > NSWidth(b) - 1) px = NSWidth(b) - 1;
        NSBezierPath *dash = [NSBezierPath bezierPath];
        [dash moveToPoint:NSMakePoint(px, 0)];
        [dash lineToPoint:NSMakePoint(px, NSHeight(b))];
        dash.lineWidth = 1.5;
        CGFloat pattern[2] = {2.5, 2.0};
        [dash setLineDash:pattern count:2 phase:0.0];
        [[NSColor.labelColor colorWithAlphaComponent:0.65] setStroke];
        [dash stroke];
    }
}
@end

static NSColor *semanticColor(NSString *key) {
    if ([key isEqual:@"gpu"]) return NSColor.systemTealColor;
    if ([key isEqual:@"mem"]) return NSColor.systemPurpleColor;
    if ([key isEqual:@"bat"]) return NSColor.systemGreenColor;
    if ([key isEqual:@"cores"]) return NSColor.systemIndigoColor;
    if ([key isEqual:@"green"]) return NSColor.systemGreenColor;
    if ([key isEqual:@"amber"]) return NSColor.systemOrangeColor;
    if ([key isEqual:@"red"]) return NSColor.systemRedColor;
    return NSColor.systemBlueColor;
}

@interface SDPillBarView : NSView
@property(nonatomic) double percent;
@property(nonatomic) NSColor *fillColor;
@end

@implementation SDPillBarView
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSRect b = self.bounds;
    CGFloat r = NSHeight(b) / 2.0;
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:b xRadius:r yRadius:r];
    [[NSColor.labelColor colorWithAlphaComponent:0.08] setFill];
    [track fill];
    double pct = MAX(0.0, MIN(100.0, self.percent)) / 100.0;
    CGFloat fw = MAX(pct > 0 ? NSHeight(b) : 0, NSWidth(b) * pct);
    if (fw > 0.5) {
        NSBezierPath *fill = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, fw, NSHeight(b)) xRadius:r yRadius:r];
        [(self.fillColor ?: NSColor.systemBlueColor) setFill];
        [fill fill];
    }
}
@end

// Draw the inspection bubble inside the chart: no transient window or tooltip
// timer. Recreated telemetry rows recover the hover on their first draw from
// the current pointer location, including after scrolling or resizing.
@interface SDTrackedChartView : NSView
- (NSUInteger)sampleAtX:(CGFloat)x;
- (NSString *)hoverTextAtX:(CGFloat)x;
- (NSUInteger)hoveredSample;
- (void)drawInspection:(NSString *)text at:(NSPoint)marker;
@end
@implementation SDTrackedChartView {
    NSTrackingArea *_tracking;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved |
                NSTrackingActiveAlways | NSTrackingInVisibleRect
        owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (void)mouseEntered:(NSEvent *)event { (void)event; self.needsDisplay = YES; }
- (void)mouseMoved:(NSEvent *)event { (void)event; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { (void)event; self.needsDisplay = YES; }
- (NSUInteger)sampleAtX:(CGFloat)x { (void)x; return NSNotFound; }
- (NSString *)hoverTextAtX:(CGFloat)x { (void)x; return @""; }
- (NSUInteger)hoveredSample {
    if (!self.window.isVisible) return NSNotFound;
    NSPoint location = [self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
    if (!NSPointInRect(location, NSIntersectionRect(self.bounds,self.visibleRect))) return NSNotFound;
    return [self sampleAtX:location.x];
}
- (void)drawInspection:(NSString *)text at:(NSPoint)marker {
    if (!text.length) return;
    [[NSColor.labelColor colorWithAlphaComponent:0.35] setStroke];
    NSBezierPath *guide = [NSBezierPath bezierPath];
    [guide moveToPoint:NSMakePoint(marker.x, 0)];
    [guide lineToPoint:NSMakePoint(marker.x, NSHeight(self.bounds))];
    guide.lineWidth = 0.75;
    [guide stroke];
    NSDictionary *attrs = @{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightSemibold],
                            NSForegroundColorAttributeName:NSColor.labelColor};
    NSSize size = [text sizeWithAttributes:attrs];
    NSRect rect = sd_chart_tooltip_rect(self.bounds,marker,size);
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:4 yRadius:4];
    [NSColor.windowBackgroundColor setFill]; [bg fill];
    [[NSColor.labelColor colorWithAlphaComponent:0.18] setStroke];
    bg.lineWidth = 0.75; [bg stroke];
    NSRect textRect = NSInsetRect(rect,5,0);
    textRect.origin.y = NSMidY(rect)-size.height/2;
    textRect.size.height = size.height;
    [text drawInRect:textRect withAttributes:attrs];
}
@end

@interface SDCoreBarsView : SDTrackedChartView
@property(nonatomic, copy) NSArray<NSString *> *loads;
@property(nonatomic) NSInteger eCores;
@end

@implementation SDCoreBarsView
- (NSUInteger)sampleAtX:(CGFloat)x {
    return sd_chart_nearest_bar(x,self.loads.count,NSWidth(self.bounds));
}
- (NSString *)hoverTextAtX:(CGFloat)x {
    NSUInteger i = [self sampleAtX:x];
    if (i == NSNotFound) return @"";
    return [NSString stringWithFormat:@"Core %lu: %@",(unsigned long)i+1,sd_chart_value(self.loads[i],@"%")];
}
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSUInteger n = self.loads.count;
    if (n == 0) return;
    CGFloat gap = sd_chart_bar_gap(n, NSWidth(self.bounds));
    CGFloat cellW = (NSWidth(self.bounds) - gap * (n - 1)) / (CGFloat)n;
    CGFloat h = NSHeight(self.bounds);
    NSUInteger hover = [self hoveredSample];
    for (NSUInteger i = 0; i < n; i++) {
        CGFloat x = i * (cellW + gap);
        NSRect cell = NSMakeRect(x, 0, cellW, h);
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:cell xRadius:5 yRadius:5];
        [[NSColor.labelColor colorWithAlphaComponent:0.05] setFill];
        [bg fill];
        double pct = MAX(4.0, MIN(100.0, self.loads[i].doubleValue)) / 100.0;
        CGFloat fh = MAX(4.0, h * pct);
        NSBezierPath *bar = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, 0, cellW, fh) xRadius:4 yRadius:4];
        NSColor *c = ((NSInteger)i < self.eCores) ? NSColor.systemTealColor : NSColor.systemIndigoColor;
        [c setFill]; [bar fill];
        if (i == hover) {
            [NSColor.labelColor setStroke];
            bg.lineWidth = 1.0; [bg stroke];
        }
    }
    if (hover != NSNotFound) {
        CGFloat x = hover * (cellW + gap) + cellW/2;
        CGFloat y = h * MIN(100,self.loads[hover].doubleValue)/100;
        [self drawInspection:[self hoverTextAtX:x] at:NSMakePoint(x,y)];
    }
}
@end

@interface SDSparklineView : SDTrackedChartView
@property(nonatomic, copy) NSArray<NSString *> *samples;
@property(nonatomic, copy) NSArray<NSString *> *timestamps;
@property(nonatomic, copy) NSString *unit;
@property(nonatomic) NSColor *strokeColor;
@property(nonatomic) BOOL linkedHover;
@end

@implementation SDSparklineView
// Direct siblings in a single dashboard card are the synchronization group.
// Read live pointer position each draw (also after telemetry rebuild), and
// invalidate the group immediately on tracking events without any shared timer.
- (void)invalidateLinkedHover {
    self.needsDisplay=YES;
    if (!self.linkedHover) return;
    for (NSView *v in self.superview.subviews)
        if ([v isKindOfClass:SDSparklineView.class] && ((SDSparklineView *)v).linkedHover) v.needsDisplay=YES;
}
- (void)mouseEntered:(NSEvent *)event { (void)event; [self invalidateLinkedHover]; }
- (void)mouseMoved:(NSEvent *)event { (void)event; [self invalidateLinkedHover]; }
- (void)mouseExited:(NSEvent *)event { (void)event; [self invalidateLinkedHover]; }
- (NSUInteger)hoveredSample {
    NSUInteger own=[super hoveredSample];
    if (own!=NSNotFound || !self.linkedHover || !self.window.isVisible || !self.samples.count) return own;
    NSPoint location=self.window.mouseLocationOutsideOfEventStream;
    for (NSView *v in self.superview.subviews) {
        if (v==self || ![v isKindOfClass:SDSparklineView.class]) continue;
        SDSparklineView *source=(SDSparklineView *)v;
        if (!source.linkedHover || source.isHiddenOrHasHiddenAncestor) continue;
        NSPoint p=[source convertPoint:location fromView:nil];
        if (!NSPointInRect(p,NSIntersectionRect(source.bounds,source.visibleRect))) continue;
        NSUInteger index=[source sampleAtX:p.x];
        if (index==NSNotFound) continue;
        if (source.timestamps.count==source.samples.count && self.timestamps.count==self.samples.count)
            return sd_chart_nearest_epoch(source.timestamps[index].doubleValue,self.timestamps);
        // Legacy histories carry no clock. Preserve only a normalized X position.
        CGFloat fraction=MAX(0,MIN(1,(p.x-2)/MAX(1,NSWidth(source.bounds)-8)));
        return [self sampleAtX:2+fraction*MAX(1,NSWidth(self.bounds)-8)];
    }
    return NSNotFound;
}
- (NSUInteger)sampleAtX:(CGFloat)x {
    return sd_chart_timed_nearest(x,self.samples.count,NSWidth(self.bounds),self.timestamps);
}
- (NSString *)hoverTextAtX:(CGFloat)x {
    NSUInteger i = [self sampleAtX:x];
    return i == NSNotFound ? @"" : sd_chart_sample_text(self.samples,self.unit,self.timestamps,i);
}
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSArray<NSString *> *pts = self.samples;
    if (!pts.count) return;
    CGFloat w = NSWidth(self.bounds);
    CGFloat h = NSHeight(self.bounds);
    double maxV = [self.unit hasPrefix:@"%"] ? 100.0 : 1.0;
    if (![self.unit hasPrefix:@"%"]) for (NSString *n in pts) if (n.doubleValue > maxV) maxV = n.doubleValue;
    NSColor *c = self.strokeColor ?: NSColor.systemBlueColor;
    NSBezierPath *line = [NSBezierPath bezierPath];
    NSBezierPath *area = [NSBezierPath bezierPath];
    line.lineWidth = 1.75;
    line.lineJoinStyle = NSLineJoinStyleRound;
    NSPoint last = NSZeroPoint, selected = NSZeroPoint;
    NSUInteger hover = [self hoveredSample];
    for (NSUInteger i = 0; i < pts.count; i++) {
        CGFloat x = sd_chart_timed_x(i,pts.count,w,self.timestamps);
        CGFloat y = (CGFloat)(MIN(maxV,MAX(0.0, pts[i].doubleValue)) / maxV) * (h - 10) + 3;
        NSPoint pt = NSMakePoint(x, y);
        if (i == 0) {
            [line moveToPoint:pt];
            [area moveToPoint:NSMakePoint(x, 2)];
            [area lineToPoint:pt];
        } else {
            [line lineToPoint:pt];
            [area lineToPoint:pt];
        }
        last = pt;
        if (i == hover) selected = pt;
    }
    [area lineToPoint:NSMakePoint(last.x, 2)];
    [area closePath];
    NSGradient *grad = [[NSGradient alloc] initWithStartingColor:[c colorWithAlphaComponent:0.22]
                                                     endingColor:[c colorWithAlphaComponent:0.02]];
    [grad drawInBezierPath:area angle:90];
    [c setStroke]; [line stroke];
    NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(last.x - 2.5, last.y - 2.5, 5, 5)];
    [c setFill]; [dot fill];
    if (hover != NSNotFound) {
        [self drawInspection:sd_chart_sample_text(pts,self.unit,self.timestamps,hover) at:selected];
        dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(selected.x-3,selected.y-3,6,6)];
        [c setFill]; [dot fill];
        [NSColor.windowBackgroundColor setStroke]; dot.lineWidth = 1; [dot stroke];
    }
}
@end

@interface SDHoverButton : NSButton
@property(nonatomic) BOOL hovered;
@end

@implementation SDHoverButton {
    NSTrackingArea *_area;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_area) [self removeTrackingArea:_area];
    _area = [[NSTrackingArea alloc] initWithRect:self.bounds
                                         options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp | NSTrackingInVisibleRect
                                           owner:self
                                        userInfo:nil];
    [self addTrackingArea:_area];
}
- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    self.hovered = YES;
    self.needsDisplay = YES;
    [NSCursor.pointingHandCursor set];
}
- (void)mouseExited:(NSEvent *)event {
    (void)event;
    self.hovered = NO;
    self.needsDisplay = YES;
    [NSCursor.arrowCursor set];
}
- (void)drawRect:(NSRect)dirtyRect {
    if (self.hovered) {
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:12 yRadius:12];
        [[NSColor.labelColor colorWithAlphaComponent:0.06] setFill];
        [path fill];
    }
}
@end

@interface SDCardView : NSView
@property(nonatomic) CGFloat radius;
@property(nonatomic) NSColor *fillColor;
@end

@implementation SDCardView
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:self.radius yRadius:self.radius];
    [(self.fillColor ?: sd_card_fill()) setFill];
    [path fill];
}
@end

static NSView *makeCardTile(NSRect frame, NSString *title, NSString *value, NSString *symbolName) {
    SDCardView *card = [[SDCardView alloc] initWithFrame:frame];
    card.radius = 11;
    card.fillColor = sd_card_fill();
    NSImageView *icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:symbolName accessibilityDescription:nil]];
    icon.frame = NSMakeRect(12, NSHeight(frame) - 26, 14, 14);
    icon.contentTintColor = NSColor.secondaryLabelColor;
    [card addSubview:icon];
    NSTextField *lbl = [NSTextField labelWithString:[title isEqual:@"Default route"] ? @"Route" : title];
    lbl.toolTip=title;
    lbl.frame = NSMakeRect(30, NSHeight(frame) - 26, NSWidth(frame) - 36, 16);
    lbl.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    lbl.textColor = NSColor.secondaryLabelColor;
    [card addSubview:lbl];
    NSTextField *val = [NSTextField labelWithString:value];
    val.frame = NSMakeRect(10, 7, NSWidth(frame) - 20, 23);
    val.toolTip=value;
    val.font = [NSFont monospacedDigitSystemFontOfSize:(value.length > 8 ? 13 : 18) weight:NSFontWeightSemibold];
    if ([val intrinsicContentSize].width>NSWidth(val.frame)) val.font=[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightSemibold];
    val.lineBreakMode = NSLineBreakByTruncatingTail;
    [card addSubview:val];
    return card;
}

// Layout/placeholder only. The actual drag destination is the entire panel
// root, not this inner row or the file cards layered above it.
@interface SDShelfDropView : NSView
@property CGFloat minimumHeight;
@property(nonatomic, strong) NSImageView *placeholderIcon;
@property(nonatomic, strong) NSTextField *placeholderHint;
@end
@implementation SDShelfDropView
@end

// Shelf contains one dynamic row; preserve the populated grid's natural
// height and center the empty placeholder in the available viewport.
void sd_ui_layout_shelf_drop(NSView *body, CGFloat viewportHeight) {
    for (NSView *child in body.subviews) {
        if (child.class != SDShelfDropView.class) continue;
        SDShelfDropView *zone = (SDShelfDropView *)child;
        CGFloat height = MAX(NSMinY(zone.frame) + zone.minimumHeight + 8, viewportHeight);
        if (fabs(NSHeight(body.frame) - height) > 0.5)
            [body setFrameSize:NSMakeSize(NSWidth(body.frame), height)];
        NSRect frame = zone.frame;
        frame.size.height = MAX(zone.minimumHeight, height - NSMinY(frame) - 8);
        if (!NSEqualRects(zone.frame, frame)) zone.frame = frame;
        if (zone.placeholderIcon && zone.placeholderHint) {
            CGFloat center = NSMidY(zone.bounds);
            zone.placeholderIcon.frame = NSMakeRect(NSMidX(zone.bounds)-14, center+5, 28, 28);
            zone.placeholderHint.frame = NSMakeRect(12, center-25, MAX(1,NSWidth(zone.bounds)-24), 22);
        }
        break;
    }
}

static NSMutableArray<NSString *> *shelfPaths(void) {
    NSArray *saved = [NSUserDefaults.standardUserDefaults stringArrayForKey:@"SDShelfPaths"];
    return [NSMutableArray arrayWithArray:saved ?: @[]];
}

static void saveShelfPaths(NSArray<NSString *> *paths) {
    [NSUserDefaults.standardUserDefaults setObject:paths forKey:@"SDShelfPaths"];
}

// Hover checks syntax only; resolve existing local paths once on actual drop.
// Never repeatedly stat a possibly slow network/cloud volume while hovering.
NSArray<NSString *> *sd_shelf_drag_paths(id<NSDraggingInfo> sender, BOOL requireExisting) {
    if (!sender || sender.draggingSource ||
        !(sender.draggingSourceOperationMask & NSDragOperationCopy)) return @[];
    NSArray<NSURL *> *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    NSMutableOrderedSet<NSString *> *paths = [NSMutableOrderedSet orderedSet];
    for (NSURL *url in urls) {
        if (![url isFileURL] || (url.host.length && ![url.host.lowercaseString isEqual:@"localhost"])) continue;
        NSString *path = requireExisting ? url.path.stringByStandardizingPath : url.path;
        if (!path.isAbsolutePath || (requireExisting && ![NSFileManager.defaultManager fileExistsAtPath:path])) continue;
        [paths addObject:path];
    }
    return paths.array;
}

BOOL sd_shelf_stage_paths(NSArray<NSString *> *paths) {
    if (!paths.count) return NO;
    NSMutableArray<NSString *> *store = shelfPaths();
    NSMutableSet<NSString *> *existing = [NSMutableSet set];
    for (NSString *path in store) [existing addObject:path.stringByStandardizingPath];
    BOOL changed = NO;
    for (NSString *path in paths) {
        if ([existing containsObject:path]) continue;
        [existing addObject:path];
        [store addObject:path];
        changed = YES;
    }
    if (changed) {
        saveShelfPaths(store);
        sd_refresh_panels();
    }
    return YES;
}

// Finder chooses the operation. Only release the references it accepted.
NSArray *sd_shelf_remaining(NSArray *paths, NSArray *dragged, NSDragOperation operation) {
    NSMutableArray *result=paths.mutableCopy;
    if (operation & (NSDragOperationMove|NSDragOperationCopy|NSDragOperationLink|NSDragOperationGeneric))
        [result removeObjectsInArray:dragged];
    return result;
}

@interface SDShelfSource : NSView <NSDraggingSource>
@property(copy) NSArray<NSString *> *paths;
@end
@implementation SDShelfSource
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit=[super hitTest:point];
    return hit ? self : nil;
}
- (void)mouseDown:(NSEvent *)event {
    NSEvent *next=[self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged|NSEventMaskLeftMouseUp];
    if (next.type!=NSEventTypeLeftMouseDragged) return;
    NSMutableArray *items=[NSMutableArray new];
    NSPoint location=[self convertPoint:next.locationInWindow fromView:nil];
    for (NSString *path in self.paths) {
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) { NSBeep(); return; }
        NSURL *url=[NSURL fileURLWithPath:path];
        NSDraggingItem *item=[[NSDraggingItem alloc] initWithPasteboardWriter:url];
        [item setDraggingFrame:NSMakeRect(location.x-16,location.y-16,32,32) contents:[NSWorkspace.sharedWorkspace iconForFile:path]];
        [items addObject:item];
    }
    if (items.count) [self beginDraggingSessionWithItems:items event:next source:self].draggingFormation=NSDraggingFormationStack;
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session;
    return context==NSDraggingContextOutsideApplication ? NSDragOperationCopy : NSDragOperationNone;
}
- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)point operation:(NSDragOperation)operation {
    if (operation==NSDragOperationNone) return;
    saveShelfPaths(sd_shelf_remaining(shelfPaths(),self.paths,operation));
    sd_refresh_panels();
}
@end

// Dashboard groups share the existing card material. Their contents are flipped
// to compose with the established row builders and retain native actions.
@interface SDDashboardCard : SDCardView
@property(nonatomic,copy) NSArray<NSArray<NSView *> *> *items;
@end
@implementation SDDashboardCard
- (BOOL)isFlipped { return YES; }
@end

static pid_t dashboardPairPid(NSArray *r) {
    NSString *kind = r.firstObject;
    NSUInteger idx = [kind isEqual:@"pillbar"] ? 5 : [kind isEqual:@"kv"] ? 3 : NSNotFound;
    if (idx == NSNotFound || r.count <= idx) return 0;
    int val = [r[idx] intValue];
    return val > 0 ? (pid_t)val : 0;
}

@interface SDDashboardPair : NSView
@property(nonatomic,strong) NSImageView *iconView;
@property(nonatomic) pid_t iconPid;
@property(nonatomic,copy) NSString *iconName;
@property(nonatomic,strong) NSTextField *keyLabel;
@property(nonatomic,strong) NSTextField *valueLabel;
@property(nonatomic,strong) SDPillBarView *bar;
@property(nonatomic,strong) NSTextField *badge;
@end
@implementation SDDashboardPair
- (BOOL)isFlipped { return YES; }
- (void)layout {
    [super layout];
    CGFloat w=NSWidth(self.bounds), h=NSHeight(self.bounds);
    CGFloat keyX=0;
    CGFloat left=self.iconView ? floor(w*0.58) : floor(w*0.43), valW=MAX(60,w-left-8);
    if (self.iconView) {
        self.iconView.frame=NSMakeRect(0,4,14,14);
        keyX=20;
    }
    self.keyLabel.frame=NSMakeRect(keyX,3,MAX(40,left-keyX-4),MAX(16,h-(self.bar?14:5)));
    self.valueLabel.frame=NSMakeRect(left+8,3,valW,MAX(16,h-(self.bar?14:self.badge?23:5)));
    if (self.bar) self.bar.frame=NSMakeRect(0,h-8,w,4);
    if (self.badge) self.badge.frame=NSMakeRect(left+8,h-21,valW,17);
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize { [super resizeSubviewsWithOldSize:oldSize]; [self layout]; }
@end

@interface SDDashboardTriplet : NSView
@property(nonatomic,copy) NSArray<NSTextField *> *names;
@property(nonatomic,copy) NSArray<NSTextField *> *values;
@property(nonatomic,copy) NSArray<NSImageView *> *icons;
@end
@implementation SDDashboardTriplet
- (BOOL)isFlipped { return YES; }
- (void)layout {
    [super layout];
    CGFloat cell=NSWidth(self.bounds)/3.0;
    for (NSUInteger i=0;i<self.values.count;i++) {
        CGFloat x=round(i*cell);
        self.icons[i].frame=NSMakeRect(x+2,8,14,14);
        self.names[i].frame=NSMakeRect(x+20,7,MAX(20,cell-23),16);
        NSTextField *value=self.values[i];
        value.frame=NSMakeRect(x+2,29,MAX(30,cell-6),24);
        value.font=[NSFont monospacedDigitSystemFontOfSize:17 weight:NSFontWeightSemibold];
        if (value.fittingSize.width>NSWidth(value.frame)) value.font=[NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightSemibold];
        if (value.fittingSize.width>NSWidth(value.frame)) value.font=[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightSemibold];
    }
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize { [super resizeSubviewsWithOldSize:oldSize]; [self layout]; }
@end

static BOOL dashboardLongNetworkIdentity(NSArray *r) {
    if (r.count<3 || ![r[0] isEqual:@"kv"]) return NO;
    BOOL identity=[r[1] hasPrefix:@"Public IP"] || [r[1] isEqual:@"Operator · IPinfo"];
    return identity && [r[2] length]>22;
}
@interface SDDashboardIdentityPair : NSView
@property(nonatomic,strong) NSTextField *keyLabel;
@property(nonatomic,strong) NSTextField *valueLabel;
@end
@implementation SDDashboardIdentityPair
- (BOOL)isFlipped { return YES; }
- (void)layout {
    [super layout];
    CGFloat w=NSWidth(self.bounds), h=NSHeight(self.bounds);
    CGFloat keyW=MIN(ceil(self.keyLabel.intrinsicContentSize.width),floor(w*0.42));
    CGFloat valueW=MAX(40,w-keyW-8);
    self.keyLabel.frame=NSMakeRect(0,3,keyW,18);
    self.valueLabel.frame=NSMakeRect(keyW+8,3,valueW,MAX(18,h-6));
    // Prioritize one line at the normal size. Shrink at most one point,
    // then wrap within the value column instead of truncating the string.
    self.valueLabel.font=sd_value_font();
    if ([self.valueLabel.stringValue sizeWithAttributes:@{NSFontAttributeName:self.valueLabel.font}].width>valueW)
        self.valueLabel.font=[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightSemibold];
    BOOL fits=[self.valueLabel.stringValue sizeWithAttributes:@{NSFontAttributeName:self.valueLabel.font}].width<=valueW;
    self.valueLabel.maximumNumberOfLines=fits?1:0;
    self.valueLabel.cell.usesSingleLineMode=fits;
    self.valueLabel.cell.wraps=!fits;
    self.valueLabel.lineBreakMode=fits?NSLineBreakByClipping:NSLineBreakByCharWrapping;
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize { [super resizeSubviewsWithOldSize:oldSize]; [self layout]; }
@end

static CGFloat dashboardNetworkIdentityHeight(NSString *value) {
    // Reserve enough height for the smallest tray value column. At larger
    // widths the same responsive row stays on one line whenever possible.
    NSMutableParagraphStyle *style=[NSMutableParagraphStyle new];
    style.lineBreakMode=NSLineBreakByCharWrapping;
    NSFont *font=[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightSemibold];
    NSRect measured=[value boundingRectWithSize:NSMakeSize(140,CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin|NSStringDrawingUsesFontLeading
        attributes:@{NSFontAttributeName:font,NSParagraphStyleAttributeName:style}];
    return MAX(25,ceil(measured.size.height)+8);
}
static CGFloat dashboardItemHeight(NSArray *r) {
    NSString *kind=r.firstObject;
    if ([kind isEqual:@"info"]) return 8+14*MAX(1,ceil([r[1] length]/32.0));
    if (dashboardLongNetworkIdentity(r)) return dashboardNetworkIdentityHeight(r[2]);
    if ([kind isEqual:@"kv"]) return ([r[2] length]>35 || [r[1] length]>24) ? 40 : 25;
    if ([kind isEqual:@"kvbadge"]) return 43;
    if ([kind isEqual:@"pillbar"]) return 33;
    if ([kind isEqual:@"tiles"]) return 66;
    if ([kind isEqual:@"spark"]) return r.count>=3 && [r[2] length] ? 63 : 28;
    CGFloat h=sd_ui_dynamic_row_height(r);
    return h>0?h:28;
}
static CGFloat dashboardHeight(NSArray *p) {
    CGFloat h=34; // header + bottom inset
    for (NSArray *r in (NSArray *)p[3]) h+=dashboardItemHeight(r);
    return h+8; // separation between cards
}
static NSTextField *dashboardLabel(NSString *text, NSFont *font, NSColor *color) {
    NSTextField *f=[NSTextField labelWithString:text ?: @""];
    f.font=font; f.textColor=color; f.toolTip=text;
    f.lineBreakMode=NSLineBreakByTruncatingTail;
    f.maximumNumberOfLines=1;
    return f;
}
static void bindBars(SDCoreBarsView *bars, NSArray<NSString *> *p) {
    bars.eCores = [p[1] integerValue];
    bars.loads = sd_chart_samples(p[3]);
    bars.accessibilityElement = YES;
    bars.accessibilityLabel = @"CPU core usage";
    NSMutableArray *values = [NSMutableArray array];
    for (NSUInteger i=0; i<bars.loads.count; i++)
        [values addObject:[NSString stringWithFormat:@"Core %lu: %@",(unsigned long)i+1,sd_chart_value(bars.loads[i],@"%")]];
    bars.accessibilityValue = [values componentsJoinedByString:@"; "];
    bars.needsDisplay=YES;
}
static void bindSpark(SDSparklineView *spark, NSArray *p) {
    spark.strokeColor = p.count >= 4 ? semanticColor(p[3]) : NSColor.systemBlueColor;
    spark.samples = sd_chart_samples(p[2]);
    spark.timestamps = sd_chart_timestamps(p,spark.samples.count);
    spark.unit = sd_chart_unit(p);
    spark.accessibilityElement = YES;
    spark.accessibilityLabel = p[1];
    spark.accessibilityValue = spark.samples.count ? [NSString stringWithFormat:@"Latest: %@",sd_chart_sample_text(spark.samples,spark.unit,spark.timestamps,spark.samples.count-1)] : @"No data";
    spark.needsDisplay=YES;
}
static NSRange rateSplit(NSArray *r) {
    if (![sd_chart_unit(r) isEqual:@"B/s"] || ![r[1] hasSuffix:@")"]) return NSMakeRange(NSNotFound,0);
    return [r[1] rangeOfString:@" (" options:NSBackwardsSearch];
}
static void setLabel(NSTextField *field, NSString *text) {
    if (![field.stringValue isEqual:text]) field.stringValue=text;
    field.toolTip=text;
}
static void bindPair(SDDashboardPair *row, NSArray *r) {
    setLabel(row.keyLabel,r[1]); setLabel(row.valueLabel,r[2]);
    if (row.iconView) {
        pid_t pid = dashboardPairPid(r);
        if (row.iconPid != pid || ![row.iconName isEqual:r[1]]) {
            row.iconPid = pid;
            row.iconName = r[1];
            row.iconView.image = sd_ui_icon_for_pid(pid, @"terminal");
        }
    }
    if (row.bar) {
        row.bar.percent=[r[3] doubleValue]; row.bar.fillColor=semanticColor(r[4]);
        row.bar.toolTip=[NSString stringWithFormat:@"%@: %@",r[1],r[2]];
        row.bar.needsDisplay=YES;
    }
    if (row.badge) {
        setLabel(row.badge,[@"● " stringByAppendingString:r[3]]);
        row.badge.textColor=semanticColor(r[4]);
    }
}
// Reuse only rows whose controls, height and interaction targets remain compatible.
static BOOL updateItem(NSArray<NSView *> *views, NSArray *old, NSArray *r) {
    if ([old isEqual:r]) return YES;
    if (![old[0] isEqual:r[0]] || old.count!=r.count || dashboardItemHeight(old)!=dashboardItemHeight(r)) return NO;
    id first=views.firstObject;
    if ([first isKindOfClass:SDDashboardPair.class]) {
        if (dashboardLongNetworkIdentity(r)) return NO;
        bindPair(first,r);
    } else if ([first isKindOfClass:SDDashboardTriplet.class]) {
        SDDashboardTriplet *row=first;
        for (NSUInteger i=0;i<3;i++) {
            NSUInteger k=1+3*i;
            setLabel(row.names[i],r[k]); setLabel(row.values[i],r[k+1]);
            if (![old[k+2] isEqual:r[k+2]])
                row.icons[i].image=[NSImage imageWithSystemSymbolName:r[k+2] accessibilityDescription:nil];
        }
        row.needsLayout=YES;
    } else if ([first isKindOfClass:SDCoreBarsView.class]) bindBars(first,r);
    else if ([r[0] isEqual:@"info"]) setLabel(first,r[1]);
    else if ([r[0] isEqual:@"spark"]) {
        NSRange split=rateSplit(r);
        if ((split.location==NSNotFound)!=(rateSplit(old).location==NSNotFound) ||
            sd_ui_dynamic_row_height(old)!=sd_ui_dynamic_row_height(r)) return NO;
        if (split.location==NSNotFound) setLabel(first,r[1]);
        else {
            NSString *label=r[1];
            setLabel(first,[label substringToIndex:split.location]);
            [first setToolTip:label];
            setLabel((NSTextField *)views.lastObject,[label substringWithRange:NSMakeRange(NSMaxRange(split),label.length-NSMaxRange(split)-1)]);
        }
        for (id view in views) if ([view isKindOfClass:SDSparklineView.class]) bindSpark(view,r);
    } else return NO;
    return YES;
}
BOOL sd_update_dashboard(NSView *body, NSArray *old, NSArray *rows) {
    if (!old || old.count!=rows.count || body.subviews.count!=rows.count) return NO;
    for (NSUInteger i=0;i<rows.count;i++) {
        NSArray *before=old[i], *after=rows[i];
        if ([before isEqual:after]) continue;
        SDDashboardCard *card=(id)body.subviews[i];
        if (![card isKindOfClass:SDDashboardCard.class] || ![after[0] isEqual:@"dashboardCard"] ||
            ![card.identifier isEqual:after[1]] || ![before[2] isEqual:after[2]]) return NO;
        NSArray *a=before[3], *b=after[3];
        if (a.count!=b.count || card.items.count!=a.count) return NO;
        for (NSUInteger j=0;j<a.count;j++) if (!updateItem(card.items[j],a[j],b[j])) return NO;
    }
    return YES;
}
static void dashboardItem(NSView *card,NSArray *r,CGFloat y,CGFloat width,id target,SEL action) {
    CGFloat h=dashboardItemHeight(r), w=MAX(100,width-2*SDCardInset);
    NSString *kind=r.firstObject;
    if ([kind isEqual:@"tiles"] && r.count>=10) {
        SDDashboardTriplet *row=[[SDDashboardTriplet alloc] initWithFrame:NSMakeRect(SDCardInset,y,w,h)];
        row.autoresizingMask=NSViewWidthSizable;
        NSMutableArray *names=[NSMutableArray array],*values=[NSMutableArray array],*icons=[NSMutableArray array];
        for (NSUInteger i=0;i<3;i++) {
            NSUInteger k=1+3*i;
            NSTextField *name=dashboardLabel(r[k],[NSFont systemFontOfSize:11 weight:NSFontWeightMedium],NSColor.secondaryLabelColor);
            NSTextField *value=dashboardLabel(r[k+1],sd_value_font(),NSColor.labelColor);
            NSImageView *icon=[NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:r[k+2] accessibilityDescription:nil]];
            icon.contentTintColor=NSColor.secondaryLabelColor;
            [row addSubview:name]; [row addSubview:value]; [row addSubview:icon];
            [names addObject:name];[values addObject:value];[icons addObject:icon];
        }
        row.names=names;row.values=values;row.icons=icons;[card addSubview:row];[row layout];return;
    }
    if ([kind isEqual:@"info"]) {
        NSTextField *f=dashboardLabel(r[1],[NSFont systemFontOfSize:11 weight:NSFontWeightRegular],NSColor.secondaryLabelColor);
        f.maximumNumberOfLines=0; f.lineBreakMode=NSLineBreakByWordWrapping;
        f.frame=NSMakeRect(SDCardInset,y+3,w,h-6); f.autoresizingMask=NSViewWidthSizable;
        [card addSubview:f]; return;
    }
    if (dashboardLongNetworkIdentity(r)) {
        SDDashboardIdentityPair *row=[[SDDashboardIdentityPair alloc] initWithFrame:NSMakeRect(SDCardInset,y,w,h)];
        row.autoresizingMask=NSViewWidthSizable;
        row.keyLabel=dashboardLabel(r[1],[NSFont systemFontOfSize:12 weight:NSFontWeightMedium],NSColor.secondaryLabelColor);
        row.valueLabel=dashboardLabel(r[2],sd_value_font(),NSColor.labelColor);
        row.valueLabel.alignment=NSTextAlignmentRight;
        row.valueLabel.selectable=YES; row.valueLabel.cell.scrollable=NO;
        [row addSubview:row.keyLabel]; [row addSubview:row.valueLabel]; [card addSubview:row]; [row layout]; return;
    }
    if ([kind isEqual:@"kv"] || [kind isEqual:@"pillbar"] || [kind isEqual:@"kvbadge"]) {
        SDDashboardPair *row=[[SDDashboardPair alloc] initWithFrame:NSMakeRect(SDCardInset,y,w,h)];
        row.autoresizingMask=NSViewWidthSizable;
        row.keyLabel=dashboardLabel(r[1],[NSFont systemFontOfSize:12 weight:NSFontWeightMedium],NSColor.secondaryLabelColor);
        row.valueLabel=dashboardLabel(r[2],sd_value_font(),NSColor.labelColor);
        row.valueLabel.alignment=NSTextAlignmentRight;
        if (h>=40) {
            row.keyLabel.lineBreakMode=NSLineBreakByWordWrapping; row.keyLabel.maximumNumberOfLines=2;
            if ([kind isEqual:@"kv"]) {row.valueLabel.lineBreakMode=NSLineBreakByWordWrapping;row.valueLabel.maximumNumberOfLines=2;}
        }
        [row addSubview:row.keyLabel]; [row addSubview:row.valueLabel];
        if (dashboardPairPid(r) > 0) {
            row.iconView=[NSImageView new];
            row.iconView.imageScaling=NSImageScaleProportionallyUpOrDown;
            row.iconView.contentTintColor=NSColor.secondaryLabelColor;
            [row addSubview:row.iconView];
        }
        if ([kind isEqual:@"pillbar"] && r.count>=5) {
            row.bar=[SDPillBarView new];
            [row addSubview:row.bar];
        }
        if ([kind isEqual:@"kvbadge"] && r.count>=5) {
            row.badge=dashboardLabel([@"● " stringByAppendingString:r[3]],[NSFont systemFontOfSize:11 weight:NSFontWeightSemibold],semanticColor(r[4]));
            row.badge.alignment=NSTextAlignmentRight; [row addSubview:row.badge];
        }
        bindPair(row,r);
        [card addSubview:row]; [row layout]; return;
    }
    // Existing chart, tile, eject and lookup controls retain their original
    // targets, units, accessibility and event handling inside the card.
    NSUInteger before=card.subviews.count;
    if (sd_ui_add_dynamic_row(card,r,y,width,target,action)) {
        for (NSUInteger i=before;i<card.subviews.count;i++) {
            NSView *child=card.subviews[i];
            if ([kind isEqual:@"spark"] && [child isKindOfClass:NSTextField.class]) {
                NSTextField *f=(NSTextField *)child;
                f.autoresizingMask=NSViewWidthSizable;
                NSString *label=r[1]; NSRange split=rateSplit(r);
                if (split.location!=NSNotFound) {
                    NSString *current=[label substringWithRange:NSMakeRange(NSMaxRange(split),label.length-NSMaxRange(split)-1)];
                    f.stringValue=[label substringToIndex:split.location]; f.toolTip=label;
                    f.frame=NSMakeRect(SDCardInset,y+2,w*0.49,18);
                    NSTextField *value=dashboardLabel(current,[NSFont monospacedDigitSystemFontOfSize:15 weight:NSFontWeightSemibold],NSColor.labelColor);
                    value.alignment=NSTextAlignmentRight;
                    value.frame=NSMakeRect(SDCardInset+w*0.50,y,w*0.50,20);
                    value.autoresizingMask=NSViewMinXMargin|NSViewWidthSizable;
                    [card addSubview:value]; break;
                }
            }
        }
    } else {
        // An unknown producer row remains inspectable instead of disappearing.
        NSTextField *f=dashboardLabel([r componentsJoinedByString:@" · "],[NSFont systemFontOfSize:11],NSColor.secondaryLabelColor);
        f.frame=NSMakeRect(SDCardInset,y+3,w,h-6); f.autoresizingMask=NSViewWidthSizable; [card addSubview:f];
    }
}
static BOOL dashboardAdd(NSView *body,NSArray *p,CGFloat y,CGFloat width,id target,SEL action) {
    if (p.count<4) return NO;
    CGFloat h=dashboardHeight(p)-8, w=MAX(100,width-2*SDCardInset);
    SDDashboardCard *card=[[SDDashboardCard alloc] initWithFrame:NSMakeRect(SDCardInset,y+4,w,h)];
    card.radius=SDCardRadius; card.identifier=p[1]; card.autoresizingMask=NSViewWidthSizable;
    [body addSubview:card];
    NSTextField *title=dashboardLabel(p[2],[NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],NSColor.labelColor);
    title.frame=NSMakeRect(SDCardInset,8,w-2*SDCardInset,18); title.autoresizingMask=NSViewWidthSizable; [card addSubview:title];
    CGFloat top=28;
    NSMutableArray *items=[NSMutableArray array];
    for (NSArray *r in (NSArray *)p[3]) {
        NSUInteger start=card.subviews.count;
        dashboardItem(card,r,top,w,target,action);
        [items addObject:[card.subviews subarrayWithRange:NSMakeRange(start,card.subviews.count-start)]];
        top+=dashboardItemHeight(r);
    }
    card.items=items;
    for (NSView *view in card.subviews)
        if ([view isKindOfClass:SDSparklineView.class]) ((SDSparklineView *)view).linkedHover=YES;
    return YES;
}

// Shared by measurement and drawing to keep quota cards stable on refresh.
static const CGFloat quotaStride=48;

CGFloat sd_ui_dynamic_row_height(NSArray<NSString *> *p) {
    if ([p[0] isEqual:@"dashboardCard"] && p.count>=4) return dashboardHeight(p);
    if ([p[0] isEqual:@"tiles"]) return 70;
    if ([p[0] isEqual:@"togglegrid"]) return 88;
    if ([p[0] isEqual:@"shelfdrop"]) {
        NSUInteger cnt = shelfPaths().count;
        if (!cnt) return 244;
        NSUInteger rows = (cnt + 2) / 3;
        return 46 + rows * 94 + 34;
    }
    if ([p[0] isEqual:@"cores"]) return 54;
    if ([p[0] isEqual:@"spark"]) return p.count<3 || !p[2].length || (p.count<5 && ![p[2] containsString:@","]) ? 28 : 60;
    if ([p[0] isEqual:@"pillbar"]) return 38;
    if ([p[0] isEqual:@"kvbadge"]) return 34;
    if ([p[0] isEqual:@"lookupNetwork"]) return 32;
    if ([p[0] isEqual:@"kv"]) return 28;
    if ([p[0] isEqual:@"info"]) return MAX(24, 8 + 14 * MAX(1, ceil((p.count > 1 ? p[1].length : 0) / 42.0)));
    if ([p[0] isEqual:@"metric"]) return 48;
    if ([p[0] isEqual:@"port"]) return 48;
    if ([p[0] isEqual:@"portGroup"] && p.count>=6)
        return 84 + 22 * (([p[4] componentsSeparatedByString:@","].count - 1) / 4);
    if ([p[0] isEqual:@"hiddenPortsToggle"]) return 34;
    if ([p[0] isEqual:@"systemPortsToggle"]) return 34;
    if ([p[0] isEqual:@"eject"]) return 40;
    if ([p[0] isEqual:@"dockPreviewSettings"]) return 174;
    if ([p[0] isEqual:@"dockWin"]) return 46;
    if ([p[0] isEqual:@"perm"]) return 120;
    if ([p[0] isEqual:@"cameraPreview"]) return 260;
    if ([p[0] isEqual:@"profile"]) {
        NSString *usage = p.count > 5 ? p[5] : @"";
        if (!usage.length) return 52;
        NSArray<NSString *> *lines = [usage componentsSeparatedByString:@"\n"];
        BOOL structured = [lines.firstObject containsString:@"|"];
        if (!structured) return 46 + lines.count * 18;
        NSUInteger rows = (lines.count + 1) / 2;
        return 46 + rows * quotaStride;
    }
    return 0;
}

BOOL sd_ui_add_dynamic_row(NSView *body, NSArray<NSString *> *p, CGFloat y, CGFloat width, id target, SEL action) {
    if ([p[0] isEqual:@"dashboardCard"]) return dashboardAdd(body,p,y,width,target,action);
    if ([p[0] isEqual:@"cameraPreview"]) {
        NSPopUpButton *picker=sd_camera_picker(NSMakeRect(8,y+4,width-16,26));
        picker.autoresizingMask=NSViewWidthSizable;
        [body addSubview:picker];
        NSView *view=sd_camera_preview(NSMakeRect(8,y+39,width-16,214));
        view.autoresizingMask=NSViewWidthSizable;
        [body addSubview:view];
        return YES;
    }
    if ([p[0] isEqual:@"profile"]) {
        CGFloat cardH = sd_ui_dynamic_row_height(p) - 8;
        SDCardView *card = [[SDCardView alloc] initWithFrame:NSMakeRect(SDCardInset, y + 4, MAX(120, width - 2*SDCardInset), cardH)];
        card.radius = SDCardRadius;
        card.fillColor = sd_card_fill();
        card.autoresizingMask = NSViewWidthSizable;
        [body addSubview:card];
        CGFloat cw = NSWidth(card.bounds);

        // Prefer real native app icon from /Applications when installed.
        NSString *appPath = [p[2] containsString:@"Claude"] ? @"/Applications/Claude.app"
                          : ([p[2] containsString:@"Codex"] || [p[2] containsString:@"ChatGPT"]) ? @"/Applications/ChatGPT.app"
                          : [p[2] containsString:@"Antigravity"] ? @"/Applications/Antigravity.app" : nil;
        NSImage *appIcon = (appPath && [NSFileManager.defaultManager fileExistsAtPath:appPath])
                         ? [NSWorkspace.sharedWorkspace iconForFile:appPath] : nil;
        if (appIcon) {
            NSImageView *iv = [NSImageView imageViewWithImage:appIcon];
            iv.frame = NSMakeRect(10, cardH - 30, 22, 22);
            [card addSubview:iv];
        } else {
            NSString *provSym = [p[2] containsString:@"Claude"] ? @"asterisk" : ([p[2] containsString:@"Codex"] || [p[2] containsString:@"ChatGPT"] ? @"cpu" : ([p[2] containsString:@"Antigravity"] ? @"sparkles" : @"bolt"));
            SDCardView *badge = [[SDCardView alloc] initWithFrame:NSMakeRect(10, cardH - 30, 22, 22)];
            badge.radius = 6;
            badge.fillColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.16];
            NSImageView *bi = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:provSym accessibilityDescription:nil]];
            bi.frame = NSMakeRect(4, 4, 14, 14);
            bi.contentTintColor = NSColor.controlAccentColor;
            [badge addSubview:bi];
            [card addSubview:badge];
        }

        // Compact 1-line header; folder path lives in tooltip.
        BOOL loading=p.count>6 && [p[6] isEqual:@"loading"];
        BOOL stale=p.count>6 && [p[6] isEqual:@"stale"];
        NSString *titleText = [NSString stringWithFormat:@"%@ · %@", p[2], p[3]];
        NSString *subText = [p[4] length] ? [p[4] stringByAbbreviatingWithTildeInPath] : @"Local profile";
        NSTextField *title = [NSTextField labelWithString:titleText];
        title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        title.lineBreakMode = NSLineBreakByTruncatingMiddle;
        title.toolTip = [NSString stringWithFormat:@"%@ — %@", titleText, subText];
        title.frame = NSMakeRect(38, cardH - 28, MAX(60, cw - 134), 18);
        title.autoresizingMask = NSViewWidthSizable;
        [card addSubview:title];

        if (stale) {
            NSTextField *badge=[NSTextField labelWithString:@"Cached"];
            badge.font=[NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
            badge.textColor=NSColor.secondaryLabelColor;
            badge.toolTip=p.count>7 && [p[7] length] ? p[7] : @"Last known usage · refresh failed";
            badge.frame=NSMakeRect(cw-141,cardH-27,50,16);
            badge.autoresizingMask=NSViewMinXMargin;
            title.frame=NSMakeRect(38,cardH-28,MAX(40,cw-183),18);
            [card addSubview:badge];
        }
        NSArray<NSString *> *actions = @[@"removeProfile", @"showProfile", @"refreshUsage"];
        NSArray<NSString *> *symbols = @[@"minus.circle", @"folder", @"arrow.clockwise"];
        NSArray<NSString *> *titles = @[[p[1] hasPrefix:@"."] ? @"Hide profile" : @"Remove profile", @"Open profile", @"Refresh usage"];
        for (NSInteger i = 0; i < 3; i++) {
            if (i == 1 && ![p[4] length]) continue;
            if (i==2 && loading) {
                NSView *indicator;
                if (sd_ui_motion()) {
                    NSProgressIndicator *spinner=[NSProgressIndicator new];
                    spinner.style=NSProgressIndicatorStyleSpinning;
                    spinner.controlSize=NSControlSizeSmall;
                    spinner.indeterminate=YES;
                    [spinner startAnimation:nil];
                    indicator=spinner;
                } else {
                    indicator=[NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"hourglass" accessibilityDescription:@"Updating usage"]];
                }
                indicator.identifier=@"usageLoading";
                indicator.frame=NSMakeRect(cw-79,cardH-27,16,16);
                indicator.autoresizingMask=NSViewMinXMargin;
                indicator.accessibilityLabel=@"Updating usage";
                indicator.toolTip=@"Updating usage";
                [card addSubview:indicator];
                continue;
            }
            NSButton *btn = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbols[i] accessibilityDescription:titles[i]] target:target action:action];
            btn.toolTip = titles[i];
            btn.bordered = NO;
            btn.contentTintColor = NSColor.secondaryLabelColor;
            btn.identifier = [NSString stringWithFormat:@"%@\t%@\t0", actions[i], p[1]];
            btn.frame = NSMakeRect(cw - 30 - i * 26, cardH - 30, 22, 22);
            btn.autoresizingMask = NSViewMinXMargin;
            [card addSubview:btn];
        }

        NSString *usageText = p.count > 5 ? p[5] : @"";
        if (usageText.length) {
            NSArray<NSString *> *lines = [usageText componentsSeparatedByString:@"\n"];
            BOOL structured = [lines.firstObject containsString:@"|"];
            CGFloat rowTop = cardH - 36;
            if (structured) {
                CGFloat gap = 12;
                CGFloat colW = floor((MAX(120, cw - 20) - gap) / 2.0);
                for (NSUInteger li = 0; li < lines.count; li++) {
                    NSArray<NSString *> *parts = [lines[li] componentsSeparatedByString:@"|"];
                    if (parts.count < 5) continue;
                    NSUInteger col = li % 2;
                    NSUInteger rowIdx = li / 2;
                    CGFloat x0 = SDCardInset + (CGFloat)col * (colW + gap);
                    CGFloat y0 = rowTop - (CGFloat)rowIdx * quotaStride;
                    NSString *wName = [parts[0] stringByReplacingOccurrencesOfString:@" · week" withString:@" wk"];
                    wName = [wName stringByReplacingOccurrencesOfString:@" · 5h" withString:@" 5h"];
                    double rem = parts[1].doubleValue;
                    double pace = parts[2].doubleValue;
                    NSString *resetStr = [[parts[3] stringByReplacingOccurrencesOfString:@"Resets " withString:@""]
                                          stringByReplacingOccurrencesOfString:@" at " withString:@" "];
                    NSColor *barColor = rem <= 10 ? NSColor.systemRedColor : (pace >= 0 && rem < pace ? NSColor.systemOrangeColor : NSColor.systemGreenColor);
                    NSAutoresizingMaskOptions colMask = (col == 0 ? NSViewMaxXMargin : NSViewMinXMargin) | NSViewWidthSizable;

                    NSTextField *value=[NSTextField labelWithString:[NSString stringWithFormat:@"%.0f%%",rem]];
                    value.font=sd_value_font();
                    value.alignment=NSTextAlignmentRight;
                    value.frame=NSMakeRect(x0+colW-44,y0-15,44,16);
                    value.autoresizingMask=NSViewMinXMargin;
                    value.accessibilityLabel=[NSString stringWithFormat:@"%@ remaining",wName];
                    [card addSubview:value];

                    NSTextField *label=[NSTextField labelWithString:wName];
                    label.font=[NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
                    label.lineBreakMode=NSLineBreakByTruncatingTail;
                    label.frame=NSMakeRect(x0,y0-15,colW-45,16);
                    label.toolTip=parts[0];
                    label.autoresizingMask=colMask;
                    [card addSubview:label];
                    if (resetStr.length) {
                        NSTextField *date=[NSTextField labelWithString:parts[3]];
                        date.font=[NSFont systemFontOfSize:11];
                        date.textColor=NSColor.secondaryLabelColor;
                        date.lineBreakMode=NSLineBreakByTruncatingTail;
                        date.frame=NSMakeRect(x0,y0-42,colW,15);
                        date.toolTip=parts[3];
                        date.autoresizingMask=colMask;
                        [card addSubview:date];
                    }
                    SDQuotaBarView *bar = [[SDQuotaBarView alloc] initWithFrame:NSMakeRect(x0, y0 - 27, colW, 11)];
                    bar.remaining = rem;
                    bar.pace = pace;
                    bar.fillColor = stale ? NSColor.secondaryLabelColor : barColor;
                    bar.autoresizingMask = colMask;
                    bar.toolTip = pace >= 0 ? [NSString stringWithFormat:@"%@ · %.0f%% left · dashed mark: %.0f%% on pace (%@)", parts[0], rem, pace, parts[3]] : [NSString stringWithFormat:@"%@ · %.0f%% left", parts[0], rem];
                    [card addSubview:bar];
                }
            } else {
                for (NSUInteger li = 0; li < lines.count; li++) {
                    NSTextField *ul = [NSTextField labelWithString:lines[li]];
                    ul.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
                    ul.textColor = NSColor.secondaryLabelColor;
                    ul.lineBreakMode = NSLineBreakByTruncatingTail;
                    ul.toolTip = lines[li];
                    ul.frame = NSMakeRect(10, rowTop - 15 - (CGFloat)li * 18, cw - 20, 15);
                    ul.autoresizingMask = NSViewWidthSizable;
                    [card addSubview:ul];
                }
            }
        }
        return YES;
    }
    if ([p[0] isEqual:@"togglegrid"] && p.count >= 9) {
        CGFloat gap = 8;
        CGFloat tileW = floor((width - 20 - gap) / 2.0);
        NSInteger visIdx = 0;
        for (NSInteger i = 0; i < 2; i++) {
            NSInteger base = 1 + i * 4;
            NSString *title = p[base];
            NSString *sym = p[base + 1];
            BOOL on = p[base + 2].boolValue;
            NSString *op = p[base + 3];

            if ([op isEqual:@"unavailable"]) continue;
            if ([op isEqual:@"appearanceToggle"]) {
                NSInteger mode = sd_system_theme_mode();
                BOOL isDark = [[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
                if (mode == 0) {
                    sym = @"circle.lefthalf.filled";
                    title = isDark ? @"Auto · Dark" : @"Auto · Light";
                    on = YES;
                } else if (mode == 1) {
                    sym = @"sun.max.fill";
                    title = @"Light Mode";
                    on = NO;
                } else {
                    sym = @"moon.fill";
                    title = @"Dark Mode";
                    on = YES;
                }
            }
            SDCardView *card = [[SDCardView alloc] initWithFrame:NSMakeRect(10 + visIdx * (tileW + gap), y + 6, tileW, 74)];
            visIdx++;
            card.radius = SDCardRadius;
            card.fillColor = on ? [NSColor.controlAccentColor colorWithAlphaComponent:0.18] : sd_card_fill();
            NSImageView *icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil]];
            icon.frame = NSMakeRect(14, 38, 22, 22);
            icon.contentTintColor = on ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
            [card addSubview:icon];
            NSTextField *lbl = [NSTextField labelWithString:title];
            lbl.frame = NSMakeRect(14, 14, tileW - 28, 18);
            lbl.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
            [card addSubview:lbl];
            SDHoverButton *hit = [[SDHoverButton alloc] initWithFrame:card.bounds];
            hit.bordered = NO;
            hit.title = @"";
            hit.accessibilityLabel = title;
            hit.accessibilityValue = on ? @"On" : @"Off";
            if ([op isEqual:@"micMute"]) lbl.stringValue = on ? @"Mic muted" : @"Mic on";
            hit.identifier = [NSString stringWithFormat:@"%@\t0\t%d", op, on ? 0 : 1];
            hit.target = target;
            hit.action = action;
            [card addSubview:hit];
            [body addSubview:card];
        }
        return YES;
    }
    if ([p[0] isEqual:@"shelfdrop"]) {
        NSMutableArray<NSString *> *paths = shelfPaths();
        NSUInteger gridRows = paths.count ? (paths.count + 2) / 3 : 0;
        CGFloat zoneH = paths.count ? (42 + gridRows * 94 + 28) : 232;
        SDShelfDropView *zone = [[SDShelfDropView alloc] initWithFrame:NSMakeRect(10, y + 4, MAX(120, width - 20), zoneH)];
        zone.autoresizingMask = NSViewWidthSizable;
        zone.minimumHeight = zoneH;

        if (paths.count) {
            SDCardView *pillBg = [[SDCardView alloc] initWithFrame:NSMakeRect(12, y + 6, width - 24, 30)];
            pillBg.radius = 8;
            pillBg.fillColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.12];
            pillBg.autoresizingMask = NSViewWidthSizable;
            [body addSubview:pillBg];

            SDShelfSource *pile = [[SDShelfSource alloc] initWithFrame:pillBg.bounds];
            pile.paths = paths;
            pile.autoresizingMask = NSViewWidthSizable;
            NSImageView *stackIcon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"square.stack" accessibilityDescription:nil]];
            stackIcon.frame = NSMakeRect(10, 7, 16, 16);
            stackIcon.contentTintColor = NSColor.controlAccentColor;
            [pile addSubview:stackIcon];
            NSTextField *hint = [NSTextField labelWithString:paths.count > 1 ? [NSString stringWithFormat:@"Drag all %lu files to Finder", (unsigned long)paths.count] : @"Drag file to Finder"];
            hint.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
            hint.textColor = NSColor.labelColor;
            hint.frame = NSMakeRect(32, 6, MAX(60, NSWidth(pile.bounds) - 40), 18);
            hint.autoresizingMask = NSViewWidthSizable;
            [pile addSubview:hint];
            [pillBg addSubview:pile];

            [body addSubview:zone positioned:NSWindowBelow relativeTo:pillBg];
        } else {
            NSImageView *trayIcon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"tray.and.arrow.down" accessibilityDescription:nil]];
            trayIcon.frame = NSMakeRect(NSMidX(zone.bounds) - 14, NSMidY(zone.bounds)+5, 28, 28);
            zone.placeholderIcon = trayIcon;
            trayIcon.contentTintColor = NSColor.secondaryLabelColor;
            trayIcon.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin;
            [zone addSubview:trayIcon];
            NSTextField *hint = [NSTextField labelWithString:@"Drop files anywhere in Shelf"];
            hint.frame = NSMakeRect(12, NSMidY(zone.bounds)-25, NSWidth(zone.bounds) - 24, 22);
            zone.placeholderHint = hint;
            hint.alignment = NSTextAlignmentCenter;
            hint.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
            hint.textColor = NSColor.secondaryLabelColor;
            hint.autoresizingMask = NSViewWidthSizable;
            [zone addSubview:hint];
            [body addSubview:zone];
        }
        NSUInteger cols = 3;
        CGFloat gap = 8;
        CGFloat cardW = floor((MAX(120, width - 24) - gap * (cols - 1)) / (CGFloat)cols);
        CGFloat cardH = 86;
        CGFloat gridTop = y + 42;
        for (NSUInteger idx = 0; idx < paths.count; idx++) {
            NSString *path = paths[idx];
            NSUInteger col = idx % cols;
            NSUInteger rowIdx = idx / cols;
            CGFloat cx = 12 + col * (cardW + gap);
            CGFloat cy = gridTop + rowIdx * (cardH + gap);

            SDCardView *card = [[SDCardView alloc] initWithFrame:NSMakeRect(cx, cy, cardW, cardH)];
            card.radius = 10;
            card.fillColor = sd_card_fill();
            [body addSubview:card];

            SDShelfSource *tile = [[SDShelfSource alloc] initWithFrame:NSMakeRect(0, 0, cardW, cardH)];
            tile.paths = @[path];
            tile.toolTip = path;
            [card addSubview:tile];

            NSImage *ficon = [NSWorkspace.sharedWorkspace iconForFile:path];
            NSImageView *iv = [NSImageView imageViewWithImage:ficon];
            iv.frame = NSMakeRect(floor((cardW - 44) / 2), cardH - 54, 44, 44);
            [tile addSubview:iv];

            NSTextField *name = [NSTextField labelWithString:path.lastPathComponent];
            name.frame = NSMakeRect(6, 10, cardW - 12, 18);
            name.alignment = NSTextAlignmentCenter;
            name.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
            name.lineBreakMode = NSLineBreakByTruncatingMiddle;
            [tile addSubview:name];

            NSButton *rmBtn = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:@"Remove from shelf"] target:target action:action];
            rmBtn.identifier = [NSString stringWithFormat:@"shelfRemove\t%@\t0", path];
            rmBtn.bordered = NO;
            rmBtn.contentTintColor = NSColor.secondaryLabelColor;
            rmBtn.frame = NSMakeRect(cardW - 22, cardH - 22, 18, 18);
            [card addSubview:rmBtn];
        }
        CGFloat afterGrid = gridTop + ((paths.count + cols - 1) / cols) * (cardH + gap);
        if (paths.count > 0) {
            NSButton *clearBtn = [NSButton buttonWithTitle:@"Clear shelf" target:target action:action];
            clearBtn.identifier = @"shelfClear\t0\t0";
            clearBtn.bezelStyle = NSBezelStylePush;
            clearBtn.controlSize = NSControlSizeSmall;
            [clearBtn sizeToFit];
            [clearBtn setFrameOrigin:NSMakePoint(width - 12 - NSWidth(clearBtn.frame), afterGrid + 2)];
            clearBtn.autoresizingMask = NSViewMinXMargin;
            [body addSubview:clearBtn];
        }
        return YES;
    }
    if ([p[0] isEqual:@"tiles"] && p.count >= 10) {
        CGFloat gap = 8;
        CGFloat tileW = floor((width - 20 - gap * 2) / 3.0);
        for (NSInteger i = 0; i < 3; i++) {
            NSInteger base = 1 + i * 3;
            NSView *tile = makeCardTile(NSMakeRect(10 + i * (tileW + gap), y + 4, tileW, 58), p[base], p[base + 1], p[base + 2]);
            [body addSubview:tile];
        }
        return YES;
    }
    if ([p[0] isEqual:@"cores"] && p.count >= 4) {
        SDCoreBarsView *bars = [[SDCoreBarsView alloc] initWithFrame:NSMakeRect(10, y + 6, MAX(80, width - 20), 40)];
        bindBars(bars,p);
        bars.autoresizingMask = NSViewWidthSizable;
        [body addSubview:bars];
        return YES;
    }
    if ([p[0] isEqual:@"pillbar"] && p.count >= 5) {
        NSTextField *label = [NSTextField labelWithString:p[1]];
        label.frame = NSMakeRect(10, y + 4, 118, 16);
        label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
        [body addSubview:label];
        NSTextField *val = [NSTextField labelWithString:p[2]];
        val.frame = NSMakeRect(130, y + 4, MAX(60, width - 140), 16);
        val.alignment = NSTextAlignmentRight;
        val.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
        val.textColor = NSColor.secondaryLabelColor;
        val.autoresizingMask = NSViewMinXMargin;
        [body addSubview:val];
        SDPillBarView *bar = [[SDPillBarView alloc] initWithFrame:NSMakeRect(10, y + 24, MAX(60, width - 20), 6)];
        bar.percent = p[3].doubleValue;
        bar.fillColor = semanticColor(p[4]);
        bar.toolTip = [NSString stringWithFormat:@"%@: %@",p[1],p[2]];
        bar.autoresizingMask = NSViewWidthSizable;
        [body addSubview:bar];
        return YES;
    }
    if ([p[0] isEqual:@"kvbadge"] && p.count >= 5) {
        NSTextField *label = [NSTextField labelWithString:p[1]];
        label.frame = NSMakeRect(10, y + 8, 70, 18);
        label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
        [body addSubview:label];
        NSColor *bc = semanticColor(p[4]);
        SDCardView *pill = [[SDCardView alloc] initWithFrame:NSMakeRect(84, y + 7, 74, 20)];
        pill.radius = 10;
        pill.fillColor = [bc colorWithAlphaComponent:0.16];
        NSTextField *bt = [NSTextField labelWithString:[@"● " stringByAppendingString:p[3]]];
        bt.frame = NSMakeRect(0, 2, 74, 15);
        bt.alignment = NSTextAlignmentCenter;
        bt.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
        bt.textColor = NSColor.labelColor;
        [pill addSubview:bt];
        [body addSubview:pill];
        NSTextField *val = [NSTextField labelWithString:p[2]];
        val.frame = NSMakeRect(166, y + 8, MAX(60, width - 176), 18);
        val.alignment = NSTextAlignmentRight;
        val.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
        val.autoresizingMask = NSViewMinXMargin;
        [body addSubview:val];
        return YES;
    }
    if ([p[0] isEqual:@"lookupNetwork"]) {
        NSButton *btn=[NSButton buttonWithTitle:p[1] target:target action:action];
        btn.identifier=p[0];
        btn.enabled=p[2].boolValue;
        btn.bordered=NO;
        btn.contentTintColor=NSColor.linkColor;
        btn.toolTip=@"Only the route to ipinfo.io is measured. VPN rules can send other sites through a different country.";
        [btn sizeToFit];
        [btn setFrameOrigin:NSMakePoint(10,y+3)];
        [body addSubview:btn];
        return YES;
    }
    if ([p[0] isEqual:@"kv"] && p.count >= 3) {
        NSTextField *label = [NSTextField labelWithString:p[1]];
        label.frame = NSMakeRect(10, y + 5, MAX(70, width * 0.42), 18);
        label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
        label.textColor = NSColor.secondaryLabelColor;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        [body addSubview:label];
        NSTextField *val = [NSTextField labelWithString:p[2]];
        val.toolTip=val.stringValue;
        val.frame = NSMakeRect(width * 0.42, y + 5, MAX(80, width * 0.58 - 10), 18);
        val.alignment = NSTextAlignmentRight;
        val.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
        val.lineBreakMode = NSLineBreakByTruncatingTail;
        val.autoresizingMask = NSViewMinXMargin;
        [body addSubview:val];
        return YES;
    }
    if ([p[0] isEqual:@"info"]) {
        CGFloat ih = sd_ui_dynamic_row_height(p);
        NSTextField *info = [NSTextField wrappingLabelWithString:p[1]];
        info.frame = NSMakeRect(12, y + 4, MAX(80, width - 24), MAX(16, ih - 8));
        info.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        info.textColor = NSColor.secondaryLabelColor;
        info.lineBreakMode = NSLineBreakByWordWrapping;
        info.maximumNumberOfLines = 0;
        info.autoresizingMask = NSViewWidthSizable;
        [body addSubview:info];
        return YES;
    }
    if ([p[0] isEqual:@"metric"]) {
        NSTextField *label = [NSTextField labelWithString:p[1]];
        label.frame = NSMakeRect(10, y + 22, MAX(80, width * 0.45), 18);
        label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
        [body addSubview:label];
        NSTextField *val = [NSTextField labelWithString:p[2]];
        val.frame = NSMakeRect(width * 0.45, y + 22, MAX(80, width * 0.55 - 10), 18);
        val.alignment = NSTextAlignmentRight;
        val.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
        val.textColor = NSColor.secondaryLabelColor;
        val.autoresizingMask = NSViewMinXMargin;
        [body addSubview:val];
        SDPillBarView *bar = [[SDPillBarView alloc] initWithFrame:NSMakeRect(10, y + 10, MAX(60, width - 20), 6)];
        bar.percent = p[3].doubleValue;
        bar.fillColor = NSColor.systemBlueColor;
        bar.toolTip = [NSString stringWithFormat:@"%@: %@",p[1],p[2]];
        bar.autoresizingMask = NSViewWidthSizable;
        [body addSubview:bar];
        return YES;
    }
    if ([p[0] isEqual:@"spark"]) {
        NSTextField *label = [NSTextField labelWithString:p[1]];
        label.frame = NSMakeRect(10, y + 2, MAX(80, width - 20), 15);
        label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        label.textColor = NSColor.secondaryLabelColor;
        [body addSubview:label];
        if (sd_ui_dynamic_row_height(p)<=28) return YES;
        SDSparklineView *spark = [[SDSparklineView alloc] initWithFrame:NSMakeRect(10, y + 20, MAX(80, width - 20), 34)];
        spark.autoresizingMask = NSViewWidthSizable;
        bindSpark(spark,p);
        [body addSubview:spark];
        return YES;
    }
    if ([p[0] isEqual:@"dockPreviewSettings"] && p.count >= 4) {
        NSInteger delayMs = p[1].integerValue;
        BOOL compactSz = p[2].boolValue;
        BOOL showClose = p[3].boolValue;

        NSView *card = [[SDCardView alloc] initWithFrame:NSMakeRect(6, y + 6, MAX(180, width - 12), 160)];
        // Status header (non-flipped card: y=0 at bottom)
        NSTextField *st = [NSTextField labelWithString:@"Active · Hover any running app in the Dock"];
        st.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
        st.textColor = [NSColor systemGreenColor];
        st.frame = NSMakeRect(12, 130, MAX(120, NSWidth(card.bounds) - 24), 18);
        st.autoresizingMask = NSViewWidthSizable;
        [card addSubview:st];

        // Hover delay selector
        NSTextField *dl = [NSTextField labelWithString:@"Hover delay"];
        dl.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        dl.frame = NSMakeRect(12, 92, 100, 18);
        [card addSubview:dl];

        NSPopUpButton *delayPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(NSWidth(card.bounds) - 126, 88, 114, 24) pullsDown:NO];
        delayPop.controlSize = NSControlSizeSmall;
        [delayPop addItemWithTitle:@"Instant"]; delayPop.lastItem.tag = 0;
        [delayPop addItemWithTitle:@"180 ms"];  delayPop.lastItem.tag = 180;
        [delayPop addItemWithTitle:@"350 ms"];  delayPop.lastItem.tag = 350;
        [delayPop selectItemWithTag:delayMs];
        delayPop.identifier = @"dockPreviewDelay\t0";
        delayPop.target = target;
        delayPop.action = action;
        delayPop.autoresizingMask = NSViewMinXMargin;
        [card addSubview:delayPop];

        // Preview size selector
        NSTextField *sl = [NSTextField labelWithString:@"Preview size"];
        sl.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        sl.frame = NSMakeRect(12, 54, 100, 18);
        [card addSubview:sl];

        NSPopUpButton *sizePop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(NSWidth(card.bounds) - 126, 50, 114, 24) pullsDown:NO];
        sizePop.controlSize = NSControlSizeSmall;
        [sizePop addItemWithTitle:@"Normal"];  sizePop.lastItem.tag = 0;
        [sizePop addItemWithTitle:@"Compact"]; sizePop.lastItem.tag = 1;
        [sizePop selectItemWithTag:compactSz ? 1 : 0];
        sizePop.identifier = @"dockPreviewSize\t0";
        sizePop.target = target;
        sizePop.action = action;
        sizePop.autoresizingMask = NSViewMinXMargin;
        [card addSubview:sizePop];

        // Show close button switch
        NSTextField *cl = [NSTextField labelWithString:@"Show close button (×) on thumbnails"];
        cl.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        cl.frame = NSMakeRect(12, 16, MAX(120, NSWidth(card.bounds) - 70), 18);
        cl.lineBreakMode = NSLineBreakByTruncatingTail;
        cl.autoresizingMask = NSViewWidthSizable;
        [card addSubview:cl];

        NSSwitch *closeSw = [NSSwitch new];
        closeSw.controlSize = NSControlSizeSmall;
        closeSw.state = showClose ? NSControlStateValueOn : NSControlStateValueOff;
        closeSw.identifier = @"dockPreviewCloseBtn\t0";
        closeSw.target = target;
        closeSw.action = action;
        [closeSw sizeToFit];
        [closeSw setFrameOrigin:NSMakePoint(NSWidth(card.bounds) - 12 - NSWidth(closeSw.frame), 15)];
        closeSw.autoresizingMask = NSViewMinXMargin;
        [card addSubview:closeSw];

        [body addSubview:card];
        return YES;
    }
    if ([p[0] isEqual:@"dockWin"] && p.count >= 4) {
        pid_t pid = (pid_t)p[1].intValue;
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        NSImage *icon = app.icon ?: [NSImage imageWithSystemSymbolName:@"macwindow" accessibilityDescription:nil];
        NSImageView *iv = [NSImageView imageViewWithImage:icon];
        iv.frame = NSMakeRect(10, y + 10, 26, 26);
        [body addSubview:iv];
        NSTextField *title = [NSTextField labelWithString:p[3]];
        title.frame = NSMakeRect(44, y + 6, MAX(80, width - 130), 17);
        title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        title.lineBreakMode = NSLineBreakByTruncatingTail;
        title.autoresizingMask = NSViewWidthSizable;
        [body addSubview:title];
        NSTextField *owner = [NSTextField labelWithString:p[2]];
        owner.frame = NSMakeRect(44, y + 23, MAX(80, width - 130), 14);
        owner.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        owner.textColor = NSColor.secondaryLabelColor;
        owner.lineBreakMode = NSLineBreakByTruncatingTail;
        owner.autoresizingMask = NSViewWidthSizable;
        [body addSubview:owner];
        NSButton *btn = [NSButton buttonWithTitle:@"Focus" target:target action:action];
        btn.identifier = [NSString stringWithFormat:@"focusApp\t%@\t0", p[1]];
        btn.bezelStyle = NSBezelStylePush;
        btn.controlSize = NSControlSizeSmall;
        [btn sizeToFit];
        [btn setFrameOrigin:NSMakePoint(width - 10 - NSWidth(btn.frame), y + round((46 - NSHeight(btn.frame)) / 2))];
        btn.autoresizingMask = NSViewMinXMargin;
        [body addSubview:btn];
        return YES;
    }
    if ([p[0] isEqual:@"eject"] && p.count >= 3) {
        NSImageView *icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"externaldrive" accessibilityDescription:nil]];
        icon.frame = NSMakeRect(10, y + 10, 20, 20);
        icon.contentTintColor = NSColor.secondaryLabelColor;
        [body addSubview:icon];
        NSTextField *name = [NSTextField labelWithString:p[2]];
        name.frame = NSMakeRect(36, y + 11, MAX(80, width - 130), 18);
        name.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        name.lineBreakMode = NSLineBreakByTruncatingTail;
        name.toolTip = p[1];
        name.autoresizingMask = NSViewWidthSizable;
        [body addSubview:name];
        NSButton *btn = [NSButton buttonWithTitle:@"Eject" target:target action:action];
        btn.identifier = [NSString stringWithFormat:@"ejectDisk\t%@\t0", p[1]];
        btn.image = [NSImage imageWithSystemSymbolName:@"eject.fill" accessibilityDescription:@"Eject"];
        btn.imagePosition = NSImageLeft;
        btn.bezelStyle = NSBezelStylePush;
        btn.controlSize = NSControlSizeSmall;
        [btn sizeToFit];
        [btn setFrameOrigin:NSMakePoint(width - 10 - NSWidth(btn.frame), y + round((40 - NSHeight(btn.frame)) / 2))];
        btn.autoresizingMask = NSViewMinXMargin;
        [body addSubview:btn];
        return YES;
    }
    if ([p[0] isEqual:@"systemPortsToggle"] && p.count >= 3) {
        BOOL expanded = p[2].boolValue;
        NSString *title = [NSString stringWithFormat:@"%@ System (%@)", expanded ? @"▾" : @"▸", p[1]];
        NSButton *btn = [NSButton buttonWithTitle:title target:target action:action];
        btn.identifier = @"toggleSystemPorts\t0\t0";
        btn.bordered = NO;
        btn.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
        btn.contentTintColor = NSColor.secondaryLabelColor;
        btn.alignment = NSTextAlignmentLeft;
        btn.frame = NSMakeRect(10, y + 6, MAX(140, width - 20), 22);
        [body addSubview:btn];
        return YES;
    }
    if ([p[0] isEqual:@"portGroup"] && p.count >= 6) {
        NSString *proc = p[1], *proj = p[2];
        NSArray<NSString *> *pids = [p[3] componentsSeparatedByString:@","];
        NSArray<NSString *> *ports = [p[4] componentsSeparatedByString:@","];
        BOOL isHiddenRow = [p[5] isEqual:@"hidden"];
        pid_t primaryPid = (pid_t)(pids.firstObject.intValue);

        CGFloat inset=[p[5] isEqual:@"visible"] ? 10 : 28;
        CGFloat height=sd_ui_dynamic_row_height(p)-8;
        CGFloat extra=height-76;
        SDCardView *card = [[SDCardView alloc] initWithFrame:NSMakeRect(inset, y + 4, MAX(120, width - inset - 10), height)];
        if (inset>10) card.identifier=@"nestedPort";
        card.radius = 10;
        card.fillColor = [NSColor.labelColor colorWithAlphaComponent:0.045];
        card.autoresizingMask = NSViewWidthSizable;
        [body addSubview:card];
        CGFloat cw = NSWidth(card.bounds);

        NSImage *img = p.count>7 && p[7].length ? sd_ui_icon_for_path(p[7], @"terminal") : sd_ui_icon_for_pid(primaryPid, @"terminal");
        NSImageView *icon = [NSImageView imageViewWithImage:img];
        icon.frame = NSMakeRect(10, extra+42, 22, 22);
        [card addSubview:icon];

        NSString *subText = proj.length && ![proj isEqual:@"/"]
            ? [NSString stringWithFormat:@"%@ · %lu PID%@", proj, (unsigned long)pids.count, pids.count > 1 ? @"s" : @""]
            : [NSString stringWithFormat:@"PID %@", [pids componentsJoinedByString:@", "]];
        NSTextField *title = [NSTextField labelWithString:proc];
        title.frame = NSMakeRect(38, extra+50, MAX(60, cw - 170), 17);
        title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        title.lineBreakMode = NSLineBreakByTruncatingTail;
        title.toolTip = subText;
        title.autoresizingMask = NSViewWidthSizable;
        [card addSubview:title];

        NSTextField *sub = [NSTextField labelWithString:subText];
        sub.frame = NSMakeRect(38, extra+33, MAX(60, cw - 170), 14);
        sub.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        sub.toolTip=subText;
        sub.textColor = NSColor.secondaryLabelColor;
        sub.lineBreakMode = NSLineBreakByTruncatingMiddle;
        sub.autoresizingMask = NSViewWidthSizable;
        [card addSubview:sub];

        // Port chips along bottom left: click any chip to open http://localhost:<port>.
        CGFloat chipX = 38;

        for (NSUInteger i = 0; i < ports.count; i++) {
            if (!(i%4)) chipX=38;
            NSString *ps = ports[i];
            NSButton *chip = [NSButton buttonWithTitle:[NSString stringWithFormat:@":%@", ps] target:target action:action];
            chip.identifier = [NSString stringWithFormat:@"openPort\t%@\t0", ps];
            chip.bezelStyle = NSBezelStyleInline;
            chip.contentTintColor=NSColor.labelColor;
            chip.controlSize = NSControlSizeSmall;
            chip.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
            chip.toolTip = [NSString stringWithFormat:@"Open http://localhost:%@", ps];
            [chip sizeToFit];
            CGFloat bw = NSWidth(chip.frame);

            [chip setFrameOrigin:NSMakePoint(chipX, extra+9-22*(i/4))];
            [card addSubview:chip];
            chipX += bw + 4;
        }
        NSString *keys=p.count>6 ? p[6] : @"";
        NSButton *hideBtn = [NSButton buttonWithTitle:isHiddenRow ? @"Show" : @"Hide" target:target action:action];
        hideBtn.identifier = [NSString stringWithFormat:@"%@\t%@\t0", isHiddenRow ? @"unhidePortGroup" : @"hidePortGroup", keys];
        hideBtn.bezelStyle = NSBezelStylePush;
        hideBtn.controlSize = NSControlSizeSmall;
        [hideBtn sizeToFit];

        CGFloat right=cw-10;
        if ([p[5] isEqual:@"visible"]) {
            NSButton *stop;
            if (pids.count>1) {
                NSPopUpButton *picker=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
                [picker addItemWithTitle:@"Stop"];
                NSArray *listeners=[p[8] componentsSeparatedByString:@"|"];
                for (NSUInteger i=0;i<pids.count;i++) {
                    NSString *title=[NSString stringWithFormat:@"PID %@ · %@",pids[i],listeners[i]];
                    NSMenuItem *item=[picker.menu addItemWithTitle:title action:action keyEquivalent:@""];
                    item.target=target;
                    item.identifier=[NSString stringWithFormat:@"killPort\t%@\t0",pids[i]];
                }
                stop=picker;
            } else {
                stop=[NSButton buttonWithTitle:@"Stop" target:target action:action];
                stop.identifier=[NSString stringWithFormat:@"killPort\t%d\t0", primaryPid];
                stop.bezelStyle=NSBezelStylePush;
            }
            stop.controlSize=NSControlSizeSmall;
            stop.contentTintColor=NSColor.systemRedColor;
            [stop sizeToFit];
            right-=NSWidth(stop.frame);
            [stop setFrameOrigin:NSMakePoint(right,extra+42)];
            stop.autoresizingMask=NSViewMinXMargin;
            [card addSubview:stop];
            right-=6;
        }
        [hideBtn setFrameOrigin:NSMakePoint(right-NSWidth(hideBtn.frame),extra+42)];
        hideBtn.autoresizingMask=NSViewMinXMargin;
        [card addSubview:hideBtn];
        return YES;
    }
    if ([p[0] isEqual:@"hiddenPortsToggle"] && p.count >= 3) {
        BOOL expanded = p[2].boolValue;
        NSString *title = [NSString stringWithFormat:@"%@ Hidden (%@)", expanded ? @"▾" : @"▸", p[1]];
        NSButton *btn = [NSButton buttonWithTitle:title target:target action:action];
        btn.identifier = @"toggleHiddenPorts\t0\t0";
        btn.bordered = NO;
        btn.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
        btn.contentTintColor = NSColor.secondaryLabelColor;
        btn.alignment = NSTextAlignmentLeft;
        btn.frame = NSMakeRect(10, y + 8, MAX(120, width - 20), 22);
        [body addSubview:btn];
        return YES;
    }
    if ([p[0] isEqual:@"port"] && p.count >= 5) {
        pid_t pid = (pid_t)p[2].intValue;
        NSString *portStr = p[1];
        NSString *proc = p[3];
        NSString *proj = p[4];
        BOOL isHiddenRow = (p.count >= 6 && [p[5] isEqual:@"hidden"]);
        NSString *key = [NSString stringWithFormat:@"%@:%@", proc, portStr];

        NSImage *img = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].icon;
        if (!img) img = [NSImage imageWithSystemSymbolName:@"terminal" accessibilityDescription:nil];
        NSImageView *icon = [NSImageView imageViewWithImage:img];
        icon.frame = NSMakeRect(10, y + 11, 26, 26);
        [body addSubview:icon];

        NSTextField *title = [NSTextField labelWithString:[NSString stringWithFormat:@":%@  %@", portStr, proc]];
        title.frame = NSMakeRect(44, y + 6, MAX(80, width - 190), 17);
        title.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightSemibold];
        title.lineBreakMode = NSLineBreakByTruncatingTail;
        title.autoresizingMask = NSViewWidthSizable;
        [body addSubview:title];

        NSString *subText = proj.length ? [NSString stringWithFormat:@"%@ · PID %d", proj, pid] : [NSString stringWithFormat:@"PID %d", pid];
        NSTextField *sub = [NSTextField labelWithString:subText];
        sub.frame = NSMakeRect(44, y + 25, MAX(80, width - 190), 18);
        sub.font = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
        sub.textColor = NSColor.secondaryLabelColor;
        sub.lineBreakMode = NSLineBreakByTruncatingTail;
        sub.autoresizingMask = NSViewWidthSizable;
        [body addSubview:sub];

        NSButton *openBtn = [NSButton buttonWithTitle:@"Open" target:target action:action];
        openBtn.identifier = [NSString stringWithFormat:@"openPort\t%@\t0", portStr];
        openBtn.bezelStyle = NSBezelStylePush;
        openBtn.controlSize = NSControlSizeSmall;
        [openBtn sizeToFit];

        NSButton *hideBtn = [NSButton buttonWithTitle:isHiddenRow ? @"Show" : @"Hide" target:target action:action];
        hideBtn.identifier = [NSString stringWithFormat:@"%@\t%@\t0", isHiddenRow ? @"unhidePort" : @"hidePort", key];
        hideBtn.bezelStyle = NSBezelStylePush;
        hideBtn.controlSize = NSControlSizeSmall;
        [hideBtn sizeToFit];

        NSButton *killBtn = [NSButton buttonWithTitle:@"Stop" target:target action:action];
        killBtn.identifier = [NSString stringWithFormat:@"killPort\t%d\t0", pid];
        killBtn.bezelStyle = NSBezelStylePush;
        killBtn.controlSize = NSControlSizeSmall;
        killBtn.contentTintColor = NSColor.systemRedColor;
        [killBtn sizeToFit];

        CGFloat killX = width - 10 - NSWidth(killBtn.frame);
        [killBtn setFrameOrigin:NSMakePoint(killX, y + round((48 - NSHeight(killBtn.frame)) / 2))];
        killBtn.autoresizingMask = NSViewMinXMargin;
        CGFloat hideX = killX - 6 - NSWidth(hideBtn.frame);
        [hideBtn setFrameOrigin:NSMakePoint(hideX, y + round((48 - NSHeight(hideBtn.frame)) / 2))];
        hideBtn.autoresizingMask = NSViewMinXMargin;
        [openBtn setFrameOrigin:NSMakePoint(hideX - 6 - NSWidth(openBtn.frame), y + round((48 - NSHeight(openBtn.frame)) / 2))];
        openBtn.autoresizingMask = NSViewMinXMargin;
        [body addSubview:openBtn];
        [body addSubview:hideBtn];
        [body addSubview:killBtn];
        return YES;
    }
    if ([p[0] isEqual:@"perm"] && p.count >= 5) {
        int permId = p[1].intValue;
        BOOL granted = p[3].boolValue;
        NSString *sym = permId == 0 ? @"waveform" : (permId == 1 ? @"video" : (permId == 2 ? @"hand.raised" : @"rectangle.dashed.badge.record"));
        NSString *why = permId == 0
            ? @"macOS asks when you lower an app’s volume."
            : (permId == 1
                ? @"Allow camera access to see a live preview."
                : (permId == 2
                    ? @"Allow access to detect hovering over Dock icons."
                    : @"Allow screen capture to show Dock thumbnails."));
        if (granted) why=@"Access is enabled in macOS.";
        else if (permId==1 && [p[2] isEqual:@"Not granted"]) why=@"Enable SignalDeck in Privacy & Security → Camera.";
        else if (permId==3 && [p[2] isEqual:@"Not granted"]) why=@"If already enabled in Settings, re-toggle SignalDeck and restart the app.";
        NSColor *bc = granted ? NSColor.systemGreenColor : (permId == 0 ? NSColor.systemBlueColor : NSColor.systemOrangeColor);

        SDCardView *card = [[SDCardView alloc] initWithFrame:NSMakeRect(10, y + 4, MAX(120, width - 20), 112)];
        card.radius = SDCardRadius;
        card.fillColor = granted ? [NSColor.systemGreenColor colorWithAlphaComponent:0.08] : [NSColor.labelColor colorWithAlphaComponent:0.05];
        card.autoresizingMask = NSViewWidthSizable;

        NSImageView *icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil]];
        icon.frame = NSMakeRect(12, 80, 20, 20);
        icon.contentTintColor = bc;
        [card addSubview:icon];

        NSTextField *label = [NSTextField labelWithString:p[4]];
        label.frame = NSMakeRect(38, 80, NSWidth(card.bounds)-166, 19);
        label.autoresizingMask = NSViewWidthSizable;
        label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        [card addSubview:label];

        SDCardView *pill = [[SDCardView alloc] initWithFrame:NSMakeRect(NSWidth(card.bounds) - 120, 80, 110, 22)];
        pill.radius = 10;
        pill.fillColor = [bc colorWithAlphaComponent:0.16];
        pill.autoresizingMask = NSViewMinXMargin;
        NSTextField *st = [NSTextField labelWithString:[@"● " stringByAppendingString:p[2]]];
        st.frame = NSMakeRect(0, 2, 110, 18);
        st.alignment = NSTextAlignmentCenter;
        st.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
        st.textColor = NSColor.labelColor;
        [pill addSubview:st];
        [card addSubview:pill];

        NSTextField *desc = [NSTextField wrappingLabelWithString:why];
        desc.frame = NSMakeRect(12, 40, MAX(80, NSWidth(card.bounds) - 24), 34);
        desc.font = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
        desc.textColor = NSColor.labelColor;
        desc.maximumNumberOfLines = 2;
        desc.lineBreakMode = NSLineBreakByWordWrapping;
        desc.autoresizingMask = NSViewWidthSizable;
        [card addSubview:desc];

        CGFloat rightX = NSWidth(card.bounds) - 10;
        NSButton *openBtn = [NSButton buttonWithTitle:@"Open System Settings" target:target action:action];
        openBtn.identifier = [NSString stringWithFormat:@"openPermission\t%@\t0", p[1]];
        openBtn.bezelStyle = NSBezelStylePush;
        openBtn.controlSize = NSControlSizeSmall;
        [openBtn sizeToFit];
        rightX -= NSWidth(openBtn.frame);
        [openBtn setFrameOrigin:NSMakePoint(rightX, 10)];
        openBtn.autoresizingMask = NSViewMinXMargin;
        [card addSubview:openBtn];

        if (!granted && permId != 0 && !(permId==1 && [p[2] isEqual:@"Not granted"])) {
            NSButton *reqBtn = [NSButton buttonWithTitle:@"Request Access" target:target action:action];
            reqBtn.identifier = [NSString stringWithFormat:@"requestPermission\t%@\t0", p[1]];
            reqBtn.bezelStyle = NSBezelStylePush;
            reqBtn.controlSize = NSControlSizeSmall;
            reqBtn.keyEquivalent = @"";
            [reqBtn sizeToFit];
            rightX -= 8 + NSWidth(reqBtn.frame);
            [reqBtn setFrameOrigin:NSMakePoint(rightX, 10)];
            reqBtn.autoresizingMask = NSViewMinXMargin;
            [card addSubview:reqBtn];
        }
        if (!granted && permId == 3) {
            NSButton *relaunchBtn = [NSButton buttonWithTitle:@"Relaunch" target:target action:action];
            relaunchBtn.identifier = @"relaunchApp\t0\t0";
            relaunchBtn.bezelStyle = NSBezelStylePush;
            relaunchBtn.controlSize = NSControlSizeSmall;
            relaunchBtn.toolTip = @"Relaunch SignalDeck so macOS applies Screen Recording permission";
            [relaunchBtn sizeToFit];
            [relaunchBtn setFrameOrigin:NSMakePoint(rightX - 8 - NSWidth(relaunchBtn.frame), 10)];
            relaunchBtn.autoresizingMask = NSViewMinXMargin;
            [card addSubview:relaunchBtn];
        }
        [body addSubview:card];
        return YES;
    }
    return NO;
}
