#pragma once
#import <Foundation/Foundation.h>

// Pure rules of the folder popup and Dock drags: geometry in, decision out.
// No windows, Accessibility, files or clock.

typedef NSDictionary<NSString *, NSValue *> SDFolderRects; // folder ID -> screen frame

typedef struct {
    NSUInteger page, pageCount;
    NSUInteger first, count; // entries on this page
    NSUInteger cols, rows;
    CGFloat cellW, cellH, pad, headerH, footerH;
    NSSize size;
} SDFolderPopupLayout;

// `compact` is the denser grid of live menu bar icons. An out-of-range page is clamped.
SDFolderPopupLayout sd_folder_popup_layout(NSUInteger entries, NSUInteger page, BOOL compact);
NSRect sd_folder_popup_cell_frame(SDFolderPopupLayout layout, NSUInteger index);
NSPoint sd_folder_popup_clamp(NSPoint origin, NSSize size, NSRect visibleFrame);

// Folder that receives an app dropped at `dropPt`: the open popup, a live tile, a tile where
// it was before the Dock slid it away, or the tile hovered a moment ago. Nil when none does.
NSString *sd_dock_folder_drop_target(NSPoint dropPt,
                                     SDFolderRects *liveRects,
                                     SDFolderRects *initialRects,
                                     NSString *activePopupFolderID,
                                     NSRect activePopupFrame,
                                     NSString *recentHoverFID,
                                     NSTimeInterval recentHoverAge);

BOOL sd_popup_should_dismiss_on_mouse_down(NSPoint mousePt,
                                           NSRect popupFrame,
                                           BOOL activeFromDock,
                                           BOOL inDockStrip,
                                           BOOL isRightClick);
