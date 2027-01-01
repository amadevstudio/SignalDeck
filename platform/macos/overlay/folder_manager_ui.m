#import "folders_panel_internal.h"
#import "panel_widgets_internal.h"

@implementation SDFoldersCoordinator (ManagerUI)

#pragma mark - Manager Window

- (void)openManagerOrTab {
    if (self.openHandler) {
        [self closePopup];
        self.openHandler();
        return;
    }
    [self openManager];
}

- (NSView *)embeddedManagerViewWithFrame:(NSRect)frame {
    if (!self.embeddedView) {
        NSView *container = [[NSView alloc] initWithFrame:frame];
        container.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

        NSButton *newDock = [NSButton buttonWithTitle:@"+ Dock Folder" target:self action:@selector(onNewDockFolder:)];
        newDock.bezelStyle = NSBezelStyleRounded;
        newDock.frame = NSMakeRect(0, frame.size.height - 30, 122, 26);
        newDock.autoresizingMask = NSViewMinYMargin;
        [container addSubview:newDock];

        NSButton *newBar = [NSButton buttonWithTitle:@"+ Menu Bar Folder" target:self action:@selector(onNewMenuBarFolder:)];
        newBar.bezelStyle = NSBezelStyleRounded;
        newBar.frame = NSMakeRect(130, frame.size.height - 30, 146, 26);
        newBar.autoresizingMask = NSViewMinYMargin;
        [container addSubview:newBar];

        self.embeddedScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, MAX(80, frame.size.height - 42))];
        self.embeddedScroll.hasVerticalScroller = YES;
        self.embeddedScroll.drawsBackground = NO;
        self.embeddedScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [container addSubview:self.embeddedScroll];

        self.embeddedView = container;
    } else {
        self.embeddedView.frame = frame;
    }
    [self reloadManager];
    return self.embeddedView;
}

- (void)openManager {
    if (!self.managerWindow) {
        self.managerWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 440)
                                                         styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                                                           backing:NSBackingStoreBuffered
                                                             defer:NO];
        self.managerWindow.title = @"SignalDeck Folders";
        self.managerWindow.releasedWhenClosed = NO;
        self.managerWindow.delegate = self;
        [self.managerWindow center];

        NSView *content = self.managerWindow.contentView;
        NSButton *newDock = [NSButton buttonWithTitle:@"+ Dock Folder" target:self action:@selector(onNewDockFolder:)];
        newDock.frame = NSMakeRect(16, 400, 120, 28);
        newDock.autoresizingMask = NSViewMinYMargin;
        [content addSubview:newDock];

        NSButton *newBar = [NSButton buttonWithTitle:@"+ Menu Bar Folder" target:self action:@selector(onNewMenuBarFolder:)];
        newBar.frame = NSMakeRect(144, 400, 144, 28);
        newBar.autoresizingMask = NSViewMinYMargin;
        [content addSubview:newBar];

        self.managerScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(16, 16, 488, 374)];
        self.managerScroll.hasVerticalScroller = YES;
        self.managerScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [content addSubview:self.managerScroll];
    }
    [self reloadManager];
    [NSApp activateIgnoringOtherApps:YES];
    [self.managerWindow makeKeyAndOrderFront:nil];
}

