#import "menubar_folders_internal.h"
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <sys/sysctl.h>

@implementation SDMenuBarAppInfo
@end

static NSArray *extras_items_for_pid(pid_t pid) {
    if (pid <= 0 || !AXIsProcessTrusted()) return @[];
    AXUIElementRef ax = AXUIElementCreateApplication(pid);
    if (!ax) return @[];
    AXUIElementSetMessagingTimeout(ax, 0.2f);
    CFTypeRef eb = NULL;
    NSMutableArray *result = [NSMutableArray new];
    if (AXUIElementCopyAttributeValue(ax, CFSTR("AXExtrasMenuBar"), &eb) == kAXErrorSuccess && eb) {
        AXUIElementSetMessagingTimeout((AXUIElementRef)eb, 0.2f);
        CFTypeRef kids = NULL;
        if (AXUIElementCopyAttributeValue((AXUIElementRef)eb, kAXChildrenAttribute, &kids) == kAXErrorSuccess && kids) {
            for (id el in (__bridge NSArray *)kids) [result addObject:el];
            CFRelease(kids);
        }
        CFRelease(eb);
    }
    CFRelease(ax);
    return result;
}

NSUInteger sd_menubar_item_count(pid_t pid) {
    return extras_items_for_pid(pid).count;
}

NSArray<SDMenuBarAppInfo *> *sd_menubar_running_items(void) {
    if (!AXIsProcessTrusted()) return @[];
    NSMutableArray *out = [NSMutableArray new];
    NSSet *skip = [NSSet setWithArray:@[@"com.apple.MenuBarAgent", @"com.apple.TextInputMenuAgent", @"com.apple.controlcenter"]];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        NSString *bid = app.bundleIdentifier;
        if (!bid.length || [skip containsObject:bid]) continue;
        NSArray *items = extras_items_for_pid(app.processIdentifier);
        if (!items.count) continue;
        SDMenuBarAppInfo *info = [SDMenuBarAppInfo new];
        info.bundleID = bid;
        info.name = app.localizedName ?: bid;
        info.appPath = app.bundleURL.path ?: @"";
        info.pid = app.processIdentifier;
        info.itemCount = items.count;
        [out addObject:info];
    }
    [out sortUsingComparator:^NSComparisonResult(SDMenuBarAppInfo *a, SDMenuBarAppInfo *b) {
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
    return out;
}

BOOL sd_menubar_open_item(NSString *bundleID, pid_t preferredPID) {
    NSRunningApplication *target = nil;
    if (preferredPID > 0) target = [NSRunningApplication runningApplicationWithProcessIdentifier:preferredPID];
    if (preferredPID > 0 && (!target || (bundleID.length && ![target.bundleIdentifier isEqual:bundleID]))) return NO;
    if (!target && bundleID.length) {
        for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
            if ([app.bundleIdentifier isEqual:bundleID]) { target = app; break; }
        }
    }
    if (!target) return NO;
    NSArray *items = extras_items_for_pid(target.processIdentifier);
    if (items.count) {
        AXUIElementRef item = (__bridge AXUIElementRef)items.firstObject;
        AXUIElementSetMessagingTimeout(item, 0.3f);
        if (AXUIElementPerformAction(item, kAXPressAction) == kAXErrorSuccess) return YES;
    }
    return [target activateWithOptions:0];
}

static BOOL readAXValue(AXUIElementRef item, CFStringRef key, AXValueType type, void *out) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(item,key,&value)!=kAXErrorSuccess || !value) return NO;
    BOOL ok = CFGetTypeID(value)==AXValueGetTypeID() && AXValueGetValue(value,type,out);
    CFRelease(value);
    return ok;
}

// Hidden extras can report stale positions now occupied by another service.
static BOOL visibleStatusFrame(AXUIElementRef item, CGRect *rect) {
    if (!readAXValue(item,kAXPositionAttribute,kAXValueTypeCGPoint,&rect->origin) ||
        !readAXValue(item,kAXSizeAttribute,kAXValueTypeCGSize,&rect->size) ||
        rect->size.width<8 || rect->size.width>120 || rect->size.height<10 || rect->size.height>44) return NO;
    AXUIElementRef system = AXUIElementCreateSystemWide(), hit = NULL;
    AXUIElementSetMessagingTimeout(system,0.15f);
    AXError err = AXUIElementCopyElementAtPosition(system,CGRectGetMidX(*rect),CGRectGetMidY(*rect),&hit);
    BOOL ok = err==kAXErrorSuccess && hit && CFEqual(hit,item);
    if (hit) CFRelease(hit);
    CFRelease(system);
    return ok;
}

