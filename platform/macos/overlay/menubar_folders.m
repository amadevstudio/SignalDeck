#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import "menubar_folders.h"
#import <ApplicationServices/ApplicationServices.h>
#include <dlfcn.h>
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
    NSMutableArray<NSRunningApplication *> *apps = [[NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID] mutableCopy];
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

static id statusItemForBundleAndPID(NSString *bundleID, pid_t preferredPID, pid_t *outPID) {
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
    return statusItemForBundleAndPID(bundleID, 0, NULL);
}

BOOL sd_menubar_show_menu_for_pid(NSString *bundleID, pid_t preferredPID) {
    id element = statusItemForBundleAndPID(bundleID, preferredPID, NULL);
    if (!element) return NO;
    AXUIElementRef item = (__bridge AXUIElementRef)element;
    AXUIElementSetMessagingTimeout(item,0.25f);
    AXError err = AXUIElementPerformAction(item,kAXShowMenuAction);
    if (err==kAXErrorSuccess) return YES;
    if (err!=kAXErrorActionUnsupported && err!=kAXErrorNotImplemented) return NO;
    CGRect rect;
    if (!CGPreflightPostEventAccess() || !visibleStatusFrame(item,&rect)) return NO;
    CGPoint point = CGPointMake(CGRectGetMidX(rect),CGRectGetMidY(rect));
    CGEventRef down = CGEventCreateMouseEvent(NULL,kCGEventRightMouseDown,point,kCGMouseButtonRight);
    CGEventRef up = CGEventCreateMouseEvent(NULL,kCGEventRightMouseUp,point,kCGMouseButtonRight);
    BOOL ready = down && up;
    if (ready) {
        CGEventSetFlags(down,0);
        CGEventSetFlags(up,0);
        CGEventPost(kCGHIDEventTap,down);
        CGEventPost(kCGHIDEventTap,up);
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

    // Find foreground bounding box and measure saturation to detect colored icons.
    size_t minX = pw, maxX = 0, minY = ph, maxY = 0;
    size_t fgCount = 0;
    size_t coloredCount = 0;
    for (size_t y = 0; y < ph; y++) {
        for (size_t x = 0; x < pw; x++) {
            size_t idx = (y * pw + x) * 4;
            double r = buf[idx], g = buf[idx + 1], b = buf[idx + 2];
            double dr = r - bgR, dg = g - bgG, db = b - bgB;
            double dist = sqrt(dr * dr + dg * dg + db * db) / 441.67; // 0..1
            if (dist > 0.20) {
                if (x < minX) minX = x;
                if (x > maxX) maxX = x;
                if (y < minY) minY = y;
                if (y > maxY) maxY = y;
                fgCount++;
                double mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b));
                if (mx - mn > 55.0) coloredCount++;
            }
        }
    }
    if (fgCount < 4 || minX > maxX || minY > maxY) {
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
            double alpha = (dist - 0.08) / 0.72;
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
                // Re-sharpen upscaled alpha to turn staircase edges into crisp smooth curves.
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
                    hi[i * 4 + 3] = (uint8_t)lround(t * 255.0);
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

static id axAttribute(id obj, CFStringRef key) {
    if (!obj) return nil;
    CFTypeRef value = NULL;
    AXUIElementCopyAttributeValue((__bridge AXUIElementRef)obj,key,&value);
    return CFBridgingRelease(value);
}
static NSArray *children(id obj) {
    id a = axAttribute(obj,kAXChildrenAttribute);
    return [a isKindOfClass:NSArray.class] ? a : @[];
}
static id childMenu(id element) {
    for (id child in children(element))
        if ([axAttribute(child,kAXRoleAttribute) isEqual:@"AXMenu"]) return child;
    return nil;
}

// The system discards an oversized spacer on macOS 27. Leave space for
// the application menu and the system overflow affordance.
CGFloat sd_spacer_length(CGFloat right, CGFloat menuEnd, CGFloat inset) {
    return menuEnd>0 ? MAX(0,floor(right-menuEnd-inset-27)) : 0;
}
CGFloat sd_spacer_anchor(CGFloat right, CGFloat prior, BOOL collapsed) {
    return collapsed && prior>0 && right>prior+60 ? prior : right;
}

// AppKit can leave the divider window at its last successful origin
// even after MenuBarAgent has evicted it. A hit inside the expected
// spacer area is stronger evidence than that stale frame.
BOOL sd_spacer_overflow(CGFloat actual, CGFloat right, CGFloat width, CGFloat itemX) {
    return itemX>0 ? itemX>right-width+60 : actual>right+60;
}

CGFloat sd_spacer_next(CGFloat width, BOOL overflow, CGFloat low, CGFloat high) {
    if (overflow) high=width;
    else low=width;
    return floor((low+high)/2);
}

// Direct macOS 27+ hiding via MenuBarClientCore MBAssessmentModeAssertion.
// Unlike a variable-width spacer item (which MenuBarAgent evicts and forces
// to jump on every app switch), the assertion hides only the selected bundle
// IDs cleanly with zero layout gap and zero menu bar movement.
typedef struct {
    BOOL checked;
    BOOL available;
    Class cfgCls;
    Class asrCls;
    SEL initSel;
    SEL actSel;
    SEL invSel;
} SDMenuBarAPI;

static SDMenuBarAPI *menubar_api(void) {
    static SDMenuBarAPI api;
    if (api.checked) return &api;
    api.checked = YES;
    void *h = dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/Versions/A/MenuBarClientCore", RTLD_LAZY);
    if (!h) h = dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_LAZY);
    if (!h) return &api;
    api.cfgCls = NSClassFromString(@"MBAssessmentModeConfiguration");
    api.asrCls = NSClassFromString(@"MBAssessmentModeAssertion");
    api.initSel = NSSelectorFromString(@"initWithAllowedSystemItems:allowedBundleIdentifiers:");
    api.actSel = NSSelectorFromString(@"activateWithConfiguration:completionHandler:");
    api.invSel = NSSelectorFromString(@"invalidate");
    api.available = (api.cfgCls && api.asrCls &&
                     [api.cfgCls instancesRespondToSelector:api.initSel] &&
                     [api.asrCls instancesRespondToSelector:api.actSel] &&
                     [api.asrCls instancesRespondToSelector:api.invSel]);
    return &api;
}

