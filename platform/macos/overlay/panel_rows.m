#import "menu_internal.h"

@interface SDSparklineView : NSView
@property(nonatomic, copy) NSArray<NSNumber *> *samples;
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
    NSBezierPath *path = [NSBezierPath bezierPath];
    path.lineWidth = 1.5;
    for (NSUInteger i = 0; i < pts.count; i++) {
        CGFloat x = (CGFloat)i / (CGFloat)(pts.count - 1) * (w - 4) + 2;
        CGFloat y = (CGFloat)(MAX(0.0, pts[i].doubleValue) / maxV) * (h - 6) + 3;
        if (i == 0) [path moveToPoint:NSMakePoint(x, y)];
        else [path lineToPoint:NSMakePoint(x, y)];
    }
    [NSColor.controlAccentColor setStroke];
    [path stroke];
}
@end

BOOL sd_ui_add_dynamic_row(NSView *body, NSArray<NSString *> *p, CGFloat y, CGFloat width, id target, SEL action) {
    if ([p[0] isEqual:@"info"]) {
        NSTextField *info = [NSTextField labelWithString:p[1]];
        info.frame = NSMakeRect(10, y + 19, MAX(80, width - 20), 20);
        info.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        info.textColor = NSColor.secondaryLabelColor;
        info.lineBreakMode = NSLineBreakByTruncatingTail;
        info.autoresizingMask = NSViewWidthSizable;
        [body addSubview:info];
        return YES;
    }
    if ([p[0] isEqual:@"metric"]) {
        NSTextField *label = [NSTextField labelWithString:p[1]];
        label.frame = NSMakeRect(10, y + 26, MAX(80, width * 0.45), 18);
        label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        [body addSubview:label];
        NSTextField *val = [NSTextField labelWithString:p[2]];
        val.frame = NSMakeRect(width * 0.45, y + 26, MAX(80, width * 0.55 - 10), 18);
        val.alignment = NSTextAlignmentRight;
        val.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
        val.textColor = NSColor.secondaryLabelColor;
        val.autoresizingMask = NSViewMinXMargin;
        [body addSubview:val];
        NSProgressIndicator *bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(10, y + 10, MAX(60, width - 20), 8)];
        bar.indeterminate = NO;
        bar.minValue = 0;
        bar.maxValue = 100;
        bar.doubleValue = MAX(0.0, MIN(100.0, p[3].doubleValue));
        bar.autoresizingMask = NSViewWidthSizable;
        [body addSubview:bar];
        return YES;
    }
    if ([p[0] isEqual:@"spark"]) {
        NSTextField *label = [NSTextField labelWithString:p[1]];
        label.frame = NSMakeRect(10, y + 36, MAX(80, width - 20), 16);
        label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        label.textColor = NSColor.secondaryLabelColor;
        [body addSubview:label];
        SDSparklineView *spark = [[SDSparklineView alloc] initWithFrame:NSMakeRect(10, y + 6, MAX(80, width - 20), 28)];
        spark.autoresizingMask = NSViewWidthSizable;
        NSMutableArray<NSNumber *> *nums = [NSMutableArray array];
        for (NSString *tok in [p[2] componentsSeparatedByString:@","]) {
            if (tok.length) [nums addObject:@(tok.doubleValue)];
        }
        spark.samples = nums;
        [body addSubview:spark];
        return YES;
    }
    if ([p[0] isEqual:@"perm"]) {
        NSTextField *label = [NSTextField labelWithString:p[4]];
        label.frame = NSMakeRect(10, y + 19, MAX(80, width - 260), 20);
        label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        label.autoresizingMask = NSViewWidthSizable;
        [body addSubview:label];
        NSTextField *st = [NSTextField labelWithString:p[2]];
        st.frame = NSMakeRect(width - 245, y + 20, 88, 18);
        st.alignment = NSTextAlignmentRight;
        st.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
        st.textColor = p[3].boolValue ? NSColor.systemGreenColor : NSColor.secondaryLabelColor;
        st.autoresizingMask = NSViewMinXMargin;
        [body addSubview:st];
        NSButton *openBtn = [NSButton buttonWithTitle:@"Open System Settings" target:target action:action];
        openBtn.identifier = [NSString stringWithFormat:@"openPermission\t%@\t0", p[1]];
        openBtn.bezelStyle = NSBezelStylePush;
        openBtn.controlSize = NSControlSizeSmall;
        [openBtn sizeToFit];
        [openBtn setFrameOrigin:NSMakePoint(width - 10 - NSWidth(openBtn.frame), y + round((58 - NSHeight(openBtn.frame)) / 2))];
        openBtn.autoresizingMask = NSViewMinXMargin;
        [body addSubview:openBtn];
        return YES;
    }
    return NO;
}