- (void)reloadManagerIntoScroll:(NSScrollView *)scrollView {
    if (!scrollView) return;
    CGFloat w = MAX(320, NSWidth(scrollView.bounds));
    BOOL hiderOK = sd_menubar_hider_supported();
    BOOL nativeEnabled = sd_native_hider_enabled();
    BOOL nativeAccess = sd_native_prefs_has_access();
    BOOL nativeReady = nativeEnabled && nativeAccess;

    NSMutableArray<SDFolder *> *barFolders = [NSMutableArray new];
    NSMutableArray<SDFolder *> *dockFolders = [NSMutableArray new];
    for (SDFolder *f in self.store.folders) {
        if (f.surface == SDFolderSurfaceDock) [dockFolders addObject:f];
        else [barFolders addObject:f];
    }

    NSMutableArray<NSDictionary *> *sections = [NSMutableArray new];
    if (barFolders.count) {
        [sections addObject:@{ @"title": @"MENU BAR", @"hint": @"", @"folders": barFolders }];
    }
    if (dockFolders.count) {
        [sections addObject:@{ @"title": @"DOCK", @"hint": @"Drag .app to Dock", @"folders": dockFolders }];
    }

    NSString *hiddenText = barFolders.count ? sd_menubar_hidden_by_macos_note(sd_menubar_names_hidden_by_macos(), nativeReady) : nil;
    NSTextField *hiddenNote = nil;
    CGFloat hiddenNoteH = 0;
    if (hiddenText) {
        hiddenNote = [NSTextField wrappingLabelWithString:hiddenText];
        hiddenNote.font = [NSFont systemFontOfSize:11];
        hiddenNote.textColor = NSColor.secondaryLabelColor;
        hiddenNoteH = ceil([hiddenNote.cell cellSizeForBounds:NSMakeRect(0, 0, w - 24, CGFLOAT_MAX)].height);
    }

    CGFloat totalH = 12 + (hiddenNote ? hiddenNoteH + 6 : 0);
    for (NSUInteger s = 0; s < sections.count; s++) {
        if (s > 0) totalH += 14; // breathing room between sections
        totalH += 22;            // section header
        NSArray<SDFolder *> *list = sections[s][@"folders"];
        for (SDFolder *f in list) {
            CGFloat rowH = (f.surface == SDFolderSurfaceDock) ? 66 : ((hiderOK && !nativeReady) ? 94 : 82);
            totalH += rowH + 8;
        }
    }
    CGFloat h = MAX(NSHeight(scrollView.bounds), totalH);
    NSView *doc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];

    CGFloat cursorY = h - 4;
    for (NSUInteger s = 0; s < sections.count; s++) {
        NSDictionary *sec = sections[s];
        NSArray<SDFolder *> *list = sec[@"folders"];
        if (s > 0) {
            cursorY -= 6;
            NSBox *sep = [[NSBox alloc] initWithFrame:NSMakeRect(6, cursorY, w - 24, 1)];
            sep.boxType = NSBoxSeparator;
            [doc addSubview:sep];
            cursorY -= 8;
        }

        cursorY -= 20;
        NSString *headerText = sec[@"title"];
        NSString *hintText = sec[@"hint"];
        NSTextField *hdr = [NSTextField labelWithString:(hintText.length ? [NSString stringWithFormat:@"%@  ·  %@", headerText, hintText] : headerText)];
        hdr.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
        hdr.textColor = NSColor.secondaryLabelColor;
        BOOL isMenuBarSection = [headerText isEqualToString:@"MENU BAR"];
        hdr.frame = NSMakeRect(8, cursorY, (isMenuBarSection && hiderOK) ? 90 : (w - 60), 16);
        [doc addSubview:hdr];

        if (isMenuBarSection && hiderOK) {
            CGFloat grantW = nativeAccess ? 0 : 62;
            CGFloat chkW = 112;
            CGFloat chkX = w - 48 - grantW - chkW - (grantW ? 6 : 0);
            NSButton *nativeChk = [NSButton checkboxWithTitle:@"Native mode"
                                                       target:self action:@selector(onToggleNativeHider:)];
            nativeChk.state = nativeEnabled ? NSControlStateValueOn : NSControlStateValueOff;
            nativeChk.font = [NSFont systemFontOfSize:11];
            nativeChk.toolTip = @"Uses macOS 27 per-app Menu Bar switches (group.com.apple.controlcenter) instead of Assessment Mode so Clock, Control Center, and Live Activities keep working normally.";
            nativeChk.frame = NSMakeRect(MAX(96, chkX), cursorY - 1, chkW, 18);
            [doc addSubview:nativeChk];
            if (!nativeAccess) {
                NSButton *grantBtn = [NSButton buttonWithTitle:@"Allow…" target:self action:@selector(onGrantNativeAccess:)];
                grantBtn.controlSize = NSControlSizeMini;
                grantBtn.bezelStyle = NSBezelStyleRounded;
                grantBtn.frame = NSMakeRect(w - 48 - grantW, cursorY - 2, grantW, 20);
                [doc addSubview:grantBtn];
            }
        }

        NSTextField *cnt = [NSTextField labelWithString:[NSString stringWithFormat:@"%lu", (unsigned long)list.count]];
        cnt.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
        cnt.textColor = NSColor.tertiaryLabelColor;
        cnt.alignment = NSTextAlignmentRight;
        cnt.frame = NSMakeRect(w - 46, cursorY, 30, 16);
        [doc addSubview:cnt];
        cursorY -= 4;

        if (isMenuBarSection && hiddenNote) {
            cursorY -= hiddenNoteH;
            hiddenNote.frame = NSMakeRect(8, cursorY, w - 24, hiddenNoteH);
            [doc addSubview:hiddenNote];
            cursorY -= 6;
        }

        for (SDFolder *f in list) {
            CGFloat rowH = (f.surface == SDFolderSurfaceDock) ? 66 : ((hiderOK && !nativeReady) ? 94 : 82);
            cursorY -= rowH;
            CGFloat cardW = w - 16;
            SDCardView *card = [[SDCardView alloc] initWithFrame:NSMakeRect(4, cursorY, cardW, rowH)];
            card.radius = 12;
            card.fillColor = sd_card_fill();

            NSImageView *icon = [NSImageView imageViewWithImage:sd_folder_render_icon(f, 44)];
            icon.frame = NSMakeRect(12, round((rowH - 44) / 2.0), 44, 44);
            [card addSubview:icon];

            NSUInteger n = f.items.count;
            NSString *itemsStr = [NSString stringWithFormat:@"%lu %@", (unsigned long)n, n == 1 ? @"item" : @"items"];
            NSString *metaText = (f.surface == SDFolderSurfaceBoth) ? [NSString stringWithFormat:@"Menu Bar + Dock · %@", itemsStr] : itemsStr;

            CGFloat textBaseY = (f.surface == SDFolderSurfaceDock) ? 16 : ((hiderOK && !nativeReady) ? 46 : 34);
            NSTextField *name = [NSTextField labelWithString:f.name];
            name.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
            name.frame = NSMakeRect(66, textBaseY + 18, MAX(100, cardW - 280), 18);
            [card addSubview:name];

            NSTextField *meta = [NSTextField labelWithString:metaText];
            meta.font = [NSFont systemFontOfSize:11];
            meta.textColor = NSColor.secondaryLabelColor;
            meta.frame = NSMakeRect(66, textBaseY, MAX(100, cardW - 280), 16);
            [card addSubview:meta];

            if (f.surface != SDFolderSurfaceDock) {
                CGFloat chkY = (hiderOK && !nativeReady) ? 22 : 10;
                NSButton *hideChk = [NSButton checkboxWithTitle:(hiderOK ? @"Hide originals" : @"Hide originals (requires macOS 27)")
                                                         target:self action:@selector(onToggleHideOriginals:)];
                hideChk.identifier = f.folderID;
                hideChk.state = f.hideOriginals ? NSControlStateValueOn : NSControlStateValueOff;
                hideChk.enabled = hiderOK;
                hideChk.font = [NSFont systemFontOfSize:11];
                hideChk.toolTip = nativeReady
                    ? @"Uses native macOS 27 Menu Bar switches. Clock, Control Center, and Live Activities stay interactive."
                    : (hiderOK ? @"Uses macOS Assessment Mode, which also hides Live Activities." : @"");
                hideChk.frame = NSMakeRect(64, chkY, 120, 18);
                [card addSubview:hideChk];

                if (hiderOK && !nativeReady) {
                    NSTextField *laNote = [NSTextField labelWithString:@"Also hides Live Activities"];
                    laNote.font = [NSFont systemFontOfSize:10];
                    laNote.textColor = NSColor.tertiaryLabelColor;
                    laNote.frame = NSMakeRect(82, 8, MAX(120, cardW - 268), 13);
                    [card addSubview:laNote];
                }

                NSSegmentedControl *mode = [NSSegmentedControl segmentedControlWithLabels:@[@"App icons", @"Live icons"]
                                                                             trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                                   target:self
                                                                                   action:@selector(onToggleIconMode:)];
                mode.identifier = f.folderID;
                mode.controlSize = NSControlSizeSmall;
                mode.selectedSegment = f.useLiveIcons ? 1 : 0;
                mode.frame = NSMakeRect(cardW - 178, (hiderOK && !nativeReady) ? 14 : 8, 170, 22);
                [card addSubview:mode];
            }

            CGFloat btnY = (f.surface == SDFolderSurfaceDock) ? round((rowH - 26) / 2.0) : ((hiderOK && !nativeReady) ? 54 : 44);
            NSButton *add = [NSButton buttonWithTitle:@"Add…" target:self action:@selector(onManagerAdd:)];
            add.identifier = f.folderID;
            add.frame = NSMakeRect(cardW - 208, btnY, 62, 26);
            [card addSubview:add];

            NSButton *open = [NSButton buttonWithTitle:(f.surface == SDFolderSurfaceMenuBar ? @"Open" : @"Show") target:self action:@selector(onManagerOpen:)];
            open.identifier = f.folderID;
            open.frame = NSMakeRect(cardW - 140, btnY, 62, 26);
            [card addSubview:open];

            NSButton *del = [NSButton buttonWithTitle:@"Delete" target:self action:@selector(onManagerDelete:)];
            del.identifier = f.folderID;
            del.frame = NSMakeRect(cardW - 72, btnY, 62, 26);
            [card addSubview:del];

            [doc addSubview:card];
            cursorY -= 8;
        }
    }
    if (!self.store.folders.count) {
        NSTextField *hint = [NSTextField labelWithString:@"Create a Dock or Menu Bar folder to group apps without Screen Recording."];
        hint.textColor = NSColor.secondaryLabelColor;
        hint.alignment = NSTextAlignmentCenter;
        hint.frame = NSMakeRect(20, h / 2 - 12, w - 40, 24);
        [doc addSubview:hint];
    }
    scrollView.documentView = doc;
}

