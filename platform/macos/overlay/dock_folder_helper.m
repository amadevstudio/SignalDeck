#import "dock_folder_helper.h"
#import <ApplicationServices/ApplicationServices.h>
#import <CoreServices/CoreServices.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSImage *itemIconForFolder(SDFolderItem *item) {
    NSString *path = item.path;
    if (!path.length && item.bundleID.length) {
        NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:item.bundleID];
        path = url.path;
    }
    if (path.length && [NSFileManager.defaultManager fileExistsAtPath:path]) {
        // Read nested helper bundles' own CFBundleIconFile directly so apps like
        // ChatGPT Dot (Spot.app) don't inherit their parent app's icon.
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
    NSAppearance *app = NSApp.effectiveAppearance ?: NSAppearance.currentDrawingAppearance;
    NSAppearanceName best = [app bestMatchFromAppearancesWithNames:@[NSAppearanceNameDarkAqua, NSAppearanceNameAqua]];
    return [best isEqualToString:NSAppearanceNameDarkAqua];
}

NSImage *sd_folder_render_icon_styled(SDFolder *folder, CGFloat size, BOOL dark) {
    return [NSImage imageWithSize:NSMakeSize(size, size) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        // Fill the macOS icon grid cleanly (matches dockie.dev / macOS 27 Liquid Glass folders,
        // avoiding the bright white sticker inside a black Dock container).
        CGFloat pad = size * 0.045;
        NSRect plate = NSInsetRect(rect, pad, pad);
        CGFloat radius = plate.size.width * 0.228;
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:plate xRadius:radius yRadius:radius];

        NSColor *topColor = dark
            ? [NSColor colorWithSRGBRed:0.19 green:0.19 blue:0.21 alpha:0.96]
            : [NSColor colorWithSRGBRed:0.96 green:0.96 blue:0.97 alpha:0.96];
        NSColor *botColor = dark
            ? [NSColor colorWithSRGBRed:0.09 green:0.09 blue:0.10 alpha:0.98]
            : [NSColor colorWithSRGBRed:0.87 green:0.87 blue:0.89 alpha:0.97];
        NSGradient *plateGrad = [[NSGradient alloc] initWithStartingColor:botColor endingColor:topColor];
        [plateGrad drawInBezierPath:bg angle:90];

        // Soft top-edge glass sheen inside the squircle.
        [NSGraphicsContext saveGraphicsState];
        [bg addClip];
        NSRect sheenRect = NSMakeRect(NSMinX(plate), NSMidY(plate), NSWidth(plate), NSHeight(plate) * 0.5);
        NSGradient *sheen = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1.0 alpha:0.0]
                                                          endingColor:[NSColor colorWithWhite:1.0 alpha:dark ? 0.06 : 0.30]];
        [sheen drawInRect:sheenRect angle:90];
        [NSGraphicsContext restoreGraphicsState];

        // Subtle crisp glass rim.
        NSColor *rimColor = dark
            ? [NSColor colorWithWhite:1.0 alpha:0.14]
            : [NSColor colorWithWhite:0.0 alpha:0.10];
        [rimColor setStroke];
        bg.lineWidth = MAX(1.0, size * 0.012);
        [bg stroke];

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
                drawRoundedMiniIcon(itemIconForFolder(items[(NSUInteger)i]), NSMakeRect(ox, oy, isz, isz), isz * 0.22);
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
            drawRoundedMiniIcon(itemIconForFolder(items[i]), NSMakeRect(x, y, cell, cell), cell * 0.22);
        }
        return YES;
    }];
}

NSImage *sd_folder_render_icon(SDFolder *folder, CGFloat size) {
    return sd_folder_render_icon_styled(folder, size, isDarkAppearance());
}

NSImage *sd_folder_render_menubar_icon(SDFolder *folder, CGFloat size) {
    return sd_folder_preview(folder, size, @{});
}

