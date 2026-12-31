#import "folder_rules.h"
#include <assert.h>

static void grid(NSUInteger entries, NSUInteger cols, NSUInteger rows, NSUInteger pages) {
    SDFolderPopupLayout l = sd_folder_popup_layout(entries, 0, NO);
    if (l.cols != cols || l.rows != rows || l.pageCount != pages)
        NSLog(@"%lu entries: %lux%lu on %lu pages", entries, l.cols, l.rows, l.pageCount);
    assert(l.cols == cols && l.rows == rows && l.pageCount == pages);
}

static void layoutChecks(void) {
    grid(0, 3, 1, 1);
    grid(1, 2, 1, 1);
    grid(3, 3, 1, 1);
    grid(4, 4, 1, 1);
    grid(5, 3, 2, 1); // 3+2, never an orphan 4+1
    grid(6, 3, 2, 1);
    grid(7, 4, 2, 1);
    grid(12, 4, 3, 1);
    grid(13, 4, 3, 2);

    SDFolderPopupLayout last = sd_folder_popup_layout(13, 9, NO);
    assert(last.page == 1 && last.first == 12 && last.count == 1 && last.cols == 4 && last.rows == 1);

    SDFolderPopupLayout normal = sd_folder_popup_layout(5, 0, NO), compact = sd_folder_popup_layout(5, 0, YES);
    assert(NSEqualSizes(normal.size, NSMakeSize(16 * 2 + 3 * 94, 40 + 2 * 94 + 14)));
    assert(NSEqualSizes(compact.size, NSMakeSize(10 * 2 + 3 * 86, 32 + 2 * 58 + 8)));
    assert(sd_folder_popup_layout(13, 0, YES).footerH == 26); // room for page dots

    // Rows go top to bottom. A short last row is centred.
    NSRect a = sd_folder_popup_cell_frame(normal, 0), d = sd_folder_popup_cell_frame(normal, 3), e = sd_folder_popup_cell_frame(normal, 4);
    assert(NSMinX(a) == 16 && NSMinY(a) == normal.size.height - 40 - 94);
    assert(NSMaxY(d) == NSMinY(a));
    assert(NSMinX(d) - 0 == normal.size.width - NSMaxX(e));

    NSRect visible = NSMakeRect(0, 80, 1000, 700);
    NSSize size = NSMakeSize(300, 200);
    assert(NSEqualPoints(sd_folder_popup_clamp(NSMakePoint(400, 300), size, visible), NSMakePoint(400, 300)));
    assert(NSEqualPoints(sd_folder_popup_clamp(NSMakePoint(-50, 0), size, visible), NSMakePoint(8, 86)));
    assert(NSEqualPoints(sd_folder_popup_clamp(NSMakePoint(990, 900), size, visible), NSMakePoint(692, 572)));
}

static void dropChecks(void) {
    SDFolderRects *tile = @{ @"ai": [NSValue valueWithRect:NSMakeRect(400, 8, 54, 54)] };
    SDFolderRects *slid = @{ @"ai": [NSValue valueWithRect:NSMakeRect(460, 8, 54, 54)] };
    NSRect popup = NSMakeRect(300, 80, 260, 200);
    NSString *(^target)(NSPoint, SDFolderRects *, SDFolderRects *, NSString *, NSString *, NSTimeInterval) =
        ^(NSPoint pt, SDFolderRects *live, SDFolderRects *initial, NSString *open, NSString *hover, NSTimeInterval age) {
            return sd_dock_folder_drop_target(pt, live, initial, open, open ? popup : NSZeroRect, hover, age);
        };
    assert([target(NSMakePoint(425, 30), tile, nil, nil, nil, 0) isEqual:@"ai"]);
    assert([target(NSMakePoint(425, 160), tile, nil, @"ai", nil, 0) isEqual:@"ai"]);
    assert(!target(NSMakePoint(100, 500), tile, nil, @"ai", nil, 0));
    // The Dock slides a tile away from the cursor, so the place it left still counts.
    assert([target(NSMakePoint(425, 30), slid, tile, nil, nil, 0) isEqual:@"ai"]);
    assert(!target(NSMakePoint(340, 30), slid, tile, nil, nil, 0));
    // So does a tile hovered a moment ago, but only nearby.
    assert([target(NSMakePoint(478, 30), tile, nil, nil, @"ai", 0.15) isEqual:@"ai"]);
    assert(!target(NSMakePoint(478, 30), tile, nil, nil, @"ai", 0.60));
    assert(!target(NSMakePoint(900, 500), tile, nil, nil, @"ai", 0.10));
}

static void dismissChecks(void) {
    NSRect popup = NSMakeRect(100, 100, 200, 200);
    NSPoint inside = NSMakePoint(150, 150), dock = NSMakePoint(420, 24), desktop = NSMakePoint(800, 500);
    assert(!sd_popup_should_dismiss_on_mouse_down(inside, popup, YES, NO, NO));
    assert(!sd_popup_should_dismiss_on_mouse_down(inside, popup, YES, NO, YES));
    // A left press in the Dock may start a drag into the open popup.
    assert(!sd_popup_should_dismiss_on_mouse_down(dock, popup, YES, YES, NO));
    assert(sd_popup_should_dismiss_on_mouse_down(dock, popup, YES, YES, YES));
    assert(sd_popup_should_dismiss_on_mouse_down(dock, popup, NO, YES, NO));
    assert(sd_popup_should_dismiss_on_mouse_down(desktop, popup, YES, NO, NO));
}

int main(void) {
    @autoreleasepool {
        layoutChecks();
        dropChecks();
        dismissChecks();
        puts("folder_rules_tests: ok");
    }
}