- (void)reloadManager {
    if (self.managerScroll && self.managerWindow.visible) [self reloadManagerIntoScroll:self.managerScroll];
    if (self.embeddedScroll) [self reloadManagerIntoScroll:self.embeddedScroll];
}

- (void)promptCreateFolder:(SDFolderSurface)surface {
    NSAlert *alert = [NSAlert new];
    alert.messageText = surface == SDFolderSurfaceDock ? @"New Dock Folder" : @"New Menu Bar Folder";
    NSTextField *input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
    input.placeholderString = @"Work, Media, Dev…";
    alert.accessoryView = input;
    [alert addButtonWithTitle:@"Create"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    SDFolder *f = [self.store createFolderNamed:input.stringValue surface:surface];
    [self.store save];
    [self regenerateHelper:f];
    [self syncAll];
}

- (void)onNewDockFolder:(id)sender { (void)sender; [self promptCreateFolder:SDFolderSurfaceDock]; }
- (void)onNewMenuBarFolder:(id)sender { (void)sender; [self promptCreateFolder:SDFolderSurfaceMenuBar]; }

- (void)onToggleHideOriginals:(NSButton *)sender {
    SDFolder *f = [self.store folderWithID:sender.identifier];
    if (!f) return;
    f.hideOriginals = (sender.state == NSControlStateValueOn);
    [self.store save];
    [self syncHiddenMenuBarBundles];
    [self reloadManager];
}

- (void)onToggleNativeHider:(NSButton *)sender {
    BOOL want = (sender.state == NSControlStateValueOn);
    if (want && !sd_native_prefs_has_access()) {
        NSError *err = nil;
        if (!sd_native_prefs_request_access(&err)) {
            if (err) {
                NSAlert *alert = [NSAlert new];
                alert.messageText = @"Menu Bar Settings Access Needed";
                alert.informativeText = err.localizedDescription ?: @"Select ~/Library/Group Containers/group.com.apple.controlcenter.";
                [alert runModal];
            }
            sender.state = NSControlStateValueOff;
            return;
        }
    }
    sd_native_hider_set_enabled(want);
    [self syncHiddenMenuBarBundles];
    [self reloadManager];
}

- (void)onGrantNativeAccess:(id)sender {
    (void)sender;
    NSError *err = nil;
    if (sd_native_prefs_request_access(&err)) {
        sd_native_hider_set_enabled(YES);
        [self syncHiddenMenuBarBundles];
        [self reloadManager];
    } else if (err) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Menu Bar Settings Access";
        alert.informativeText = err.localizedDescription;
        [alert runModal];
    }
}

