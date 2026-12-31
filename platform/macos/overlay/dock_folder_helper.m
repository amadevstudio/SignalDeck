#import "dock_folder_helper.h"
#include "../log.h"
#include <stdio.h>
#include <errno.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreServices/CoreServices.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <limits.h>
#include <stdatomic.h>
#include <unistd.h>

BOOL sd_dock_safe_resource_filename(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    if ([name containsString:@"/"] || [name containsString:@"\\"] || [name containsString:@".."]) return NO;
    NSString *ext = name.pathExtension.lowercaseString;
    static NSSet<NSString *> *allowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        allowed = [NSSet setWithObjects:@"png", @"icns", @"tiff", @"tif", @"jpg", @"jpeg", @"pdf", nil];
    });
    return [allowed containsObject:ext];
}

NSImage *sd_dock_app_bundle_icon(NSString *path) {
    if (!path.length || ![NSFileManager.defaultManager fileExistsAtPath:path]) return nil;
    if ([path.pathExtension.lowercaseString isEqual:@"app"]) {
        NSBundle *bundle = [NSBundle bundleWithPath:path];
        // Read nested helper bundles' own CFBundleIconFile directly so nested helpers
        // don't inherit their enclosing parent app's icon.
        if ([path containsString:@".app/"]) {
            NSString *iconFile = [bundle objectForInfoDictionaryKey:@"CFBundleIconFile"];
            if ([iconFile isKindOfClass:NSString.class] && iconFile.length) {
                if (!iconFile.pathExtension.length) iconFile = [iconFile stringByAppendingPathExtension:@"icns"];
                NSURL *icns = [bundle.resourceURL URLByAppendingPathComponent:iconFile];
                NSImage *direct = [[NSImage alloc] initWithContentsOfURL:icns];
                if (direct) return direct;
            }
        }
        // Apps with NSDockTilePlugIn may render an alternate Dock icon selected in their
        // own defaults domain (DockIconResourceName inside Contents/Resources/).
        NSString *dockPlugin = [bundle objectForInfoDictionaryKey:@"NSDockTilePlugIn"];
        NSString *bid = bundle.bundleIdentifier;
        if ([dockPlugin isKindOfClass:NSString.class] && dockPlugin.length && bid.length && bundle.resourceURL) {
            CFPropertyListRef raw = CFPreferencesCopyAppValue(CFSTR("DockIconResourceName"), (__bridge CFStringRef)bid);
            id rawObj = raw ? (__bridge_transfer id)raw : nil;
            NSString *resName = [rawObj isKindOfClass:NSString.class] ? (NSString *)rawObj : nil;
            if (sd_dock_safe_resource_filename(resName)) {
                NSURL *resURL = [bundle.resourceURL URLByAppendingPathComponent:resName];
                NSImage *custom = [[NSImage alloc] initWithContentsOfURL:resURL];
                if (custom) return custom;
            }
        }
    }
    return [NSWorkspace.sharedWorkspace iconForFile:path];
}

static NSImage *itemIconForFolder(SDFolderItem *item) {
    NSString *path = item.path;
    if (!path.length && item.bundleID.length) {
        NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:item.bundleID];
        path = url.path;
    }
    NSImage *img = sd_dock_app_bundle_icon(path);
    if (img) return img;
    return [NSImage imageWithSystemSymbolName:@"app" accessibilityDescription:nil];
}

static void drawRoundedMiniIcon(NSImage *img, NSRect slot, CGFloat cornerR) {
    if (!img) return;
    NSRect drawRect = NSInsetRect(slot, -slot.size.width * 0.09, -slot.size.height * 0.09);
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:slot xRadius:cornerR yRadius:cornerR];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0.0 alpha:0.18];
    sh.shadowOffset = NSMakeSize(0, -MAX(0.5, slot.size.height * 0.025));
    sh.shadowBlurRadius = MAX(1.0, slot.size.height * 0.06);
    [sh set];
    [clip addClip];
    [img drawInRect:drawRect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
    [NSGraphicsContext restoreGraphicsState];
}

static BOOL isDarkAppearance(void) {
    NSString *style = (__bridge_transfer NSString *)CFPreferencesCopyValue(
        CFSTR("AppleInterfaceStyle"), kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if ([style isKindOfClass:NSString.class]) {
        return [style isEqualToString:@"Dark"];
    }
    return NO;
}

static NSImage *renderFolderIconStyledWithIcons(SDFolder *folder, CGFloat size, BOOL dark, NSArray * _Nullable cachedIcons, BOOL forDockTile) {
    return [NSImage imageWithSize:NSMakeSize(size, size) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        // For NSDockTilePlugIn (direct Dock tile view), match Apple's exact HIG macOS icon grid
        // (~824/1024 squircle = 9.8% inset + subtle drop shadow + glass rim) so the folder
        // matches neighboring icons pixel-for-pixel. For .icns fallback, use 4.5% inset.
        CGFloat pad = size * (forDockTile ? 0.098 : 0.045);
        NSRect plate = NSInsetRect(rect, pad, pad);
        CGFloat radius = plate.size.width * 0.225;
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:plate xRadius:radius yRadius:radius];

        NSColor *topColor = dark
            ? [NSColor colorWithSRGBRed:0.20 green:0.20 blue:0.22 alpha:0.96]
            : [NSColor colorWithSRGBRed:0.96 green:0.96 blue:0.98 alpha:0.96];
        NSColor *botColor = dark
            ? [NSColor colorWithSRGBRed:0.10 green:0.10 blue:0.11 alpha:0.98]
            : [NSColor colorWithSRGBRed:0.86 green:0.86 blue:0.89 alpha:0.97];
        NSGradient *plateGrad = [[NSGradient alloc] initWithStartingColor:botColor endingColor:topColor];
        if (forDockTile) {
            [NSGraphicsContext saveGraphicsState];
            NSShadow *drop = [NSShadow new];
            drop.shadowColor = [NSColor colorWithWhite:0.0 alpha:dark ? 0.42 : 0.24];
            drop.shadowOffset = NSMakeSize(0, -MAX(1.0, size * 0.011));
            drop.shadowBlurRadius = MAX(2.0, size * 0.024);
            [drop set];
            [botColor setFill];
            [bg fill];
            [NSGraphicsContext restoreGraphicsState];
        }
        [plateGrad drawInBezierPath:bg angle:90];

        // Soft top-edge glass sheen inside the squircle.
        [NSGraphicsContext saveGraphicsState];
        [bg addClip];
        NSRect sheenRect = NSMakeRect(NSMinX(plate), NSMidY(plate), NSWidth(plate), NSHeight(plate) * 0.5);
        NSGradient *sheen = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1.0 alpha:0.0]
                                                          endingColor:[NSColor colorWithWhite:1.0 alpha:dark ? 0.08 : 0.34]];
        [sheen drawInRect:sheenRect angle:90];
        [NSGraphicsContext restoreGraphicsState];

        if (forDockTile) {
            [[NSColor colorWithWhite:1.0 alpha:dark ? 0.16 : 0.55] setStroke];
            bg.lineWidth = MAX(1.0, size * 0.006);
            [bg stroke];
        }

        NSRect well = NSInsetRect(plate, plate.size.width * 0.115, plate.size.height * 0.115);
        NSArray<SDFolderItem *> *items = folder.items ?: @[];
        if (folder.style == SDFolderStyleSymbol || !items.count) {
            NSImage *sym = [NSImage imageWithSystemSymbolName:@"square.grid.2x2.fill" accessibilityDescription:nil];
            if (sym) {
                NSColor *symColor = dark
                    ? [NSColor colorWithWhite:0.92 alpha:0.88]
                    : [NSColor colorWithWhite:0.20 alpha:0.78];
                NSImage *tinted = [sym imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:symColor]];
                NSRect sr = NSInsetRect(well, well.size.width * 0.20, well.size.height * 0.20);
                [(tinted ?: sym) drawInRect:sr fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:0.95];
            }
            return YES;
        }
        if (folder.style == SDFolderStyleStack) {
            NSUInteger n = MIN(items.count, 3);
            for (NSInteger i = (NSInteger)n - 1; i >= 0; i--) {
                CGFloat isz = MIN(well.size.width, well.size.height) * (0.72 - (CGFloat)i * 0.09);
                CGFloat ox = NSMidX(well) - isz / 2.0 + (CGFloat)i * size * 0.055;
                CGFloat oy = NSMidY(well) - isz / 2.0 + (CGFloat)i * size * 0.032 - size * 0.015;
                id cached = (cachedIcons && (NSUInteger)i < cachedIcons.count) ? cachedIcons[(NSUInteger)i] : nil;
                NSImage *icon = [cached isKindOfClass:NSImage.class] ? cached : itemIconForFolder(items[(NSUInteger)i]);
                drawRoundedMiniIcon(icon, NSMakeRect(ox, oy, isz, isz), isz * 0.22);
            }
            return YES;
        }

        // Crisp 2x2 or 3x3 grid centered inside the glass squircle.
        NSUInteger cols = (folder.style == SDFolderStyleGrid3x3) ? 3 : 2;
        NSUInteger count = MIN(items.count, cols * cols);
        NSUInteger rows = (count + cols - 1) / cols;
        CGFloat gap = size * (cols == 3 ? 0.038 : 0.056);
        CGFloat maxCellW = (well.size.width - gap * (cols - 1)) / cols;
        CGFloat maxCellH = (well.size.height - gap * (cols - 1)) / cols;
        CGFloat cell = MIN(maxCellW, maxCellH);
        CGFloat gridW = cell * cols + gap * (cols - 1);
        CGFloat gridH = cell * rows + gap * (rows - 1);
        CGFloat gx = NSMidX(well) - gridW / 2.0;
        CGFloat gy = NSMidY(well) - gridH / 2.0;
        for (NSUInteger i = 0; i < count; i++) {
            NSUInteger col = i % cols;
            NSUInteger row = i / cols;
            CGFloat x = gx + col * (cell + gap);
            CGFloat y = gy + (rows - 1 - row) * (cell + gap);
            id cached = (cachedIcons && i < cachedIcons.count) ? cachedIcons[i] : nil;
            NSImage *icon = [cached isKindOfClass:NSImage.class] ? cached : itemIconForFolder(items[i]);
            drawRoundedMiniIcon(icon, NSMakeRect(x, y, cell, cell), cell * 0.22);
        }
        return YES;
    }];
}

