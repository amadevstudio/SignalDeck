#import "dock_folder_helper.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

        NSURL *tmp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        [NSFileManager.defaultManager createDirectoryAtURL:tmp withIntermediateDirectories:YES attributes:nil error:nil];

        NSString *helperBin = [tmp URLByAppendingPathComponent:@"sd-folder-helper"].path;
        // Compile real helper binary into temp dir for end-to-end verification.
        NSTask *cc = [NSTask new];
        cc.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcrun"];
        cc.arguments = @[@"clang", @"-O2", @"-Wall", @"-Werror", @"-fobjc-arc",
                         @"platform/macos/overlay/folder_helper_main.m",
                         @"-framework", @"AppKit", @"-framework", @"ApplicationServices",
                         @"-o", helperBin];
        assert([cc launchAndReturnError:NULL]);
        [cc waitUntilExit];
        assert(cc.terminationStatus == 0);

        SDFolder *folder = [[SDFolder alloc] initWithID:@"work_01" name:@"Work Tools" surface:SDFolderSurfaceDock];
        folder.style = SDFolderStyleGrid2x2;
        [folder addItem:[[SDFolderItem alloc] initWithPath:@"/System/Applications/Notes.app" bundleID:@"com.apple.Notes" name:@"Notes"]];
        [folder addItem:[[SDFolderItem alloc] initWithPath:@"/System/Applications/Calculator.app" bundleID:@"com.apple.calculator" name:@"Calculator"]];

        NSError *err = nil;
        NSURL *bundle = sd_dock_folder_write_bundle(folder, tmp, helperBin, @"/Applications/SignalDeck.app", &err);
        assert(bundle && !err);

        // Verify Info.plist metadata & localized display name
        NSDictionary *plist = [NSDictionary dictionaryWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Contents/Info.plist"]];
        assert([plist[@"CFBundleIdentifier"] isEqual:@"local.signaldeck.folder.work_01"]);
        assert([plist[@"CFBundleDisplayName"] isEqual:@"Work Tools"]);
        assert([plist[@"LSHasLocalizedDisplayName"] boolValue] == YES);
        assert([plist[@"LSUIElement"] boolValue] == YES);
        assert([plist[@"SDFolderID"] isEqual:@"work_01"]);
        NSArray *docTypes = plist[@"CFBundleDocumentTypes"];
        assert([docTypes isKindOfClass:NSArray.class] && docTypes.count == 1);
        NSDictionary *dt = docTypes[0];
        assert([dt[@"CFBundleTypeRole"] isEqual:@"Viewer"]);
        assert([dt[@"LSHandlerRank"] isEqual:@"Alternate"]);
        NSArray *utis = dt[@"LSItemContentTypes"];
        assert([utis containsObject:@"com.apple.application-bundle"] && [utis containsObject:@"public.item"]);
        NSString *enStrings = [NSString stringWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Contents/Resources/en.lproj/InfoPlist.strings"] encoding:NSUTF8StringEncoding error:nil];
        assert([enStrings containsString:@"\"CFBundleDisplayName\" = \"Work Tools\""]);

        // Verify unique cache-busting icon file is referenced by Info.plist and readable with multiple sizes
        NSString *iconFile = plist[@"CFBundleIconFile"];
        assert([iconFile isKindOfClass:NSString.class] && [iconFile hasPrefix:@"AppIcon-"]);
        NSURL *iconURL = [bundle URLByAppendingPathComponent:[NSString stringWithFormat:@"Contents/Resources/%@.icns", iconFile]];
        NSImage *icns = [[NSImage alloc] initWithContentsOfURL:iconURL];
        assert(icns && icns.representations.count >= 4);

        // Verify dark/light Dock folder icons render as glass squircles (no white sticker in Dark Mode)
        NSImage *darkIcon = sd_folder_render_icon_styled(folder, 128, YES);
        NSBitmapImageRep *darkRep = [NSBitmapImageRep imageRepWithData:darkIcon.TIFFRepresentation];
        assert(darkRep && [darkRep colorAtX:0 y:0].alphaComponent < 0.05);
        NSColor *darkPlate = [[darkRep colorAtX:darkRep.pixelsWide / 2 y:(NSInteger)(darkRep.pixelsHigh * 0.14)] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        assert(darkPlate.alphaComponent > 0.85 && darkPlate.redComponent < 0.35 && darkPlate.blueComponent < 0.35);

        NSImage *lightIcon = sd_folder_render_icon_styled(folder, 128, NO);
        NSBitmapImageRep *lightRep = [NSBitmapImageRep imageRepWithData:lightIcon.TIFFRepresentation];
        assert(lightRep && [lightRep colorAtX:0 y:0].alphaComponent < 0.05);
        NSColor *lightPlate = [[lightRep colorAtX:lightRep.pixelsWide / 2 y:(NSInteger)(lightRep.pixelsHigh * 0.14)] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        assert(lightPlate.alphaComponent > 0.85 && lightPlate.redComponent > 0.80);

        // Verify menu bar icon renders as non-template rounded rectangle with mini-icons
        NSImage *mbIcon = sd_folder_render_menubar_icon(folder, 20);
        assert(mbIcon && !mbIcon.isTemplate);
        assert(mbIcon.size.width == 20 && mbIcon.size.height == 20);
        NSData *mbTiff = mbIcon.TIFFRepresentation;
        NSBitmapImageRep *mbRep = [NSBitmapImageRep imageRepWithData:mbTiff];
        assert(mbRep && mbRep.pixelsWide > 0 && mbRep.pixelsHigh > 0);
        NSColor *corner = [mbRep colorAtX:0 y:0];
        NSColor *center = [mbRep colorAtX:mbRep.pixelsWide / 2 y:mbRep.pixelsHigh / 2];
        assert(corner.alphaComponent < 0.2);
        assert(center.alphaComponent > 0.9);

        NSImage *red = [NSImage imageWithSize:NSMakeSize(24,24) flipped:NO drawingHandler:^BOOL(NSRect r){
            [NSColor.redColor setFill]; NSRectFill(r); return YES;
        }];
        NSImage *preview=sd_folder_preview(folder,20,@{@"com.apple.Notes":red});
        NSBitmapImageRep *pixels=[NSBitmapImageRep imageRepWithData:preview.TIFFRepresentation];
        NSColor *first=[[pixels colorAtX:pixels.pixelsWide/4 y:pixels.pixelsHigh/4] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        assert(first.redComponent>.85 && first.greenComponent<.2);

        // Filtered preview draws only the provided subset of items (e.g., running apps in a menu bar folder).
        NSImage *blue = [NSImage imageWithSize:NSMakeSize(24,24) flipped:NO drawingHandler:^BOOL(NSRect r){
            [NSColor.blueColor setFill]; NSRectFill(r); return YES;
        }];
        NSImage *filteredPreview = sd_folder_preview_items(@[folder.items[1]], 20, @{@"com.apple.calculator": blue});
        NSBitmapImageRep *fPix = [NSBitmapImageRep imageRepWithData:filteredPreview.TIFFRepresentation];
        NSColor *fCenter = [[fPix colorAtX:fPix.pixelsWide/2 y:fPix.pixelsHigh/2] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        assert(fCenter.blueComponent > 0.85 && fCenter.redComponent < 0.2);

        // Verify codesign --verify --deep --strict
        NSTask *verify = [NSTask new];
        verify.executableURL = [NSURL fileURLWithPath:@"/usr/bin/codesign"];
        verify.arguments = @[@"--verify", @"--deep", @"--strict", bundle.path];
        assert([verify launchAndReturnError:NULL]);
        [verify waitUntilExit];
        assert(verify.terminationStatus == 0);

        // Verify badge aggregation
        NSDictionary *badges = @{
            @"/System/Applications/Notes.app": @"4",
            @"Calculator": @"7",
        };
        assert([sd_folder_aggregate_badge(folder, badges) isEqual:@"11"]);
        assert([sd_folder_aggregate_badge(folder, @{ @"Notes": @"new" }) isEqual:@"•"]);
        assert([sd_folder_aggregate_badge(folder, @{}) isEqual:@""]);

        // Verify badge diff-filter only emits when value changes
        NSMutableDictionary *lastBadges = [NSMutableDictionary new];
        assert(sd_dock_badge_changed(@"work_01", @"", lastBadges));
        assert(!sd_dock_badge_changed(@"work_01", @"", lastBadges));
        assert(sd_dock_badge_changed(@"work_01", @"3", lastBadges));
        assert(!sd_dock_badge_changed(@"work_01", @"3", lastBadges));
        assert(sd_dock_badge_changed(@"work_01", @"", lastBadges));

        // Verify crash-loop relaunch guard (max 3 per 30s)
        assert(sd_dock_folder_allow_relaunch(@"guard_test", 100.0));
        assert(sd_dock_folder_allow_relaunch(@"guard_test", 105.0));
        assert(sd_dock_folder_allow_relaunch(@"guard_test", 110.0));
        assert(!sd_dock_folder_allow_relaunch(@"guard_test", 115.0));
        assert(sd_dock_folder_allow_relaunch(@"guard_test", 140.0));

        // Verify bundle lives at <helpersDir>/<folderID>/<Name>.app so Dock always displays the human name
        assert([bundle.lastPathComponent isEqual:@"Work Tools.app"]);
        assert([bundle.URLByDeletingLastPathComponent.lastPathComponent isEqual:@"work_01"]);
        assert([sd_dock_folder_find_bundle(@"work_01", tmp).URLByResolvingSymlinksInPath.path isEqual:bundle.URLByResolvingSymlinksInPath.path]);

        // Verify rename updates <folderID>/<NewName>.app, removes old <OldName>.app, and updates InfoPlist.strings
        folder.name = @"Renamed Tools";
        NSURL *renamed = sd_dock_folder_write_bundle(folder, tmp, helperBin, @"/Applications/SignalDeck.app", &err);
        assert(renamed && !err);
        assert([renamed.lastPathComponent isEqual:@"Renamed Tools.app"]);
        assert(![NSFileManager.defaultManager fileExistsAtPath:bundle.path]);
        assert([sd_dock_folder_find_bundle(@"work_01", tmp).URLByResolvingSymlinksInPath.path isEqual:renamed.URLByResolvingSymlinksInPath.path]);
        NSDictionary *rPlist = [NSDictionary dictionaryWithContentsOfURL:[renamed URLByAppendingPathComponent:@"Contents/Info.plist"]];
        assert([rPlist[@"CFBundleDisplayName"] isEqual:@"Renamed Tools"]);
        assert([rPlist[@"LSHasLocalizedDisplayName"] boolValue] == YES);
        NSString *rStrings = [NSString stringWithContentsOfURL:[renamed URLByAppendingPathComponent:@"Contents/Resources/en.lproj/InfoPlist.strings"] encoding:NSUTF8StringEncoding error:nil];
        assert([rStrings containsString:@"\"CFBundleDisplayName\" = \"Renamed Tools\""]);
        NSString *rBaseStrings = [NSString stringWithContentsOfURL:[renamed URLByAppendingPathComponent:@"Contents/Resources/Base.lproj/InfoPlist.strings"] encoding:NSUTF8StringEncoding error:nil];
        assert([rBaseStrings containsString:@"\"CFBundleDisplayName\" = \"Renamed Tools\""]);

        // Verify display name strips trailing .app
        assert([sd_folder_display_name(@"Claude.app") isEqual:@"Claude"]);
        assert([sd_folder_display_name(@"T3 Code (Beta).app") isEqual:@"T3 Code (Beta)"]);
        assert([sd_folder_display_name(@"ChatGPT") isEqual:@"ChatGPT"]);

        // Verify legacy flat <folderID>.app migration removes the old flat bundle
        NSURL *legacyFlatApp = [tmp URLByAppendingPathComponent:@"work_01.app" isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:legacyFlatApp withIntermediateDirectories:YES attributes:nil error:nil];
        assert([NSFileManager.defaultManager fileExistsAtPath:legacyFlatApp.path]);
        // A failed signing leaves BOTH the current and legacy paths intact.
        NSURL *bad=[tmp URLByAppendingPathComponent:@"bad"];
        [NSFileManager.defaultManager createDirectoryAtURL:bad withIntermediateDirectories:YES attributes:nil error:nil];
        assert(!sd_dock_folder_write_bundle(folder,tmp,bad.path,nil,nil));
        assert([NSFileManager.defaultManager fileExistsAtPath:legacyFlatApp.path]);
        assert([[NSData dataWithContentsOfURL:[renamed URLByAppendingPathComponent:@"Contents/MacOS/SDFolderHelper"]] length]>0);
        NSURL *rewritten = sd_dock_folder_write_bundle(folder, tmp, helperBin, @"/Applications/SignalDeck.app", &err);
        assert(rewritten && !err);
        assert([rewritten.lastPathComponent isEqual:@"Renamed Tools.app"]);
        assert(![NSFileManager.defaultManager fileExistsAtPath:legacyFlatApp.path]);

        // Verify pure persistent-apps filtering: preserve unrelated and missing entries, repair only known stale paths
        NSDictionary *otherApp = @{
            @"tile-data": @{
                @"bundle-identifier": @"com.apple.Safari",
                @"file-label": @"Safari",
                @"file-data": @{ @"_CFURLString": @"file:///System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/", @"_CFURLStringType": @15 },
            },
        };
        NSDictionary *deletedFolder = @{
            @"tile-data": @{
                @"bundle-identifier": @"local.signaldeck.folder.deleted_01",
                @"file-label": @"Old",
                @"file-data": @{ @"_CFURLString": @"file:///tmp/deleted_01.app/", @"_CFURLStringType": @15 },
            },
        };
        NSDictionary *brokenFolder = @{
            @"tile-data": @{
                @"bundle-identifier": @"local.signaldeck.folder.broken_01",
                @"file-label": @"Broken",
                @"file-data": @{ @"_CFURLString": @"file:///tmp/broken_01.app/", @"_CFURLStringType": @15 },
            },
        };
        NSDictionary *staleFolder = @{
            @"tile-data": @{
                @"bundle-identifier": @"local.signaldeck.folder.work_01",
                @"file-label": @"work_01",
                @"book": [NSData dataWithBytes:"old" length:3],
                @"file-data": @{ @"_CFURLString": @"file:///tmp/old/work_01/Work%20Tools.app/", @"_CFURLStringType": @15 },
            },
        };
        NSDictionary *validByID = @{
            @"work_01": @{ @"path": @"/tmp/Folders/work_01.app", @"label": @"Renamed Tools" },
            @"broken_01": @{ @"path": @"/tmp/Folders/missing_broken.app", @"label": @"Broken" },
        };
        BOOL (^mockExists)(NSString *) = ^BOOL(NSString *p) {
            return [p isEqual:@"/tmp/Folders/work_01.app"];
        };
        NSArray *filtered = sd_dock_filter_persistent_apps(@[otherApp, deletedFolder, brokenFolder, staleFolder], validByID, mockExists);
        assert(filtered && filtered.count == 4);
        assert([filtered[1] isEqual:deletedFolder] && [filtered[2] isEqual:brokenFolder]);
        assert(!sd_dock_filter_persistent_apps(filtered,@{},mockExists));
        assert([filtered[0][@"tile-data"][@"bundle-identifier"] isEqual:@"com.apple.Safari"]);
        assert([filtered[3][@"tile-data"][@"bundle-identifier"] isEqual:@"local.signaldeck.folder.work_01"]);
        assert([filtered[3][@"tile-data"][@"file-label"] isEqual:@"Renamed Tools"]);
        assert(filtered[3][@"tile-data"][@"book"] == nil);
        assert([filtered[3][@"tile-data"][@"file-data"][@"_CFURLString"] isEqual:@"file:///tmp/Folders/work_01.app/"]);
        NSMutableDictionary *localized=[filtered[3][@"tile-data"] mutableCopy];
        localized[@"file-label"]=@"Localized name";
        localized[@"book"]=[NSData data];
        NSArray *pinned=@[@{@"tile-data":localized}];
        assert(!sd_dock_filter_persistent_apps(pinned, validByID, mockExists));
        NSMutableDictionary *rawIDLabel = [filtered[3][@"tile-data"] mutableCopy];
        rawIDLabel[@"file-label"] = @"work_01";
        rawIDLabel[@"book"] = [NSData dataWithBytes:"keep" length:4];
        NSArray *repairedRaw = sd_dock_filter_persistent_apps(@[@{@"tile-data": rawIDLabel}], validByID, mockExists);
        assert(repairedRaw.count == 1 && [repairedRaw[0][@"tile-data"][@"file-label"] isEqual:@"Renamed Tools"]);
        assert(repairedRaw[0][@"tile-data"][@"book"] != nil);
        // Verify pure persistent-apps lookup & removal for safe Dock move detection.
        assert(sd_dock_persistent_apps_contains_path(@[otherApp, filtered[3]], @"/tmp/Folders/work_01.app"));
        assert(!sd_dock_persistent_apps_contains_path(@[otherApp, filtered[3]], @"/Applications/NonExistent.app"));
        NSDictionary *t3Entry = @{
            @"tile-data": @{
                @"bundle-identifier": @"com.t3tools.t3code",
                @"file-label": @"T3 Code (Beta)",
                @"file-data": @{ @"_CFURLString": @"file:///Applications/T3%20Code%20(Beta).app/", @"_CFURLStringType": @15 },
            },
        };
        NSArray *afterT3Remove = sd_dock_remove_app_from_persistent_apps(@[otherApp, filtered[3], t3Entry], @"/Applications/T3 Code (Beta).app");
        assert(afterT3Remove.count == 2);
        assert([afterT3Remove[0][@"tile-data"][@"bundle-identifier"] isEqual:@"com.apple.Safari"]);
        assert([afterT3Remove[1][@"tile-data"][@"bundle-identifier"] isEqual:@"local.signaldeck.folder.work_01"]);
        // Batch unpin removes multiple paths while preserving Safari and SignalDeck folder pins.
        NSSet *batchTargets = [NSSet setWithArray:@[@"/Applications/T3 Code (Beta).app", @"/tmp/Folders/work_01.app"]];
        NSArray *afterBatch = sd_dock_remove_apps_from_persistent_apps(@[otherApp, filtered[3], t3Entry], batchTargets);
        assert(afterBatch.count == 2);
        assert([afterBatch[0][@"tile-data"][@"bundle-identifier"] isEqual:@"com.apple.Safari"]);
        assert([afterBatch[1][@"tile-data"][@"bundle-identifier"] isEqual:@"local.signaldeck.folder.work_01"]);
        assert(sd_dock_remove_apps_from_persistent_apps(@[otherApp, filtered[3]], [NSSet setWithObject:@"/Applications/Nope.app"]) == nil);
        // Never remove a SignalDeck folder entry via app removal.
        assert(sd_dock_remove_app_from_persistent_apps(@[filtered[3]], @"/tmp/Folders/work_01.app") == nil);
        NSDictionary *deletion=@{@"work_01":@{@"deleted":@YES}};
        assert(sd_dock_filter_persistent_apps(pinned,deletion,mockExists).count==0);
        // Second pass with already-clean list returns nil (no unnecessary Dock restart).
        assert(sd_dock_filter_persistent_apps(filtered, validByID, mockExists) == nil);

        // Verify live-icon.png writer for zero-restart NSDockTilePlugIn updates
        assert(sd_dock_folder_write_live_icon(folder, tmp));
        NSURL *livePNG = [[tmp URLByAppendingPathComponent:@"work_01" isDirectory:YES] URLByAppendingPathComponent:@"live-icon.png"];
        NSImage *liveImg = [[NSImage alloc] initWithContentsOfURL:livePNG];
        assert(liveImg && liveImg.size.width >= 256 && liveImg.size.height >= 256);

        // Verify DockMenus.strings localized title lookup includes Apple's system strings + fallbacks
        NSArray<NSString *> *optTitles = sd_dock_localized_menu_titles(@"OPTIONS", @[@"Options", @"Параметры"]);
        assert([optTitles containsObject:@"Options"] && [optTitles containsObject:@"Параметры"]);
        NSArray<NSString *> *remTitles = sd_dock_localized_menu_titles(@"REMOVE_FROM_DOCK", @[@"Remove from Dock", @"Удалить из Dock"]);
        assert([remTitles containsObject:@"Remove from Dock"] && [remTitles containsObject:@"Удалить из Dock"]);
        NSArray<NSString *> *keepTitles = sd_dock_localized_menu_titles(@"KEEP_IN_DOCK", @[@"Keep in Dock", @"Оставить в Dock"]);
        assert([keepTitles containsObject:@"Keep in Dock"] && [keepTitles containsObject:@"Оставить в Dock"]);

        // Running pinned apps expose checked "Keep in Dock" instead of "Remove from Dock".
        assert(sd_dock_ax_keep_item_is_checked(@"✓", nil));
        assert(sd_dock_ax_keep_item_is_checked(@"", @YES));
        assert(!sd_dock_ax_keep_item_is_checked(nil, nil));
        assert(!sd_dock_ax_keep_item_is_checked(@"", @NO));

        // Live Dock AX list pin detection (items before AXSeparatorDockItem are pinned; items after are running-only).
        NSArray<NSDictionary *> *liveDock = @[
            @{ @"subrole": @"AXApplicationDockItem", @"path": @"/Applications/Firefox.app" },
            @{ @"subrole": @"AXSpacerDockItem", @"path": @"" },
            @{ @"subrole": @"AXApplicationDockItem", @"path": @"/Applications/T3 Code (Beta).app" },
            @{ @"subrole": @"AXSeparatorDockItem", @"path": @"" },
            @{ @"subrole": @"AXApplicationDockItem", @"path": @"/Applications/ChatGPT.app" },
        ];
        assert(sd_dock_ax_list_has_pinned_path(liveDock, @"/Applications/Firefox.app") == SDDockAXPinPinned);
        assert(sd_dock_ax_list_has_pinned_path(liveDock, @"/Applications/T3 Code (Beta).app") == SDDockAXPinPinned);
        assert(sd_dock_ax_list_has_pinned_path(liveDock, @"/Applications/ChatGPT.app") == SDDockAXPinNotPinned);
        assert(sd_dock_ax_list_has_pinned_path(liveDock, @"/Applications/Other.app") == SDDockAXPinNotPinned);
        assert(sd_dock_ax_list_has_pinned_path(@[], @"/Applications/Firefox.app") == SDDockAXPinUnknown);

        // Single canonical fallback policy:
        // - Removed (stopped app): zero blink once gone from live AXList; fallback only if still pinned.
        // - UncheckedKeep (running app): relayout Dock so the running tile moves across the divider immediately.
        // - NotPinned: never restart Dock.
        // - Failed: fallback only if still pinned in live AX (or cfprefsd when AX unknown).
        assert(sd_dock_needs_fallback_after_ax_outcome(SDDockAXUnpinUncheckedKeep, SDDockAXPinPinned, YES));
        assert(sd_dock_needs_fallback_after_ax_outcome(SDDockAXUnpinUncheckedKeep, SDDockAXPinPinned, NO));
        assert(!sd_dock_needs_fallback_after_ax_outcome(SDDockAXUnpinNotPinned, SDDockAXPinPinned, YES));
        assert(!sd_dock_needs_fallback_after_ax_outcome(SDDockAXUnpinRemoved, SDDockAXPinNotPinned, YES));
        assert(sd_dock_needs_fallback_after_ax_outcome(SDDockAXUnpinRemoved, SDDockAXPinPinned, NO));
        assert(sd_dock_needs_fallback_after_ax_outcome(SDDockAXUnpinFailed, SDDockAXPinPinned, YES));
        assert(!sd_dock_needs_fallback_after_ax_outcome(SDDockAXUnpinFailed, SDDockAXPinNotPinned, YES));
        assert(sd_dock_needs_fallback_after_ax_outcome(SDDockAXUnpinFailed, SDDockAXPinUnknown, YES));
        assert(!sd_dock_needs_fallback_after_ax_outcome(SDDockAXUnpinRemoved, SDDockAXPinUnknown, NO));

        // Unpin-only refresh with updated=0 skips restart unless forceRelayout or iconcache is requested.
        assert(!sd_dock_refresh_should_restart(NO, NO, NO));
        assert(sd_dock_refresh_should_restart(NO, YES, NO));
        assert(sd_dock_refresh_should_restart(YES, NO, NO));
        assert(sd_dock_refresh_should_restart(NO, NO, YES));

        // Safe DockIconResourceName validation (no traversal, image extensions only).
        assert(sd_dock_safe_resource_filename(@"icon-codex-light.png"));
        assert(sd_dock_safe_resource_filename(@"AppIcon.icns"));
        assert(!sd_dock_safe_resource_filename(nil));
        assert(!sd_dock_safe_resource_filename(@""));
        assert(!sd_dock_safe_resource_filename(@"../secret.png"));
        assert(!sd_dock_safe_resource_filename(@"sub/icon.png"));
        assert(!sd_dock_safe_resource_filename(@"Info.plist"));

        // Verify sd_dock_app_bundle_icon resolves a DockTilePlugIn app's configured resource icon.
        NSURL *mockPluginApp = [tmp URLByAppendingPathComponent:@"MockPlugin.app" isDirectory:YES];
        NSURL *mockRes = [mockPluginApp URLByAppendingPathComponent:@"Contents/Resources" isDirectory:YES];
        assert([NSFileManager.defaultManager createDirectoryAtURL:mockRes withIntermediateDirectories:YES attributes:nil error:nil]);
        // One fixed name: macOS keeps the file of an emptied domain.
        NSString *mockBID = @"local.signaldeck.test.icon";
        NSDictionary *mockPlist = @{
            @"CFBundleIdentifier": mockBID,
            @"NSDockTilePlugIn": @"Mock.docktileplugin",
        };
        assert([mockPlist writeToURL:[mockPluginApp URLByAppendingPathComponent:@"Contents/Info.plist"] atomically:YES]);
        NSBitmapImageRep *blueRep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                            pixelsWide:32 pixelsHigh:32
                                                                         bitsPerSample:8 samplesPerPixel:4
                                                                              hasAlpha:YES isPlanar:NO
                                                                        colorSpaceName:NSCalibratedRGBColorSpace
                                                                           bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:blueRep]];
        [[NSColor colorWithCalibratedRed:0.1 green:0.2 blue:0.95 alpha:1.0] setFill];
        NSRectFill(NSMakeRect(0, 0, 32, 32));
        [NSGraphicsContext restoreGraphicsState];
        NSData *bluePNG = [blueRep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        assert([bluePNG writeToURL:[mockRes URLByAppendingPathComponent:@"custom-dock.png"] atomically:YES]);
        CFPreferencesSetAppValue(CFSTR("DockIconResourceName"), CFSTR("custom-dock.png"), (__bridge CFStringRef)mockBID);
        CFPreferencesAppSynchronize((__bridge CFStringRef)mockBID);
        NSImage *resolved = sd_dock_app_bundle_icon(mockPluginApp.path);
        assert(resolved != nil && resolved.size.width >= 32);
        NSBitmapImageRep *resolvedRep = (NSBitmapImageRep *)resolved.representations.firstObject;
        assert([resolvedRep isKindOfClass:NSBitmapImageRep.class]);
        NSColor *px = [resolvedRep colorAtX:16 y:16];
        assert(px.blueComponent > 0.8 && px.redComponent < 0.3);
        CFPreferencesSetAppValue(CFSTR("DockIconResourceName"), NULL, (__bridge CFStringRef)mockBID);
        CFPreferencesAppSynchronize((__bridge CFStringRef)mockBID);

        // Verify dock-extra migration upgrades existing folder pin without dropping bookmark
        NSMutableDictionary *noExtraTile = [filtered[3][@"tile-data"] mutableCopy];
        noExtraTile[@"dock-extra"] = @NO;
        noExtraTile[@"book"] = [NSData dataWithBytes:"bk" length:2];
        NSDictionary *withExtraValid = @{
            @"work_01": @{ @"path": @"/tmp/Folders/work_01.app", @"label": @"Renamed Tools", @"dockExtra": @YES },
        };
        NSArray *upgradedExtra = sd_dock_filter_persistent_apps(@[@{@"tile-data": noExtraTile}], withExtraValid, mockExists);
        assert(upgradedExtra.count == 1 && [upgradedExtra[0][@"tile-data"][@"dock-extra"] boolValue] == YES);
        assert(upgradedExtra[0][@"tile-data"][@"book"] != nil);
        assert(sd_dock_filter_persistent_apps(upgradedExtra, withExtraValid, mockExists) == nil);

        // Verify AXShowMenu error classification and Dock duplicate-drop policy.
        assert(sd_dock_ax_show_menu_triggered(kAXErrorSuccess));
        assert(sd_dock_ax_show_menu_triggered(kAXErrorCannotComplete));
        assert(!sd_dock_ax_show_menu_triggered(kAXErrorActionUnsupported));
        assert(!sd_dock_ax_show_menu_triggered(kAXErrorAPIDisabled));
        assert(sd_dock_should_unpin_after_url_drop(NO, NO, @"/Applications/T3 Code (Beta).app", YES));
        assert(!sd_dock_should_unpin_after_url_drop(YES, NO, @"/Applications/T3 Code (Beta).app", YES));
        assert(!sd_dock_should_unpin_after_url_drop(NO, YES, @"/Applications/T3 Code (Beta).app", YES));
        assert(!sd_dock_should_unpin_after_url_drop(NO, NO, @"/Users/kinton/Notes.txt", YES));
        assert(!sd_dock_should_unpin_after_url_drop(NO, NO, @"/Applications/T3 Code (Beta).app", NO));

        // Verify cleanup removes <helpersDir>/<folderID>.app
        assert(sd_dock_folder_remove_bundle(@"work_01", tmp));
        assert(![NSFileManager.defaultManager fileExistsAtPath:bundle.path]);

        [NSFileManager.defaultManager removeItemAtURL:tmp error:nil];
        puts("dock_folder_tests: ok");
    }
    return 0;
}
