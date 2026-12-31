#import "folders_panel_internal.h"
#include "../log.h"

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

void sd_folder_animate_hover(NSStatusBarButton *btn, BOOL active) {
    if (!btn) return;
    btn.wantsLayer = YES;
    btn.highlighted = active;
    CALayer *layer = btn.layer;
    NSRect b = btn.bounds;
    layer.anchorPoint = CGPointMake(0.5, 0.5);
    layer.position = CGPointMake(NSMidX(b), NSMidY(b));
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.16];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    layer.transform = active ? CATransform3DMakeScale(1.18, 1.18, 1.0) : CATransform3DIdentity;
    [CATransaction commit];
}

void sd_folder_animate_absorb(NSStatusBarButton *btn) {
    if (!btn) return;
    btn.wantsLayer = YES;
    btn.highlighted = NO;
    CALayer *layer = btn.layer;
    NSRect b = btn.bounds;
    layer.anchorPoint = CGPointMake(0.5, 0.5);
    layer.position = CGPointMake(NSMidX(b), NSMidY(b));
    layer.transform = CATransform3DIdentity;
    CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pop.values = @[@1.18, @0.84, @1.10, @0.97, @1.0];
    pop.keyTimes = @[@0.0, @0.28, @0.58, @0.80, @1.0];
    pop.duration = 0.42;
    pop.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [layer addAnimation:pop forKey:@"sdFolderAbsorb"];
}

@implementation SDFolderPopupPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end