NSImage *sd_folder_render_icon_styled(SDFolder *folder, CGFloat size, BOOL dark) {
    return renderFolderIconStyledWithIcons(folder, size, dark, nil, NO);
}

NSImage *sd_folder_render_icon(SDFolder *folder, CGFloat size) {
    return sd_folder_render_icon_styled(folder, size, isDarkAppearance());
}

NSImage *sd_folder_render_menubar_icon(SDFolder *folder, CGFloat size) {
    return sd_folder_preview(folder, size, @{});
}

NSImage *sd_folder_preview(SDFolder *folder, CGFloat size, NSDictionary<NSString *,NSImage *> *icons) {
    return sd_folder_preview_items(folder.items ?: @[], size, icons);
}

NSImage *sd_folder_preview_items(NSArray<SDFolderItem *> *sourceItems, CGFloat size, NSDictionary<NSString *,NSImage *> *icons) {
    NSArray<SDFolderItem *> *snapshot = sourceItems.copy ?: @[];
    NSImage *img = [NSImage imageWithSize:NSMakeSize(size, size) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        CGFloat strokeW = MAX(0.75, size * 0.025);
        NSRect plate = NSInsetRect(rect, strokeW * 0.65, strokeW * 0.65);
        CGFloat r = MAX(3.5, plate.size.width * 0.23);
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:plate xRadius:r yRadius:r];
        [[NSColor colorWithCalibratedWhite:0.97 alpha:0.96] setFill];
        [bg fill];
        [[NSColor colorWithWhite:0.0 alpha:0.20] setStroke];
        bg.lineWidth = strokeW;
        [bg stroke];

        NSArray<SDFolderItem *> *items = snapshot;
        if (!items.count) return YES;

        CGFloat pad = plate.size.width * 0.105;
        NSRect well = NSInsetRect(plate, pad, pad);
        if (items.count == 1) {
            NSImage *live = icons[items[0].bundleID];
            NSImage *src = live ?: itemIconForFolder(items[0]);
            NSRect slot = well;
            NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:slot xRadius:slot.size.width * 0.22 yRadius:slot.size.height * 0.22];
            [NSGraphicsContext saveGraphicsState];
            [clip addClip];
            if (live && live.isTemplate) {
                NSImage *tinted = [live copy];
                tinted.template = NO;
                [tinted lockFocus];
                [[NSColor colorWithCalibratedWhite:0.08 alpha:1.0] setFill];
                NSRectFillUsingOperation(NSMakeRect(0, 0, tinted.size.width, tinted.size.height), NSCompositingOperationSourceAtop);
                [tinted unlockFocus];
                [tinted drawInRect:NSInsetRect(slot, slot.size.width * 0.04, slot.size.height * 0.04)
                          fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
            } else {
                [src drawInRect:NSInsetRect(slot, -slot.size.width * 0.04, -slot.size.height * 0.04)
                       fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
            }
            [NSGraphicsContext restoreGraphicsState];
            return YES;
        }
        CGFloat gap = MAX(1.0, plate.size.width * 0.055);
        CGFloat cell = (MIN(well.size.width, well.size.height) - gap) / 2.0;
        CGFloat gx = NSMidX(well) - (cell * 2.0 + gap) / 2.0;
        CGFloat gy = NSMidY(well) - (cell * 2.0 + gap) / 2.0;
        for (NSUInteger i = 0; i < MIN(items.count, 4); i++) {
            NSUInteger col = i % 2;
            NSUInteger row = i / 2;
            CGFloat x = gx + col * (cell + gap);
            CGFloat y = gy + (1 - row) * (cell + gap);
            NSRect slot = NSMakeRect(x, y, cell, cell);
            NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:slot xRadius:cell * 0.22 yRadius:cell * 0.22];
            [NSGraphicsContext saveGraphicsState];
            [clip addClip];
            NSImage *live = icons[items[i].bundleID];
            NSImage *src = live ?: itemIconForFolder(items[i]);
            if (live && live.isTemplate) {
                NSImage *tinted = [live copy];
                tinted.template = NO;
                [tinted lockFocus];
                [[NSColor colorWithCalibratedWhite:0.08 alpha:1.0] setFill];
                NSRectFillUsingOperation(NSMakeRect(0, 0, tinted.size.width, tinted.size.height), NSCompositingOperationSourceAtop);
                [tinted unlockFocus];
                [tinted drawInRect:slot fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
            } else {
                [src drawInRect:NSInsetRect(slot, -cell * 0.06, -cell * 0.06)
                       fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
            }
            [NSGraphicsContext restoreGraphicsState];
        }
        return YES;
    }];
    img.template = NO;
    return img;
}

BOOL sd_folder_write_icns(SDFolder *folder, NSURL *outputURL) {
    NSArray<NSNumber *> *sizes = @[@16, @32, @64, @128, @256, @512];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)outputURL,
                                                               (__bridge CFStringRef)UTTypeICNS.identifier,
                                                               sizes.count,
                                                               NULL);
    if (!dest) return NO;
    BOOL dark = isDarkAppearance();
    NSUInteger maxItems = (folder.style == SDFolderStyleGrid3x3) ? 9 : ((folder.style == SDFolderStyleStack) ? 3 : 4);
    NSArray<SDFolderItem *> *items = folder.items ?: @[];
    NSUInteger iconCount = (folder.style == SDFolderStyleSymbol) ? 0 : MIN(items.count, maxItems);
    NSMutableArray *cachedIcons = [NSMutableArray arrayWithCapacity:iconCount];
    for (NSUInteger i = 0; i < iconCount; i++) {
        NSImage *icon = itemIconForFolder(items[i]);
        [cachedIcons addObject:icon ?: NSNull.null];
    }
    BOOL wrote = NO;
    for (NSNumber *n in sizes) {
        CGFloat px = n.doubleValue;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                        pixelsWide:(NSInteger)px
                                                                        pixelsHigh:(NSInteger)px
                                                                     bitsPerSample:8
                                                                   samplesPerPixel:4
                                                                          hasAlpha:YES
                                                                          isPlanar:NO
                                                                    colorSpaceName:NSCalibratedRGBColorSpace
                                                                       bytesPerRow:0
                                                                      bitsPerPixel:0];
        if (!rep) continue;
        rep.size = NSMakeSize(px, px);
        NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = ctx;
        [renderFolderIconStyledWithIcons(folder, px, dark, cachedIcons, NO) drawInRect:NSMakeRect(0, 0, px, px)];
        [ctx flushGraphics];
        [NSGraphicsContext restoreGraphicsState];
        CGImageRef cg = rep.CGImage;
        if (cg) {
            CGImageDestinationAddImage(dest, cg, NULL);
            wrote = YES;
        }
    }
    BOOL ok = wrote && CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return ok;
}

BOOL sd_dock_folder_write_live_icon(SDFolder *folder, NSURL *helpersDir) {
    if (![SDFolderStore isValidFolderID:folder.folderID] || !helpersDir) return NO;
    NSURL *folderDir = [helpersDir URLByAppendingPathComponent:folder.folderID isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:folderDir withIntermediateDirectories:YES attributes:nil error:nil]) {
        return NO;
    }
    const CGFloat px = 512.0;
    BOOL dark = isDarkAppearance();
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                    pixelsWide:(NSInteger)px
                                                                    pixelsHigh:(NSInteger)px
                                                                 bitsPerSample:8
                                                               samplesPerPixel:4
                                                                      hasAlpha:YES
                                                                      isPlanar:NO
                                                                colorSpaceName:NSCalibratedRGBColorSpace
                                                                   bytesPerRow:0
                                                                  bitsPerPixel:0];
    if (!rep) return NO;
    rep.size = NSMakeSize(px, px);
    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = ctx;
    [renderFolderIconStyledWithIcons(folder, px, dark, nil, YES) drawInRect:NSMakeRect(0, 0, px, px)];
    [ctx flushGraphics];
    [NSGraphicsContext restoreGraphicsState];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (!png.length) return NO;
    NSURL *outURL = [folderDir URLByAppendingPathComponent:@"live-icon.png"];
    if (![png writeToURL:outURL options:NSDataWritingAtomic error:nil]) return NO;
    sd_dock_folder_send_reload_icon(folder.folderID);
    return YES;
}

