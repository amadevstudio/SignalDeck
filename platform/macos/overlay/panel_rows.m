#import "menu_internal.h"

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
    lbl.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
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

CGFloat sd_ui_dynamic_row_height(NSArray<NSString *> *p) {
    if ([p[0] isEqual:@"tiles"]) return 70;
    if ([p[0] isEqual:@"togglegrid"]) return 88;
    if ([p[0] isEqual:@"shelfdrop"]) {
        NSUInteger cnt = shelfPaths().count;
        return 116 + (cnt > 0 ? (cnt * 44 + 40) : 0);
    }
    if ([p[0] isEqual:@"cores"]) return 54;
    if ([p[0] isEqual:@"spark"]) return 60;
    if ([p[0] isEqual:@"pillbar"]) return 38;
    if ([p[0] isEqual:@"kvbadge"]) return 34;
    if ([p[0] isEqual:@"kv"]) return 28;
    if ([p[0] isEqual:@"info"]) return 32;
    if ([p[0] isEqual:@"metric"]) return 48;
    if ([p[0] isEqual:@"port"]) return 48;
    if ([p[0] isEqual:@"hiddenPortsToggle"]) return 36;
    if ([p[0] isEqual:@"perm"]) return 96;
    return 0;
}

BOOL sd_ui_add_dynamic_row(NSView *body, NSArray<NSString *> *p, CGFloat y, CGFloat width, id target, SEL action) {
    if ([p[0] isEqual:@"togglegrid"] && p.count >= 9) {
        CGFloat gap = 10;
        CGFloat tileW = floor((width - 20 - gap) / 2.0);
        for (NSInteger i = 0; i < 2; i++) {
            NSInteger base = 1 + i * 4;
            NSString *title = p[base];
            NSString *sym = p[base + 1];
            BOOL on = p[base + 2].boolValue;
            NSString *op = p[base + 3];
            if ([op isEqual:@"appearanceToggle"]) {
                on = [[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
            }
            SDCardView *card = [[SDCardView alloc] initWithFrame:NSMakeRect(10 + i * (tileW + gap), y + 6, tileW, 74)];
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
        SDShelfDropView *zone = [[SDShelfDropView alloc] initWithFrame:NSMakeRect(10, y + 6, MAX(120, width - 20), 96)];
        zone.autoresizingMask = NSViewWidthSizable;
        __weak id weakTarget = target;
        zone.onDropPaths = ^(NSArray<NSString *> *newPaths) {
            NSMutableArray<NSString *> *store = shelfPaths();
            for (NSString *path in newPaths) {
                if (![store containsObject:path]) [store addObject:path];
            }
            saveShelfPaths(store);
            NSString *snap = sd_ui_snapshot();
            if (snap && weakTarget) [(SDPanel *)weakTarget render:snap];
        };
        NSImageView *trayIcon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"tray.and.arrow.down" accessibilityDescription:nil]];
        trayIcon.frame = NSMakeRect(NSMidX(zone.bounds) - 14, 52, 28, 28);
        trayIcon.contentTintColor = NSColor.secondaryLabelColor;
        trayIcon.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin;
        [zone addSubview:trayIcon];
        NSTextField *hint = [NSTextField labelWithString:@"Drop files here to stage them temporarily"];
        hint.frame = NSMakeRect(12, 22, NSWidth(zone.bounds) - 24, 18);
        hint.alignment = NSTextAlignmentCenter;
        hint.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        hint.textColor = NSColor.secondaryLabelColor;
        hint.autoresizingMask = NSViewWidthSizable;
        [zone addSubview:hint];
        [body addSubview:zone];

        CGFloat itemY = y + 114;
        for (NSString *path in paths) {
            NSImage *ficon = [NSWorkspace.sharedWorkspace iconForFile:path];
            NSImageView *iv = [NSImageView imageViewWithImage:ficon];
            iv.frame = NSMakeRect(12, itemY + 8, 26, 26);
            [body addSubview:iv];
            NSTextField *name = [NSTextField labelWithString:path.lastPathComponent];
            name.frame = NSMakeRect(46, itemY + 12, MAX(80, width - 160), 18);
            name.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
            name.lineBreakMode = NSLineBreakByTruncatingMiddle;
            name.autoresizingMask = NSViewWidthSizable;
            [body addSubview:name];
            NSButton *openBtn = [NSButton buttonWithTitle:@"Open" target:target action:action];
            openBtn.identifier = [NSString stringWithFormat:@"shelfOpen\t%@\t0", path];
            openBtn.bezelStyle = NSBezelStylePush;
            openBtn.controlSize = NSControlSizeSmall;
            [openBtn sizeToFit];
            NSButton *rmBtn = [NSButton buttonWithTitle:@"×" target:target action:action];
            rmBtn.identifier = [NSString stringWithFormat:@"shelfRemove\t%@\t0", path];
            rmBtn.bezelStyle = NSBezelStylePush;
            rmBtn.controlSize = NSControlSizeSmall;
            [rmBtn sizeToFit];
            CGFloat rmX = width - 10 - NSWidth(rmBtn.frame);
            [rmBtn setFrameOrigin:NSMakePoint(rmX, itemY + round((42 - NSHeight(rmBtn.frame)) / 2))];
            rmBtn.autoresizingMask = NSViewMinXMargin;
            [openBtn setFrameOrigin:NSMakePoint(rmX - 6 - NSWidth(openBtn.frame), itemY + round((42 - NSHeight(openBtn.frame)) / 2))];
            openBtn.autoresizingMask = NSViewMinXMargin;
            [body addSubview:openBtn];
            [body addSubview:rmBtn];
            itemY += 44;
        }
        if (paths.count > 0) {
            NSButton *clearBtn = [NSButton buttonWithTitle:@"Clear shelf" target:target action:action];
            clearBtn.identifier = @"shelfClear\t0\t0";
            clearBtn.bezelStyle = NSBezelStylePush;
            clearBtn.controlSize = NSControlSizeSmall;
            [clearBtn sizeToFit];
            [clearBtn setFrameOrigin:NSMakePoint(width - 10 - NSWidth(clearBtn.frame), itemY + 6)];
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
        bt.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
        bt.textColor = bc;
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
        label.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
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
        sub.frame = NSMakeRect(44, y + 25, MAX(80, width - 190), 14);
        sub.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        sub.textColor = NSColor.secondaryLabelColor;
        sub.lineBreakMode = NSLineBreakByTruncatingTail;
        sub.autoresizingMask = NSViewWidthSizable;
        [body addSubview:sub];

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
        [hideBtn setFrameOrigin:NSMakePoint(killX - 6 - NSWidth(hideBtn.frame), y + round((48 - NSHeight(hideBtn.frame)) / 2))];
        hideBtn.autoresizingMask = NSViewMinXMargin;
        [body addSubview:hideBtn];
        [body addSubview:killBtn];
        return YES;
    }
    if ([p[0] isEqual:@"perm"] && p.count >= 5) {
        int permId = p[1].intValue;
        BOOL granted = p[3].boolValue;
        NSString *sym = permId == 0 ? @"waveform" : (permId == 1 ? @"video" : (permId == 2 ? @"hand.raised" : @"rectangle.dashed.badge.record"));
        NSString *why = permId == 0
            ? @"Needed only for per-app volume sliders. macOS asks automatically when you adjust an app below 100%."
            : (permId == 1
                ? @"Needed to show your live camera preview. Click Request Access, then allow SignalDeck."
                : (permId == 2
                    ? @"Needed to detect Dock icon hovers. Click Request Access and toggle SignalDeck ON in Accessibility."
                    : @"Needed to capture window thumbnails in Dock Preview. Toggle SignalDeck ON in Screen Recording."));
        NSColor *bc = granted ? NSColor.systemGreenColor : (permId == 0 ? NSColor.systemBlueColor : NSColor.systemOrangeColor);

        SDCardView *card = [[SDCardView alloc] initWithFrame:NSMakeRect(10, y + 4, MAX(120, width - 20), 86)];
        card.radius = 12;
        card.fillColor = granted ? [NSColor.systemGreenColor colorWithAlphaComponent:0.08] : [NSColor.labelColor colorWithAlphaComponent:0.05];
        card.autoresizingMask = NSViewWidthSizable;

        NSImageView *icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil]];
        icon.frame = NSMakeRect(12, 12, 20, 20);
        icon.contentTintColor = bc;
        [card addSubview:icon];

        NSTextField *label = [NSTextField labelWithString:p[4]];
        label.frame = NSMakeRect(38, 12, MAX(80, NSWidth(card.bounds) - 160), 19);
        label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        [card addSubview:label];

        SDCardView *pill = [[SDCardView alloc] initWithFrame:NSMakeRect(NSWidth(card.bounds) - 112, 12, 100, 20)];
        pill.radius = 10;
        pill.fillColor = [bc colorWithAlphaComponent:0.16];
        pill.autoresizingMask = NSViewMinXMargin;
        NSTextField *st = [NSTextField labelWithString:[@"● " stringByAppendingString:p[2]]];
        st.frame = NSMakeRect(0, 2, 100, 15);
        st.alignment = NSTextAlignmentCenter;
        st.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold];
        st.textColor = bc;
        [pill addSubview:st];
        [card addSubview:pill];

        NSTextField *desc = [NSTextField wrappingLabelWithString:why];
        desc.frame = NSMakeRect(12, 34, MAX(80, NSWidth(card.bounds) - 24), 24);
        desc.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        desc.textColor = NSColor.secondaryLabelColor;
        desc.maximumNumberOfLines = 2;
        desc.lineBreakMode = NSLineBreakByTruncatingTail;
        desc.autoresizingMask = NSViewWidthSizable;
        [card addSubview:desc];

        CGFloat rightX = NSWidth(card.bounds) - 10;
        NSButton *openBtn = [NSButton buttonWithTitle:@"Open System Settings" target:target action:action];
        openBtn.identifier = [NSString stringWithFormat:@"openPermission\t%@\t0", p[1]];
        openBtn.bezelStyle = NSBezelStylePush;
        openBtn.controlSize = NSControlSizeSmall;
        [openBtn sizeToFit];
        rightX -= NSWidth(openBtn.frame);
        [openBtn setFrameOrigin:NSMakePoint(rightX, 58)];
        openBtn.autoresizingMask = NSViewMinXMargin;
        [card addSubview:openBtn];

        if (!granted && permId != 0) {
            NSButton *reqBtn = [NSButton buttonWithTitle:@"Request Access" target:target action:action];
            reqBtn.identifier = [NSString stringWithFormat:@"requestPermission\t%@\t0", p[1]];
            reqBtn.bezelStyle = NSBezelStylePush;
            reqBtn.controlSize = NSControlSizeSmall;
            reqBtn.keyEquivalent = @"";
            [reqBtn sizeToFit];
            [reqBtn setFrameOrigin:NSMakePoint(rightX - 8 - NSWidth(reqBtn.frame), 58)];
            reqBtn.autoresizingMask = NSViewMinXMargin;
            [card addSubview:reqBtn];
        }
        [body addSubview:card];
        return YES;
    }
    return NO;
}
