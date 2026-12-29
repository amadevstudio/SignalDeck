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

        // Verify Info.plist metadata
        NSDictionary *plist = [NSDictionary dictionaryWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Contents/Info.plist"]];
        assert([plist[@"CFBundleIdentifier"] isEqual:@"local.signaldeck.folder.work_01"]);
        assert([plist[@"CFBundleDisplayName"] isEqual:@"Work Tools"]);
        assert([plist[@"SDFolderID"] isEqual:@"work_01"]);

        // Verify AppIcon.icns is readable with multiple sizes
        NSImage *icns = [[NSImage alloc] initWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Contents/Resources/AppIcon.icns"]];
        assert(icns && icns.representations.count >= 4);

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

        // Verify crash-loop relaunch guard (max 3 per 30s)
        assert(sd_dock_folder_allow_relaunch(@"guard_test", 100.0));
        assert(sd_dock_folder_allow_relaunch(@"guard_test", 105.0));
        assert(sd_dock_folder_allow_relaunch(@"guard_test", 110.0));
        assert(!sd_dock_folder_allow_relaunch(@"guard_test", 115.0));
        assert(sd_dock_folder_allow_relaunch(@"guard_test", 140.0));

        // Verify bundle lives at <helpersDir>/<folderID>/<SafeName>.app so Dock tooltip shows folder name
        assert([bundle.lastPathComponent isEqual:@"Work Tools.app"]);
        assert([bundle.URLByDeletingLastPathComponent.lastPathComponent isEqual:@"work_01"]);
        assert([sd_dock_folder_find_bundle(@"work_01", tmp).URLByResolvingSymlinksInPath.path isEqual:bundle.URLByResolvingSymlinksInPath.path]);

        // Verify display name strips trailing .app
        assert([sd_folder_display_name(@"Claude.app") isEqual:@"Claude"]);
        assert([sd_folder_display_name(@"T3 Code (Beta).app") isEqual:@"T3 Code (Beta)"]);
        assert([sd_folder_display_name(@"ChatGPT") isEqual:@"ChatGPT"]);

        // Verify legacy flat <folderID>.app migration removes the old bundle
        NSURL *legacyBundle = [tmp URLByAppendingPathComponent:@"work_01.app" isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:legacyBundle withIntermediateDirectories:YES attributes:nil error:nil];
        assert([NSFileManager.defaultManager fileExistsAtPath:legacyBundle.path]);
        NSURL *rewritten = sd_dock_folder_write_bundle(folder, tmp, helperBin, @"/Applications/SignalDeck.app", &err);
        assert(rewritten && !err);
        assert(![NSFileManager.defaultManager fileExistsAtPath:legacyBundle.path]);

        // Verify cleanup removes <helpersDir>/<folderID>
        assert(sd_dock_folder_remove_bundle(@"work_01", tmp));
        assert(![NSFileManager.defaultManager fileExistsAtPath:bundle.path]);
        assert(![NSFileManager.defaultManager fileExistsAtPath:bundle.URLByDeletingLastPathComponent.path]);

        [NSFileManager.defaultManager removeItemAtURL:tmp error:nil];
        puts("dock_folder_tests: ok");
    }
    return 0;
}