static NSURL * _Nullable bundledDockTilePluginURL(void) {
    NSURL *res = NSBundle.mainBundle.resourceURL;
    if (!res) return nil;
    NSURL *plugin = [res URLByAppendingPathComponent:@"SDFolderDockTile.docktileplugin" isDirectory:YES];
    BOOL isDir = NO;
    if ([NSFileManager.defaultManager fileExistsAtPath:plugin.path isDirectory:&isDir] && isDir) return plugin;
    return nil;
}

static BOOL codesign_adhoc(NSURL *targetURL) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/codesign"];
    task.arguments = @[@"--force", @"--sign", @"-", targetURL.path];
    task.standardOutput = [NSPipe pipe];
    task.standardError = [NSPipe pipe];
    if (![task launchAndReturnError:NULL]) return NO;
    [task waitUntilExit];
    return task.terminationStatus == 0;
}

NSString *sd_folder_display_name(NSString *rawName) {
    NSString *s = [rawName ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([s.lowercaseString hasSuffix:@".app"] && s.length > 4) {
        s = [s substringToIndex:s.length - 4];
    }
    return s.length ? s : @"Item";
}

static NSString *safeBundleNameForFolder(SDFolder *folder) {
    NSString *raw = [folder.name ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/\\:"];
    NSArray<NSString *> *parts = [raw componentsSeparatedByCharactersInSet:bad];
    NSString *clean = [[parts componentsJoinedByString:@" "] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([clean.lowercaseString hasSuffix:@".app"] && clean.length > 4) {
        clean = [clean substringToIndex:clean.length - 4];
    }
    if (!clean.length || [clean isEqualToString:@"."] || [clean isEqualToString:@".."]) {
        clean = folder.folderID.length ? folder.folderID : @"Folder";
    }
    return [clean stringByAppendingPathExtension:@"app"];
}

NSURL *sd_dock_folder_find_bundle(NSString *folderID, NSURL *helpersDir) {
    if (![SDFolderStore isValidFolderID:folderID] || !helpersDir) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    // Prefer <helpersDir>/<folderID>/<Name>.app so macOS Dock always derives the human
    // folder name even if it ignores Info.plist and falls back to the .app filename.
    NSURL *folderDir = [helpersDir URLByAppendingPathComponent:folderID isDirectory:YES];
    NSArray<NSURL *> *kids = [fm contentsOfDirectoryAtURL:folderDir
                               includingPropertiesForKeys:nil
                                                  options:NSDirectoryEnumerationSkipsHiddenFiles
                                                    error:nil];
    for (NSURL *u in kids) {
        if ([u.pathExtension.lowercaseString isEqual:@"app"]) return u;
    }
    // Fall back to legacy <helpersDir>/<folderID>.app before migration.
    NSURL *legacy = [helpersDir URLByAppendingPathComponent:[folderID stringByAppendingString:@".app"] isDirectory:YES];
    if ([fm fileExistsAtPath:legacy.path]) return legacy;
    return nil;
}

static NSString *escapeStringsValue(NSString *s) {
    NSString *v = [s ?: @"" stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    v = [v stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    v = [v stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    return v;
}

BOOL sd_dock_folder_has_live_plugin(SDFolder *folder, NSURL *helpersDir) {
    if (![SDFolderStore isValidFolderID:folder.folderID] || !helpersDir) return NO;
    NSURL *folderDir = [helpersDir URLByAppendingPathComponent:folder.folderID isDirectory:YES];
    NSURL *bundleURL = [folderDir URLByAppendingPathComponent:safeBundleNameForFolder(folder) isDirectory:YES];
    NSURL *pluginURL = [bundleURL URLByAppendingPathComponent:@"Contents/PlugIns/SDFolderDockTile.docktileplugin" isDirectory:YES];
    BOOL isDir = NO;
    return [NSFileManager.defaultManager fileExistsAtPath:pluginURL.path isDirectory:&isDir] && isDir;
}

static NSURL *buildHelper(SDFolder *folder, NSURL *bundleURL, NSString *helperBinaryPath,
                          NSString *hostAppPath, NSError **outError) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *contents = [bundleURL URLByAppendingPathComponent:@"Contents" isDirectory:YES];
    NSURL *macos = [contents URLByAppendingPathComponent:@"MacOS" isDirectory:YES];
    NSURL *resources = [contents URLByAppendingPathComponent:@"Resources" isDirectory:YES];
    if (![fm createDirectoryAtURL:macos withIntermediateDirectories:YES attributes:nil error:outError] ||
        ![fm createDirectoryAtURL:resources withIntermediateDirectories:YES attributes:nil error:outError]) {
        return nil;
    }
    NSURL *execURL = [macos URLByAppendingPathComponent:@"SDFolderHelper"];
    if (![fm copyItemAtURL:[NSURL fileURLWithPath:helperBinaryPath] toURL:execURL error:outError]) return nil;
    [fm setAttributes:@{ NSFilePosixPermissions: @0755 } ofItemAtPath:execURL.path error:nil];

    // Embed NSDockTilePlugIn when bundled with SignalDeck so Dock icons & badges update
    // live (<20ms) inside com.apple.dock.external.extra with zero killall Dock.
    NSURL *srcPlugin = bundledDockTilePluginURL();
    NSURL *dstPlugin = nil;
    if (srcPlugin) {
        NSURL *pluginsDir = [contents URLByAppendingPathComponent:@"PlugIns" isDirectory:YES];
        if ([fm createDirectoryAtURL:pluginsDir withIntermediateDirectories:YES attributes:nil error:outError]) {
            dstPlugin = [pluginsDir URLByAppendingPathComponent:@"SDFolderDockTile.docktileplugin" isDirectory:YES];
            if (![fm copyItemAtURL:srcPlugin toURL:dstPlugin error:outError]) dstPlugin = nil;
        }
    }

    // Unique icon filename + version per build defeats macOS IconServices/Dock icon cache
    // without needing to touch system caches or switch away from LSUIElement=YES.
    NSString *iconStamp = [NSString stringWithFormat:@"AppIcon-%08x", arc4random()];
    NSURL *icnsURL = [resources URLByAppendingPathComponent:[iconStamp stringByAppendingPathExtension:@"icns"]];
    if (!sd_folder_write_icns(folder, icnsURL)) {
        if (outError) *outError = [NSError errorWithDomain:@"SignalDeck" code:2 userInfo:@{ NSLocalizedDescriptionKey: @"Failed to write AppIcon.icns" }];
        return nil;
    }

    // Write localized display name so Dock & Finder show the human folder name.
    NSString *escName = escapeStringsValue(folder.name);
    NSString *stringsContent = [NSString stringWithFormat:@"\"CFBundleDisplayName\" = \"%@\";\n\"CFBundleName\" = \"%@\";\n", escName, escName];
    for (NSString *lproj in @[@"en.lproj", @"Base.lproj"]) {
        NSURL *lprojDir = [resources URLByAppendingPathComponent:lproj isDirectory:YES];
        [fm createDirectoryAtURL:lprojDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSURL *stringsURL = [lprojDir URLByAppendingPathComponent:@"InfoPlist.strings"];
        if (![stringsContent writeToURL:stringsURL atomically:YES encoding:NSUTF8StringEncoding error:outError]) return nil;
    }

    NSString *buildVer = [NSString stringWithFormat:@"%lld", (long long)(NSDate.date.timeIntervalSince1970 * 1000.0)];
    NSMutableDictionary *plist = [@{
        @"CFBundleName": folder.name,
        @"CFBundleDisplayName": folder.name,
        @"LSHasLocalizedDisplayName": @YES,
        @"CFBundleExecutable": @"SDFolderHelper",
        @"CFBundleIconFile": iconStamp,
        @"CFBundleIdentifier": [@"local.signaldeck.folder." stringByAppendingString:folder.folderID],
        @"CFBundlePackageType": @"APPL",
        @"CFBundleShortVersionString": @"1.0.0",
        @"CFBundleVersion": buildVer,
        @"LSMinimumSystemVersion": @"15.0",
        @"LSUIElement": @YES,
        @"NSHighResolutionCapable": @YES,
        @"SDFolderID": folder.folderID,
        @"SDSignalDeckPath": hostAppPath ?: @"/Applications/SignalDeck.app",
        // Required so macOS Dock highlights this folder tile and invokes application:openURLs:
        // when apps or files are dragged onto it. LSHandlerRank=Alternate prevents stealing defaults.
        @"CFBundleDocumentTypes": @[
            @{
                @"CFBundleTypeName": @"Any Item",
                @"CFBundleTypeRole": @"Viewer",
                @"LSHandlerRank": @"Alternate",
                @"LSItemContentTypes": @[@"com.apple.application-bundle", @"public.item"],
            },
        ],
    } mutableCopy];
    if (dstPlugin) {
        plist[@"NSDockTilePlugIn"] = @"SDFolderDockTile.docktileplugin";
    }
    NSURL *plistURL = [contents URLByAppendingPathComponent:@"Info.plist"];
    NSData *plistData = [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListXMLFormat_v1_0 options:0 error:outError];
    if (!plistData || ![plistData writeToURL:plistURL options:NSDataWritingAtomic error:outError]) return nil;

    if (dstPlugin && !codesign_adhoc(dstPlugin)) {
        if (outError) *outError = [NSError errorWithDomain:@"SignalDeck" code:3 userInfo:@{ NSLocalizedDescriptionKey: @"Failed to sign dock tile plugin" }];
        return nil;
    }
    if (!codesign_adhoc(execURL) || !codesign_adhoc(bundleURL)) {
        if (outError) *outError = [NSError errorWithDomain:@"SignalDeck" code:3 userInfo:@{ NSLocalizedDescriptionKey: @"Failed to sign folder helper" }];
        return nil;
    }
    return bundleURL;
}

NSURL *sd_dock_folder_write_bundle(SDFolder *folder, NSURL *helpersDir, NSString *helperBinaryPath,
                                    NSString *hostAppPath, NSError **outError) {
    if (![SDFolderStore isValidFolderID:folder.folderID] || !helpersDir || !helperBinaryPath.length) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *folderDir = [helpersDir URLByAppendingPathComponent:folder.folderID isDirectory:YES];
    if (![fm createDirectoryAtURL:folderDir withIntermediateDirectories:YES attributes:nil error:outError]) {
        return nil;
    }
    NSString *appName = safeBundleNameForFolder(folder);
    NSURL *bundleURL = [folderDir URLByAppendingPathComponent:appName isDirectory:YES];
    NSURL *stage = [helpersDir URLByAppendingPathComponent:[@"." stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    NSURL *candidate = [stage URLByAppendingPathComponent:appName isDirectory:YES];
    BOOL exists = NO;
    BOOL replace = [fm fileExistsAtPath:bundleURL.path isDirectory:&exists];
    if (replace && !exists) return nil;
    // Same filesystem, atomic swap. Until this succeeds both old paths remain usable.
    BOOL built = buildHelper(folder, candidate, helperBinaryPath, hostAppPath, outError) != nil;
    if (built && renamex_np(candidate.fileSystemRepresentation, bundleURL.fileSystemRepresentation,
                            replace ? RENAME_SWAP : RENAME_EXCL) != 0) {
        if (outError) *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        built = NO;
    }
    [fm removeItemAtURL:stage error:nil];
    if (!built) return nil;
    // Clean up any previous <oldName>.app inside <folderID>/ and legacy <folderID>.app.
    NSArray<NSURL *> *kids = [fm contentsOfDirectoryAtURL:folderDir
                               includingPropertiesForKeys:nil
                                                  options:NSDirectoryEnumerationSkipsHiddenFiles
                                                    error:nil];
    for (NSURL *u in kids) {
        if ([u.pathExtension.lowercaseString isEqual:@"app"] && ![u.lastPathComponent isEqual:appName]) {
            [fm removeItemAtURL:u error:nil];
        }
    }
    NSURL *legacy = [helpersDir URLByAppendingPathComponent:[folder.folderID stringByAppendingString:@".app"] isDirectory:YES];
    if ([fm fileExistsAtPath:legacy.path]) [fm removeItemAtURL:legacy error:nil];
    // Bump bundle directory mtime so IconServices invalidates cached icons.
    [fm setAttributes:@{ NSFileModificationDate: NSDate.date } ofItemAtPath:bundleURL.path error:nil];
    // Write live-icon.png beside the bundle so NSDockTilePlugIn renders immediately.
    sd_dock_folder_write_live_icon(folder, helpersDir);
    // Notify LaunchServices, Finder/Dock and any running helper to refresh display name & icon cache.
    LSRegisterURL((__bridge CFURLRef)bundleURL, true);
    NSString *notifyPath = [bundleURL.path copy];
    NSString *notifyFID = [folder.folderID copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSWorkspace.sharedWorkspace noteFileSystemChanged:notifyPath];
        sd_dock_folder_send_reload_icon(notifyFID);
    });
    return bundleURL;
}

NSArray *sd_dock_filter_persistent_apps(NSArray *persistentApps,
                                        NSDictionary<NSString *, NSDictionary *> *validFoldersByID,
                                        BOOL (^pathExists)(NSString *path)) {
    if (![persistentApps isKindOfClass:NSArray.class]) return nil;
    BOOL (^exists)(NSString *) = pathExists ?: ^BOOL(NSString *p) {
        BOOL isDir = NO;
        return p.length && [NSFileManager.defaultManager fileExistsAtPath:p isDirectory:&isDir] && isDir;
    };
    NSString *prefix = @"local.signaldeck.folder.";
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:persistentApps.count];
    BOOL changed = NO;

    for (id raw in persistentApps) {
        if (![raw isKindOfClass:NSDictionary.class]) {
            [result addObject:raw];
            continue;
        }
        NSDictionary *entry = raw;
        NSDictionary *tile = [entry[@"tile-data"] isKindOfClass:NSDictionary.class] ? entry[@"tile-data"] : nil;
        NSString *bid = [tile[@"bundle-identifier"] isKindOfClass:NSString.class] ? tile[@"bundle-identifier"] : @"";
        if (![bid hasPrefix:prefix]) {
            [result addObject:entry];
            continue;
        }
        NSString *fid = [bid substringFromIndex:prefix.length];
        NSDictionary *info = validFoldersByID[fid];
        NSString *targetPath = [info[@"path"] isKindOfClass:NSString.class] ? info[@"path"] : @"";
        NSString *targetLabel = [info[@"label"] isKindOfClass:NSString.class] ? info[@"label"] : fid;

        if ([info[@"deleted"] boolValue]) { changed=YES; continue; }
        if (!info || !targetPath.length || !exists(targetPath)) {
            [result addObject:entry];
            continue;
        }

        NSString *expectedURL = [NSURL fileURLWithPath:targetPath isDirectory:YES].absoluteString;
        NSDictionary *fileData = [tile[@"file-data"] isKindOfClass:NSDictionary.class] ? tile[@"file-data"] : nil;
        NSString *currentURL = [fileData[@"_CFURLString"] isKindOfClass:NSString.class] ? fileData[@"_CFURLString"] : @"";
        // A localized Dock label is not a broken pin. Retain its bookmark,
        // except when the label is still a stale raw folder ID.
        NSString *currentLabel = [tile[@"file-label"] isKindOfClass:NSString.class] ? tile[@"file-label"] : @"";
        BOOL staleRawIDLabel = [currentLabel isEqualToString:fid] && ![targetLabel isEqualToString:fid];
        BOOL wantDockExtra = [info[@"dockExtra"] boolValue];
        BOOL needsDockExtra = wantDockExtra && ![tile[@"dock-extra"] boolValue];
        if (![currentURL isEqual:expectedURL] && ![[NSURL URLWithString:currentURL].path isEqual:targetPath]) {
            NSMutableDictionary *mutEntry = [entry mutableCopy];
            NSMutableDictionary *mutTile = [tile mutableCopy];
            mutTile[@"file-data"] = @{
                @"_CFURLString": expectedURL,
                @"_CFURLStringType": @15,
            };
            mutTile[@"file-label"] = targetLabel;
            if (wantDockExtra) mutTile[@"dock-extra"] = @YES;
            [mutTile removeObjectForKey:@"book"]; // Force Dock to rebind cleanly to targetPath.
            mutEntry[@"tile-data"] = mutTile;
            [result addObject:mutEntry];
            changed = YES;
        } else if (staleRawIDLabel || needsDockExtra) {
            NSMutableDictionary *mutEntry = [entry mutableCopy];
            NSMutableDictionary *mutTile = [tile mutableCopy];
            if (staleRawIDLabel) mutTile[@"file-label"] = targetLabel;
            if (needsDockExtra) mutTile[@"dock-extra"] = @YES;
            mutEntry[@"tile-data"] = mutTile;
            [result addObject:mutEntry];
            changed = YES;
        } else {
            [result addObject:entry];
        }
    }
    return changed ? result : nil;
}

void sd_dock_update_pin(NSString *fid, NSURL *bundle, NSString *label) {
    if (![SDFolderStore isValidFolderID:fid]) return;
    BOOL hasPlugin = NO;
    if (bundle) {
        NSURL *plug = [bundle URLByAppendingPathComponent:@"Contents/PlugIns/SDFolderDockTile.docktileplugin" isDirectory:YES];
        BOOL isDir = NO;
        hasPlugin = [NSFileManager.defaultManager fileExistsAtPath:plug.path isDirectory:&isDir] && isDir;
    }
    NSDictionary *valid = @{fid: bundle ? @{@"path": bundle.path, @"label": label ?: fid, @"dockExtra": @(hasPlugin)} : @{@"deleted": @YES}};
    NSUserDefaults *dock = [[NSUserDefaults alloc] initWithSuiteName:@"com.apple.dock"];
    NSArray *apps = [dock arrayForKey:@"persistent-apps"];
    NSArray *updated = sd_dock_filter_persistent_apps(apps, valid, nil);
    if (updated && [[dock arrayForKey:@"persistent-apps"] isEqual:apps]) {
        [dock setObject:updated forKey:@"persistent-apps"];
        [dock synchronize];
        sd_dock_refresh_icon_cache();
    }
}

static NSMutableSet<NSString *> *sd_pending_unpin_paths(void) {
    static NSMutableSet<NSString *> *paths;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ paths = [NSMutableSet new]; });
    return paths;
}

static dispatch_queue_t sd_dock_refresh_queue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("local.signaldeck.dock-refresh", DISPATCH_QUEUE_SERIAL); });
    return q;
}