NSArray<NSRunningApplication *> *sd_menubar_instances_for_bundle(NSString *bundleID) {
    if (!bundleID.length) return @[];
    NSMutableArray<NSRunningApplication *> *apps = [NSMutableArray new];
    for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID]) {
        if (!app.terminated) [apps addObject:app];
    }
    [apps sortUsingComparator:^NSComparisonResult(NSRunningApplication *a, NSRunningApplication *b) {
        if (a.processIdentifier < b.processIdentifier) return NSOrderedAscending;
        if (a.processIdentifier > b.processIdentifier) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    return apps;
}

static NSString *userDataDirNameForPID(pid_t pid) {
    if (pid <= 0) return nil;
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0 || size < sizeof(int) || size > 262144) return nil;
    char *buf = malloc(size);
    if (!buf) return nil;
    NSString *result = nil;
    if (sysctl(mib, 3, buf, &size, NULL, 0) == 0 && size > sizeof(int)) {
        int argc = 0;
        memcpy(&argc, buf, sizeof(int));
        size_t pos = sizeof(int);
        // Skip executable path + trailing NULs
        while (pos < size && buf[pos] != '\0') pos++;
        while (pos < size && buf[pos] == '\0') pos++;
        NSString *prev = nil;
        for (int i = 0; i < argc && pos < size; i++) {
            NSString *arg = [NSString stringWithUTF8String:buf + pos];
            pos += strlen(buf + pos) + 1;
            if (!arg) continue;
            if ([arg hasPrefix:@"--user-data-dir="]) {
                NSString *dir = [arg substringFromIndex:16];
                if (dir.length) { result = dir.lastPathComponent; break; }
            } else if ([prev isEqual:@"--user-data-dir"] && arg.length) {
                result = arg.lastPathComponent;
                break;
            }
            prev = arg;
        }
    }
    free(buf);
    return result;
}

NSString *sd_instance_label_for_pid(pid_t pid, NSString *baseName, NSUInteger index, NSUInteger total) {
    NSString *base = baseName.length ? baseName : @"App";
    if (total <= 1) return base;
    NSString *dirName = userDataDirNameForPID(pid);
    if (dirName.length) return dirName;
    if (index == 0) return base;
    return [NSString stringWithFormat:@"%@ #%lu", base, (unsigned long)(index + 1)];
}

NSImage *sd_bundle_tray_template_icon(NSString *appPath) {
    if (!appPath.length) return nil;
    NSString *res = [appPath stringByAppendingPathComponent:@"Contents/Resources"];
    for (NSString *file in @[@"TrayIconTemplate@3x.png", @"TrayIconTemplate@2x.png", @"TrayIconTemplate.png"]) {
        NSString *full = [res stringByAppendingPathComponent:file];
        if ([NSFileManager.defaultManager fileExistsAtPath:full]) {
            NSImage *img = [[NSImage alloc] initWithContentsOfFile:full];
            if (img) {
                img.template = YES;
                return img;
            }
        }
    }
    return nil;
}

id sd_mb_status_item_for_bundle_and_pid(NSString *bundleID, pid_t preferredPID, pid_t *outPID) {
    if (outPID) *outPID = 0;
    if (!bundleID.length) return nil;
    NSArray<NSRunningApplication *> *apps = sd_menubar_instances_for_bundle(bundleID);
    if (!apps.count) return nil;
    for (NSRunningApplication *app in apps) {
        if (preferredPID > 0 && app.processIdentifier != preferredPID) continue;
        NSArray *items = extras_items_for_pid(app.processIdentifier);
        if (items.count) {
            if (outPID) *outPID = app.processIdentifier;
            return items.firstObject;
        }
    }
    return nil;
}

