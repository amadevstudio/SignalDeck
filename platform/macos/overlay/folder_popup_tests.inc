#import "folders.h"
@interface SDFoldersCoordinator : NSObject
@property(nonatomic,strong) SDFolderStore *store;
@property(nonatomic,strong) NSPanel *popup;
- (void)openPopupForFolderID:(NSString *)fid anchorRect:(NSRect)anchor fromDock:(BOOL)dock;
- (void)closePopup;
- (void)refreshPopupIcons;
@property(nonatomic,strong) NSTimer *iconTimer;
@end
@interface SDTestFolders : SDFoldersCoordinator
@property(nonatomic) NSUInteger clicks;
@property(nonatomic,copy) void (^reply)(NSDictionary *,NSDictionary *);

@end
@implementation SDTestFolders
- (void)loadIcons:(NSSet *)ids completion:(void (^)(NSDictionary *,NSDictionary *))completion {
    assert([ids containsObject:@"local.fixture"]);
    self.reply=completion;
}
- (BOOL)showServiceMenu:(NSButton *)tile {
    assert([tile.accessibilityLabel isEqual:@"App"]);
    self.clicks++;
    return YES;
}
@end
static void folderChecks(void) {
    SDTestFolders *c=[SDTestFolders new];
    SDFolder *f=[c.store createFolderNamed:@"Sample" surface:SDFolderSurfaceBoth];
    [f addItem:[[SDFolderItem alloc] initWithPath:@"/fixture.app" bundleID:@"local.fixture" name:@"App"]];
    void (^late)(NSDictionary *,NSDictionary *)=nil;
    for (int i=0;i<3;i++) {
        [c openPopupForFolderID:f.folderID anchorRect:NSZeroRect fromDock:i==1];
        NSView *container = c.popup.contentView;
        NSView *v = container;
        if (@available(macOS 26.0, *)) {
            assert([v isKindOfClass:NSGlassEffectView.class]);
            NSGlassEffectView *g = (id)v;
            assert(g.cornerRadius == 20);
            v = g.contentView;
        } else {
            NSVisualEffectView *ev = (id)v;
            assert(ev.maskImage && ev.maskImage.capInsets.left > 0);
            assert(ev.material == NSVisualEffectMaterialMenu && ev.layer.cornerRadius == 13);
        }
        NSButton *tile=nil;
        for(NSView *cell in v.subviews) for(NSView *child in cell.subviews)
            if([child isKindOfClass:NSClassFromString(@"SDFolderTileButton")]) tile=(id)child;
        assert(tile && tile.menu);
        assert(fabs(NSMidX(tile.superview.frame)-NSMidX(v.bounds))<1);
        assert([c respondsToSelector:NSSelectorFromString(@"refreshPopupIcons")]);
        assert([tile respondsToSelector:NSSelectorFromString(@"serviceMenuAction")]);
        if(i!=1){
            [tile rightMouseDown:[NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:c.popup.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1]];
            NSEvent *e=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSZeroPoint modifierFlags:NSEventModifierFlagControl timestamp:0 windowNumber:c.popup.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
            [tile mouseDown:e];
        } else assert(![tile valueForKey:@"serviceMenuAction"]);
        if (i!=1) {
            assert(c.iconTimer.valid);
            assert(c.reply);
            NSImage *image=[NSImage imageWithSize:NSMakeSize(16,16) flipped:NO drawingHandler:^BOOL(NSRect r){return YES;}];
            c.reply(@{@"local.fixture":image},@{@"App":@"7"});
            assert(tile.imageScaling == NSImageScaleNone);
            assert(tile.image.size.width == 22 && tile.image.size.height == 22 && [[[tile valueForKey:@"badge"] valueForKey:@"text"] isEqual:@"7"]);
            NSImage *firstTile = tile.image;
            if (late) { late(@{},@{}); assert(tile.image == firstTile); }
            [c refreshPopupIcons];
            c.reply(@{},@{});
            assert(tile.image.size.width == 22 && [[tile valueForKey:@"badge"] isHidden]);
            [c refreshPopupIcons];
            late=c.reply;
            assert(c.popup.contentView == container && tile.window == c.popup);
        }
        [c closePopup];
        assert(!c.iconTimer.valid);
    }
    assert(c.clicks==4);
}