static BOOL g_dockRefreshNeedsIconCache = NO;
static BOOL g_dockRefreshForceRelayout = NO;

BOOL sd_dock_refresh_should_restart(BOOL needIconCache, BOOL didModifyPersistentApps, BOOL forceRelayout) {
    return needIconCache || didModifyPersistentApps || forceRelayout;
}

static void sd_dock_schedule_refresh(BOOL needIconCache, BOOL forceRelayout) {
    // Only refresh Dock inside the real SignalDeck host app (never from unit tests).
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"local.signaldeck.app"]) return;
    static dispatch_block_t pending = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (needIconCache) g_dockRefreshNeedsIconCache = YES;
        if (forceRelayout) g_dockRefreshForceRelayout = YES;
        if (pending) dispatch_block_cancel(pending);
        dispatch_block_t block = dispatch_block_create(0, ^{
            pending = nil;
            BOOL wantIconCache = g_dockRefreshNeedsIconCache;
            BOOL wantForceRelayout = g_dockRefreshForceRelayout;
            g_dockRefreshNeedsIconCache = NO;
            g_dockRefreshForceRelayout = NO;
            NSSet<NSString *> *unpinPaths = sd_pending_unpin_paths().copy;
            [sd_pending_unpin_paths() removeAllObjects];
            dispatch_async(sd_dock_refresh_queue(), ^{
                // Apply pending unpins RIGHT BEFORE restarting Dock (after Dock.app's
                // drag-settle animation has finished flushing persistent-apps to cfprefsd).
                BOOL didModify = NO;
                if (unpinPaths.count) {
                    CFStringRef domain = CFSTR("com.apple.dock");
                    CFPreferencesAppSynchronize(domain);
                    CFPropertyListRef raw = CFPreferencesCopyAppValue(CFSTR("persistent-apps"), domain);
                    if (raw) {
                        NSArray *apps = (__bridge_transfer NSArray *)raw;
                        NSArray *updated = sd_dock_remove_apps_from_persistent_apps(apps, unpinPaths);
                        sd_logf("dock-drag", "refresh unpin targets=%lu apps=%lu updated=%lu relayout=%d",
                                (unsigned long)unpinPaths.count, (unsigned long)apps.count,
                                (unsigned long)(updated ? updated.count : 0), wantForceRelayout);
                        if (updated) {
                            CFPreferencesSetAppValue(CFSTR("persistent-apps"), (__bridge CFPropertyListRef)updated, domain);
                            CFPreferencesAppSynchronize(domain);
                            didModify = YES;
                        }
                    }
                } else {
                    sd_logf("dock-drag", "refresh iconcache only (no unpins)");
                }
                if (!sd_dock_refresh_should_restart(wantIconCache, didModify, wantForceRelayout)) {
                    sd_logf("dock-drag", "refresh skipped (no-op, updated=0)");
                    return;
                }
                // macOS 27 Dock serves stale UIElement icons from com.apple.dock.iconcache
                // even across restarts and CFBundleVersion bumps. Clearing only the user's
                // Dock iconcache file lets Dock immediately display the fresh folder .icns.
                char cacheDir[PATH_MAX];
                if (confstr(_CS_DARWIN_USER_CACHE_DIR, cacheDir, sizeof(cacheDir)) > 0) {
                    NSString *cachePath = [[NSString stringWithUTF8String:cacheDir]
                                           stringByAppendingPathComponent:@"com.apple.dock.iconcache"];
                    unlink(cachePath.fileSystemRepresentation);
                }
                NSTask *task = [NSTask new];
                task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/killall"];
                // Use SIGKILL when unpinning/relayouting so exiting Dock.app cannot flush its stale
                // in-memory persistent-apps back to cfprefsd and overwrite our removal.
                task.arguments = (didModify || wantForceRelayout) ? @[@"-9", @"Dock"] : @[@"Dock"];
                task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
                task.standardError = [NSFileHandle fileHandleWithNullDevice];
                if ([task launchAndReturnError:nil]) {
                    [task waitUntilExit];
                }
                // Guard against Dock.app flushing a dirty in-memory drag reorder:
                // re-verify persistent-apps once after Dock exits and strip any survivor.
                if (didModify || wantForceRelayout) {
                    usleep(180000);
                    CFStringRef domain = CFSTR("com.apple.dock");
                    CFPreferencesAppSynchronize(domain);
                    CFPropertyListRef postRaw = CFPreferencesCopyAppValue(CFSTR("persistent-apps"), domain);
                    if (postRaw) {
                        NSArray *postApps = (__bridge_transfer NSArray *)postRaw;
                        NSArray *postUpdated = sd_dock_remove_apps_from_persistent_apps(postApps, unpinPaths);
                        if (postUpdated) {
                            sd_logf("dock-drag", "post-killall survivor stripped apps=%lu -> %lu",
                                    (unsigned long)postApps.count, (unsigned long)postUpdated.count);
                            CFPreferencesSetAppValue(CFSTR("persistent-apps"), (__bridge CFPropertyListRef)postUpdated, domain);
                            CFPreferencesAppSynchronize(domain);
                            NSTask *retry = [NSTask new];
                            retry.executableURL = [NSURL fileURLWithPath:@"/usr/bin/killall"];
                            retry.arguments = @[@"-9", @"Dock"];
                            retry.standardOutput = [NSFileHandle fileHandleWithNullDevice];
                            retry.standardError = [NSFileHandle fileHandleWithNullDevice];
                            [retry launchAndReturnError:nil];
                        }
                    }
                }
            });
        });
        pending = block;
        // 450ms coalesce lets Dock.app finish any drag-drop reorder flush before we strip
        // unpinned apps from persistent-apps and reload the folder icon cache.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(450 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), block);
    });
}

