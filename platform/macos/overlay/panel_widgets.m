#import "panel_widgets_internal.h"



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

NSColor *sd_pw_semantic_color(NSString *key) {
    if ([key isEqual:@"gpu"]) return NSColor.systemTealColor;
    if ([key isEqual:@"mem"]) return NSColor.systemPurpleColor;
    if ([key isEqual:@"bat"]) return NSColor.systemGreenColor;
    if ([key isEqual:@"cores"]) return NSColor.systemIndigoColor;
    if ([key isEqual:@"green"]) return NSColor.systemGreenColor;
    if ([key isEqual:@"amber"]) return NSColor.systemOrangeColor;
    if ([key isEqual:@"red"]) return NSColor.systemRedColor;
    return NSColor.systemBlueColor;
}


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


@implementation SDCardView
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:self.radius yRadius:self.radius];
    [(self.fillColor ?: sd_card_fill()) setFill];
    [path fill];
}
@end

NSView *sd_pw_make_card_tile(NSRect frame, NSString *title, NSString *value, NSString *symbolName) {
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

NSMutableArray<NSString *> *sd_pw_shelf_paths(void) {
    NSArray *saved = [NSUserDefaults.standardUserDefaults stringArrayForKey:@"SDShelfPaths"];
    return [NSMutableArray arrayWithArray:saved ?: @[]];
}

void sd_pw_save_shelf_paths(NSArray<NSString *> *paths) {
    [NSUserDefaults.standardUserDefaults setObject:paths forKey:@"SDShelfPaths"];
}

// Hover checks syntax only; resolve existing local paths once on actual drop.
// Never repeatedly stat a possibly slow network/cloud volume while hovering.
NSArray<NSString *> *sd_shelf_drag_paths(id<NSDraggingInfo> sender, BOOL requireExisting) {
    if ([sender.draggingPasteboard.types containsObject:@"local.signaldeck.folder-item"]) return @[];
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
    NSMutableArray<NSString *> *store = sd_pw_shelf_paths();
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
        sd_pw_save_shelf_paths(store);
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
    sd_pw_save_shelf_paths(sd_shelf_remaining(sd_pw_shelf_paths(),self.paths,operation));
    sd_refresh_panels();
}
@end

// Dashboard groups share the existing card material. Their contents are flipped
// to compose with the established row builders and retain native actions.
@implementation SDDashboardCard
- (BOOL)isFlipped { return YES; }
@end

pid_t sd_pw_dashboard_pair_pid(NSArray *r) {
    NSString *kind = r.firstObject;
    NSUInteger idx = [kind isEqual:@"pillbar"] ? 5 : [kind isEqual:@"kv"] ? 3 : NSNotFound;
    if (idx == NSNotFound || r.count <= idx) return 0;
    int val = [r[idx] intValue];
    return val > 0 ? (pid_t)val : 0;
}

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

BOOL sd_dashboard_long_network_identity(NSArray *r) {
    if (r.count<3 || ![r[0] isEqual:@"kv"]) return NO;
    BOOL identity=[r[1] hasPrefix:@"Public IP"] || [r[1] isEqual:@"Operator · IPinfo"];
    return identity && [r[2] length]>22;
}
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