@implementation SDFolderStatusDropView {
    NSTrackingArea *_superviewTrackingArea;
}
- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    if (self.onEnter) self.onEnter();
}
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL, kFolderItemPasteboardType]];
        self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
            options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
            owner:self userInfo:nil]];
    }
    return self;
}
- (void)detachSuperviewTrackingArea {
    if (_superviewTrackingArea) {
        [self.superview removeTrackingArea:_superviewTrackingArea];
        _superviewTrackingArea = nil;
    }
}
- (void)viewWillMoveToSuperview:(NSView *)newSuperview {
    [self detachSuperviewTrackingArea];
    [super viewWillMoveToSuperview:newSuperview];
}
- (void)viewDidMoveToSuperview {
    [super viewDidMoveToSuperview];
    // Attach tracking area to the hit-testable NSStatusBarButton superview because
    // this drop overlay returns nil from hitTest: (to preserve clicks & Cmd-drag).
    if (self.superview) {
        _superviewTrackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
            options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
            owner:self userInfo:nil];
        [self.superview addTrackingArea:_superviewTrackingArea];
    }
}
- (void)dealloc {
    [self detachSuperviewTrackingArea];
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

BOOL sd_folder_should_remove_after_drag_ex(BOOL isDockTile,
                                           NSDragOperation operation,
                                           NSPoint screenPoint,
                                           NSRect popupFrame,
                                           BOOL droppedInDockStrip,
                                           BOOL droppedInMenuBarStrip,
                                           BOOL cancelledWithEscape) {
    if (!NSIsEmptyRect(popupFrame) && NSPointInRect(screenPoint, popupFrame)) return NO;
    if (cancelledWithEscape) return NO;
    if (operation == NSDragOperationDelete) return YES;
    if (isDockTile && droppedInDockStrip && operation != NSDragOperationNone) return YES;
    if (!isDockTile && droppedInMenuBarStrip && operation == NSDragOperationNone) return YES;
    return NO;
}

BOOL sd_folder_should_remove_after_drag(BOOL isDockTile,
                                        NSDragOperation operation,
                                        NSPoint screenPoint,
                                        NSRect popupFrame,
                                        BOOL droppedInDockStrip) {
    return sd_folder_should_remove_after_drag_ex(isDockTile, operation, screenPoint, popupFrame, droppedInDockStrip, NO, NO);
}

BOOL sd_drag_pasteboard_is_from_finder(NSArray<NSString *> *types) {
    for (NSString *t in types) {
        if ([t hasPrefix:@"com.apple.finder."]) return YES;
    }
    return NO;
}

NSString *sd_folder_hovered_status_id(NSPoint mouseLoc,
                                      NSDictionary<NSString *, NSValue *> *buttonFrames,
                                      NSArray<NSValue *> *screenFrames) {
    if (!buttonFrames.count || !sd_menubar_point_in_strip(mouseLoc, screenFrames, SDMenuBarStripHeight)) return nil;
    for (NSString *fid in buttonFrames) {
        if (NSPointInRect(mouseLoc, buttonFrames[fid].rectValue)) return fid;
    }
    return nil;
}

NSUInteger sd_folder_reorder_target_index(NSPoint point, NSArray<NSValue *> *cellRects) {
    if (!cellRects.count) return NSNotFound;
    for (NSUInteger i = 0; i < cellRects.count; i++) {
        if (NSPointInRect(point, cellRects[i].rectValue)) return i;
    }
    NSUInteger best = 0;
    CGFloat bestDist = CGFLOAT_MAX;
    for (NSUInteger i = 0; i < cellRects.count; i++) {
        NSRect r = cellRects[i].rectValue;
        CGFloat d = hypot(point.x - NSMidX(r), point.y - NSMidY(r));
        if (d < bestDist) { bestDist = d; best = i; }
    }
    return best;
}

@implementation SDFolderDropView
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL, kFolderItemPasteboardType]];
    }
    return self;
}
- (NSDictionary *)folderItemInfoFromSender:(id<NSDraggingInfo>)sender {
    NSString *raw = [sender.draggingPasteboard stringForType:kFolderItemPasteboardType];
    if (!raw.length) return nil;
    NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *info = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return [info isKindOfClass:NSDictionary.class] ? info : nil;
}
- (NSDragOperation)operationForSender:(id<NSDraggingInfo>)sender {
    NSDictionary *info = [self folderItemInfoFromSender:sender];
    if (info) {
        BOOL sameFolder = [info[@"folderID"] isEqual:self.folderID];
        if (sameFolder) return self.onReorderDrop ? NSDragOperationMove : NSDragOperationNone;
        return NSDragOperationMove;
    }
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    return urls.count > 0 ? NSDragOperationCopy : NSDragOperationNone;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    self.reorderPerformedDrop = NO;
    NSDictionary *info = [self folderItemInfoFromSender:sender];
    if (info && [info[@"folderID"] isEqual:self.folderID] && self.onReorderHover) {
        NSPoint local = [self convertPoint:sender.draggingLocation fromView:nil];
        self.onReorderHover(info, local);
        return NSDragOperationMove;
    }
    NSDragOperation op = [self operationForSender:sender];
    self.dropActive = (op != NSDragOperationNone);
    if (self.dropActive) {
        self.wantsLayer = YES;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.14;
            [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
                self.layer.backgroundColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.10].CGColor;
            }];
        }];
    }
    return op;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    NSDictionary *info = [self folderItemInfoFromSender:sender];
    if (info && [info[@"folderID"] isEqual:self.folderID] && self.onReorderHover) {
        NSPoint local = [self convertPoint:sender.draggingLocation fromView:nil];
        self.onReorderHover(info, local);
        return NSDragOperationMove;
    }
    return [self operationForSender:sender];
}
- (void)draggingExited:(id<NSDraggingInfo>)sender {
    (void)sender;
    self.dropActive = NO;
    self.layer.backgroundColor = NSColor.clearColor.CGColor;
}
- (void)draggingEnded:(id<NSDraggingInfo>)sender {
    (void)sender;
    self.dropActive = NO;
    self.layer.backgroundColor = NSColor.clearColor.CGColor;
    if (!self.reorderPerformedDrop && self.onReorderCancel) {
        self.onReorderCancel();
    }
    self.reorderPerformedDrop = NO;
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    return [self operationForSender:sender] != NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    self.dropActive = NO;
    self.layer.backgroundColor = NSColor.clearColor.CGColor;
    NSDictionary *info = [self folderItemInfoFromSender:sender];
    if (info) {
        if ([info[@"folderID"] isEqual:self.folderID] && self.onReorderDrop) {
            self.reorderPerformedDrop = YES;
            NSPoint local = [self convertPoint:sender.draggingLocation fromView:nil];
            return self.onReorderDrop(info, local);
        }
        if (self.onDropFolderItem) return self.onDropFolderItem(info);
    }
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (!urls.count) return NO;
    if (self.onDropURLsWithSource) {
        BOOL fromFinder = sd_drag_pasteboard_is_from_finder(sender.draggingPasteboard.types);
        return self.onDropURLsWithSource(urls, fromFinder);
    }
    if (!self.onDropURLs) return NO;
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
- (void)mouseEntered:(NSEvent *)event { (void)event; self.hovered = YES; [self applyHoverTransform]; if (self.hoverAction) self.hoverAction(self, YES); }
- (void)mouseExited:(NSEvent *)event { (void)event; self.hovered = NO; [self applyHoverTransform]; if (self.hoverAction) self.hoverAction(self, NO); }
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
    // Crisp Apple press-down tactile squeeze on grab.
    self.wantsLayer = YES;
    self.layer.anchorPoint = CGPointMake(0.5, 0.5);
    self.layer.position = CGPointMake(NSMidX(self.frame), NSMidY(self.frame));
    if (sd_ui_motion()) {
        CABasicAnimation *press = [CABasicAnimation animationWithKeyPath:@"transform"];
        press.fromValue = [NSValue valueWithCATransform3D:self.layer.transform];
        press.toValue = [NSValue valueWithCATransform3D:CATransform3DMakeScale(0.92, 0.92, 1.0)];
        press.duration = 0.08;
        press.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
        [self.layer addAnimation:press forKey:@"pressScale"];
        self.layer.transform = CATransform3DMakeScale(0.92, 0.92, 1.0);
    }
    while (YES) {
        NSEvent *next = [self.window nextEventMatchingMask:(NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp)
                                                 untilDate:NSDate.distantFuture
                                                    inMode:NSEventTrackingRunLoopMode
                                                   dequeue:YES];
        if (!next) break;
        if (next.type == NSEventTypeLeftMouseUp) {
            if (sd_ui_motion()) {
                CABasicAnimation *up = [CABasicAnimation animationWithKeyPath:@"transform"];
                up.fromValue = [NSValue valueWithCATransform3D:self.layer.transform];
                up.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
                up.duration = 0.12;
                up.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
                [self.layer addAnimation:up forKey:@"releaseScale"];
            }
            self.layer.transform = CATransform3DIdentity;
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
                CGFloat dim = self.isDockTile ? 64 : ((sz.width > 0 && sz.width <= 32) ? sz.width : 32);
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
                session.animatesToStartingPositionsOnCancelOrFail = YES;
                if (self.dragStartAction) self.dragStartAction(self);
                self.wantsLayer = YES;
                self.layer.anchorPoint = CGPointMake(0.5, 0.5);
                self.layer.position = CGPointMake(NSMidX(self.frame), NSMidY(self.frame));
                if (sd_ui_motion()) {
                    CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform"];
                    scale.fromValue = [NSValue valueWithCATransform3D:self.layer.transform];
                    scale.toValue = [NSValue valueWithCATransform3D:CATransform3DMakeScale(0.65, 0.65, 1.0)];
                    scale.duration = 0.14;
                    scale.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
                    [self.layer addAnimation:scale forKey:@"liftScale"];
                    self.layer.transform = CATransform3DMakeScale(0.65, 0.65, 1.0);
                    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
                        ctx.duration = 0.14;
                        self.animator.alphaValue = 0.0;
                        self.badge.animator.alphaValue = 0.0;
                    }];
                } else {
                    self.alphaValue = 0.0;
                    self.badge.alphaValue = 0.0;
                }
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
- (void)draggingSession:(NSDraggingSession *)session movedToPoint:(NSPoint)screenPoint {
    if (self.isDockTile) return;
    NSRect wf = self.window ? self.window.frame : NSZeroRect;
    BOOL inMenuBar = sd_menubar_point_in_live_strip(screenPoint) &&
                     (NSIsEmptyRect(wf) || !NSPointInRect(screenPoint, wf));
    // Suppress snap-back animation when releasing over the menu bar to restore the app there.
    session.animatesToStartingPositionsOnCancelOrFail = !inMenuBar;
}
- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)screenPoint operation:(NSDragOperation)operation {
    (void)session;
    BOOL droppedInDock = NO;
    for (NSScreen *sc in NSScreen.screens) {
        if (NSPointInRect(screenPoint, sc.frame)) {
            droppedInDock = sd_dock_hit_strip(screenPoint, sc.frame, sc.visibleFrame);
            break;
        }
    }
    BOOL droppedInMenuBar = sd_menubar_point_in_live_strip(screenPoint);
    NSEvent *cur = NSApp.currentEvent;
    BOOL escaped = (cur && cur.type == NSEventTypeKeyDown && cur.keyCode == 53) ||
                   CGEventSourceKeyState(kCGEventSourceStateHIDSystemState, 53);
    BOOL shouldRemove = self.dragOutAction &&
        sd_folder_should_remove_after_drag_ex(self.isDockTile, operation, screenPoint,
                                              self.window ? self.window.frame : NSZeroRect,
                                              droppedInDock, droppedInMenuBar, escaped);
    sd_logf("dock-drag", "tile dragEnded path=%s op=%lu pt=(%.0f,%.0f) inDock=%d inBar=%d esc=%d remove=%d",
            self.itemPath.UTF8String ?: "", (unsigned long)operation, screenPoint.x, screenPoint.y,
            droppedInDock, droppedInMenuBar, escaped, shouldRemove);
    if (shouldRemove) {
        // Keep the lifted tile invisible as it disappears into Dock / Trash.
        self.alphaValue = 0.0;
        self.badge.alphaValue = 0.0;
        self.dragOutAction(self, screenPoint);
        return;
    }
    // Cancelled drag, Move, Link, or Copy: smoothly restore the tile back into its slot.
    if (sd_ui_motion()) {
        CABasicAnimation *restore = [CABasicAnimation animationWithKeyPath:@"transform"];
        restore.fromValue = [NSValue valueWithCATransform3D:self.layer.transform];
        restore.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
        restore.duration = 0.18;
        restore.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
        [self.layer addAnimation:restore forKey:@"restoreScale"];
        self.layer.transform = CATransform3DIdentity;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.18;
            self.animator.alphaValue = 1.0;
            self.badge.animator.alphaValue = 1.0;
        }];
    } else {
        self.layer.transform = CATransform3DIdentity;
        self.alphaValue = 1.0;
        self.badge.alphaValue = 1.0;
    }
}
- (BOOL)accessibilityPerformShowMenu {
    if (self.serviceMenuAction && self.serviceMenuAction(self)) return YES;
    return [super accessibilityPerformShowMenu];
}
@end