static void sd_dock_enqueue_unpin_ex(NSString *appPath, BOOL forceRelayout) {
    if (!appPath.length) return;
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"local.signaldeck.app"]) return;
    NSString *norm = [appPath stringByStandardizingPath];
    sd_logf("dock-drag", "enqueue_unpin path=%s relayout=%d", norm.UTF8String, forceRelayout);
    dispatch_async(dispatch_get_main_queue(), ^{
        [sd_pending_unpin_paths() addObject:norm];
        sd_dock_schedule_refresh(NO, forceRelayout);
    });
}

void sd_dock_enqueue_unpin(NSString *appPath) {
    sd_dock_enqueue_unpin_ex(appPath, NO);
}

void sd_dock_refresh_icon_cache(void) {
    sd_dock_schedule_refresh(YES, NO);
}

NSArray *sd_dock_remove_apps_from_persistent_apps(NSArray *persistentApps, NSSet<NSString *> *appPaths) {
    if (![persistentApps isKindOfClass:NSArray.class] || !appPaths.count) return nil;
    NSMutableSet<NSString *> *targets = [NSMutableSet setWithCapacity:appPaths.count];
    for (NSString *p in appPaths) {
        if ([p isKindOfClass:NSString.class] && p.length) {
            [targets addObject:[p stringByStandardizingPath]];
        }
    }
    if (!targets.count) return nil;
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:persistentApps.count];
    BOOL removed = NO;
    for (id raw in persistentApps) {
        if (![raw isKindOfClass:NSDictionary.class]) {
            [result addObject:raw];
            continue;
        }
        NSDictionary *tile = raw[@"tile-data"];
        NSString *bid = [tile isKindOfClass:NSDictionary.class] ? tile[@"bundle-identifier"] : nil;
        if ([bid isKindOfClass:NSString.class] && [bid hasPrefix:@"local.signaldeck.folder."]) {
            [result addObject:raw];
            continue;
        }
        NSDictionary *fileData = [tile isKindOfClass:NSDictionary.class] ? tile[@"file-data"] : nil;
        NSString *urlStr = [fileData isKindOfClass:NSDictionary.class] ? fileData[@"_CFURLString"] : nil;
        NSString *path = ([urlStr isKindOfClass:NSString.class] && urlStr.length)
            ? [[NSURL URLWithString:urlStr].path stringByStandardizingPath]
            : nil;
        if (path.length && [targets containsObject:path]) {
            removed = YES;
            continue;
        }
        [result addObject:raw];
    }
    return removed ? result : nil;
}

NSArray *sd_dock_remove_app_from_persistent_apps(NSArray *persistentApps, NSString *appPath) {
    if (!appPath.length) return nil;
    return sd_dock_remove_apps_from_persistent_apps(persistentApps, [NSSet setWithObject:appPath]);
}

BOOL sd_dock_remove_app_from_dock(NSString *appPath) {
    if (!appPath.length) return NO;
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"local.signaldeck.app"]) return NO;
    sd_dock_enqueue_unpin(appPath);
    return YES;
}

