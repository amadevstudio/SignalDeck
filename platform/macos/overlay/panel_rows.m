#import "menu_internal.h"
#import "quota.h"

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

@interface SDCoreBarsView : NSView
@property(nonatomic, copy) NSArray<NSNumber *> *loads;
@property(nonatomic) NSInteger eCores;
@end

@implementation SDCoreBarsView
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSUInteger n = self.loads.count;
    if (n == 0) return;
    CGFloat gap = 4.0;
    CGFloat cellW = (NSWidth(self.bounds) - gap * (n - 1)) / (CGFloat)n;
    CGFloat h = NSHeight(self.bounds);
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
        [c setFill];
        [bar fill];
    }
}
@end

@interface SDSparklineView : NSView
@property(nonatomic, copy) NSArray<NSNumber *> *samples;
@property(nonatomic) NSColor *strokeColor;
@end

@implementation SDSparklineView
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSArray<NSNumber *> *pts = self.samples;
    if (pts.count < 2) return;
    CGFloat w = NSWidth(self.bounds);
    CGFloat h = NSHeight(self.bounds);
    double maxV = 1.0;
    for (NSNumber *n in pts) if (n.doubleValue > maxV) maxV = n.doubleValue;
    NSColor *c = self.strokeColor ?: NSColor.systemBlueColor;
    NSBezierPath *line = [NSBezierPath bezierPath];
    NSBezierPath *area = [NSBezierPath bezierPath];
    line.lineWidth = 1.75;
    line.lineJoinStyle = NSLineJoinStyleRound;
    NSPoint last = NSZeroPoint;
    for (NSUInteger i = 0; i < pts.count; i++) {
        CGFloat x = (CGFloat)i / (CGFloat)(pts.count - 1) * (w - 8) + 2;
        CGFloat y = (CGFloat)(MAX(0.0, pts[i].doubleValue) / maxV) * (h - 10) + 3;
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
    }
    [area lineToPoint:NSMakePoint(last.x, 2)];
    [area closePath];
    NSGradient *grad = [[NSGradient alloc] initWithStartingColor:[c colorWithAlphaComponent:0.22]
                                                     endingColor:[c colorWithAlphaComponent:0.02]];
    [grad drawInBezierPath:area angle:90];
    [c setStroke];
    [line stroke];
    NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(last.x - 2.5, last.y - 2.5, 5, 5)];
    [c setFill];
    [dot fill];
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
    [(self.fillColor ?: [NSColor.labelColor colorWithAlphaComponent:0.055]) setFill];
    [path fill];
}
@end

static NSView *makeCardTile(NSRect frame, NSString *title, NSString *value, NSString *symbolName) {
    SDCardView *card = [[SDCardView alloc] initWithFrame:frame];
    card.radius = 11;
    card.fillColor = [NSColor.labelColor colorWithAlphaComponent:0.055];
    NSImageView *icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:symbolName accessibilityDescription:nil]];
    icon.frame = NSMakeRect(12, NSHeight(frame) - 26, 14, 14);
    icon.contentTintColor = NSColor.secondaryLabelColor;
    [card addSubview:icon];
    NSTextField *lbl = [NSTextField labelWithString:title];
    lbl.frame = NSMakeRect(30, NSHeight(frame) - 26, NSWidth(frame) - 38, 15);
    lbl.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    lbl.textColor = NSColor.secondaryLabelColor;
    [card addSubview:lbl];
    NSTextField *val = [NSTextField labelWithString:value];
    val.frame = NSMakeRect(12, 10, NSWidth(frame) - 24, 24);
    val.font = [NSFont monospacedDigitSystemFontOfSize:(value.length > 8 ? 13 : 18) weight:NSFontWeightSemibold];
    val.lineBreakMode = NSLineBreakByTruncatingTail;
    [card addSubview:val];
    return card;
}

@interface SDShelfDropView : NSView <NSDraggingDestination>
@property BOOL populated;
@property(nonatomic, copy) void (^onDropPaths)(NSArray<NSString *> *paths);
@property(nonatomic) BOOL highlighted;
@end

