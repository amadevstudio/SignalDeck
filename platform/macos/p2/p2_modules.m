#import "p2_modules.h"

@implementation SDShelfStore {
    NSMutableArray<NSString *> *_paths;
}

- (instancetype)init {
    self = [super init];
    if (self) _paths = [NSMutableArray new];
    return self;
}

- (NSArray<NSString *> *)items {
    return [_paths copy];
}

- (void)addPath:(NSString *)path {
    if (!path.length || [_paths containsObject:path]) return;
    [_paths addObject:path];
}

- (void)removePath:(NSString *)path {
    [_paths removeObject:path];
}

- (void)clear {
    [_paths removeAllObjects];
}

@end

@implementation SDP2Lifecycle

- (BOOL)enableCameraWithPermission:(int32_t)permStatus {
    if (permStatus != 1) {
        _cameraActive = NO;
        return NO;
    }
    _cameraActive = YES;
    return YES;
}

- (void)stopCamera {
    _cameraActive = NO;
}

- (BOOL)enableDockPreviewWithAccessibility:(int32_t)axStatus screen:(int32_t)screenStatus {
    if (axStatus != 1 || screenStatus != 1) {
        _dockPreviewActive = NO;
        return NO;
    }
    _dockPreviewActive = YES;
    return YES;
}

- (void)stopDockPreview {
    _dockPreviewActive = NO;
}

@end
