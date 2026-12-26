#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdio.h>

static CGColorSpaceRef sRGB(void) {
    static CGColorSpaceRef cs = NULL;
    if (!cs) cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    return cs;
}

static CGColorRef rgba(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    CGFloat comps[4] = {r / 255.0, g / 255.0, b / 255.0, a};
    return CGColorCreate(sRGB(), comps);
}

static CGColorRef hexColor(uint32_t hex, CGFloat a) {
    return rgba((hex >> 16) & 0xFF, (hex >> 8) & 0xFF, hex & 0xFF, a);
}

// Exact Apple macOS continuous corner squircle (G2 cubic Bezier)
static CGPathRef createAppleSquirclePath(CGRect rect) {
    CGFloat w = rect.size.width, h = rect.size.height;
    CGFloat x = rect.origin.x, y = rect.origin.y;
    CGFloat r = MIN(w, h) * 0.2237;
    CGFloat d = r * 1.528665;
    CGFloat c1 = r * 1.088493, c2 = r * 0.868407, c3 = r * 0.669934;
    CGFloat c4 = r * 0.372824, c5 = r * 0.169060, c6 = r * 0.074911;

    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, x + w - d, y + h);
    CGPathAddCurveToPoint(p, NULL, x + w - c1, y + h, x + w - c2, y + h, x + w - c3, y + h - c6);
    CGPathAddCurveToPoint(p, NULL, x + w - c4, y + h - c5, x + w - c5, y + h - c4, x + w - c6, y + h - c3);
    CGPathAddCurveToPoint(p, NULL, x + w, y + h - c2, x + w, y + h - c1, x + w, y + h - d);
    CGPathAddLineToPoint(p, NULL, x + w, y + d);
    CGPathAddCurveToPoint(p, NULL, x + w, y + c1, x + w, y + c2, x + w - c6, y + c3);
    CGPathAddCurveToPoint(p, NULL, x + w - c5, y + c4, x + w - c4, y + c5, x + w - c3, y + c6);
    CGPathAddCurveToPoint(p, NULL, x + w - c2, y, x + w - c1, y, x + w - d, y);
    CGPathAddLineToPoint(p, NULL, x + d, y);
    CGPathAddCurveToPoint(p, NULL, x + c1, y, x + c2, y, x + c3, y + c6);
    CGPathAddCurveToPoint(p, NULL, x + c4, y + c5, x + c5, y + c4, x + c6, y + c3);
    CGPathAddCurveToPoint(p, NULL, x, y + c2, x, y + c1, x, y + d);
    CGPathAddLineToPoint(p, NULL, x, y + h - d);
    CGPathAddCurveToPoint(p, NULL, x, y + h - c1, x, y + h - c2, x + c6, y + h - c3);
    CGPathAddCurveToPoint(p, NULL, x + c5, y + h - c4, x + c4, y + h - c5, x + c3, y + h - c6);
    CGPathAddCurveToPoint(p, NULL, x + c2, y + h, x + c1, y + h, x + d, y + h);
    CGPathCloseSubpath(p);
    return p;
}