BOOL sd_dock_persistent_apps_contains_path(NSArray *persistentApps, NSString *appPath) {
    if (![persistentApps isKindOfClass:NSArray.class] || !appPath.length) return NO;
    NSString *normTarget = [appPath stringByStandardizingPath];
    for (id raw in persistentApps) {
        if (![raw isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *tile = raw[@"tile-data"];
        if (![tile isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *fileData = tile[@"file-data"];
        NSString *urlStr = [fileData isKindOfClass:NSDictionary.class] ? fileData[@"_CFURLString"] : nil;
        if (![urlStr isKindOfClass:NSString.class] || !urlStr.length) continue;
        NSString *path = [[NSURL URLWithString:urlStr].path stringByStandardizingPath];
        if (path.length && [path isEqualToString:normTarget]) return YES;
    }
    return NO;
}

static NSString *sd_ax_string_attr(AXUIElementRef el, CFStringRef attr) {
    CFTypeRef ref = NULL;
    if (AXUIElementCopyAttributeValue(el, attr, &ref) != kAXErrorSuccess || !ref) return nil;
    NSString *out = [(__bridge id)ref isKindOfClass:NSString.class] ? [(__bridge NSString *)ref copy] : nil;
    CFRelease(ref);
    return out;
}

static AXUIElementRef sd_ax_find_menu_item_matching(AXUIElementRef menu, NSArray<NSString *> *titles) {
    if (!menu) return NULL;
    CFTypeRef kids = NULL;
    if (AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute, &kids) != kAXErrorSuccess || !kids) return NULL;
    AXUIElementRef found = NULL;
    for (id child in (__bridge NSArray *)kids) {
        AXUIElementRef el = (__bridge AXUIElementRef)child;
        NSString *title = sd_ax_string_attr(el, kAXTitleAttribute);
        if (title.length && [titles containsObject:title]) {
            found = (AXUIElementRef)CFRetain(el);
            break;
        }
    }
    CFRelease(kids);
    return found;
}

static void enumerateDockAXItems(void (^visitor)(AXUIElementRef el, BOOL *stop));

NSArray<NSString *> *sd_dock_localized_menu_titles(NSString *key, NSArray<NSString *> *fallbacks) {
    NSMutableArray<NSString *> *titles = [NSMutableArray new];
    if (key.length) {
        NSBundle *dockBundle = [NSBundle bundleWithPath:@"/System/Library/CoreServices/Dock.app"];
        if (dockBundle) {
            NSString *loc = [dockBundle localizedStringForKey:key value:@"" table:@"DockMenus"];
            if (loc.length && ![loc isEqualToString:key]) {
                [titles addObject:loc];
            }
        }
    }
    for (NSString *fb in fallbacks) {
        if (fb.length && ![titles containsObject:fb]) [titles addObject:fb];
    }
    return titles;
}

BOOL sd_dock_ax_show_menu_triggered(AXError err) {
    // AXShowMenu can return immediately (kAXErrorSuccess) or time out while the menu is open (kAXErrorCannotComplete).
    return err == kAXErrorSuccess || err == kAXErrorCannotComplete;
}

BOOL sd_dock_ax_keep_item_is_checked(NSString *markChar, id value) {
    if ([markChar isKindOfClass:NSString.class] && markChar.length > 0) return YES;
    if ([value respondsToSelector:@selector(boolValue)] && [value boolValue]) return YES;
    return NO;
}

SDDockAXPinState sd_dock_ax_list_has_pinned_path(NSArray<NSDictionary *> *items, NSString *appPath) {
    if (!appPath.length || ![items isKindOfClass:NSArray.class] || !items.count) return SDDockAXPinUnknown;
    NSString *normTarget = [appPath stringByStandardizingPath];
    for (NSDictionary *entry in items) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *subrole = [entry[@"subrole"] isKindOfClass:NSString.class] ? entry[@"subrole"] : @"";
        if ([subrole isEqualToString:@"AXSeparatorDockItem"]) {
            return SDDockAXPinNotPinned;
        }
        NSString *p = [entry[@"path"] isKindOfClass:NSString.class] ? entry[@"path"] : @"";
        if (p.length && [[p stringByStandardizingPath] isEqualToString:normTarget]) {
            return SDDockAXPinPinned;
        }
    }
    return SDDockAXPinNotPinned;
}

SDDockAXPinState sd_dock_live_pin_state(NSString *appPath) {
    if (!appPath.length || !AXIsProcessTrusted()) return SDDockAXPinUnknown;
    NSMutableArray<NSDictionary *> *items = [NSMutableArray new];
    enumerateDockAXItems(^(AXUIElementRef el, BOOL *stop) {
        NSString *subrole = sd_ax_string_attr(el, kAXSubroleAttribute) ?: @"";
        NSString *itemPath = @"";
        if (![subrole isEqualToString:@"AXSeparatorDockItem"]) {
            CFTypeRef urlRef = NULL;
            if (AXUIElementCopyAttributeValue(el, kAXURLAttribute, &urlRef) == kAXErrorSuccess && urlRef) {
                id val = (__bridge id)urlRef;
                NSURL *u = [val isKindOfClass:NSURL.class] ? val : ([val isKindOfClass:NSString.class] ? [NSURL URLWithString:val] : nil);
                itemPath = u.path.stringByStandardizingPath ?: @"";
                CFRelease(urlRef);
            }
        }
        [items addObject:@{ @"subrole": subrole, @"path": itemPath }];
        if ([subrole isEqualToString:@"AXSeparatorDockItem"]) {
            *stop = YES;
        }
    });
    return sd_dock_ax_list_has_pinned_path(items, appPath);
}

BOOL sd_dock_needs_fallback_after_ax_outcome(SDDockAXUnpinOutcome outcome,
                                             SDDockAXPinState liveState,
                                             BOOL cfprefsPinned) {
    if (outcome == SDDockAXUnpinNotPinned) return NO;
    // Running pinned app: macOS leaves it left of the divider until quit, so relayout Dock
    // to immediately move the running tile across the divider to the right section.
    if (outcome == SDDockAXUnpinUncheckedKeep) return YES;
    if (liveState == SDDockAXPinNotPinned) return NO;
    if (liveState == SDDockAXPinPinned) return YES;
    return cfprefsPinned;
}

BOOL sd_dock_should_unpin_after_url_drop(BOOL fromFinder,
                                         BOOL isMenuBarSurface,
                                         NSString *path,
                                         BOOL itemInFolder) {
    return !fromFinder && !isMenuBarSurface && itemInFolder &&
           [path.pathExtension.lowercaseString isEqualToString:@"app"];
}

static AXUIElementRef sd_ax_find_dock_menu(AXUIElementRef targetItem,
                                           AXUIElementRef dockAX,
                                           const char **outVia) {
    CFTypeRef shownRef = NULL;
    if (AXUIElementCopyAttributeValue(targetItem, CFSTR("AXShownMenuUIElement"), &shownRef) == kAXErrorSuccess && shownRef) {
        if (outVia) *outVia = "AXShownMenuUIElement";
        return (AXUIElementRef)shownRef;
    }
    CFTypeRef kids = NULL;
    if (AXUIElementCopyAttributeValue(targetItem, kAXChildrenAttribute, &kids) == kAXErrorSuccess && kids) {
        AXUIElementRef found = NULL;
        for (id child in (__bridge NSArray *)kids) {
            AXUIElementRef el = (__bridge AXUIElementRef)child;
            if ([sd_ax_string_attr(el, kAXRoleAttribute) isEqualToString:@"AXMenu"]) {
                found = (AXUIElementRef)CFRetain(el);
                break;
            }
        }
        CFRelease(kids);
        if (found) {
            if (outVia) *outVia = "target.AXChildren";
            return found;
        }
    }
    if (dockAX) {
        CFTypeRef dkids = NULL;
        if (AXUIElementCopyAttributeValue(dockAX, kAXChildrenAttribute, &dkids) == kAXErrorSuccess && dkids) {
            AXUIElementRef found = NULL;
            for (id child in (__bridge NSArray *)dkids) {
                AXUIElementRef el = (__bridge AXUIElementRef)child;
                if ([sd_ax_string_attr(el, kAXRoleAttribute) isEqualToString:@"AXMenu"]) {
                    found = (AXUIElementRef)CFRetain(el);
                    break;
                }
            }
            CFRelease(dkids);
            if (found) {
                if (outVia) *outVia = "dockAX.AXChildren";
                return found;
            }
        }
    }
    return NULL;
}

SDDockAXUnpinOutcome sd_dock_unpin_app_via_ax(NSString *appPath) {
    if (!appPath.length || !AXIsProcessTrusted()) return SDDockAXUnpinFailed;
    NSString *normTarget = [appPath stringByStandardizingPath];
    NSRunningApplication *dockApp = nil;
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([app.bundleIdentifier isEqual:@"com.apple.dock"]) { dockApp = app; break; }
    }
    AXUIElementRef dockAX = dockApp ? AXUIElementCreateApplication(dockApp.processIdentifier) : NULL;
    if (dockAX) AXUIElementSetMessagingTimeout(dockAX, 0.35f);

    __block AXUIElementRef targetItem = NULL;
    enumerateDockAXItems(^(AXUIElementRef el, BOOL *stop) {
        CFTypeRef urlRef = NULL;
        if (AXUIElementCopyAttributeValue(el, kAXURLAttribute, &urlRef) != kAXErrorSuccess || !urlRef) return;
        id val = (__bridge id)urlRef;
        NSURL *u = [val isKindOfClass:NSURL.class] ? val : ([val isKindOfClass:NSString.class] ? [NSURL URLWithString:val] : nil);
        NSString *itemPath = u.path.stringByStandardizingPath;
        CFRelease(urlRef);
        if (itemPath.length && [itemPath isEqualToString:normTarget]) {
            targetItem = (AXUIElementRef)CFRetain(el);
            *stop = YES;
        }
    });
    if (!targetItem) {
        if (dockAX) CFRelease(dockAX);
        sd_logf("dock-drag", "remove_via_ax path=%s target=0", normTarget.UTF8String);
        return SDDockAXUnpinFailed;
    }
    AXUIElementSetMessagingTimeout(targetItem, 0.35f);

    NSArray<NSString *> *optionsTitles = sd_dock_localized_menu_titles(@"OPTIONS", @[@"Options", @"Параметры"]);
    NSArray<NSString *> *removeTitles = sd_dock_localized_menu_titles(@"REMOVE_FROM_DOCK", @[@"Remove from Dock", @"Удалить из Dock"]);
    NSArray<NSString *> *keepTitles = sd_dock_localized_menu_titles(@"KEEP_IN_DOCK", @[@"Keep in Dock", @"Оставить в Dock"]);

    NSTimeInterval t0 = NSProcessInfo.processInfo.systemUptime;
    __block _Atomic(int) showDone = 0;
    __block _Atomic(int) showErr = kAXErrorSuccess;
    AXUIElementRef targetForShow = (AXUIElementRef)CFRetain(targetItem);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        AXError err = AXUIElementPerformAction(targetForShow, kAXShowMenuAction);
        atomic_store(&showErr, (int)err);
        atomic_store(&showDone, 1);
        CFRelease(targetForShow);
    });

    AXUIElementRef menu = NULL;
    const char *foundVia = "none";
    for (int attempt = 0; attempt < 30 && !menu; attempt++) {
        usleep(20000);
        menu = sd_ax_find_dock_menu(targetItem, dockAX, &foundVia);
        if (menu) break;
        if (atomic_load(&showDone) && !sd_dock_ax_show_menu_triggered((AXError)atomic_load(&showErr))) {
            break;
        }
    }

    SDDockAXUnpinOutcome outcome = SDDockAXUnpinFailed;
    BOOL foundOpts = NO;
    const char *matchedAction = "none";
    AXError pressErr = kAXErrorFailure;
    NSMutableArray<NSString *> *seenSubItems = [NSMutableArray new];
    if (menu) {
        AXUIElementSetMessagingTimeout(menu, 0.35f);
        AXUIElementRef optionsItem = sd_ax_find_menu_item_matching(menu, optionsTitles);
        if (optionsItem) {
            foundOpts = YES;
            AXUIElementSetMessagingTimeout(optionsItem, 0.35f);
            CFTypeRef subKids = NULL;
            if (AXUIElementCopyAttributeValue(optionsItem, kAXChildrenAttribute, &subKids) == kAXErrorSuccess && subKids) {
                for (id sub in (__bridge NSArray *)subKids) {
                    AXUIElementRef subMenu = (__bridge AXUIElementRef)sub;
                    AXUIElementSetMessagingTimeout(subMenu, 0.35f);
                    // Stopped apps show "Remove from Dock"; running pinned apps show checked "Keep in Dock".
                    AXUIElementRef actionItem = sd_ax_find_menu_item_matching(subMenu, removeTitles);
                    SDDockAXUnpinOutcome successOutcome = SDDockAXUnpinRemoved;
                    if (actionItem) {
                        matchedAction = "remove";
                    } else {
                        AXUIElementRef keepItem = sd_ax_find_menu_item_matching(subMenu, keepTitles);
                        if (keepItem) {
                            AXUIElementSetMessagingTimeout(keepItem, 0.35f);
                            NSString *mark = sd_ax_string_attr(keepItem, kAXMenuItemMarkCharAttribute);
                            CFTypeRef valRef = NULL;
                            id val = nil;
                            if (AXUIElementCopyAttributeValue(keepItem, kAXValueAttribute, &valRef) == kAXErrorSuccess && valRef) {
                                val = (__bridge_transfer id)valRef;
                            }
                            if (sd_dock_ax_keep_item_is_checked(mark, val)) {
                                actionItem = keepItem;
                                successOutcome = SDDockAXUnpinUncheckedKeep;
                                matchedAction = "keep_uncheck";
                            } else {
                                outcome = SDDockAXUnpinNotPinned;
                                matchedAction = "keep_unchecked";
                                CFRelease(keepItem);
                                break;
                            }
                        }
                    }
                    if (actionItem) {
                        AXUIElementSetMessagingTimeout(actionItem, 0.35f);
                        pressErr = AXUIElementPerformAction(actionItem, kAXPressAction);
                        if (pressErr == kAXErrorSuccess) outcome = successOutcome;
                        CFRelease(actionItem);
                        break;
                    }
                    CFTypeRef smKids = NULL;
                    if (AXUIElementCopyAttributeValue(subMenu, kAXChildrenAttribute, &smKids) == kAXErrorSuccess && smKids) {
                        for (id s in (__bridge NSArray *)smKids) {
                            NSString *t = sd_ax_string_attr((__bridge AXUIElementRef)s, kAXTitleAttribute);
                            if (t.length) [seenSubItems addObject:t];
                        }
                        CFRelease(smKids);
                    }
                }
                CFRelease(subKids);
            }
            CFRelease(optionsItem);
        }
        if (outcome != SDDockAXUnpinRemoved && outcome != SDDockAXUnpinUncheckedKeep) {
            AXUIElementPerformAction(menu, kAXCancelAction);
        }
        CFRelease(menu);
    }
    CFRelease(targetItem);
    if (dockAX) CFRelease(dockAX);
    double ms = (NSProcessInfo.processInfo.systemUptime - t0) * 1000.0;
    sd_logf("dock-drag", "remove_via_ax path=%s menu=%d via=%s opts=%d action=%s pressErr=%d outcome=%ld ms=%.1f seen=%s",
            normTarget.UTF8String, menu != NULL, foundVia, foundOpts, matchedAction, (int)pressErr, (long)outcome, ms,
            [[seenSubItems componentsJoinedByString:@"|"] UTF8String]);
    return outcome;
}