- (void)onToggleIconMode:(NSSegmentedControl *)sender {
    SDFolder *f = [self.store folderWithID:sender.identifier];
    if (!f) return;
    f.useLiveIcons = (sender.selectedSegment == 1);
    [self.store save];
    [self syncMenuBarItems];
    [self syncHiddenMenuBarBundles];
    if ([self.activeFolderID isEqual:f.folderID] && self.popup.visible) [self renderPopup];
}

- (void)onManagerAdd:(NSButton *)sender {
    SDFolder *f = [self.store folderWithID:sender.identifier];
    if (!f) return;
    if (f.surface == SDFolderSurfaceMenuBar) {
        [self showMenuBarAppPickerForFolder:f anchoredTo:sender];
        return;
    }
    [self showDockAddMenuForFolder:f anchoredTo:sender];
}

- (NSArray<NSDictionary<NSString *, id> *> *)installedAppsExcluding:(SDFolder *)folder {
    NSMutableSet<NSString *> *existing = [NSMutableSet new];
    for (SDFolderItem *it in folder.items) {
        if (it.path.length) [existing addObject:it.path];
    }
    NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *byPath = [NSMutableDictionary new];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSString *> *roots = @[@"/Applications", @"/System/Applications", @"/System/Applications/Utilities", @"/Applications/Utilities", [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]];
    for (NSString *root in roots) {
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:root error:nil];
        for (NSString *entry in entries) {
            if (![entry.pathExtension.lowercaseString isEqual:@"app"]) continue;
            NSString *full = [root stringByAppendingPathComponent:entry];
            if ([existing containsObject:full] || byPath[full]) continue;
            NSString *name = [fm displayNameAtPath:full];
            if (!name.length) name = [entry stringByDeletingPathExtension];
            if ([name.lowercaseString hasSuffix:@".app"] && name.length > 4) name = [name substringToIndex:name.length - 4];
            NSImage *icon = sd_dock_app_bundle_icon(full) ?: [NSWorkspace.sharedWorkspace iconForFile:full];
            byPath[full] = @{ @"path": full, @"name": name, @"icon": icon };
        }
    }
    return [byPath.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
}

