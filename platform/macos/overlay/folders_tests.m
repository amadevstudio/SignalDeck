#import "folders.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        NSURL *dir = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        NSURL *file = [dir URLByAppendingPathComponent:@"folders.json"];
        SDFolderStore *store = [[SDFolderStore alloc] initWithFileURL:file];

        assert([SDFolderStore isValidFolderID:@"work_01-abc"]);
        assert(![SDFolderStore isValidFolderID:@"../escape"]);
        assert(![SDFolderStore isValidFolderID:@""]);
        assert(![SDFolderStore isValidFolderID:@"bad/id"]);

        SDFolder *work = [store createFolderNamed:@"  Work\tApps\n" surface:SDFolderSurfaceBoth];
        assert([work.name isEqual:@"Work Apps"]);
        work.style = SDFolderStyleGrid3x3;
        work.hideOriginals = YES;
        work.useLiveIcons = NO;
        assert([work addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/Safari.app" bundleID:@"com.apple.Safari" name:@"Safari"]]);
        // Duplicate path rejected
        assert(![work addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/Safari.app" bundleID:@"com.apple.Safari" name:@"Safari"]]);
        // Relative path rejected
        assert(![work addItem:[[SDFolderItem alloc] initWithPath:@"relative.app" bundleID:@"" name:@"Bad"]]);
        // Never hide SignalDeck itself
        assert([work addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/SignalDeck.app" bundleID:@"local.signaldeck.app" name:@"SignalDeck"]]);
        assert([work addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/Notes.app" bundleID:@"com.apple.Notes" name:@"Notes"]]);
        assert([work moveItemFromIndex:2 toIndex:0]);
        assert([work.items[0].name isEqual:@"Notes"]);

        SDFolder *dockOnly = [store createFolderNamed:@"Dock Only" surface:SDFolderSurfaceDock];
        dockOnly.hideOriginals = YES;
        assert([dockOnly addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/Mail.app" bundleID:@"com.apple.mail" name:@"Mail"]]);

        NSSet *hidden = [store hiddenMenuBarBundleIDs];
        assert([hidden containsObject:@"com.apple.Safari"]);
        assert([hidden containsObject:@"com.apple.Notes"]);
        assert(![hidden containsObject:@"local.signaldeck.app"]);
        assert(![hidden containsObject:@"com.apple.mail"]);

        assert([store save]);
        SDFolderStore *reloaded = [[SDFolderStore alloc] initWithFileURL:file];
        assert([reloaded load]);
        assert(reloaded.folders.count == 2);
        SDFolder *rWork = [reloaded folderWithID:work.folderID];
        assert(rWork && [rWork.name isEqual:@"Work Apps"] && rWork.style == SDFolderStyleGrid3x3 && rWork.hideOriginals && !rWork.useLiveIcons);
        assert(rWork.items.count == 3 && [rWork.items[0].name isEqual:@"Notes"]);
        assert([rWork removeItemAtPath:@"/Applications/Notes.app"] && rWork.items.count == 2);
        assert([reloaded deleteFolderWithID:dockOnly.folderID] && reloaded.folders.count == 1);

        // Moving an item between folders must NOT drop it from source if destination already has it
        SDFolder *srcF = [reloaded createFolderNamed:@"Src" surface:SDFolderSurfaceMenuBar];
        SDFolder *dstF = [reloaded createFolderNamed:@"Dst" surface:SDFolderSurfaceMenuBar];
        [srcF addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/Safari.app" bundleID:@"com.apple.Safari" name:@"Safari"]];
        [dstF addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/Safari.app" bundleID:@"com.apple.Safari" name:@"Safari"]];
        assert(![reloaded moveItemWithPath:@"/Applications/Safari.app" bundleID:@"com.apple.Safari" name:@"Safari" fromFolderID:srcF.folderID toFolderID:dstF.folderID]);
        assert(srcF.items.count == 1 && dstF.items.count == 1);
        // Same-folder move rejected
        assert(![reloaded moveItemWithPath:@"/Applications/Safari.app" bundleID:@"com.apple.Safari" name:@"Safari" fromFolderID:srcF.folderID toFolderID:srcF.folderID]);
        assert(srcF.items.count == 1);
        // Valid cross-folder move removes from source and adds to destination
        [srcF addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/Notes.app" bundleID:@"com.apple.Notes" name:@"Notes"]];
        assert([reloaded moveItemWithPath:@"/Applications/Notes.app" bundleID:@"com.apple.Notes" name:@"Notes" fromFolderID:srcF.folderID toFolderID:dstF.folderID]);
        assert(srcF.items.count == 1 && dstF.items.count == 2);

        // Corrupt JSON sets lastLoadCorrupted so Dock sync never deletes pinned folders
        assert([@"not json" writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        assert(![reloaded load] && reloaded.lastLoadCorrupted);
        assert(![reloaded save]); // Refuse to overwrite corrupt user file blindly

        [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
        puts("folders_tests: ok");
    }
    return 0;
}