static BOOL sd_dock_is_app_pinned_now(NSString *appPath) {
    CFStringRef domain = CFSTR("com.apple.dock");
    CFPreferencesAppSynchronize(domain);
    CFPropertyListRef raw = CFPreferencesCopyAppValue(CFSTR("persistent-apps"), domain);
    if (!raw) return NO;
    NSArray *apps = (__bridge_transfer NSArray *)raw;
    return sd_dock_persistent_apps_contains_path(apps, appPath);
}

void sd_dock_unpin_app_without_blink(NSString *appPath) {
    if (!appPath.length) return;
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"local.signaldeck.app"]) return;
    NSString *pathCopy = [appPath stringByStandardizingPath];
    // Wait briefly so Dock.app finishes its drag-end settle animation before we query AXShowMenu.
    // Verify against Dock.app's live AXList (left of AXSeparatorDockItem), never stale cfprefsd.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(200 * NSEC_PER_MSEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (sd_dock_live_pin_state(pathCopy) == SDDockAXPinNotPinned) {
            sd_logf("dock-drag", "unpin_skip live_not_pinned path=%s", pathCopy.UTF8String);
            return;
        }
        SDDockAXUnpinOutcome outcome = sd_dock_unpin_app_via_ax(pathCopy);
        if (outcome == SDDockAXUnpinNotPinned) {
            sd_logf("dock-drag", "unpin_done zero_blink outcome=not_pinned path=%s", pathCopy.UTF8String);
            return;
        }
        if (outcome == SDDockAXUnpinUncheckedKeep) {
            sd_logf("dock-drag", "unpin_relayout running_app path=%s", pathCopy.UTF8String);
            sd_dock_enqueue_unpin_ex(pathCopy, YES);
            return;
        }
        SDDockAXPinState liveState = SDDockAXPinUnknown;
        int maxPolls = (outcome == SDDockAXUnpinRemoved) ? 6 : 2;
        for (int i = 0; i < maxPolls; i++) {
            usleep(100000);
            liveState = sd_dock_live_pin_state(pathCopy);
            if (liveState == SDDockAXPinNotPinned) break;
        }
        BOOL cfprefsPinned = (liveState == SDDockAXPinUnknown) ? sd_dock_is_app_pinned_now(pathCopy) : NO;
        sd_logf("dock-drag", "unpin_verify path=%s outcome=%ld live=%ld cfprefs=%d",
                pathCopy.UTF8String, (long)outcome, (long)liveState, cfprefsPinned);
        if (sd_dock_needs_fallback_after_ax_outcome(outcome, liveState, cfprefsPinned)) {
            sd_dock_enqueue_unpin_ex(pathCopy, NO);
        }
    });
}

