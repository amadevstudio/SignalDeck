#import "folders_panel_internal.h"

NSString *const kFolderItemPasteboardType = @"local.signaldeck.folder-item";

@implementation SDBadgeView
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)isFlipped { return NO; }
+ (NSSize)sizeForText:(NSString *)text {
    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:11.0 weight:NSFontWeightSemibold];
    NSDictionary *attrs = @{ NSFontAttributeName: font };
    CGFloat tw = ceil([text sizeWithAttributes:attrs].width);
    CGFloat h = 18.0;
    CGFloat w = MAX(h, tw + 10.0);
    return NSMakeSize(w, h);
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!self.text.length) return;
    NSRect pill = NSInsetRect(self.bounds, 1.0, 1.0);
    CGFloat r = pill.size.height / 2.0;
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:r yRadius:r];

    [NSGraphicsContext saveGraphicsState];
    NSShadow *sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0.0 alpha:0.32];
    sh.shadowOffset = NSMakeSize(0, -1.0);
    sh.shadowBlurRadius = 2.0;
    [sh set];
    [[NSColor colorWithCalibratedRed:1.0 green:0.231 blue:0.188 alpha:1.0] setFill];
    [path fill];
    [NSGraphicsContext restoreGraphicsState];

    [[NSColor colorWithWhite:1.0 alpha:0.16] setStroke];
    path.lineWidth = 0.5;
    [path stroke];

    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:11.0 weight:NSFontWeightSemibold];
    NSDictionary *attrs = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: NSColor.whiteColor,
    };
    NSSize sz = [self.text sizeWithAttributes:attrs];
    CGFloat tx = NSMidX(pill) - sz.width / 2.0;
    CGFloat ty = NSMidY(pill) - font.capHeight / 2.0 + font.descender;
    [self.text drawAtPoint:NSMakePoint(tx, ty) withAttributes:attrs];
}
@end

@implementation SDFolderPopupPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end



@implementation SDFolderStatusDropView
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL, kFolderItemPasteboardType]];
        self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    }
    return self;
}
- (NSView *)hitTest:(NSPoint)point {
    (void)point;
    return nil; // Never block clicks, right-clicks, or Command-drag reordering.
}
- (NSDragOperation)operationForSender:(id<NSDraggingInfo>)sender {
    NSString *raw = [sender.draggingPasteboard stringForType:kFolderItemPasteboardType];
    if (raw.length) {
        NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *info = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([info isKindOfClass:NSDictionary.class] && ![info[@"folderID"] isEqual:self.folderID]) {
            return NSDragOperationMove;
        }
        return NSDragOperationNone;
    }
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    return urls.count ? NSDragOperationCopy : NSDragOperationNone;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSDragOperation op = [self operationForSender:sender];
    if (op != NSDragOperationNone) sd_folder_animate_hover(self.targetButton, YES);
    return op;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    return [self operationForSender:sender];
}
- (void)draggingExited:(id<NSDraggingInfo>)sender {
    (void)sender;
    sd_folder_animate_hover(self.targetButton, NO);
}
- (void)draggingEnded:(id<NSDraggingInfo>)sender {
    (void)sender;
    sd_folder_animate_hover(self.targetButton, NO);
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    return [self operationForSender:sender] != NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSString *raw = [sender.draggingPasteboard stringForType:kFolderItemPasteboardType];
    if (raw.length && self.onDropFolderItem && self.folderID.length) {
        NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *info = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([info isKindOfClass:NSDictionary.class]) {
            BOOL ok = self.onDropFolderItem(self.folderID, info);
            if (ok) sd_folder_animate_absorb(self.targetButton);
            else sd_folder_animate_hover(self.targetButton, NO);
            return ok;
        }
    }
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (!urls.count || !self.onDropURLs || !self.folderID.length) {
        sd_folder_animate_hover(self.targetButton, NO);
        return NO;
    }
    BOOL ok = self.onDropURLs(self.folderID, urls);
    if (ok) sd_folder_animate_absorb(self.targetButton);
    else sd_folder_animate_hover(self.targetButton, NO);
    return ok;
}
@end