static id g_activeAssertion = nil;
static NSSet<NSString *> *g_lastHidden = nil;
static NSSet<NSString *> *g_lastAllowed = nil;
static NSMutableSet<NSString *> *g_pendingAllowed = nil;
static NSSet<NSString *> *selected = nil;
static BOOL folded = NO;
static BOOL g_hooksInstalled = NO;
static BOOL g_observerInstalled = NO;
static BOOL g_refreshScheduled = NO;
static void *kSDRunningAppsContext = &kSDRunningAppsContext;

NSArray<NSString *> *sd_menubar_build_allowed_bundles(NSSet<NSString *> *runningIDs,
                                                      NSSet<NSString *> *pendingLaunchIDs,
                                                      NSSet<NSString *> *hiddenIDs,
                                                      NSString *selfBundleID) {
    NSMutableOrderedSet<NSString *> *allowed = [NSMutableOrderedSet orderedSet];
    [allowed addObject:@"local.signaldeck.app"];
    [allowed addObject:@"com.apple.TextInputMenuAgent"];
    [allowed addObject:@"com.apple.controlcenter"];
    [allowed addObject:@"com.apple.MenuBarAgent"];
    if (selfBundleID.length) [allowed addObject:selfBundleID];
    for (NSString *bid in runningIDs) {
        if (bid.length && ![hiddenIDs containsObject:bid]) [allowed addObject:bid];
    }
    for (NSString *bid in pendingLaunchIDs) {
        if (bid.length && ![hiddenIDs containsObject:bid]) [allowed addObject:bid];
    }
    return allowed.array;
}