@implementation SDShelfDropView
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    return self;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if ([sender.draggingSource isKindOfClass:NSClassFromString(@"SDShelfSource")]) return NSDragOperationNone;
    self.highlighted = YES;
    self.needsDisplay = YES;
    return NSDragOperationCopy;
}
- (void)draggingExited:(id<NSDraggingInfo>)sender {
    self.highlighted = NO;
    self.needsDisplay = YES;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    self.highlighted = NO;
    self.needsDisplay = YES;
    NSPasteboard *pb = sender.draggingPasteboard;
    NSArray<NSURL *> *urls = [pb readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSURL *u in urls) if (u.path.length) [paths addObject:u.path];
    if (paths.count > 0 && self.onDropPaths) self.onDropPaths(paths);
    return paths.count > 0;
}
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (!self.highlighted && self.populated) return;
    NSRect inset = NSInsetRect(self.bounds, 2, 2);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:inset xRadius:12 yRadius:12];
    NSColor *fill = self.highlighted ? [NSColor.controlAccentColor colorWithAlphaComponent:0.12] : [NSColor.labelColor colorWithAlphaComponent:0.04];
    [fill setFill];
    [path fill];
    CGFloat dash[] = {6, 4};
    [path setLineDash:dash count:2 phase:0];
    path.lineWidth = 1.5;
    [(self.highlighted ? NSColor.controlAccentColor : [NSColor.secondaryLabelColor colorWithAlphaComponent:0.35]) setStroke];
    [path stroke];
}
@end

static NSMutableArray<NSString *> *shelfPaths(void) {
    NSArray *saved = [NSUserDefaults.standardUserDefaults stringArrayForKey:@"SDShelfPaths"];
    return [NSMutableArray arrayWithArray:saved ?: @[]];
}

static void saveShelfPaths(NSArray<NSString *> *paths) {
    [NSUserDefaults.standardUserDefaults setObject:paths forKey:@"SDShelfPaths"];
}

// Finder chooses the operation. Only release the references it accepted.
NSArray *sd_shelf_remaining(NSArray *paths, NSArray *dragged, NSDragOperation operation) {
    NSMutableArray *result=paths.mutableCopy;
    if (operation & (NSDragOperationMove|NSDragOperationCopy|NSDragOperationLink|NSDragOperationGeneric))
        [result removeObjectsInArray:dragged];
    return result;
}

@interface SDShelfSource : SDShelfDropView <NSDraggingSource>
@property(copy) NSArray<NSString *> *paths;
@end
@implementation SDShelfSource
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    (void)sender;
    return NSDragOperationNone;
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    // Never draw a drop-target border on an individual staged file card.
}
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
    return context==NSDraggingContextOutsideApplication ? NSDragOperationCopy|NSDragOperationMove|NSDragOperationLink : NSDragOperationNone;
}
- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)point operation:(NSDragOperation)operation {
    if (operation==NSDragOperationNone) return;
    saveShelfPaths(sd_shelf_remaining(shelfPaths(),self.paths,operation));
    sd_refresh_panels();
}
@end