static id singleStatusItem(NSString *bundleID) {
    return sd_mb_status_item_for_bundle_and_pid(bundleID, 0, NULL);
}

SDAXShowMenuResult sd_menubar_classify_show_menu_error(AXError err) {
    if (err == kAXErrorSuccess || err == kAXErrorCannotComplete) {
        // AXShowMenu can open a modal status menu and time out waiting for reply.
        return SDAXShowMenuResultTriggered;
    }
    if (err == kAXErrorActionUnsupported || err == kAXErrorNotImplemented) {
        return SDAXShowMenuResultFallbackClick;
    }
    return SDAXShowMenuResultFailed;
}

BOOL sd_menubar_show_menu_for_pid(NSString *bundleID, pid_t preferredPID) {
    id element = sd_mb_status_item_for_bundle_and_pid(bundleID, preferredPID, NULL);
    if (!element) return NO;
    AXUIElementRef item = (__bridge AXUIElementRef)element;
    AXUIElementSetMessagingTimeout(item,0.25f);
    AXError err = AXUIElementPerformAction(item,kAXShowMenuAction);
    SDAXShowMenuResult cls = sd_menubar_classify_show_menu_error(err);
    if (cls == SDAXShowMenuResultTriggered) return YES;
    if (cls != SDAXShowMenuResultFallbackClick) return NO;
    CGRect rect;
    if (!CGPreflightPostEventAccess() || !visibleStatusFrame(item,&rect)) return NO;
    CGEventRef cursor = CGEventCreate(NULL);
    CGPoint before = cursor ? CGEventGetLocation(cursor) : CGPointZero;
    BOOL hasBefore = (cursor != NULL);
    if (cursor) CFRelease(cursor);
    CGPoint point = CGPointMake(CGRectGetMidX(rect),CGRectGetMidY(rect));
    CGEventRef down = CGEventCreateMouseEvent(NULL,kCGEventRightMouseDown,point,kCGMouseButtonRight);
    CGEventRef up = CGEventCreateMouseEvent(NULL,kCGEventRightMouseUp,point,kCGMouseButtonRight);
    BOOL ready = down && up;
    if (ready) {
        CGEventSetFlags(down,0);
        CGEventSetFlags(up,0);
        CGEventPost(kCGHIDEventTap,down);
        CGEventPost(kCGHIDEventTap,up);
        if (hasBefore) CGWarpMouseCursorPosition(before);
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    return ready;
}

BOOL sd_menubar_show_menu(NSString *bundleID) {
    return sd_menubar_show_menu_for_pid(bundleID, 0);
}

// Extract a crisp, centered, background-free glyph from a menu bar capture.
// Monochrome icons become template NSImages so they adapt cleanly to both
// light and dark popups (and white menu bar folder plates) without black boxes.
// Captures whose foreground touches the left/right edge are rejected as clipped.
NSImage *sd_status_tile_from_image(CGImageRef sample, NSSize size, BOOL *clipped) {
    if (clipped) *clipped = NO;
    if (!sample) return nil;
    size_t pw = CGImageGetWidth(sample);
    size_t ph = CGImageGetHeight(sample);
    if (pw < 8 || ph < 8 || pw > 512 || ph > 256) return nil;

    uint8_t *buf = calloc(pw * ph * 4, 1);
    if (!buf) return nil;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, pw, ph, 8, pw * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(buf); return nil; }
    CGContextDrawImage(ctx, CGRectMake(0, 0, pw, ph), sample);
    CGContextRelease(ctx);

    // Estimate background color from the 4 corners (median/average of valid corners).
    double bgR = 0, bgG = 0, bgB = 0;
    size_t corners[4][2] = {{0, 0}, {pw - 1, 0}, {0, ph - 1}, {pw - 1, ph - 1}};
    for (int i = 0; i < 4; i++) {
        size_t idx = (corners[i][1] * pw + corners[i][0]) * 4;
        bgR += buf[idx];
        bgG += buf[idx + 1];
        bgB += buf[idx + 2];
    }
    bgR /= 4.0; bgG /= 4.0; bgB /= 4.0;

    // Find foreground bounding box, contrast histogram (for dimmed/appearsDisabled icons),
    // edge sharpness (to reject blurred menu bar wallpaper gradients), and saturation.
    size_t minX = pw, maxX = 0, minY = ph, maxY = 0;
    size_t fgCount = 0;
    size_t coloredCount = 0;
    size_t distHist[64] = {0};
    double maxNeighborDiff = 0.0;
    for (size_t y = 0; y < ph; y++) {
        for (size_t x = 0; x < pw; x++) {
            size_t idx = (y * pw + x) * 4;
            double r = buf[idx], g = buf[idx + 1], b = buf[idx + 2];
            double dr = r - bgR, dg = g - bgG, db = b - bgB;
            double dist = sqrt(dr * dr + dg * dg + db * db) / 441.67; // 0..1
            if (dist > 0.18) {
                if (x < minX) minX = x;
                if (x > maxX) maxX = x;
                if (y < minY) minY = y;
                if (y > maxY) maxY = y;
                fgCount++;
                size_t bin = (size_t)(dist * 63.0);
                if (bin > 63) bin = 63;
                distHist[bin]++;
                double mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b));
                if (mx - mn > 55.0) coloredCount++;
            }
            if (x + 1 < pw) {
                size_t ridx = idx + 4;
                double nd = sqrt(pow(r - buf[ridx], 2) + pow(g - buf[ridx + 1], 2) + pow(b - buf[ridx + 2], 2)) / 441.67;
                if (nd > maxNeighborDiff) maxNeighborDiff = nd;
            }
            if (y + 1 < ph) {
                size_t bidx = ((y + 1) * pw + x) * 4;
                double nd = sqrt(pow(r - buf[bidx], 2) + pow(g - buf[bidx + 1], 2) + pow(b - buf[bidx + 2], 2)) / 441.67;
                if (nd > maxNeighborDiff) maxNeighborDiff = nd;
            }
        }
    }
    if (fgCount < 4 || minX > maxX || minY > maxY || maxNeighborDiff < 0.10) {
        free(buf);
        return nil;
    }
    // 95th percentile contrast distinguishes full-bright glyphs (~0.70-1.0)
    // from dimmed/appearsDisabled states (e.g. Pause Flow mode ~0.22-0.45).
    double peakDist = 0.80;
    {
        size_t target = (fgCount * 95 + 99) / 100;
        size_t acc = 0;
        for (size_t b = 0; b < 64; b++) {
            acc += distHist[b];
            if (acc >= target) {
                peakDist = (double)(b + 1) / 64.0;
                break;
            }
        }
    }
    if (peakDist < 0.22) {
        free(buf);
        return nil;
    }
    // Reject horizontally clipped captures (e.g., AXPosition lagged behind layout).
    // Require multiple strong foreground pixels on the edge so a tight sunburst
    // glyph (like Claude) isn't falsely rejected for a faint anti-aliased pixel.
    size_t leftEdgeStrong = 0, rightEdgeStrong = 0;
    for (size_t y = 0; y < ph; y++) {
        size_t lIdx = (y * pw + 0) * 4;
        double dl = sqrt(pow(buf[lIdx] - bgR, 2) + pow(buf[lIdx + 1] - bgG, 2) + pow(buf[lIdx + 2] - bgB, 2)) / 441.67;
        if (dl > 0.35) leftEdgeStrong++;
        size_t rIdx = (y * pw + (pw - 1)) * 4;
        double dr = sqrt(pow(buf[rIdx] - bgR, 2) + pow(buf[rIdx + 1] - bgG, 2) + pow(buf[rIdx + 2] - bgB, 2)) / 441.67;
        if (dr > 0.35) rightEdgeStrong++;
    }
    if (leftEdgeStrong >= 4 || rightEdgeStrong >= 4) {
        if (clipped) *clipped = YES;
        free(buf);
        return nil;
    }

    BOOL isMono = (coloredCount * 10 < fgCount); // <10% colored pixels -> template glyph
    double monoHi = MAX(0.20, peakDist);
    double monoLo = MIN(0.08, monoHi * 0.25);
    double monoSpan = MAX(0.12, monoHi - monoLo);
    double dimScale = (peakDist >= 0.58) ? 1.0 : MAX(0.36, MIN(1.0, peakDist / 0.65));
    size_t bw = maxX - minX + 1;
    size_t bh = maxY - minY + 1;

    uint8_t *out = calloc(bw * bh * 4, 1);
    if (!out) { free(buf); return nil; }
    for (size_t y = 0; y < bh; y++) {
        for (size_t x = 0; x < bw; x++) {
            size_t sidx = ((minY + y) * pw + (minX + x)) * 4;
            size_t didx = (y * bw + x) * 4;
            double r = buf[sidx], g = buf[sidx + 1], b = buf[sidx + 2];
            double dr = r - bgR, dg = g - bgG, db = b - bgB;
            double dist = sqrt(dr * dr + dg * dg + db * db) / 441.67;
            double alpha = isMono ? ((dist - monoLo) / monoSpan) : ((dist - 0.08) / 0.72);
            if (alpha < 0.0) alpha = 0.0;
            if (alpha > 1.0) alpha = 1.0;
            // Gentle smoothstep to remove jagged threshold edges at Retina scale.
            alpha = alpha * alpha * (3.0 - 2.0 * alpha);
            uint8_t a8 = (uint8_t)lround(alpha * 255.0);
            if (isMono) {
                out[didx] = 0;
                out[didx + 1] = 0;
                out[didx + 2] = 0;
                out[didx + 3] = a8;
            } else {
                // Premultiply RGB by extracted alpha
                out[didx] = (uint8_t)lround(r * alpha);
                out[didx + 1] = (uint8_t)lround(g * alpha);
                out[didx + 2] = (uint8_t)lround(b * alpha);
                out[didx + 3] = a8;
            }
        }
    }
    free(buf);

    CGColorSpaceRef ocs = CGColorSpaceCreateDeviceRGB();
    CGContextRef octx = CGBitmapContextCreate(out, bw, bh, 8, bw * 4, ocs,
                                              kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGImageRef cropped = octx ? CGBitmapContextCreateImage(octx) : NULL;
    if (octx) CGContextRelease(octx);
    CGColorSpaceRelease(ocs);
    free(out);
    if (!cropped) return nil;

    // High-resolution 128x128pt canvas (256x256px @2x) with supersampled
    // smoothstep contour filtering for monochrome glyphs so edges are vector-smooth.
    CGFloat canvas = 128.0;
    CGFloat pad = 10.0;
    CGFloat scale = size.width > 0 && pw > 0 ? size.width / (CGFloat)pw : 0.5;
    CGFloat ptW = (CGFloat)bw * scale;
    CGFloat ptH = (CGFloat)bh * scale;
    CGFloat fit = MIN((canvas - pad * 2.0) / MAX(1.0, ptW), (canvas - pad * 2.0) / MAX(1.0, ptH));
    CGFloat dw = ptW * fit;
    CGFloat dh = ptH * fit;

    if (isMono) {
        size_t outSize = 256;
        uint8_t *hi = calloc(outSize * outSize * 4, 1);
        if (hi) {
            CGColorSpaceRef hcs = CGColorSpaceCreateDeviceRGB();
            CGContextRef hctx = CGBitmapContextCreate(hi, outSize, outSize, 8, outSize * 4, hcs,
                                                      kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
            if (hctx) {
                CGContextSetInterpolationQuality(hctx, kCGInterpolationHigh);
                CGFloat ox = (canvas - dw) * 2.0 / 2.0; // outSize / canvas == 2.0
                CGFloat oy = (canvas - dh) * 2.0 / 2.0;
                CGContextDrawImage(hctx, CGRectMake(ox, oy, dw * 2.0, dh * 2.0), cropped);
                CGContextRelease(hctx);
                // Re-sharpen normalized glyph shape, then re-apply real dimming opacity.
                size_t total = outSize * outSize;
                for (size_t i = 0; i < total; i++) {
                    double a = hi[i * 4 + 3] / 255.0;
                    double t = (a - 0.22) / 0.56;
                    if (t < 0.0) t = 0.0;
                    if (t > 1.0) t = 1.0;
                    t = t * t * (3.0 - 2.0 * t);
                    hi[i * 4 + 0] = 0;
                    hi[i * 4 + 1] = 0;
                    hi[i * 4 + 2] = 0;
                    hi[i * 4 + 3] = (uint8_t)lround(t * dimScale * 255.0);
                }
                CGContextRef fctx = CGBitmapContextCreate(hi, outSize, outSize, 8, outSize * 4, hcs,
                                                          kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
                CGImageRef smoothImg = fctx ? CGBitmapContextCreateImage(fctx) : NULL;
                if (fctx) CGContextRelease(fctx);
                CGColorSpaceRelease(hcs);
                free(hi);
                if (smoothImg) {
                    CGImageRelease(cropped);
                    NSImage *result = [[NSImage alloc] initWithCGImage:smoothImg size:NSMakeSize(canvas, canvas)];
                    CGImageRelease(smoothImg);
                    result.template = YES;
                    return result;
                }
            } else {
                CGColorSpaceRelease(hcs);
                free(hi);
            }
        }
    }

    NSImage *glyph = [[NSImage alloc] initWithCGImage:cropped size:NSMakeSize((CGFloat)bw, (CGFloat)bh)];
    CGImageRelease(cropped);
    NSImage *result = [NSImage imageWithSize:NSMakeSize(canvas, canvas) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        (void)rect;
        NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
        [glyph drawInRect:NSMakeRect((canvas - dw) / 2.0, (canvas - dh) / 2.0, dw, dh)
                 fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
        return YES;
    }];
    result.template = isMono;
    return result;
}

// Capture the verified status item only after its position stabilizes.
// Drop the image if the menu rearranged or the glyph is clipped.
void sd_menubar_icons(NSSet<NSString *> *bundleIDs, void (^completion)(NSDictionary<NSString *, NSImage *> *)) {
    if (!bundleIDs.count || !CGPreflightScreenCaptureAccess()) { completion(@{}); return; }
    NSMutableDictionary *images = [NSMutableDictionary new];
    dispatch_group_t group = dispatch_group_create();
    if (@available(macOS 15.2,*)) {
        for (NSString *bid in bundleIDs) {
            id element = singleStatusItem(bid);
            if (!element) continue;
            CGRect frame;
            if (!visibleStatusFrame((__bridge AXUIElementRef)element,&frame)) continue;
            dispatch_group_enter(group);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                CGRect stable;
                if (!visibleStatusFrame((__bridge AXUIElementRef)element, &stable) || !CGRectEqualToRect(stable, frame)) {
                    dispatch_group_leave(group);
                    return;
                }
                [SCScreenshotManager captureImageInRect:stable completionHandler:^(CGImageRef sample, NSError *err) {
                    CGRect current;
                    if (sample && !err && visibleStatusFrame((__bridge AXUIElementRef)element,&current)
                        && CGRectEqualToRect(current,stable)) {
                        BOOL clipped = NO;
                        NSImage *icon = sd_status_tile_from_image(sample, stable.size, &clipped);
                        if (icon && !clipped) {
                            @synchronized(images) { images[bid] = icon; }
                        }
                    }
                    dispatch_group_leave(group);
                }];
            });
        }
    }
    dispatch_group_notify(group,dispatch_get_main_queue(),^{ completion(images); });
}