BOOL sd_menubar_needs_allowed_refresh(NSSet<NSString *> *candidateIDs,
                                      NSSet<NSString *> *hiddenIDs,
                                      NSSet<NSString *> *lastAllowedIDs) {
    for (NSString *bid in candidateIDs) {
        if (!bid.length) continue;
        if ([hiddenIDs containsObject:bid]) continue;
        if (lastAllowedIDs && [lastAllowedIDs containsObject:bid]) continue;
        return YES;
    }
    return NO;
}

static void invalidate_assertion(id assertion) {
    if (!assertion) return;
    SDMenuBarAPI *api = menubar_api();
    if (api->invSel && [assertion respondsToSelector:api->invSel]) {
        ((void (*)(id, SEL))[assertion methodForSelector:api->invSel])(assertion, api->invSel);
    }
}

static void on_term_restore(void) {
    id old = g_activeAssertion;
    g_activeAssertion = nil;
    g_lastHidden = nil;
    g_lastAllowed = nil;
    [g_pendingAllowed removeAllObjects];
    g_refreshScheduled = NO;
    folded = NO;
    invalidate_assertion(old);
}

static void install_exit_hooks(void) {
    if (g_hooksInstalled) return;
    g_hooksInstalled = YES;
    atexit(on_term_restore);
}

static NSSet<NSString *> *clean_hidden_ids(NSSet<NSString *> *ids) {
    NSMutableSet<NSString *> *clean = [NSMutableSet new];
    for (NSString *bid in ids) {
        if (bid.length &&
            ![bid isEqual:@"local.signaldeck.app"] &&
            ![bid isEqual:@"com.apple.TextInputMenuAgent"] &&
            ![bid isEqual:@"com.apple.controlcenter"] &&
            ![bid isEqual:@"com.apple.MenuBarAgent"]) {
            [clean addObject:bid];
        }
    }
    return clean;
}

static BOOL activate_hidden_assertion(NSSet<NSString *> *clean) {
    if (!clean.count) {
        on_term_restore();
        return YES;
    }
    SDMenuBarAPI *api = menubar_api();
    if (!api->available) return NO;

    NSMutableSet<NSString *> *runningIDs = [NSMutableSet new];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        NSString *bid = app.bundleIdentifier;
        if (bid.length) [runningIDs addObject:bid];
    }
    NSArray<NSString *> *allowedArr = sd_menubar_build_allowed_bundles(
        runningIDs,
        g_pendingAllowed,
        clean,
        NSBundle.mainBundle.bundleIdentifier
    );
    NSSet<NSString *> *allowedSet = [NSSet setWithArray:allowedArr];
    if (g_activeAssertion && g_lastHidden && [g_lastHidden isEqual:clean] &&
        g_lastAllowed && [allowedSet isSubsetOfSet:g_lastAllowed]) {
        folded = YES;
        return YES;
    }

    install_exit_hooks();

    // Preserve all native macOS system items (Clock, Wi-Fi, Battery, Control Center, Focus, etc.).
    NSMutableArray<NSNumber *> *sysItems = [NSMutableArray arrayWithCapacity:256];
    for (int i = 0; i <= 255; i++) [sysItems addObject:@(i)];

    id cfg = [api->cfgCls alloc];
    cfg = ((id (*)(id, SEL, id, id))[cfg methodForSelector:api->initSel])(cfg, api->initSel, sysItems, allowedArr);
    if (!cfg) return NO;
    id nextAssertion = [[api->asrCls alloc] init];
    if (!nextAssertion) return NO;

    id previous = g_activeAssertion;
    g_activeAssertion = nextAssertion;
    g_lastHidden = [clean copy];
    g_lastAllowed = [allowedSet copy];
    folded = YES;

    __weak id weakNext = nextAssertion;
    void (^completion)(NSError *) = ^(NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (err) {
                if (g_activeAssertion == weakNext) {
                    g_activeAssertion = nil;
                    g_lastHidden = nil;
                    g_lastAllowed = nil;
                    folded = NO;
                }
                invalidate_assertion(weakNext);
            } else if (previous && previous != weakNext) {
                invalidate_assertion(previous);
            }
        });
    };
    ((void (*)(id, SEL, id, id))[nextAssertion methodForSelector:api->actSel])(nextAssertion, api->actSel, cfg, completion);
    return YES;
}