@implementation SDFolderDropView
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL, kFolderItemPasteboardType]];
    }
    return self;
}
- (NSDragOperation)operationForSender:(id<NSDraggingInfo>)sender {
    NSString *raw = [sender.draggingPasteboard stringForType:kFolderItemPasteboardType];
    if (raw.length) {
        NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *info = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([info isKindOfClass:NSDictionary.class] && ![info[@"folderID"] isEqual:self.folderID]) {
            return NSDragOperationMove;
        }
        return NSDragOperationNone;
    }
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    return urls.count > 0 ? NSDragOperationCopy : NSDragOperationNone;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSDragOperation op = [self operationForSender:sender];
    self.dropActive = (op != NSDragOperationNone);
    if (self.dropActive) {
        self.layer.borderWidth = 2.0;
        [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
            self.layer.borderColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.7].CGColor;
        }];
    }
    return op;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    return [self operationForSender:sender];
}
- (void)draggingExited:(id<NSDraggingInfo>)sender {
    (void)sender;
    self.dropActive = NO;
    self.layer.borderWidth = 0;
}
- (void)draggingEnded:(id<NSDraggingInfo>)sender {
    (void)sender;
    self.dropActive = NO;
    self.layer.borderWidth = 0;
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    return [self operationForSender:sender] != NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    self.dropActive = NO;
    self.layer.borderWidth = 0;
    NSString *raw = [sender.draggingPasteboard stringForType:kFolderItemPasteboardType];
    if (raw.length && self.onDropFolderItem) {
        NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *info = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([info isKindOfClass:NSDictionary.class]) return self.onDropFolderItem(info);
    }
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (!urls.count || !self.onDropURLs) return NO;
    return self.onDropURLs(urls);
}
@end