NSURL *sd_default_icon_cache_directory(void) {
    const char *override = getenv("SD_ICON_CACHE_DIR");
    if (override && override[0] != '\0') {
        NSString *p = [NSString stringWithUTF8String:override];
        if (p.isAbsolutePath) return [NSURL fileURLWithPath:p isDirectory:YES];
    }
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    return [[support URLByAppendingPathComponent:@"SignalDeck" isDirectory:YES]
            URLByAppendingPathComponent:@"icon_cache" isDirectory:YES];
}

static BOOL isSafeIconCacheKey(NSString *bundleID) {
    if (![bundleID isKindOfClass:NSString.class] || !bundleID.length || bundleID.length > 200) return NO;
    if ([bundleID containsString:@".."] || [bundleID containsString:@"/"] || [bundleID containsString:@"\\"]) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"];
    return [bundleID rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

BOOL sd_save_cached_menubar_icon(NSString *bundleID, NSImage *image, NSURL *cacheDir) {
    if (!isSafeIconCacheKey(bundleID) || !image || !cacheDir) return NO;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtURL:cacheDir withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
    NSData *tiff = image.TIFFRepresentation;
    NSBitmapImageRep *rep = tiff ? [NSBitmapImageRep imageRepWithData:tiff] : nil;
    NSData *png = rep ? [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] : nil;
    if (!png.length) return NO;
    BOOL tmpl = image.isTemplate;
    NSURL *dst = [cacheDir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@__%@.png", bundleID, tmpl ? @"tmpl" : @"color"]];
    NSURL *other = [cacheDir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@__%@.png", bundleID, tmpl ? @"color" : @"tmpl"]];
    BOOL ok = [png writeToURL:dst atomically:YES];
    if (ok) [fm removeItemAtURL:other error:nil];
    return ok;
}

NSDictionary<NSString *, NSImage *> *sd_load_cached_menubar_icons(NSSet<NSString *> *bundleIDs, NSURL *cacheDir) {
    if (!bundleIDs.count || !cacheDir) return @{};
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableDictionary<NSString *, NSImage *> *out = [NSMutableDictionary new];
    for (NSString *bid in bundleIDs) {
        if (!isSafeIconCacheKey(bid)) continue;
        for (NSNumber *flag in @[@YES, @NO]) {
            BOOL tmpl = flag.boolValue;
            NSURL *url = [cacheDir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@__%@.png", bid, tmpl ? @"tmpl" : @"color"]];
            if (![fm fileExistsAtPath:url.path]) continue;
            NSImage *img = [[NSImage alloc] initWithContentsOfURL:url];
            if (!img) continue;
            img.template = tmpl;
            img.size = NSMakeSize(22, 22);
            out[bid] = img;
            break;
        }
    }
    return out;
}

id sd_mb_ax_attribute(id obj, CFStringRef key) {
    if (!obj) return nil;
    CFTypeRef value = NULL;
    AXUIElementCopyAttributeValue((__bridge AXUIElementRef)obj,key,&value);
    return CFBridgingRelease(value);
}
NSArray *sd_mb_ax_children(id obj) {
    id a = sd_mb_ax_attribute(obj,kAXChildrenAttribute);
    return [a isKindOfClass:NSArray.class] ? a : @[];
}
id sd_mb_ax_child_menu(id element) {
    for (id child in sd_mb_ax_children(element))
        if ([sd_mb_ax_attribute(child,kAXRoleAttribute) isEqual:@"AXMenu"]) return child;
    return nil;
}


// Subscribe only to the status item, never to the application's entire AX tree.
// Register off the UI thread, then deliver callbacks on the main run loop.
@implementation SDStatusIconObservation {
    AXObserverRef _observer;
    void (^_changed)(void);
}
static void statusChanged(AXObserverRef observer, AXUIElementRef element, CFStringRef name, void *context) {
    SDStatusIconObservation *watch = (__bridge SDStatusIconObservation *)context;
    watch->_changed();
}
+ (instancetype)observeBundle:(NSString *)bid changed:(void (^)(void))changed {
    id item = singleStatusItem(bid);
    AXUIElementRef element = (__bridge AXUIElementRef)item;
    pid_t pid = 0;
    if (!element || AXUIElementGetPid(element, &pid) != kAXErrorSuccess || pid == getpid()) return nil;
    SDStatusIconObservation *watch = [self new];
    if (AXObserverCreate(pid, statusChanged, &watch->_observer) != kAXErrorSuccess) return nil;
    watch->_changed = [changed copy];
    AXUIElementSetMessagingTimeout(element, 0.2);
    BOOL subscribed = NO;
    for (NSString *name in @[(id)kAXValueChangedNotification, (id)kAXTitleChangedNotification,
                             (id)kAXLayoutChangedNotification]) {
        AXError result = AXObserverAddNotification(watch->_observer, element, (__bridge CFStringRef)name,
                                                   (__bridge void *)watch);
        subscribed |= result == kAXErrorSuccess;
    }
    return subscribed ? watch : nil;
}
- (void)start {
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(_observer), kCFRunLoopCommonModes);
}
- (void)dealloc {
    if (!_observer) return;
    CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(_observer), kCFRunLoopCommonModes);
    CFRelease(_observer);
}
@end