static void scheduleCoalescedRefresh(void) {
    if (g_refreshScheduled) return;
    g_refreshScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        g_refreshScheduled = NO;
        if (folded && selected.count) activate_hidden_assertion(selected);
    });
}

@interface SDHideObserver : NSObject
@end
@implementation SDHideObserver
- (void)appWillLaunch:(NSNotification *)n {
    if (!folded || !selected.count) return;
    NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
    NSString *bid = app.bundleIdentifier;
    if (!bid.length) return;
    if (!g_pendingAllowed) g_pendingAllowed = [NSMutableSet new];
    if ([selected containsObject:bid]) return;
    [g_pendingAllowed addObject:bid];
    if (!sd_menubar_needs_allowed_refresh([NSSet setWithObject:bid], selected, g_lastAllowed)) return;
    // Immediate activation before the launching app creates its menu bar item.
    if (NSThread.isMainThread) {
        activate_hidden_assertion(selected);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (folded && selected.count) activate_hidden_assertion(selected);
        });
    }
}
- (void)appLaunched:(NSNotification *)n {
    if (!folded || !selected.count) return;
    NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
    NSString *bid = app.bundleIdentifier;
    if (!bid.length) return;
    [g_pendingAllowed removeObject:bid];
    if (!sd_menubar_needs_allowed_refresh([NSSet setWithObject:bid], selected, g_lastAllowed)) return;
    scheduleCoalescedRefresh();
}
- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context != kSDRunningAppsContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    if (!folded || !selected.count) return;
    NSArray *added = change[NSKeyValueChangeNewKey];
    if (![added isKindOfClass:NSArray.class] || !added.count) return;
    NSMutableSet<NSString *> *candidates = [NSMutableSet new];
    for (id obj in added) {
        if (![obj isKindOfClass:NSRunningApplication.class]) continue;
        NSString *bid = ((NSRunningApplication *)obj).bundleIdentifier;
        if (bid.length) [candidates addObject:bid];
    }
    if (!candidates.count) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!folded || !selected.count) return;
        if (!sd_menubar_needs_allowed_refresh(candidates, selected, g_lastAllowed)) return;
        scheduleCoalescedRefresh();
    });
}
@end

BOOL sd_spacer_collapsed(void) { return folded; }
BOOL sd_menubar_hider_supported(void) { return menubar_api()->available; }

void sd_spacer_reveal(void) {
    on_term_restore();
}

void sd_menubar_reveal_only(NSString *bundleID) {
    if (!bundleID.length || !selected.count || !folded) {
        sd_spacer_reveal();
        return;
    }
    NSMutableSet<NSString *> *remaining = [selected mutableCopy];
    [remaining removeObject:bundleID];
    if (!remaining.count) {
        on_term_restore();
        return;
    }
    activate_hidden_assertion(remaining);
}

void sd_spacer_collapse(void) {
    if (!selected.count) return;
    activate_hidden_assertion(selected);
}

void sd_menubar_restore_all(void) {
    on_term_restore();
    selected = nil;
}

