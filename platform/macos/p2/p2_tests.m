#import "p2_modules.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    @autoreleasepool {
        // 1. Shelf add / dedup / remove / clear
        SDShelfStore *shelf = [SDShelfStore new];
        assert(shelf.items.count == 0);
        [shelf addPath:@"/tmp/a.txt"];
        [shelf addPath:@"/tmp/a.txt"];
        [shelf addPath:@"/tmp/b.txt"];
        assert(shelf.items.count == 2);
        [shelf removePath:@"/tmp/a.txt"];
        assert(shelf.items.count == 1);
        [shelf clear];
        assert(shelf.items.count == 0);

        // 2. Lazy TCC gating & clean teardown for Camera Preview and Dock Preview
        SDP2Lifecycle *p2 = [SDP2Lifecycle new];
        assert(!p2.cameraActive && !p2.dockPreviewActive);
        assert(![p2 enableCameraWithPermission:0] && !p2.cameraActive);
        assert(![p2 enableCameraWithPermission:2] && !p2.cameraActive);
        assert([p2 enableCameraWithPermission:1] && p2.cameraActive);
        [p2 stopCamera];
        assert(!p2.cameraActive);

        assert(![p2 enableDockPreviewWithAccessibility:2 screen:1] && !p2.dockPreviewActive);
        assert(![p2 enableDockPreviewWithAccessibility:1 screen:2] && !p2.dockPreviewActive);
        assert([p2 enableDockPreviewWithAccessibility:1 screen:1] && p2.dockPreviewActive);
        [p2 stopDockPreview];
        assert(!p2.dockPreviewActive);

        puts("p2_tests: ok");
    }
    return 0;
}
