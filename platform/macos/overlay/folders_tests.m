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

        // Corrupt JSON fails gracefully
        assert([@"not json" writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        assert(![reloaded load] && reloaded.folders.count == 1);
        assert(![reloaded save]);
        assert([store save] && [reloaded load]);
        SDFolder *dst=[reloaded folderWithID:dockOnly.folderID];
        SDFolder *src=[reloaded folderWithID:work.folderID];
        NSString *key=src.items.firstObject.path;
        assert([dst addItem:src.items.firstObject]);
        assert(![reloaded transferItem:key from:src to:dst] && src.items.count==3);
        assert([dst removeItemAtPath:key]);
        assert([reloaded transferItem:key from:src to:dst]);
        assert(![reloaded transferItem:key from:src to:dst]);
        assert([reloaded load] && [reloaded folderWithID:work.folderID].items.count==2);
        SDFolderStore *blocked=[[SDFolderStore alloc] initWithFileURL:[file URLByAppendingPathComponent:@"blocked"]];
        SDFolder *a=[blocked createFolderNamed:@"A" surface:SDFolderSurfaceMenuBar];
        SDFolder *b=[blocked createFolderNamed:@"B" surface:SDFolderSurfaceMenuBar];
        [a addItem:work.items.firstObject];
        assert(![blocked transferItem:key from:a to:b] && a.items.count==1 && !b.items.count);

        // Pure menu bar running-apps filter: excludes non-running apps, keeps non-app files.
        SDFolderItem *itRunning = [[SDFolderItem alloc] initWithPath:@"/Applications/Hex.app" bundleID:@"anomaly.hex" name:@"Hex"];
        SDFolderItem *itStopped = [[SDFolderItem alloc] initWithPath:@"/Applications/Claude.app" bundleID:@"com.anthropic.claudefordesktop" name:@"Claude"];
        SDFolderItem *itNoBidRunning = [[SDFolderItem alloc] initWithPath:@"/Applications/Custom.app" bundleID:@"" name:@"Custom"];
        SDFolderItem *itNoBidStopped = [[SDFolderItem alloc] initWithPath:@"/Applications/Offline.app" bundleID:@"" name:@"Offline"];
        SDFolderItem *itPlainFile = [[SDFolderItem alloc] initWithPath:@"/Users/test/notes.txt" bundleID:@"" name:@"notes.txt"];
        NSArray<SDFolderItem *> *mixed = @[itStopped, itRunning, itNoBidStopped, itNoBidRunning, itPlainFile];
        NSSet<NSString *> *runBids = [NSSet setWithObject:@"anomaly.hex"];
        NSSet<NSString *> *runPaths = [NSSet setWithObject:@"/Applications/Custom.app"];
        NSArray<SDFolderItem *> *vis = sd_folder_visible_menubar_items(mixed, runBids, runPaths);
        assert(vis.count == 3);
        assert(vis[0] == itRunning);
        assert(vis[1] == itNoBidRunning);
        assert(vis[2] == itPlainFile);
        NSArray<SDFolderItem *> *noneApps = sd_folder_visible_menubar_items(@[itStopped, itRunning], [NSSet set], [NSSet set]);
        assert(noneApps.count == 0);
        SDFolder *holder = [[SDFolder alloc] initWithID:@"aaaaaaaa-bbb" name:@"H" surface:SDFolderSurfaceMenuBar];
        [holder addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/One.app" bundleID:@"com.one" name:@"One"]];
        assert(sd_folder_holds_app(holder, @"com.one", nil) && sd_folder_holds_app(holder, @"com.renamed", @"/Applications/./One.app"));
        assert(!sd_folder_holds_app(holder, @"com.two", @"/Applications/Two.app") && !sd_folder_holds_app(holder, nil, nil) && !sd_folder_holds_app(nil, @"com.one", nil));

        [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
        puts("folders_tests: ok");
    }
    return 0;
}