- (void)showDockAddMenuForFolder:(SDFolder *)folder anchoredTo:(NSView *)anchor {
    SDFolder *snapshot=folder.copy;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSArray *apps=[self installedAppsExcluding:snapshot];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!anchor.window.visible || [self.store folderWithID:snapshot.folderID]!=folder) return;
            [self presentDockPicker:apps folder:folder anchor:anchor];
        });
    });
}

- (void)presentDockPicker:(NSArray *)apps folder:(SDFolder *)folder anchor:(NSView *)anchor {
    NSMenu *menu = [NSMenu new];
    NSMenuItem *appsHeader = [[NSMenuItem alloc] initWithTitle:@"Applications" action:NULL keyEquivalent:@""];
    NSMenu *appsSub = [NSMenu new];
    if (apps.count) {
        for (NSDictionary<NSString *, id> *app in apps) {
            NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:app[@"name"] action:@selector(onPickDockItem:) keyEquivalent:@""];
            mi.target = self;
            mi.representedObject = @{ @"folderID": folder.folderID, @"path": app[@"path"], @"name": app[@"name"] };
            NSImage *icon = app[@"icon"];
            if (icon) { icon = [icon copy]; icon.size = NSMakeSize(18, 18); mi.image = icon; }
            [appsSub addItem:mi];
        }
    } else {
        NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:@"All installed apps already added" action:NULL keyEquivalent:@""];
        empty.enabled = NO;
        [appsSub addItem:empty];
    }
    appsHeader.submenu = appsSub;
    [menu addItem:appsHeader];
    [menu addItem:NSMenuItem.separatorItem];

    NSArray<NSArray *> *choices = @[
        @[@"Choose App…", @0, @"app"],
        @[@"Choose File…", @1, @"doc"],
        @[@"Choose Folder…", @2, @"folder"],
    ];
    for (NSArray *c in choices) {
        NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:c[0] action:@selector(onChooseDockPanelMode:) keyEquivalent:@""];
        mi.target = self;
        mi.representedObject = @{ @"folderID": folder.folderID, @"mode": c[1] };
        mi.image = [NSImage imageWithSystemSymbolName:c[2] accessibilityDescription:nil];
        [menu addItem:mi];
    }
    if (anchor && anchor.window) {
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(anchor.bounds) + 4) inView:anchor];
    } else {
        [menu popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
    }
}

