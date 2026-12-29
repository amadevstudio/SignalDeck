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

        // Verify AppIcon.icns is readable with multiple sizes
        NSImage *icns = [[NSImage alloc] initWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Contents/Resources/AppIcon.icns"]];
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

        // Verify bundle lives at stable <helpersDir>/<folderID>.app so renames never break Dock bookmarks
        assert([bundle.lastPathComponent isEqual:@"work_01.app"]);
        assert([sd_dock_folder_find_bundle(@"work_01", tmp).URLByResolvingSymlinksInPath.path isEqual:bundle.URLByResolvingSymlinksInPath.path]);

        // Verify rename keeps the exact same .app path while updating CFBundleDisplayName & InfoPlist.strings
        folder.name = @"Renamed Tools";
        NSURL *renamed = sd_dock_folder_write_bundle(folder, tmp, helperBin, @"/Applications/SignalDeck.app", &err);
        assert(renamed && !err);
        assert([renamed.URLByResolvingSymlinksInPath.path isEqual:bundle.URLByResolvingSymlinksInPath.path]);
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

        // Verify legacy nested <folderID>/<Name>.app migration removes the old nested folder
        NSURL *legacyNestedDir = [tmp URLByAppendingPathComponent:@"work_01" isDirectory:YES];
        NSURL *legacyNestedApp = [legacyNestedDir URLByAppendingPathComponent:@"Work Tools.app" isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:legacyNestedApp withIntermediateDirectories:YES attributes:nil error:nil];
        assert([NSFileManager.defaultManager fileExistsAtPath:legacyNestedApp.path]);
        NSURL *rewritten = sd_dock_folder_write_bundle(folder, tmp, helperBin, @"/Applications/SignalDeck.app", &err);
        assert(rewritten && !err);
        assert([rewritten.lastPathComponent isEqual:@"work_01.app"]);
        assert(![NSFileManager.defaultManager fileExistsAtPath:legacyNestedDir.path]);

        // Verify pure persistent-apps filtering: keeps non-SignalDeck apps, drops deleted/broken, repairs renamed/stale book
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
        assert(filtered && filtered.count == 2);
        assert([filtered[0][@"tile-data"][@"bundle-identifier"] isEqual:@"com.apple.Safari"]);
        assert([filtered[1][@"tile-data"][@"bundle-identifier"] isEqual:@"local.signaldeck.folder.work_01"]);
        assert([filtered[1][@"tile-data"][@"file-label"] isEqual:@"Renamed Tools"]);
        assert(filtered[1][@"tile-data"][@"book"] == nil);
        assert([filtered[1][@"tile-data"][@"file-data"][@"_CFURLString"] isEqual:@"file:///tmp/Folders/work_01.app/"]);
        // Second pass with already-clean list returns nil (no unnecessary Dock restart).
        assert(sd_dock_filter_persistent_apps(filtered, validByID, mockExists) == nil);

        // Verify failed migration does NOT delete legacy nested <folderID>/<Name>.app
        NSURL *failLegacyDir = [tmp URLByAppendingPathComponent:@"fail_01" isDirectory:YES];
        NSURL *failLegacyApp = [failLegacyDir URLByAppendingPathComponent:@"Old.app" isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:failLegacyApp withIntermediateDirectories:YES attributes:nil error:nil];
        SDFolder *failFolder = [[SDFolder alloc] initWithID:@"fail_01" name:@"New" surface:SDFolderSurfaceDock];
        NSError *failErr = nil;
        assert(sd_dock_folder_write_bundle(failFolder, tmp, @"/nonexistent/sd-folder-helper", @"/Applications/SignalDeck.app", &failErr) == nil);
        assert([NSFileManager.defaultManager fileExistsAtPath:failLegacyApp.path]);
        [NSFileManager.defaultManager removeItemAtURL:failLegacyDir error:nil];

        // Verify matching path in persistent-apps is NOT rewritten just because file-label differs
        NSDictionary *matchingPathDiffLabel = @{
            @"tile-data": @{
                @"bundle-identifier": @"local.signaldeck.folder.work_01",
                @"file-label": @"Custom Dock Label",
                @"book": [NSData dataWithBytes:"keep" length:4],
                @"file-data": @{ @"_CFURLString": @"file:///tmp/Folders/work_01.app/", @"_CFURLStringType": @15 },
            },
        };
        assert(sd_dock_filter_persistent_apps(@[otherApp, matchingPathDiffLabel], validByID, mockExists) == nil);

        // Verify cleanup removes <helpersDir>/<folderID>.app
        assert(sd_dock_folder_remove_bundle(@"work_01", tmp));
        assert(![NSFileManager.defaultManager fileExistsAtPath:bundle.path]);

        [NSFileManager.defaultManager removeItemAtURL:tmp error:nil];
        puts("dock_folder_tests: ok");
    }
    return 0;
}