BOOL sd_menubar_apply_hidden_bundles(NSSet<NSString *> *ids) {
    NSSet<NSString *> *clean = clean_hidden_ids(ids);
    if (!clean.count) {
        sd_menubar_restore_all();
        return YES;
    }
    if (!selected || ![selected isEqual:clean]) {
        [g_pendingAllowed removeAllObjects];
    }
    selected = [clean copy];
    if (!g_observerInstalled) {
        static SDHideObserver *obs;
        obs = [SDHideObserver new];
        NSNotificationCenter *wc = NSWorkspace.sharedWorkspace.notificationCenter;
        [wc addObserver:obs
               selector:@selector(appWillLaunch:)
                   name:NSWorkspaceWillLaunchApplicationNotification
                 object:nil];
        [wc addObserver:obs
               selector:@selector(appLaunched:)
                   name:NSWorkspaceDidLaunchApplicationNotification
                 object:nil];
        [NSWorkspace.sharedWorkspace addObserver:obs
                                      forKeyPath:@"runningApplications"
                                         options:NSKeyValueObservingOptionNew
                                         context:kSDRunningAppsContext];
        g_observerInstalled = YES;
    }
    return activate_hidden_assertion(clean);
}

// Some status items publish their commands only while tracking a context menu.
// Inspect only the requested process's menu, never application windows.
static id trackingMenu(pid_t pid) {
    NSArray *windows=CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,0));
    for (NSDictionary *window in windows) {
        if ([window[@"kCGWindowOwnerPID"] intValue]!=pid ||
            [window[@"kCGWindowLayer"] intValue]!=CGWindowLevelForKey(kCGPopUpMenuWindowLevelKey)) continue;
        CGRect frame;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)window[@"kCGWindowBounds"],&frame)) continue;
        AXUIElementRef sys=AXUIElementCreateSystemWide();
        AXUIElementSetMessagingTimeout(sys,0.12);
        for (CGFloat y=MAX(35,CGRectGetMinY(frame)+10);y<CGRectGetMaxY(frame);y+=22) {
            AXUIElementRef hit=NULL;
            AXUIElementCopyElementAtPosition(sys,CGRectGetMidX(frame),y,&hit);
            if (!hit) continue;
            pid_t owner=0;
            AXUIElementGetPid(hit,&owner);
            id node=CFBridgingRelease(hit);
            if (owner!=pid) continue;
            for (int i=0; node && i<4;i++,node=axAttribute(node,kAXParentAttribute)) {
                if ([axAttribute(node,kAXRoleAttribute) isEqual:@"AXMenu"]) {
                    CFRelease(sys);
                    return node;
                }
            }
        }
        CFRelease(sys);
    }
    return nil;
}

static id openContext(NSString *bid,pid_t pid) {
    if (trackingMenu(pid)) return nil;
    CGEventRef cursor=CGEventCreate(NULL);
    CGPoint before=CGEventGetLocation(cursor);
    CFRelease(cursor);
    if (!sd_menubar_show_menu_for_pid(bid,pid)) return nil;
    id menu=nil;
    for (int i=0;i<15 && !menu;i++) {
        [NSThread sleepForTimeInterval:.025];
        menu=trackingMenu(pid);
    }
    CGWarpMouseCursorPosition(before);
    return menu;
}

static void cancelContext(id menu,pid_t pid) {
    if (menu && AXUIElementPerformAction((__bridge AXUIElementRef)menu,kAXCancelAction)!=kAXErrorSuccess && trackingMenu(pid)) {
        for (int i=0;i<2;i++) {
            CGEventRef event=CGEventCreateKeyboardEvent(NULL,53,i==0);
            CGEventPostToPid(pid,event);
            CFRelease(event);
        }
    }
}

@implementation SDServiceMenuCache {
    NSMutableDictionary<NSString *, NSMutableDictionary<NSNumber *, NSMenu *> *> *_menus;
}
- (instancetype)init {
    if ((self=[super init])) _menus=[NSMutableDictionary new];
    return self;
}
- (void)store:(NSMenu *)menu bundle:(NSString *)bid pid:(pid_t)pid {
    if (!bid.length || pid<=0) return;
    if (menu && !_menus[bid]) _menus[bid]=[NSMutableDictionary new];
    _menus[bid][@(pid)]=menu;
    if (!_menus[bid].count) [_menus removeObjectForKey:bid];
}
- (NSMenu *)menuFor:(NSString *)bid pid:(pid_t)pid {
    return _menus[bid][@(pid)];
}
- (void)keepBundles:(NSSet *)ids {
    for (NSString *bid in _menus.allKeys)
        if (![ids containsObject:bid]) [_menus removeObjectForKey:bid];
}
@end