CGFloat sd_ui_dynamic_row_height(NSArray<NSString *> *p) {
    if ([p[0] isEqual:@"tiles"]) return 70;
    if ([p[0] isEqual:@"togglegrid"]) return 88;
    if ([p[0] isEqual:@"shelfdrop"]) {
        NSUInteger cnt = shelfPaths().count;
        if (!cnt) return 110;
        NSUInteger rows = (cnt + 2) / 3;
        return 46 + rows * 94 + 34;
    }
    if ([p[0] isEqual:@"cores"]) return 54;
    if ([p[0] isEqual:@"spark"]) return 60;
    if ([p[0] isEqual:@"pillbar"]) return 38;
    if ([p[0] isEqual:@"kvbadge"]) return 34;
    if ([p[0] isEqual:@"kv"]) return 28;
    if ([p[0] isEqual:@"info"]) return 32;
    if ([p[0] isEqual:@"metric"]) return 48;
    if ([p[0] isEqual:@"port"]) return 48;
    if ([p[0] isEqual:@"portGroup"]) return 68;
    if ([p[0] isEqual:@"hiddenPortsToggle"]) return 34;
    if ([p[0] isEqual:@"systemPortsToggle"]) return 34;
    if ([p[0] isEqual:@"eject"]) return 40;
    if ([p[0] isEqual:@"dockWin"]) return 46;
    if ([p[0] isEqual:@"perm"]) return 120;
    if ([p[0] isEqual:@"cameraPreview"]) return 224;
    if ([p[0] isEqual:@"profile"]) {
        NSString *usage = p.count > 5 ? p[5] : @"";
        if (!usage.length) return 52;
        NSArray<NSString *> *lines = [usage componentsSeparatedByString:@"\n"];
        BOOL structured = [lines.firstObject containsString:@"|"];
        if (!structured) return 46 + lines.count * 18;
        NSUInteger rows = (lines.count + 1) / 2;
        return 46 + rows * 34;
    }
    return 0;
}