@implementation SDFolderTileButton
- (void)updateBadge:(NSString *)text {
    if (!text.length) { self.badge.hidden = YES; return; }
    if (!self.badge) {
        self.badge = [SDBadgeView new];
        [self.superview addSubview:self.badge];
    }
    self.badge.hidden = NO;
    if ([self.badge.text isEqual:text]) return;
    self.badge.text = text;
    NSSize size = [SDBadgeView sizeForText:text];
    self.badge.frame = NSMakeRect(round(NSWidth(self.superview.bounds)-size.width-12),
        round(NSHeight(self.superview.bounds)-size.height-7),size.width+2,size.height+2);
    self.badge.needsDisplay = YES;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (self.hoverArea) [self removeTrackingArea:self.hoverArea];
    self.hoverArea = [[NSTrackingArea alloc] initWithRect:self.bounds
                                                  options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                    owner:self
                                                 userInfo:nil];
    [self addTrackingArea:self.hoverArea];
}
- (void)applyHoverTransform {
    if (!self.isDockTile) { [self setNeedsDisplay:YES]; return; }
    self.wantsLayer = YES;
    CALayer *layer = self.layer;
    NSRect b = self.bounds;
    layer.anchorPoint = CGPointMake(0.5, 0.5);
    layer.position = CGPointMake(NSMidX(self.frame), NSMidY(self.frame));
    CATransform3D target = self.hovered ? CATransform3DMakeScale(1.06, 1.06, 1.0) : CATransform3DIdentity;
    if (sd_ui_motion()) {
        CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"transform"];
        anim.fromValue = [NSValue valueWithCATransform3D:layer.presentationLayer ? layer.presentationLayer.transform : layer.transform];
        anim.toValue = [NSValue valueWithCATransform3D:target];
        anim.duration = 0.14;
        anim.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
        [layer addAnimation:anim forKey:@"hoverScale"];
    }
    layer.transform = target;
    (void)b;
}
- (void)mouseEntered:(NSEvent *)event { (void)event; self.hovered = YES; [self applyHoverTransform]; }
- (void)mouseExited:(NSEvent *)event { (void)event; self.hovered = NO; [self applyHoverTransform]; }
- (void)drawRect:(NSRect)dirtyRect {
    if (self.hovered && !self.isDockTile) {
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 6, 2) xRadius:11 yRadius:11];
        [[NSColor.labelColor colorWithAlphaComponent:0.08] setFill];
        [bg fill];
    }
    [super drawRect:dirtyRect];
}
- (void)rightMouseDown:(NSEvent *)event {
    if (!(event.modifierFlags & NSEventModifierFlagOption) &&
        self.serviceMenuAction && self.serviceMenuAction(self)) return;
    if (self.menu) [NSMenu popUpContextMenu:self.menu withEvent:event forView:self];
    else [super rightMouseDown:event];
}
- (void)mouseDown:(NSEvent *)event {
    if (event.modifierFlags & NSEventModifierFlagControl) {
        [self rightMouseDown:event];
        return;
    }
    if (!self.dragOutAction) {
        [super mouseDown:event];
        return;
    }
    NSPoint start = event.locationInWindow;
    BOOL dragged = NO;
    while (YES) {
        NSEvent *next = [self.window nextEventMatchingMask:(NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp)
                                                 untilDate:NSDate.distantFuture
                                                    inMode:NSEventTrackingRunLoopMode
                                                   dequeue:YES];
        if (!next) break;
        if (next.type == NSEventTypeLeftMouseUp) {
            if (!dragged) [self sendAction:self.action to:self.target];
            break;
        }
        if (next.type == NSEventTypeLeftMouseDragged) {
            NSPoint p = next.locationInWindow;
            if (hypot(p.x - start.x, p.y - start.y) >= 6.0) {
                dragged = YES;
                // Use a private pasteboard type (never a real /Applications/*.app file URL)
                // so macOS never triggers App Management TCC or Shelf file-drag detection.
                NSDictionary *payload = @{
                    @"folderID": self.folderID ?: @"",
                    @"path": self.itemPath ?: @"",
                    @"bundleID": self.itemBundleID ?: @"",
                    @"name": self.accessibilityLabel ?: @""
                };
                NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
                NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
                NSPasteboardItem *pb = [NSPasteboardItem new];
                [pb setString:json forType:kFolderItemPasteboardType];
                // For Dock folder tiles, also provide the real file URL so Finder (Desktop)
                // can create an alias/copy safely (strictly Link/Copy, never Move).
                if (self.isDockTile && self.itemPath.length) {
                    NSURL *url = [NSURL fileURLWithPath:self.itemPath];
                    if (url) [pb setString:url.absoluteString forType:NSPasteboardTypeFileURL];
                }
                NSDraggingItem *di = [[NSDraggingItem alloc] initWithPasteboardWriter:pb];
                NSImage *img = self.image ?: self.appIcon;
                NSSize sz = img.size;
                CGFloat dim = (sz.width > 0 && sz.width <= 32) ? sz.width : 32;
                NSImage *dragImg = img;
                if (img && img.isTemplate) {
                    NSImage *tinted = [[NSImage alloc] initWithSize:NSMakeSize(dim, dim)];
                    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
                        [tinted lockFocus];
                        [img drawInRect:NSMakeRect(0, 0, dim, dim) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
                        [NSColor.labelColor setFill];
                        NSRectFillUsingOperation(NSMakeRect(0, 0, dim, dim), NSCompositingOperationSourceAtop);
                        [tinted unlockFocus];
                    }];
                    tinted.template = NO;
                    dragImg = tinted;
                }
                NSRect frame = NSMakeRect(NSMidX(self.bounds) - dim / 2.0, NSMidY(self.bounds) - dim / 2.0, dim, dim);
                [di setDraggingFrame:frame contents:dragImg];
                NSDraggingSession *session = [self beginDraggingSessionWithItems:@[di] event:event source:self];
                session.animatesToStartingPositionsOnCancelOrFail = NO;
                self.alphaValue = 0.25;
                break;
            }
        }
    }
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session;
    if (context == NSDraggingContextOutsideApplication) {
        return self.isDockTile
            ? (NSDragOperationLink | NSDragOperationCopy | NSDragOperationDelete)
            : NSDragOperationDelete;
    }
    return NSDragOperationMove;
}
- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)screenPoint operation:(NSDragOperation)operation {
    (void)session;
    self.alphaValue = 1.0;
    if (!self.dragOutAction) return;
    // If dropped onto another folder inside SignalDeck (Move) or Finder created an alias/copy (Link/Copy),
    // keep the item in this folder.
    if (operation == NSDragOperationMove || operation == NSDragOperationLink || operation == NSDragOperationCopy) return;
    NSRect wf = self.window ? self.window.frame : NSZeroRect;
    if (!NSPointInRect(screenPoint, wf)) {
        self.dragOutAction(self, screenPoint);
    }
}
- (BOOL)accessibilityPerformShowMenu {
    if (self.serviceMenuAction && self.serviceMenuAction(self)) return YES;
    return [super accessibilityPerformShowMenu];
}
@end