static SDServiceMenuCache *serviceCache(void) {
    static SDServiceMenuCache *cache;
    if (!cache) cache=[SDServiceMenuCache new];
    return cache;
}

static pid_t servicePID(NSString *bid) {
    return sd_menubar_instances_for_bundle(bid).firstObject.processIdentifier;
}

static BOOL ownsService(NSString *bid,pid_t pid) {
    NSRunningApplication *app=[NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    return app && !app.terminated && [app.bundleIdentifier isEqual:bid];
}

void sd_forget_service_menu(NSString *bid,pid_t pid) {
    [serviceCache() store:nil bundle:bid pid:pid];
}

NSMenu *sd_cached_service_menu_for_pid(NSString *bid, pid_t preferredPID) {
    if (!bid.length) return nil;
    pid_t pid=preferredPID>0 ? preferredPID : servicePID(bid);
    return pid>0 && ownsService(bid,pid) ? [serviceCache() menuFor:bid pid:pid] : nil;
}

NSMenu *sd_cached_service_menu(NSString *bid) {
    return sd_cached_service_menu_for_pid(bid, 0);
}

@interface SDMenuCommand : NSObject
@property(nonatomic,copy) NSString *bundleID;
@property(nonatomic) pid_t pid;
@property(nonatomic,strong) id source;
@property(nonatomic,copy) NSArray *path;
@property(nonatomic,copy) void (^finished)(void);
@end
@implementation SDMenuCommand
- (void)invoke:(id)root tracking:(BOOL)tracking {
    pid_t pid=self.pid;
    if (!ownsService(self.bundleID,pid)) { NSBeep(); return; }
    id menu=root, command=nil;
    for (NSArray *step in self.path) {
        NSArray *rows=children(menu);
        NSUInteger index=[step[0] unsignedIntegerValue];
        command=index<rows.count ? rows[index] : nil;
        if (![axAttribute(command,kAXTitleAttribute) isEqual:step[1]]) { command=nil; break; }
        menu=childMenu(command);
    }
    if (!command || menu || ![axAttribute(command,kAXEnabledAttribute) boolValue] ||
        AXUIElementPerformAction((__bridge AXUIElementRef)command,kAXPressAction)!=kAXErrorSuccess) {
        if (tracking) cancelContext(root,pid);
        sd_forget_service_menu(self.bundleID,pid);
        NSBeep();
    }
    if (self.finished) self.finished();
}
- (void)perform:(id)sender {
    if (!ownsService(self.bundleID,self.pid)) { NSBeep(); return; }
    // A retained AXMenu can outlive its window. Never press a cached row
    // without validating its entire path against the live process.
    if (children(self.source).count) {
        [self invoke:self.source tracking:NO];
        return;
    }
    BOOL restore=sd_spacer_collapsed();
    if (restore) sd_menubar_reveal_only(self.bundleID);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(restore?520:0)*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if (ownsService(self.bundleID,self.pid)) {
            id root=childMenu(statusItemForBundleAndPID(self.bundleID,self.pid,NULL));
            BOOL tracking=!children(root).count;
            if (tracking) root=openContext(self.bundleID,self.pid);
            [self invoke:root tracking:tracking];
        }
        if (restore) sd_spacer_collapse();
    });
}
@end