BOOL sd_dock_folder_remove_bundle(NSString *folderID, NSURL *helpersDir) {
    if (![SDFolderStore isValidFolderID:folderID] || !helpersDir) return NO;
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"local.signaldeck.folder.quit"
                                                                  object:folderID
                                                                userInfo:nil
                                                      deliverImmediately:YES];
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL removed = NO;
    NSURL *folderDir = [helpersDir URLByAppendingPathComponent:folderID isDirectory:YES];
    if ([fm fileExistsAtPath:folderDir.path]) {
        removed |= [fm removeItemAtURL:folderDir error:nil];
    }
    NSURL *legacy = [helpersDir URLByAppendingPathComponent:[folderID stringByAppendingString:@".app"] isDirectory:YES];
    if ([fm fileExistsAtPath:legacy.path]) {
        removed |= [fm removeItemAtURL:legacy error:nil];
    }
    return removed;
}

static void enumerateDockAXItems(void (^visitor)(AXUIElementRef el, BOOL *stop)) {
    if (!visitor || !AXIsProcessTrusted()) return;
    NSRunningApplication *dock = nil;
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([app.bundleIdentifier isEqual:@"com.apple.dock"]) { dock = app; break; }
    }
    if (!dock) return;
    AXUIElementRef dockAX = AXUIElementCreateApplication(dock.processIdentifier);
    if (!dockAX) return;
    AXUIElementSetMessagingTimeout(dockAX, 0.25f);
    CFTypeRef kids = NULL;
    BOOL stop = NO;
    if (AXUIElementCopyAttributeValue(dockAX, kAXChildrenAttribute, &kids) == kAXErrorSuccess && kids) {
        for (id child in (__bridge NSArray *)kids) {
            CFTypeRef roleRef = NULL;
            if (AXUIElementCopyAttributeValue((__bridge AXUIElementRef)child, kAXRoleAttribute, &roleRef) != kAXErrorSuccess || !roleRef)
                continue;
            BOOL isList = [(__bridge NSString *)roleRef isEqual:@"AXList"];
            CFRelease(roleRef);
            if (!isList) continue;
            CFTypeRef items = NULL;
            if (AXUIElementCopyAttributeValue((__bridge AXUIElementRef)child, kAXChildrenAttribute, &items) == kAXErrorSuccess && items) {
                for (id item in (__bridge NSArray *)items) {
                    visitor((__bridge AXUIElementRef)item, &stop);
                    if (stop) break;
                }
                CFRelease(items);
            }
            if (stop) break;
        }
        CFRelease(kids);
    }
    CFRelease(dockAX);
}

NSRect sd_dock_tile_frame_for_folder(NSString *folderID, NSURL *helpersDir) {
    if (![SDFolderStore isValidFolderID:folderID]) return NSZeroRect;
    NSURL *bundleURL = sd_dock_folder_find_bundle(folderID, helpersDir);
    NSString *targetPath = bundleURL.path;
    NSString *idToken = [@"/" stringByAppendingString:[folderID stringByAppendingString:@"/"]];
    NSString *legacyToken = [folderID stringByAppendingString:@".app"];
    __block NSRect found = NSZeroRect;
    enumerateDockAXItems(^(AXUIElementRef el, BOOL *stop) {
        CFTypeRef urlRef = NULL;
        if (AXUIElementCopyAttributeValue(el, kAXURLAttribute, &urlRef) != kAXErrorSuccess || !urlRef) return;
        NSString *path = ((__bridge NSURL *)urlRef).path ?: @"";
        BOOL match = (targetPath.length && [path isEqual:targetPath]) ||
                     [path containsString:idToken] ||
                     [path hasSuffix:legacyToken];
        CFRelease(urlRef);
        if (!match) return;
        CGPoint pos = CGPointZero;
        CGSize sz = CGSizeZero;
        CFTypeRef pRef = NULL, sRef = NULL;
        if (AXUIElementCopyAttributeValue(el, kAXPositionAttribute, &pRef) == kAXErrorSuccess && pRef) {
            AXValueGetValue((AXValueRef)pRef, kAXValueCGPointType, &pos);
            CFRelease(pRef);
        }
        if (AXUIElementCopyAttributeValue(el, kAXSizeAttribute, &sRef) == kAXErrorSuccess && sRef) {
            AXValueGetValue((AXValueRef)sRef, kAXValueCGSizeType, &sz);
            CFRelease(sRef);
        }
        // AX coordinates originate at the primary screen's top-left corner.
        CGFloat mainH = NSScreen.screens.firstObject ? NSHeight(NSScreen.screens.firstObject.frame) : 0;
        if (sz.width > 0 && sz.height > 0) {
            found = NSMakeRect(pos.x, mainH - pos.y - sz.height, sz.width, sz.height);
            *stop = YES;
        }
    });
    return found;
}

NSDictionary<NSString *, NSString *> *sd_dock_badge_labels(void) {
    NSMutableDictionary<NSString *, NSString *> *badges = [NSMutableDictionary new];
    enumerateDockAXItems(^(AXUIElementRef el, BOOL *stop) {
        (void)stop;
        CFTypeRef stRef = NULL;
        if (AXUIElementCopyAttributeValue(el, CFSTR("AXStatusLabel"), &stRef) != kAXErrorSuccess || !stRef) return;
        NSString *label = [(__bridge id)stRef isKindOfClass:NSString.class] ? (__bridge NSString *)stRef : @"";
        if (label.length) {
            CFTypeRef urlRef = NULL, titleRef = NULL;
            if (AXUIElementCopyAttributeValue(el, kAXURLAttribute, &urlRef) == kAXErrorSuccess && urlRef) {
                NSString *path = ((__bridge NSURL *)urlRef).path;
                if (path.length) badges[path] = [label copy];
                CFRelease(urlRef);
            }
            if (AXUIElementCopyAttributeValue(el, kAXTitleAttribute, &titleRef) == kAXErrorSuccess && titleRef) {
                NSString *title = (__bridge NSString *)titleRef;
                if (title.length) badges[title] = [label copy];
                CFRelease(titleRef);
            }
        }
        CFRelease(stRef);
    });
    return badges;
}

BOOL sd_dock_badge_changed(NSString *folderID, NSString *label, NSMutableDictionary<NSString *, NSString *> *lastSent) {
    if (!folderID.length || !lastSent) return NO;
    NSString *next = label ?: @"";
    NSString *prev = lastSent[folderID];
    if (prev && [prev isEqualToString:next]) return NO;
    lastSent[folderID] = next;
    return YES;
}

NSString *sd_folder_aggregate_badge(SDFolder *folder, NSDictionary<NSString *, NSString *> *badges) {
    if (!folder || !badges.count) return @"";
    NSInteger sum = 0;
    BOOL hasDot = NO;
    for (SDFolderItem *item in folder.items) {
        NSString *label = badges[item.path] ?: badges[item.name];
        if (!label.length) continue;
        NSScanner *scanner = [NSScanner scannerWithString:label];
        NSInteger n = 0;
        if ([scanner scanInteger:&n] && scanner.isAtEnd && n > 0) sum += n;
        else hasDot = YES;
    }
    if (sum > 0) return sum > 99 ? @"99+" : [NSString stringWithFormat:@"%ld", (long)sum];
    return hasDot ? @"•" : @"";
}

void sd_dock_folder_send_badge(NSString *folderID, NSString *label) {
    if (!folderID.length) return;
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"local.signaldeck.folder.badge"
                                                                  object:folderID
                                                                userInfo:@{ @"label": label ?: @"" }
                                                      deliverImmediately:YES];
}

void sd_dock_folder_send_reload_icon(NSString *folderID) {
    if (!folderID.length) return;
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"local.signaldeck.folder.reloadIcon"
                                                                  object:folderID
                                                                userInfo:nil
                                                      deliverImmediately:YES];
}

BOOL sd_dock_folder_allow_relaunch(NSString *folderID, NSTimeInterval now) {
    static NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *history;
    if (!folderID.length) return NO;
    if (!history) history = [NSMutableDictionary new];
    NSMutableArray<NSNumber *> *times = history[folderID];
    if (!times) history[folderID] = times = [NSMutableArray new];
    while (times.count && now - times.firstObject.doubleValue > 30.0) [times removeObjectAtIndex:0];
    if (times.count >= 3) return NO;
    [times addObject:@(now)];
    return YES;
}

BOOL sd_dock_folder_launch(NSString *folderID, NSURL *helpersDir) {
    if (![SDFolderStore isValidFolderID:folderID] || !helpersDir) return NO;
    NSURL *bundleURL = sd_dock_folder_find_bundle(folderID, helpersDir);
    if (!bundleURL) return NO;
    NSString *bid = [@"local.signaldeck.folder." stringByAppendingString:folderID];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([app.bundleIdentifier isEqual:bid]) {
            if ([app.bundleURL.path isEqual:bundleURL.path]) return YES;
            // Old bundle path (e.g. migration from <id>.app to <id>/<Name>.app): restart on the new path.
            [app terminate];
            break;
        }
    }
    if (!sd_dock_folder_allow_relaunch(folderID, NSProcessInfo.processInfo.systemUptime)) return NO;
    NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration new];
    cfg.activates = NO;
    cfg.arguments = @[@"--background"];
    [NSWorkspace.sharedWorkspace openApplicationAtURL:bundleURL configuration:cfg completionHandler:nil];
    return YES;
}