BOOL sd_ui_add_dynamic_row(NSView *body, NSArray<NSString *> *p, CGFloat y, CGFloat width, id target, SEL action) {
    if ([p[0] isEqual:@"cameraPreview"]) {
        NSView *view=sd_camera_preview(NSMakeRect(8,y+5,width-16,214));
        view.autoresizingMask=NSViewWidthSizable;
        [body addSubview:view];
        return YES;
    }
    if ([p[0] isEqual:@"profile"]) {
        CGFloat cardH = sd_ui_dynamic_row_height(p) - 8;
        SDCardView *card = [[SDCardView alloc] initWithFrame:NSMakeRect(10, y + 4, MAX(120, width - 20), cardH)];
        card.radius = 12;
        card.fillColor = [NSColor.labelColor colorWithAlphaComponent:0.05];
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
        NSString *titleText = [NSString stringWithFormat:@"%@ · %@", p[2], p[3]];
        NSString *subText = [p[4] length] ? [p[4] stringByAbbreviatingWithTildeInPath] : @"Local profile";
        NSTextField *title = [NSTextField labelWithString:titleText];
        title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        title.lineBreakMode = NSLineBreakByTruncatingMiddle;
        title.toolTip = [NSString stringWithFormat:@"%@ — %@", titleText, subText];
        title.frame = NSMakeRect(38, cardH - 28, MAX(60, cw - 134), 18);
        title.autoresizingMask = NSViewWidthSizable;
        [card addSubview:title];

        NSArray<NSString *> *actions = @[@"removeProfile", @"showProfile", @"refreshUsage"];
        NSArray<NSString *> *symbols = @[@"minus.circle", @"folder", @"arrow.clockwise"];
        NSArray<NSString *> *titles = @[[p[1] hasPrefix:@"."] ? @"Hide profile" : @"Remove profile", @"Open profile", @"Refresh usage"];
        for (NSInteger i = 0; i < 3; i++) {
            if (i == 1 && ![p[4] length]) continue;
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
                    CGFloat x0 = 10 + (CGFloat)col * (colW + gap);
                    CGFloat y0 = rowTop - (CGFloat)rowIdx * 34;
                    NSString *wName = [parts[0] stringByReplacingOccurrencesOfString:@" · week" withString:@" wk"];
                    wName = [wName stringByReplacingOccurrencesOfString:@" · 5h" withString:@" 5h"];
                    double rem = parts[1].doubleValue;
                    double pace = parts[2].doubleValue;
                    NSString *resetStr = [[parts[3] stringByReplacingOccurrencesOfString:@"Resets " withString:@""]
                                          stringByReplacingOccurrencesOfString:@" at " withString:@" "];
                    NSColor *barColor = rem <= 10 ? NSColor.systemRedColor : (pace >= 0 && rem < pace ? NSColor.systemOrangeColor : NSColor.systemGreenColor);
                    NSAutoresizingMaskOptions colMask = (col == 0 ? NSViewMaxXMargin : NSViewMinXMargin) | NSViewWidthSizable;

                    CGFloat rlW = 0;
                    NSTextField *rl = nil;
                    if (resetStr.length) {
                        rl = [NSTextField labelWithString:resetStr];
                        rl.font = [NSFont systemFontOfSize:9.5 weight:NSFontWeightRegular];
                        rl.textColor = NSColor.secondaryLabelColor;
                        rl.alignment = NSTextAlignmentRight;
                        rl.lineBreakMode = NSLineBreakByTruncatingTail;
                        rlW = MIN(floor(colW * 0.48), ceil(rl.fittingSize.width) + 2);
                        rl.frame = NSMakeRect(x0 + colW - rlW, y0 - 14, rlW, 14);
                        rl.autoresizingMask = NSViewMinXMargin;
                        [card addSubview:rl];
                    }
                    CGFloat lblW = resetStr.length ? MAX(40, colW - rlW - 6) : colW;
                    NSTextField *lbl = [NSTextField labelWithString:[NSString stringWithFormat:@"%@ · %.0f%%", wName, rem]];
                    lbl.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
                    lbl.textColor = NSColor.labelColor;
                    lbl.lineBreakMode = NSLineBreakByTruncatingTail;
                    lbl.frame = NSMakeRect(x0, y0 - 14, lblW, 14);
                    lbl.autoresizingMask = colMask;
                    [card addSubview:lbl];

                    SDQuotaBarView *bar = [[SDQuotaBarView alloc] initWithFrame:NSMakeRect(x0, y0 - 27, colW, 11)];
                    bar.remaining = rem;
                    bar.pace = pace;
                    bar.fillColor = barColor;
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
        CGFloat gap = 10;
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
            card.radius = 12;
            card.fillColor = on ? [NSColor.controlAccentColor colorWithAlphaComponent:0.18] : [NSColor.labelColor colorWithAlphaComponent:0.055];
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
        CGFloat zoneH = paths.count ? (42 + gridRows * 94 + 28) : 98;
        SDShelfDropView *zone = [[SDShelfDropView alloc] initWithFrame:NSMakeRect(10, y + 4, MAX(120, width - 20), zoneH)];
        zone.autoresizingMask = NSViewWidthSizable;

        zone.onDropPaths = ^(NSArray<NSString *> *newPaths) {
            NSMutableArray<NSString *> *store = shelfPaths();
            for (NSString *path in newPaths) {
                if (![store containsObject:path]) [store addObject:path];
            }
            saveShelfPaths(store);
            sd_refresh_panels();
        };
        if (paths.count) {
            SDCardView *pillBg = [[SDCardView alloc] initWithFrame:NSMakeRect(12, y + 6, width - 24, 30)];
            pillBg.radius = 8;
            pillBg.fillColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.12];
            pillBg.autoresizingMask = NSViewWidthSizable;
            [body addSubview:pillBg];

            SDShelfSource *pile = [[SDShelfSource alloc] initWithFrame:pillBg.bounds];
            pile.paths = paths;
            pile.populated = YES;
            pile.onDropPaths = zone.onDropPaths;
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

            zone.populated = YES;
            [body addSubview:zone positioned:NSWindowBelow relativeTo:pillBg];
        } else {
            BOOL compactCalm = (body.window == sd_ui_menu_panel()) && ![[NSPasteboard pasteboardWithName:NSPasteboardNameDrag].types containsObject:NSPasteboardTypeFileURL];
            NSView *emptyContainer = compactCalm ? [[NSView alloc] initWithFrame:zone.frame] : (NSView *)zone;
            emptyContainer.autoresizingMask = NSViewWidthSizable;
            NSImageView *trayIcon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"tray.and.arrow.down" accessibilityDescription:nil]];
            trayIcon.frame = NSMakeRect(NSMidX(emptyContainer.bounds) - 14, 52, 28, 28);
            trayIcon.contentTintColor = NSColor.secondaryLabelColor;
            trayIcon.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin;
            [emptyContainer addSubview:trayIcon];
            NSTextField *hint = [NSTextField labelWithString:@"Shake a dragged file or drop onto the menu bar icon"];
            hint.frame = NSMakeRect(12, 22, NSWidth(emptyContainer.bounds) - 24, 18);
            hint.alignment = NSTextAlignmentCenter;
            hint.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
            hint.textColor = NSColor.secondaryLabelColor;
            hint.autoresizingMask = NSViewWidthSizable;
            [emptyContainer addSubview:hint];
            [body addSubview:emptyContainer];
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
            card.fillColor = [NSColor.labelColor colorWithAlphaComponent:0.055];
            [body addSubview:card];

            SDShelfSource *tile = [[SDShelfSource alloc] initWithFrame:NSMakeRect(0, 0, cardW, cardH)];
            tile.paths = @[path];
            tile.populated = YES;
            tile.onDropPaths = zone.onDropPaths;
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
        CGFloat gap = 10;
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
        bars.eCores = p[1].integerValue;
        NSMutableArray<NSNumber *> *nums = [NSMutableArray array];
        for (NSString *tok in [p[3] componentsSeparatedByString:@","]) {
            if (tok.length) [nums addObject:@(tok.doubleValue)];
        }
        bars.loads = nums;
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
    if ([p[0] isEqual:@"kv"] && p.count >= 3) {
        NSTextField *label = [NSTextField labelWithString:p[1]];
        label.frame = NSMakeRect(10, y + 5, MAX(70, width * 0.42), 18);
        label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
        label.textColor = NSColor.secondaryLabelColor;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        [body addSubview:label];
        NSTextField *val = [NSTextField labelWithString:p[2]];
        val.frame = NSMakeRect(width * 0.42, y + 5, MAX(80, width * 0.58 - 10), 18);
        val.alignment = NSTextAlignmentRight;
        val.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
        val.lineBreakMode = NSLineBreakByTruncatingTail;
        val.autoresizingMask = NSViewMinXMargin;
        [body addSubview:val];
        return YES;
    }
    if ([p[0] isEqual:@"info"]) {
        NSTextField *info = [NSTextField labelWithString:p[1]];
        info.frame = NSMakeRect(10, y + 6, MAX(80, width - 20), 18);
        info.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        info.textColor = NSColor.secondaryLabelColor;
        info.lineBreakMode = NSLineBreakByTruncatingTail;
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
        SDSparklineView *spark = [[SDSparklineView alloc] initWithFrame:NSMakeRect(10, y + 20, MAX(80, width - 20), 34)];
        spark.autoresizingMask = NSViewWidthSizable;
        spark.strokeColor = p.count >= 4 ? semanticColor(p[3]) : NSColor.systemBlueColor;
        NSMutableArray<NSNumber *> *nums = [NSMutableArray array];
        for (NSString *tok in [p[2] componentsSeparatedByString:@","]) {
            if (tok.length) [nums addObject:@(tok.doubleValue)];
        }
        spark.samples = nums;
        [body addSubview:spark];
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

        SDCardView *card = [[SDCardView alloc] initWithFrame:NSMakeRect(10, y + 4, MAX(120, width - 20), 60)];
        card.radius = 10;
        card.fillColor = [NSColor.labelColor colorWithAlphaComponent:0.045];
        card.autoresizingMask = NSViewWidthSizable;
        [body addSubview:card];
        CGFloat cw = NSWidth(card.bounds);

        NSImage *img = [NSRunningApplication runningApplicationWithProcessIdentifier:primaryPid].icon;
        if (!img) img = [NSImage imageWithSystemSymbolName:@"terminal" accessibilityDescription:nil];
        NSImageView *icon = [NSImageView imageViewWithImage:img];
        icon.frame = NSMakeRect(10, 28, 22, 22);
        [card addSubview:icon];

        NSString *subText = proj.length
            ? [NSString stringWithFormat:@"%@ · %lu PID%@", proj, (unsigned long)pids.count, pids.count > 1 ? @"s" : @""]
            : [NSString stringWithFormat:@"PID %@", pids.firstObject ?: @"?"];
        NSTextField *title = [NSTextField labelWithString:proc];
        title.frame = NSMakeRect(38, 32, MAX(60, cw - 150), 17);
        title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        title.lineBreakMode = NSLineBreakByTruncatingTail;
        title.toolTip = subText;
        title.autoresizingMask = NSViewWidthSizable;
        [card addSubview:title];

        NSTextField *sub = [NSTextField labelWithString:subText];
        sub.frame = NSMakeRect(38, 17, MAX(60, cw - 150), 14);
        sub.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightRegular];
        sub.textColor = NSColor.secondaryLabelColor;
        sub.lineBreakMode = NSLineBreakByTruncatingMiddle;
        sub.autoresizingMask = NSViewWidthSizable;
        [card addSubview:sub];

        // Port chips along bottom left: click any chip to open http://localhost:<port>.
        CGFloat chipX = 38;
        NSUInteger maxChips = MIN((NSUInteger)5, ports.count);
        for (NSUInteger i = 0; i < maxChips; i++) {
            NSString *ps = ports[i];
            NSButton *chip = [NSButton buttonWithTitle:[NSString stringWithFormat:@":%@", ps] target:target action:action];
            chip.identifier = [NSString stringWithFormat:@"openPort\t%@\t0", ps];
            chip.bezelStyle = NSBezelStyleInline;
            chip.controlSize = NSControlSizeSmall;
            chip.font = [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightMedium];
            chip.toolTip = [NSString stringWithFormat:@"Open http://localhost:%@", ps];
            [chip sizeToFit];
            CGFloat bw = NSWidth(chip.frame);
            if (chipX + bw > cw - 10) break;
            [chip setFrameOrigin:NSMakePoint(chipX, 2)];
            [card addSubview:chip];
            chipX += bw + 4;
        }
        if (ports.count > maxChips && chipX + 32 <= cw - 10) {
            NSTextField *more = [NSTextField labelWithString:[NSString stringWithFormat:@"+%lu", (unsigned long)(ports.count - maxChips)]];
            more.font = [NSFont systemFontOfSize:10 weight:NSFontWeightMedium];
            more.textColor = NSColor.secondaryLabelColor;
            more.frame = NSMakeRect(chipX + 2, 4, 30, 13);
            [card addSubview:more];
        }

        NSMutableArray<NSString *> *keys = [NSMutableArray array];
        for (NSString *ps in ports) [keys addObject:[NSString stringWithFormat:@"%@:%@", proc, ps]];
        NSButton *hideBtn = [NSButton buttonWithTitle:isHiddenRow ? @"Show" : @"Hide" target:target action:action];
        hideBtn.identifier = [NSString stringWithFormat:@"%@\t%@\t0", isHiddenRow ? @"unhidePortGroup" : @"hidePortGroup", [keys componentsJoinedByString:@","]];
        hideBtn.bezelStyle = NSBezelStylePush;
        hideBtn.controlSize = NSControlSizeSmall;
        [hideBtn sizeToFit];

        NSButton *killBtn = [NSButton buttonWithTitle:@"Stop" target:target action:action];
        killBtn.identifier = [NSString stringWithFormat:@"killPort\t%d\t0", primaryPid];
        killBtn.bezelStyle = NSBezelStylePush;
        killBtn.controlSize = NSControlSizeSmall;
        killBtn.contentTintColor = NSColor.systemRedColor;
        [killBtn sizeToFit];

        CGFloat killX = cw - 10 - NSWidth(killBtn.frame);
        [killBtn setFrameOrigin:NSMakePoint(killX, 28)];
        killBtn.autoresizingMask = NSViewMinXMargin;
        [hideBtn setFrameOrigin:NSMakePoint(killX - 6 - NSWidth(hideBtn.frame), 28)];
        hideBtn.autoresizingMask = NSViewMinXMargin;
        [card addSubview:hideBtn];
        [card addSubview:killBtn];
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
        card.radius = 12;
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