static NSMenu *copyCommands(id source,NSString *bid,pid_t pid,id root,NSArray *path,void (^finished)(void)) {
    if (path.count>5) return nil;
    NSMenu *menu=[NSMenu new];
    menu.autoenablesItems=NO;
    BOOL separator=NO;
    NSArray *rows=children(source);
    for (NSUInteger i=0;i<rows.count;i++) {
        id row=rows[i];
        NSString *title=axAttribute(row,kAXTitleAttribute);
        if (!title.length) { separator=menu.numberOfItems>0; continue; }
        if ([axAttribute(row,CFSTR("AXHidden")) boolValue]) continue;
        NSArray *next=[path arrayByAddingObject:@[@(i),title]];
        if (separator) [menu addItem:NSMenuItem.separatorItem];
        separator=NO;
        NSMenuItem *item=[menu addItemWithTitle:title action:NULL keyEquivalent:@""];
        item.enabled=[axAttribute(row,kAXEnabledAttribute) boolValue];
        if ([axAttribute(row,kAXMenuItemMarkCharAttribute) length]) item.state=NSControlStateValueOn;
        id sub=childMenu(row);
        if (sub) {
            item.submenu=copyCommands(sub,bid,pid,root,next,finished);
            if (!item.submenu.numberOfItems) item.enabled=NO;
        } else {
            SDMenuCommand *cmd=[SDMenuCommand new];
            cmd.bundleID=bid; cmd.pid=pid; cmd.source=root; cmd.path=next; cmd.finished=finished;
            item.representedObject=cmd;
            item.target=cmd;
            item.action=@selector(perform:);
        }
    }
    return menu.numberOfItems ? menu : nil;
}

BOOL sd_service_menu_is_open_for_pid(NSString *bid, pid_t preferredPID) {
    pid_t pid = preferredPID > 0 ? preferredPID : servicePID(bid);
    return pid > 0 && trackingMenu(pid) != nil;
}

BOOL sd_service_menu_is_open(NSString *bid) {
    return sd_service_menu_is_open_for_pid(bid, 0);
}

BOOL sd_service_menu_keep_native(BOOL dynamic, BOOL allowsNative) {
    return dynamic && allowsNative;
}

NSMenu *sd_service_menu_or_native_for_pid(NSString *bid, pid_t preferredPID, BOOL *openedNative, void (^finished)(void)) {
    if (openedNative) *openedNative = NO;
    NSMenu *cached = sd_cached_service_menu_for_pid(bid, preferredPID);
    if (cached) return cached;
    pid_t ownerPID = 0;
    id element = statusItemForBundleAndPID(bid, preferredPID, &ownerPID);
    if (!element) return nil;
    pid_t pid = ownerPID;
    if (pid <= 0) AXUIElementGetPid((__bridge AXUIElementRef)element, &pid);
    if (pid <= 0 || pid == getpid()) return nil;
    id root = childMenu(element);
    BOOL dynamic = !children(root).count;
    if (dynamic) root=openContext(bid,pid);
    if (!root) return nil;
    NSMenu *result = copyCommands(root, bid, pid, root, @[], finished);
    if (result) [serviceCache() store:result bundle:bid pid:pid];
    if (dynamic) {
        if (sd_service_menu_keep_native(dynamic, openedNative != NULL)) {
            *openedNative = YES;
            return nil;
        }
        cancelContext(root, pid);
    }
    return result;
}

NSMenu *sd_service_menu_or_native(NSString *bid, BOOL *openedNative, void (^finished)(void)) {
    return sd_service_menu_or_native_for_pid(bid, 0, openedNative, finished);
}

NSMenu *sd_service_menu(NSString *bid, void (^finished)(void)) {
    return sd_service_menu_or_native(bid, NULL, finished);
}

// Only read menus already exposed by Accessibility. Never post an input
// event during launch, application activation or folder preparation.
void sd_prepare_service_menus(NSSet *ids, void (^finished)(void)) {
    [serviceCache() keepBundles:ids];
    for (NSString *bid in ids) for (NSRunningApplication *app in sd_menubar_instances_for_bundle(bid)) {
        pid_t pid=app.processIdentifier;
        if (pid<=0 || pid==getpid() || sd_cached_service_menu_for_pid(bid,pid)) continue;
        id root=childMenu(statusItemForBundleAndPID(bid,pid,NULL));
        if (!root) continue;
        NSMenu *menu=copyCommands(root,bid,pid,root,@[],finished);
        if (menu) [serviceCache() store:menu bundle:bid pid:pid];
    }
}