static void fillLinearGradient(CGContextRef ctx, CGPoint start, CGPoint end,
                               NSArray<NSNumber *> *hexColors, NSArray<NSNumber *> *locs) {
    NSMutableArray *colors = [NSMutableArray arrayWithCapacity:hexColors.count];
    CGFloat *locations = calloc(locs.count, sizeof(CGFloat));
    for (NSUInteger i = 0; i < hexColors.count; i++) {
        CGColorRef c = hexColor(hexColors[i].unsignedIntValue, 1.0);
        [colors addObject:(__bridge id)c];
        CGColorRelease(c);
        locations[i] = locs[i].doubleValue;
    }
    CGGradientRef grad = CGGradientCreateWithColors(sRGB(), (__bridge CFArrayRef)colors, locations);
    CGContextDrawLinearGradient(ctx, grad, start, end,
                                kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(grad);
    free(locations);
}

static void drawHardwareKnob(CGContextRef ctx, CGPoint p, CGFloat r, CGFloat tickAngle,
                             uint32_t bodyHex, uint32_t tickHex, BOOL drawTick) {
    CGContextSaveGState(ctx);
    CGColorRef body = hexColor(bodyHex, 1.0);
    CGContextSetFillColorWithColor(ctx, body);
    CGContextFillEllipseInRect(ctx, CGRectMake(p.x - r, p.y - r, r * 2, r * 2));
    CGColorRelease(body);

    if (drawTick) {
        CGContextTranslateCTM(ctx, p.x, p.y);
        CGContextRotateCTM(ctx, tickAngle);
        CGFloat tw = r * 0.22;
        CGFloat th = r * 0.72;
        CGPathRef tick = CGPathCreateWithRoundedRect(CGRectMake(-tw * 0.5, -th * 0.5, tw, th), tw * 0.5, tw * 0.5, NULL);
        CGColorRef tc = hexColor(tickHex, 1.0);
        CGContextAddPath(ctx, tick);
        CGContextSetFillColorWithColor(ctx, tc);
        CGContextFillPath(ctx);
        CGColorRelease(tc);
        CGPathRelease(tick);
    }
    CGContextRestoreGState(ctx);
}

static void drawRotaryIcon(CGContextRef ctx, int pxSize, BOOL dark) {
    CGFloat scale = (CGFloat)pxSize / 1024.0;
    CGContextSaveGState(ctx);
    CGContextScaleCTM(ctx, scale, scale);

    // Official macOS HIG icon grid: 824x824 continuous squircle centered in 1024x1024 transparent canvas
    CGRect tile = CGRectMake(100, 100, 824, 824);
    CGPathRef sq = createAppleSquirclePath(tile);
    CGContextAddPath(ctx, sq);
    CGContextClip(ctx);

    NSArray<NSNumber *> *bgHex = dark ? @[@(0x1A1B22), @(0x101116)] : @[@(0xF6F5F0), @(0xE6E4DC)];
    uint32_t trackHex = dark ? 0x252731 : 0xDAD7CE;
    NSArray<NSNumber *> *outerHex = dark ? @[@(0x28C4B6), @(0x2B6BF3)] : @[@(0x3B7BFF), @(0x1C4ED8)];
    NSArray<NSNumber *> *innerHex = dark ? @[@(0xFFB338), @(0xF2522E)] : @[@(0xFF8A2B), @(0xEA4322)];
    uint32_t knobHex = dark ? 0xF5F6FA : 0x18191E;
    uint32_t tickHex = dark ? 0x181920 : 0xF6F5F0;
    uint32_t coreHex = dark ? 0xF5F6FA : 0x18191E;

    fillLinearGradient(ctx,
                       CGPointMake(CGRectGetMidX(tile), CGRectGetMaxY(tile)),
                       CGPointMake(CGRectGetMidX(tile), CGRectGetMinY(tile)),
                       bgHex, @[@0.0, @1.0]);

    CGPoint c = CGPointMake(CGRectGetMidX(tile), CGRectGetMidY(tile));
    CGFloat trackW = 78.0;
    CGFloat rOuter = 238.0;
    CGFloat rInner = 130.0;

    CGColorRef trackCol = hexColor(trackHex, 1.0);
    CGContextSetStrokeColorWithColor(ctx, trackCol);
    CGContextSetLineWidth(ctx, trackW);
    CGContextAddArc(ctx, c.x, c.y, rOuter, 0, M_PI * 2, 0);
    CGContextStrokePath(ctx);
    CGContextAddArc(ctx, c.x, c.y, rInner, 0, M_PI * 2, 0);
    CGContextStrokePath(ctx);
    CGColorRelease(trackCol);

    CGFloat a1Start = M_PI_2;
    CGFloat a1End = a1Start - 2.0 * M_PI * 0.64;
    CGContextSaveGState(ctx);
    CGMutablePathRef arc1 = CGPathCreateMutable();
    CGPathAddArc(arc1, NULL, c.x, c.y, rOuter, a1Start, a1End, true);
    CGPathRef stroked1 = CGPathCreateCopyByStrokingPath(arc1, NULL, trackW, kCGLineCapRound, kCGLineJoinRound, 4.0);
    CGContextAddPath(ctx, stroked1);
    CGContextClip(ctx);
    fillLinearGradient(ctx,
                       CGPointMake(c.x + rOuter, c.y + rOuter),
                       CGPointMake(c.x - rOuter, c.y - rOuter),
                       outerHex, @[@0.0, @1.0]);
    CGPathRelease(stroked1);
    CGPathRelease(arc1);
    CGContextRestoreGState(ctx);

    CGFloat a2Start = M_PI_2;
    CGFloat a2End = a2Start - 2.0 * M_PI * 0.42;
    CGContextSaveGState(ctx);
    CGMutablePathRef arc2 = CGPathCreateMutable();
    CGPathAddArc(arc2, NULL, c.x, c.y, rInner, a2Start, a2End, true);
    CGPathRef stroked2 = CGPathCreateCopyByStrokingPath(arc2, NULL, trackW, kCGLineCapRound, kCGLineJoinRound, 4.0);
    CGContextAddPath(ctx, stroked2);
    CGContextClip(ctx);
    fillLinearGradient(ctx,
                       CGPointMake(c.x, c.y + rInner),
                       CGPointMake(c.x + rInner, c.y - rInner),
                       innerHex, @[@0.0, @1.0]);
    CGPathRelease(stroked2);
    CGPathRelease(arc2);
    CGContextRestoreGState(ctx);

    BOOL drawTick = pxSize >= 64;
    CGFloat knobR = 32.0;
    CGPoint k1 = CGPointMake(c.x + rOuter * cos(a1End), c.y + rOuter * sin(a1End));
    CGPoint k2 = CGPointMake(c.x + rInner * cos(a2End), c.y + rInner * sin(a2End));
    drawHardwareKnob(ctx, k1, knobR, a1End + M_PI_2, knobHex, tickHex, drawTick);
    drawHardwareKnob(ctx, k2, knobR, a2End + M_PI_2, knobHex, tickHex, drawTick);

    CGFloat coreR = 44.0;
    CGColorRef coreCol = hexColor(coreHex, 1.0);
    CGContextSetFillColorWithColor(ctx, coreCol);
    CGContextFillEllipseInRect(ctx, CGRectMake(c.x - coreR, c.y - coreR, coreR * 2, coreR * 2));
    CGColorRelease(coreCol);

    // Subtle crisp inner rim hairline so both Light and Dark tiles separate cleanly
    CGFloat rimW = MAX(2.0, 1.0 / scale);
    CGPathRef rimPath = createAppleSquirclePath(CGRectInset(tile, rimW * 0.5, rimW * 0.5));
    CGColorRef rimCol = dark ? rgba(255, 255, 255, 0.12) : rgba(0, 0, 0, 0.08);
    CGContextAddPath(ctx, rimPath);
    CGContextSetStrokeColorWithColor(ctx, rimCol);
    CGContextSetLineWidth(ctx, rimW);
    CGContextStrokePath(ctx);
    CGColorRelease(rimCol);
    CGPathRelease(rimPath);
    CGPathRelease(sq);

    CGContextRestoreGState(ctx);
}

static BOOL writeIconPNG(NSString *path, int pxSize, BOOL dark) {
    CGContextRef ctx = CGBitmapContextCreate(NULL, pxSize, pxSize, 8, pxSize * 4, sRGB(),
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    if (!ctx) return NO;
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    drawRotaryIcon(ctx, pxSize, dark);
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!img) return NO;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
    CGImageRelease(img);
    NSData *data = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return [data writeToFile:path atomically:YES];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2) {
            fprintf(stderr, "usage: gen-icon <out-xcassets-dir>\n");
            return 2;
        }
        NSString *root = [NSString stringWithUTF8String:argv[1]];
        NSString *setDir = [root stringByAppendingPathComponent:@"AppIcon.appiconset"];
        NSFileManager *fm = NSFileManager.defaultManager;
        NSError *err = nil;
        if (![fm createDirectoryAtPath:setDir withIntermediateDirectories:YES attributes:nil error:&err]) {
            fprintf(stderr, "mkdir failed: %s\n", err.localizedDescription.UTF8String);
            return 1;
        }

        // Write root Contents.json for xcassets
        NSString *rootJSON = @"{\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n";
        [rootJSON writeToFile:[root stringByAppendingPathComponent:@"Contents.json"] atomically:YES encoding:NSUTF8StringEncoding error:nil];

        int pts[] = {16, 32, 128, 256, 512};
        NSMutableArray *entries = [NSMutableArray array];
        for (size_t i = 0; i < sizeof(pts) / sizeof(*pts); i++) {
            int pt = pts[i];
            for (int scale = 1; scale <= 2; scale++) {
                int px = pt * scale;
                NSString *sizeStr = [NSString stringWithFormat:@"%dx%d", pt, pt];
                NSString *scaleStr = [NSString stringWithFormat:@"%dx", scale];

                // Light / Any appearance (F1 Rotary Ceramic)
                NSString *lightName = [NSString stringWithFormat:@"icon_light_%d_%dx.png", pt, scale];
                if (!writeIconPNG([setDir stringByAppendingPathComponent:lightName], px, NO)) return 1;
                [entries addObject:@{
                    @"filename": lightName,
                    @"idiom": @"mac",
                    @"scale": scaleStr,
                    @"size": sizeStr,
                }];

                // Dark appearance (F4 Rotary Black)
                NSString *darkName = [NSString stringWithFormat:@"icon_dark_%d_%dx.png", pt, scale];
                if (!writeIconPNG([setDir stringByAppendingPathComponent:darkName], px, YES)) return 1;
                [entries addObject:@{
                    @"appearances": @[@{@"appearance": @"luminosity", @"value": @"dark"}],
                    @"filename": darkName,
                    @"idiom": @"mac",
                    @"scale": scaleStr,
                    @"size": sizeStr,
                }];
            }
        }

        NSDictionary *manifest = @{
            @"images": entries,
            @"info": @{@"author": @"xcode", @"version": @1},
        };
        NSData *json = [NSJSONSerialization dataWithJSONObject:manifest options:NSJSONWritingPrettyPrinted error:&err];
        if (!json || ![json writeToFile:[setDir stringByAppendingPathComponent:@"Contents.json"] atomically:YES]) {
            fprintf(stderr, "manifest write failed\n");
            return 1;
        }
        return 0;
    }
}
