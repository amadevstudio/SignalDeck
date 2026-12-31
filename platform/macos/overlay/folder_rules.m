#import "folder_rules.h"

SDFolderPopupLayout sd_folder_popup_layout(NSUInteger entries, NSUInteger page, BOOL compact) {
    const NSUInteger maxCols = 4, perPage = maxCols * 3;
    SDFolderPopupLayout l = {0};
    l.pageCount = MAX(1, (entries + perPage - 1) / perPage);
    l.page = MIN(page, l.pageCount - 1);
    l.first = l.page * perPage;
    l.count = MIN(perPage, entries - l.first);
    // Balance columns like Launchpad: five items are 3+2, never an orphan 4+1.
    if (l.pageCount > 1 || l.count >= 7) l.cols = maxCols;
    else if (l.count == 5 || l.count == 6) l.cols = 3;
    else if (l.count == 0) l.cols = 3;
    else l.cols = MAX(2, l.count);
    l.rows = MAX(1, (l.count + l.cols - 1) / l.cols);

    l.cellW = compact ? 86 : 94;
    l.cellH = compact ? 58 : 94;
    l.pad = compact ? 10 : 16;
    l.headerH = compact ? 32 : 40;
    l.footerH = l.pageCount > 1 ? 26 : (compact ? 8 : 14);
    l.size = NSMakeSize(l.pad * 2 + l.cols * l.cellW, l.headerH + l.rows * l.cellH + l.footerH);
    return l;
}

NSRect sd_folder_popup_cell_frame(SDFolderPopupLayout l, NSUInteger index) {
    NSUInteger col = index % l.cols, row = index / l.cols;
    NSUInteger inRow = (row == l.rows - 1) ? l.count - row * l.cols : l.cols;
    CGFloat left = inRow < l.cols ? round((l.size.width - inRow * l.cellW) / 2.0) : l.pad;
    return NSMakeRect(left + col * l.cellW, l.size.height - l.headerH - (row + 1) * l.cellH, l.cellW, l.cellH);
}

NSPoint sd_folder_popup_clamp(NSPoint origin, NSSize size, NSRect visible) {
    return NSMakePoint(MAX(NSMinX(visible) + 8, MIN(origin.x, NSMaxX(visible) - size.width - 8)),
                       MAX(NSMinY(visible) + 6, MIN(origin.y, NSMaxY(visible) - size.height - 8)));
}

static NSString *folderAround(NSPoint pt, SDFolderRects *rects, CGFloat dx, CGFloat dy) {
    for (NSString *fid in rects) {
        NSRect r = rects[fid].rectValue;
        if (!NSIsEmptyRect(r) && NSPointInRect(pt, NSInsetRect(r, -dx, -dy))) return fid;
    }
    return nil;
}

NSString *sd_dock_folder_drop_target(NSPoint dropPt,
                                     SDFolderRects *liveRects,
                                     SDFolderRects *initialRects,
                                     NSString *activePopupFolderID,
                                     NSRect activePopupFrame,
                                     NSString *recentHoverFID,
                                     NSTimeInterval recentHoverAge) {
    if (activePopupFolderID.length && !NSIsEmptyRect(activePopupFrame) &&
        NSPointInRect(dropPt, NSInsetRect(activePopupFrame, -8, -8))) {
        return activePopupFolderID;
    }
    // Dock.app slides the folder tile sideways by ~60pt the moment a dragged Dock icon
    // approaches it; checking the initial pre-drag tile rect defeats that dodge.
    NSString *fid = folderAround(dropPt, liveRects, 8, 8) ?: folderAround(dropPt, initialRects, 4, 6);
    if (fid) return fid;
    if (!recentHoverFID.length || recentHoverAge < 0 || recentHoverAge > 0.35) return nil;
    NSValue *hovered = liveRects[recentHoverFID] ?: initialRects[recentHoverFID];
    return hovered ? folderAround(dropPt, @{recentHoverFID: hovered}, 38, 28) : nil;
}

BOOL sd_popup_should_dismiss_on_mouse_down(NSPoint mousePt,
                                           NSRect popupFrame,
                                           BOOL activeFromDock,
                                           BOOL inDockStrip,
                                           BOOL isRightClick) {
    if (!NSIsEmptyRect(popupFrame) && NSPointInRect(mousePt, popupFrame)) return NO;
    // Keep Dock folder popup open when user left-clicks in Dock strip so they can drag
    // an app from Dock straight into the open popup (plain clicks dismiss on mouseUp).
    if (!isRightClick && activeFromDock && inDockStrip) return NO;
    return YES;
}