#pragma mark - Pure Command-Drag State Machine

BOOL sd_cmd_drag_meets_threshold(CGPoint startCG, CGPoint endCG) {
    return hypot(endCG.x - startCG.x, endCG.y - startCG.y) >= 12.0;
}

NSString *sd_folder_id_at_point(NSDictionary<NSString *, NSValue *> *frames, NSPoint appKitPoint) {
    for (NSString *fid in frames) {
        NSRect frame = NSInsetRect(frames[fid].rectValue, -4, -2);
        if (NSPointInRect(appKitPoint, frame)) return fid;
    }
    return nil;
}

@implementation SDCmdDragState {
    BOOL _active;
    NSUInteger _token;
    CGPoint _startCG;
    BOOL _resolved;
    BOOL _failed;
    NSString *_bundleID;
    NSString *_name;
    NSString *_path;
    NSString *_pendingFolderID;
}
- (BOOL)active { @synchronized(self) { return _active; } }
- (NSUInteger)token { @synchronized(self) { return _token; } }

- (void)resetLocked {
    _active = NO;
    _resolved = NO;
    _failed = NO;
    _bundleID = nil;
    _name = nil;
    _path = nil;
    _pendingFolderID = nil;
}

- (NSUInteger)beginAtPoint:(CGPoint)startCG {
    @synchronized(self) {
        _token++;
        _active = YES;
        _startCG = startCG;
        _resolved = NO;
        _failed = NO;
        _bundleID = nil;
        _name = nil;
        _path = nil;
        _pendingFolderID = nil;
        return _token;
    }
}

- (void)resolveToken:(NSUInteger)token bundleID:(NSString *)bid name:(NSString *)name path:(NSString *)path {
    void (^cb)(NSString *, NSString *, NSString *, NSString *) = nil;
    NSString *pendingFID = nil;
    @synchronized(self) {
        if (token != _token) return;
        if (!bid.length) {
            _failed = YES;
            if (_pendingFolderID.length) [self resetLocked];
            return;
        }
        _resolved = YES;
        _bundleID = [bid copy];
        _name = [name copy];
        _path = [path copy];
        if (_pendingFolderID.length) {
            pendingFID = _pendingFolderID;
            cb = self.onDrop;
            [self resetLocked];
        }
    }
    if (cb && pendingFID.length) cb(pendingFID, bid, name ?: bid, path ?: @"");
}

- (void)cancelToken:(NSUInteger)token {
    @synchronized(self) {
        if (token != _token) return;
        _failed = YES;
        if (_pendingFolderID.length) [self resetLocked];
    }
}

- (BOOL)endAtPoint:(CGPoint)endCG targetFolderID:(NSString *)folderID {
    void (^cb)(NSString *, NSString *, NSString *, NSString *) = nil;
    NSString *bid = nil, *name = nil, *path = nil;
    @synchronized(self) {
        if (!_active) return NO;
        _active = NO;
        if (!sd_cmd_drag_meets_threshold(_startCG, endCG) || !folderID.length || _failed) {
            [self resetLocked];
            return NO;
        }
        if (_resolved && _bundleID.length) {
            bid = _bundleID;
            name = _name ?: bid;
            path = _path ?: @"";
            cb = self.onDrop;
            [self resetLocked];
        } else {
            // AX lookup hasn't finished yet: defer the drop so it still fires on the 1st attempt.
            _pendingFolderID = [folderID copy];
            return YES;
        }
    }
    if (cb && bid.length) cb(folderID, bid, name, path);
    return YES;
}
@end