NSImage *sd_folder_preview(SDFolder *folder, CGFloat size, NSDictionary<NSString *,NSImage *> *icons) {
    NSArray<SDFolderItem *> *snapshot = folder.items.copy;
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
        [sd_folder_render_icon(folder, px) drawInRect:NSMakeRect(0, 0, px, px)];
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

NSURL *sd_dock_folder_find_bundle(NSString *folderID, NSURL *helpersDir) {
    if (![SDFolderStore isValidFolderID:folderID] || !helpersDir) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    // Prefer stable <helpersDir>/<folderID>.app so renames never invalidate Dock bookmarks.
    NSURL *stable = [helpersDir URLByAppendingPathComponent:[folderID stringByAppendingString:@".app"] isDirectory:YES];
    if ([fm fileExistsAtPath:stable.path]) return stable;
    // Fall back to legacy nested <helpersDir>/<folderID>/<Name>.app before migration.
    NSURL *folderDir = [helpersDir URLByAppendingPathComponent:folderID isDirectory:YES];
    NSArray<NSURL *> *kids = [fm contentsOfDirectoryAtURL:folderDir
                               includingPropertiesForKeys:nil
                                                  options:NSDirectoryEnumerationSkipsHiddenFiles
                                                    error:nil];
    for (NSURL *u in kids) {
        if ([u.pathExtension.lowercaseString isEqual:@"app"]) return u;
    }
    return nil;
}

static NSString *escapeStringsValue(NSString *s) {
    NSString *v = [s ?: @"" stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    v = [v stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    v = [v stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    return v;
}

NSURL *sd_dock_folder_write_bundle(SDFolder *folder,
                                   NSURL *helpersDir,
                                   NSString *helperBinaryPath,
                                   NSString *hostAppPath,
                                   NSError **outError) {
    if (!folder || ![SDFolderStore isValidFolderID:folder.folderID] || !helpersDir) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:helperBinaryPath]) {
        if (outError) *outError = [NSError errorWithDomain:@"SignalDeck" code:1 userInfo:@{ NSLocalizedDescriptionKey: @"Missing sd-folder-helper binary" }];
        return nil;
    }
    // Keep the .app path stable across renames (<helpersDir>/<folderID>.app) so Dock never shows "?".
    NSURL *bundleURL = [helpersDir URLByAppendingPathComponent:[folder.folderID stringByAppendingString:@".app"] isDirectory:YES];
    NSURL *stagingURL = [helpersDir URLByAppendingPathComponent:[NSString stringWithFormat:@".staging-%@-%@.app", folder.folderID, NSUUID.UUID.UUIDString] isDirectory:YES];

    NSURL *contents = [stagingURL URLByAppendingPathComponent:@"Contents" isDirectory:YES];
    NSURL *macos = [contents URLByAppendingPathComponent:@"MacOS" isDirectory:YES];
    NSURL *resources = [contents URLByAppendingPathComponent:@"Resources" isDirectory:YES];
    if (![fm createDirectoryAtURL:macos withIntermediateDirectories:YES attributes:nil error:outError] ||
        ![fm createDirectoryAtURL:resources withIntermediateDirectories:YES attributes:nil error:outError]) {
        [fm removeItemAtURL:stagingURL error:nil];
        return nil;
    }
    NSURL *execURL = [macos URLByAppendingPathComponent:@"SDFolderHelper"];
    if (![fm copyItemAtURL:[NSURL fileURLWithPath:helperBinaryPath] toURL:execURL error:outError]) {
        [fm removeItemAtURL:stagingURL error:nil];
        return nil;
    }
    [fm setAttributes:@{ NSFilePosixPermissions: @0755 } ofItemAtPath:execURL.path error:nil];

    NSURL *icnsURL = [resources URLByAppendingPathComponent:@"AppIcon.icns"];
    if (!sd_folder_write_icns(folder, icnsURL)) {
        if (outError) *outError = [NSError errorWithDomain:@"SignalDeck" code:2 userInfo:@{ NSLocalizedDescriptionKey: @"Failed to write AppIcon.icns" }];
        [fm removeItemAtURL:stagingURL error:nil];
        return nil;
    }

    // Write localized display name so Dock & Finder show the human folder name for <folderID>.app.
    NSString *escName = escapeStringsValue(folder.name);
    NSString *stringsContent = [NSString stringWithFormat:@"\"CFBundleDisplayName\" = \"%@\";\n\"CFBundleName\" = \"%@\";\n", escName, escName];
    for (NSString *lproj in @[@"en.lproj", @"Base.lproj"]) {
        NSURL *lprojDir = [resources URLByAppendingPathComponent:lproj isDirectory:YES];
        [fm createDirectoryAtURL:lprojDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSURL *stringsURL = [lprojDir URLByAppendingPathComponent:@"InfoPlist.strings"];
        [stringsContent writeToURL:stringsURL atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }

    NSDictionary *plist = @{
        @"CFBundleName": folder.name,
        @"CFBundleDisplayName": folder.name,
        @"LSHasLocalizedDisplayName": @YES,
        @"CFBundleExecutable": @"SDFolderHelper",
        @"CFBundleIconFile": @"AppIcon",
        @"CFBundleIdentifier": [@"local.signaldeck.folder." stringByAppendingString:folder.folderID],
        @"CFBundlePackageType": @"APPL",
        @"CFBundleShortVersionString": @"1.0.0",
        @"CFBundleVersion": @"1",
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
    };
    NSURL *plistURL = [contents URLByAppendingPathComponent:@"Info.plist"];
    NSData *plistData = [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListXMLFormat_v1_0 options:0 error:outError];
    if (!plistData || ![plistData writeToURL:plistURL options:NSDataWritingAtomic error:outError]) {
        [fm removeItemAtURL:stagingURL error:nil];
        return nil;
    }

    if (!codesign_adhoc(execURL) || !codesign_adhoc(stagingURL)) {
        if (outError) *outError = [NSError errorWithDomain:@"SignalDeck" code:3 userInfo:@{ NSLocalizedDescriptionKey: @"Failed to sign folder helper" }];
        [fm removeItemAtURL:stagingURL error:nil];
        return nil;
    }

    // Atomically swap staged bundle into place so a failed build/sign never destroys the previous helper.
    if ([fm fileExistsAtPath:bundleURL.path]) {
        if (![fm replaceItemAtURL:bundleURL withItemAtURL:stagingURL backupItemName:nil options:0 resultingItemURL:NULL error:outError]) {
            [fm removeItemAtURL:stagingURL error:nil];
            return nil;
        }
    } else if (![fm moveItemAtURL:stagingURL toURL:bundleURL error:outError]) {
        [fm removeItemAtURL:stagingURL error:nil];
        return nil;
    }

    // Only remove legacy nested <helpersDir>/<folderID>/<Name>.app AFTER the new bundle is safely in place.
    NSURL *legacyDir = [helpersDir URLByAppendingPathComponent:folder.folderID isDirectory:YES];
    BOOL isDir = NO;
    if ([fm fileExistsAtPath:legacyDir.path isDirectory:&isDir] && isDir) {
        [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"local.signaldeck.folder.quit"
                                                                      object:folder.folderID
                                                                    userInfo:nil
                                                          deliverImmediately:YES];
        [fm removeItemAtURL:legacyDir error:nil];
    }

    // Bump bundle directory mtime so IconServices invalidates cached icons for <folderID>.app.
    [fm setAttributes:@{ NSFileModificationDate: NSDate.date } ofItemAtPath:bundleURL.path error:nil];
    // Notify LaunchServices, Finder/Dock and any running helper to refresh display name & icon cache.
    LSRegisterURL((__bridge CFURLRef)bundleURL, true);
    [NSWorkspace.sharedWorkspace noteFileSystemChanged:bundleURL.path];
    sd_dock_folder_send_reload_icon(folder.folderID);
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

        if (!info || !exists(targetPath)) {
            changed = YES;
            continue; // Remove deleted or broken SignalDeck folder entry.
        }

        NSString *expectedURL = [NSURL fileURLWithPath:targetPath isDirectory:YES].absoluteString;
        NSDictionary *fileData = [tile[@"file-data"] isKindOfClass:NSDictionary.class] ? tile[@"file-data"] : nil;
        NSString *currentURL = [fileData[@"_CFURLString"] isKindOfClass:NSString.class] ? fileData[@"_CFURLString"] : @"";
        NSString *normCurrent = [currentURL hasSuffix:@"/"] ? currentURL : [currentURL stringByAppendingString:@"/"];

        // Preserve existing Dock entry & bookmark whenever the bundle path already matches
        // (avoids unnecessary plist rewrites and killall Dock just because file-label differs).
        if (![normCurrent isEqual:expectedURL]) {
            NSMutableDictionary *mutEntry = [entry mutableCopy];
            NSMutableDictionary *mutTile = [tile mutableCopy];
            mutTile[@"file-data"] = @{
                @"_CFURLString": expectedURL,
                @"_CFURLStringType": @15,
            };
            mutTile[@"file-label"] = targetLabel;
            [mutTile removeObjectForKey:@"book"]; // Force Dock to rebind cleanly to targetPath.
            mutEntry[@"tile-data"] = mutTile;
            [result addObject:mutEntry];
            changed = YES;
        } else {
            [result addObject:entry];
        }
    }
    return changed ? result : nil;
}

BOOL sd_dock_sync_persistent_apps(NSArray<SDFolder *> *folders, NSURL *helpersDir) {
    if (!helpersDir) return NO;
    NSMutableDictionary<NSString *, NSDictionary *> *valid = [NSMutableDictionary new];
    for (SDFolder *f in folders) {
        if (f.surface != SDFolderSurfaceDock && f.surface != SDFolderSurfaceBoth) continue;
        NSURL *bundle = sd_dock_folder_find_bundle(f.folderID, helpersDir);
        if (bundle.path.length) {
            valid[f.folderID] = @{
                @"path": bundle.path,
                @"label": f.name.length ? f.name : f.folderID,
            };
        }
    }
    NSUserDefaults *dock = [[NSUserDefaults alloc] initWithSuiteName:@"com.apple.dock"];
    NSArray *apps = [dock arrayForKey:@"persistent-apps"];
    if (!apps) return NO;
    NSArray *updated = sd_dock_filter_persistent_apps(apps, valid, nil);
    if (!updated) return NO;
    [dock setObject:updated forKey:@"persistent-apps"];
    [dock synchronize];

    NSTask *killDock = [NSTask new];
    killDock.executableURL = [NSURL fileURLWithPath:@"/usr/bin/killall"];
    killDock.arguments = @[@"Dock"];
    [killDock launchAndReturnError:NULL];
    [killDock waitUntilExit];
    return YES;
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

void sd_dock_refresh_icon_cache(void) {
    static BOOL pending = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (pending) return;
        pending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSTask *killDock = [NSTask new];
            killDock.executableURL = [NSURL fileURLWithPath:@"/usr/bin/killall"];
            killDock.arguments = @[@"Dock"];
            [killDock launchAndReturnError:NULL];
            [killDock waitUntilExit];
            dispatch_async(dispatch_get_main_queue(), ^{ pending = NO; });
        });
    });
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
    [NSWorkspace.sharedWorkspace openApplicationAtURL:bundleURL configuration:cfg completionHandler:nil];
    return YES;
}
