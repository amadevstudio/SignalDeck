// Out-of-process NSDockTilePlugIn for SignalDeck Dock folders.
// Loaded by com.apple.dock.external.extra so Dock folder icons and badges update
// live (<20ms) with LSUIElement=YES (hidden from Cmd-Tab & Force Quit) and ZERO killall Dock.
#import <AppKit/AppKit.h>

static NSString *const kReloadIconNotification = @"local.signaldeck.folder.reloadIcon";
static NSString *const kBadgeNotification = @"local.signaldeck.folder.badge";

@interface SDFolderDockTilePlugin : NSObject <NSDockTilePlugIn>
@property(nonatomic, strong) NSDockTile *dockTile;
@property(nonatomic, copy) NSString *folderID;
@property(nonatomic, strong) NSURL *liveIconURL;
@property(nonatomic, strong) NSImageView *imageView;
@end

@implementation SDFolderDockTilePlugin

- (void)dealloc {
    [NSDistributedNotificationCenter.defaultCenter removeObserver:self];
}

- (void)setDockTile:(NSDockTile *)dockTile {
    [NSDistributedNotificationCenter.defaultCenter removeObserver:self];
    _dockTile = dockTile;
    if (!dockTile) {
        self.imageView = nil;
        return;
    }

    // Plugin lives at <Folders>/<folderID>/<Name>.app/Contents/PlugIns/SDFolderDockTile.docktileplugin
    NSURL *pluginURL = [NSBundle bundleForClass:self.class].bundleURL;
    NSURL *appURL = pluginURL.URLByDeletingLastPathComponent
                             .URLByDeletingLastPathComponent
                             .URLByDeletingLastPathComponent;
    NSURL *plistURL = [appURL URLByAppendingPathComponent:@"Contents/Info.plist"];
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfURL:plistURL];
    NSString *fid = [plist[@"SDFolderID"] isKindOfClass:NSString.class] ? plist[@"SDFolderID"] : @"";
    self.folderID = fid;

    if (fid.length) {
        // Resolve live-icon.png beside the .app bundle so updating the icon never touches
        // the signed .app bundle or triggers stale vnodes across atomic replacements.
        NSURL *folderDir = appURL.URLByDeletingLastPathComponent;
        self.liveIconURL = [folderDir URLByAppendingPathComponent:@"live-icon.png"];

        NSDistributedNotificationCenter *dnc = NSDistributedNotificationCenter.defaultCenter;
        [dnc addObserver:self selector:@selector(onReloadIcon:) name:kReloadIconNotification object:fid];
        [dnc addObserver:self selector:@selector(onBadge:) name:kBadgeNotification object:fid];
        [self applyLiveIcon];
    }
}

- (void)applyLiveIcon {
    if (!self.dockTile || !self.liveIconURL) return;
    NSData *data = [NSData dataWithContentsOfURL:self.liveIconURL options:NSDataReadingUncached error:nil];
    if (!data.length) return;
    NSImage *img = [[NSImage alloc] initWithData:data];
    if (!img) return;

    NSSize sz = self.dockTile.size;
    if (sz.width < 16 || sz.height < 16) sz = NSMakeSize(128, 128);
    if (!self.imageView) {
        self.imageView = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, sz.width, sz.height)];
        self.imageView.imageScaling = NSImageScaleProportionallyUpOrDown;
    } else {
        self.imageView.frame = NSMakeRect(0, 0, sz.width, sz.height);
    }
    self.imageView.image = img;
    self.dockTile.contentView = self.imageView;
    [self.dockTile display];
}

- (void)onReloadIcon:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self applyLiveIcon];
    });
}

- (void)onBadge:(NSNotification *)note {
    NSString *label = [note.userInfo[@"label"] isKindOfClass:NSString.class] ? note.userInfo[@"label"] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.dockTile.badgeLabel = label.length ? label : nil;
    });
}

@end
