#import "menubar_folders.h"
#include <math.h>

BOOL sd_cmd_drag_meets_threshold(CGPoint startCG, CGPoint endCG) {
    return hypot(endCG.x - startCG.x, endCG.y - startCG.y) >= 12.0;
}

NSString *sd_folder_id_at_point(NSDictionary<NSString *, NSValue *> *frames, NSPoint appKitPoint) {
    for (NSString *fid in frames) {
        NSRect frame = NSInsetRect(frames[fid].rectValue, -4, -2);
        if (NSPointInRect(appKitPoint, frame)) return fid;
    }
    return nil;
}

@implementation SDCmdDragState {
    BOOL _active;
    NSUInteger _token;
    CGPoint _startCG;
    BOOL _resolved;
    BOOL _failed;
    NSString *_bundleID;
    NSString *_name;
    NSString *_path;
    NSString *_pendingFolderID;
}
- (BOOL)active { @synchronized(self) { return _active; } }
- (NSUInteger)token { @synchronized(self) { return _token; } }

- (void)resetLocked {
    _active = NO;
    _resolved = NO;
    _failed = NO;
    _bundleID = nil;
    _name = nil;
    _path = nil;
    _pendingFolderID = nil;
}

- (NSUInteger)beginAtPoint:(CGPoint)startCG {
    @synchronized(self) {
        _token++;
        _active = YES;
        _startCG = startCG;
        _resolved = NO;
        _failed = NO;
        _bundleID = nil;
        _name = nil;
        _path = nil;
        _pendingFolderID = nil;
        return _token;
    }
}

- (void)resolveToken:(NSUInteger)token bundleID:(NSString *)bid name:(NSString *)name path:(NSString *)path {
    void (^cb)(NSString *, NSString *, NSString *, NSString *) = nil;
    NSString *pendingFID = nil;
    @synchronized(self) {
        if (token != _token) return;
        if (!bid.length) {
            _failed = YES;
            if (_pendingFolderID.length) [self resetLocked];
            return;
        }
        _resolved = YES;
        _bundleID = [bid copy];
        _name = [name copy];
        _path = [path copy];
        if (_pendingFolderID.length) {
            pendingFID = _pendingFolderID;
            cb = self.onDrop;
            [self resetLocked];
        }
    }
    if (cb && pendingFID.length) cb(pendingFID, bid, name ?: bid, path ?: @"");
}

- (void)cancelToken:(NSUInteger)token {
    @synchronized(self) {
        if (token != _token) return;
        _failed = YES;
        if (_pendingFolderID.length) [self resetLocked];
    }
}

- (BOOL)endAtPoint:(CGPoint)endCG targetFolderID:(NSString *)folderID {
    void (^cb)(NSString *, NSString *, NSString *, NSString *) = nil;
    NSString *bid = nil, *name = nil, *path = nil;
    @synchronized(self) {
        if (!_active) return NO;
        _active = NO;
        if (!sd_cmd_drag_meets_threshold(_startCG, endCG) || !folderID.length || _failed) {
            [self resetLocked];
            return NO;
        }
        if (_resolved && _bundleID.length) {
            bid = _bundleID;
            name = _name ?: bid;
            path = _path ?: @"";
            cb = self.onDrop;
            [self resetLocked];
        } else {
            // AX lookup hasn't finished yet: defer the drop so it still fires on the 1st attempt.
            _pendingFolderID = [folderID copy];
            return YES;
        }
    }
    if (cb && bid.length) cb(folderID, bid, name, path);
    return YES;
}
@end