- (void)showMenuBarAppPickerForFolder:(SDFolder *)folder anchoredTo:(NSView *)anchor {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Add to Folder"];
    NSMutableSet<NSString *> *seenBundleIDs = [NSMutableSet new];
    NSArray<SDMenuBarAppInfo *> *running = sd_menubar_running_items();
    for (SDMenuBarAppInfo *info in running) {
        if (!info.bundleID.length || [info.bundleID isEqual:@"local.signaldeck.app"]) continue;
        [seenBundleIDs addObject:info.bundleID];
        NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:info.name action:@selector(onPickMenuBarApp:) keyEquivalent:@""];
        mi.target = self;
        mi.representedObject = @{ @"folderID": folder.folderID, @"bundleID": info.bundleID, @"name": info.name, @"path": info.appPath ?: @"" };
        if (info.appPath.length) {
            NSImage *ic = sd_ui_icon_for_path(info.appPath, @"app");
            ic.size = NSMakeSize(16, 16);
            mi.image = ic;
        }
        BOOL already = NO;
        for (SDFolderItem *it in folder.items) {
            if ([it.bundleID isEqual:info.bundleID]) { already = YES; break; }
        }
        mi.state = already ? NSControlStateValueOn : NSControlStateValueOff;
        [menu addItem:mi];
    }
    // Keep already-added items toggleable even when hidden by MBAssessmentModeAssertion or not currently running.
    for (SDFolderItem *it in folder.items) {
        if (!it.bundleID.length || [seenBundleIDs containsObject:it.bundleID]) continue;
        [seenBundleIDs addObject:it.bundleID];
        NSString *display = sd_folder_display_name(it.name);
        NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:display action:@selector(onPickMenuBarApp:) keyEquivalent:@""];
        mi.target = self;
        mi.representedObject = @{ @"folderID": folder.folderID, @"bundleID": it.bundleID, @"name": display, @"path": it.path ?: @"" };
        if (it.path.length) {
            NSImage *ic = sd_ui_icon_for_path(it.path, @"app");
            ic.size = NSMakeSize(16, 16);
            mi.image = ic;
        }
        mi.state = NSControlStateValueOn;
        [menu addItem:mi];
    }
    if (!menu.numberOfItems) {
        NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:(AXIsProcessTrusted() ? @"No menu bar apps detected" : @"Grant Accessibility to list menu bar apps") action:nil keyEquivalent:@""];
        empty.enabled = NO;
        [menu addItem:empty];
    }
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *browse = [[NSMenuItem alloc] initWithTitle:@"Choose App or File…" action:@selector(onPickBrowseFiles:) keyEquivalent:@""];
    browse.target = self;
    browse.representedObject = folder.folderID;
    [menu addItem:browse];
    if (anchor && anchor.window) {
        NSPoint loc = (anchor == self.popup.contentView) ? NSMakePoint(NSWidth(anchor.bounds) - 24, NSHeight(anchor.bounds) - 32)
                                                         : NSMakePoint(0, NSHeight(anchor.bounds));
        [menu popUpMenuPositioningItem:nil atLocation:loc inView:anchor];
    } else {
        [menu popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
    }
}

- (void)onPickMenuBarApp:(NSMenuItem *)sender {
    NSDictionary *d = sender.representedObject;
    SDFolder *f = [self.store folderWithID:d[@"folderID"]];
    if (!f) return;
    NSString *bid = d[@"bundleID"], *path = d[@"path"], *name = d[@"name"];
    BOOL removed = NO;
    for (SDFolderItem *it in f.items.copy) {
        if ([it.bundleID isEqual:bid]) { [f.items removeObject:it]; removed = YES; }
    }
    if (!removed) {
        [f addItem:[[SDFolderItem alloc] initWithPath:path bundleID:bid name:name]];
    }
    [self.store save];
    [self regenerateHelper:f];
    [self syncAll];
    if (self.popup.visible && [self.activeFolderID isEqual:f.folderID]) [self renderPopup];
}

- (void)onPickBrowseFiles:(NSMenuItem *)sender {
    [self addItemsViaPanelToFolderID:sender.representedObject];
}

- (void)onManagerOpen:(NSButton *)sender {
    SDFolder *f = [self.store folderWithID:sender.identifier];
    if (!f) return;
    if (f.surface == SDFolderSurfaceMenuBar) {
        NSStatusItem *si = self.statusItems[f.folderID];
        NSRect anchor = (si && si.button.window) ? si.button.window.frame : NSZeroRect;
        [self openPopupForFolderID:f.folderID anchorRect:anchor fromDock:NO];
    } else {
        NSURL *url = sd_dock_folder_find_bundle(f.folderID, [SDFolderStore defaultHelpersDirectory]);
        if (url && [NSFileManager.defaultManager fileExistsAtPath:url.path]) {
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[url]];
        }
    }
}

- (void)onManagerDelete:(NSButton *)sender {
    [self confirmAndDeleteFolderID:sender.identifier];
}

@end
