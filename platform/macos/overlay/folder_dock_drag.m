#import "folder_dock_drag.h"
#include "../log.h"

static const CGFloat kDragThreshold = 12.0;
static const NSTimeInterval kFrameRefresh = 0.20, kSpringDelay = 0.25, kRecentApp = 15.0;

@implementation SDDockDrag {
    __weak id<SDDockDragHost> _host;
    id<SDDockReader> _reader;
    NSUInteger _token; // one per press, so late answers of an earlier press are dropped
    BOOL _active, _moved, _onFolderTile, _lookupDone, _waitingForLookup;
    NSPoint _start, _dropPoint;
    NSString *_path, *_lastPath, *_hoverID;
    NSTimeInterval _lastPathAt, _hoverAt, _framesAt;
    SDFolderRects *_initialFrames, *_frames;
    dispatch_block_t _spring;
}

- (instancetype)initWithHost:(id<SDDockDragHost>)host reader:(id<SDDockReader>)reader {
    if ((self = [super init])) {
        _host = host;
        _reader = reader;
        _clock = ^{ return NSProcessInfo.processInfo.systemUptime; };
    }
    return self;
}

- (void)read:(void (^)(id<SDDockReader> reader))work then:(void (^)(void))done {
    id<SDDockReader> reader = _reader;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        work(reader);
        dispatch_async(dispatch_get_main_queue(), done);
    });
}

- (void)beginAt:(NSPoint)point dockPoint:(CGPoint)dockPoint {
    NSArray<NSString *> *folderIDs = [_host dockFolderIDs];
    if (!folderIDs.count) return;
    [self cancel];
    NSUInteger token = _token;
    _active = YES;
    _start = point;
    __weak typeof(self) weakSelf = self;
    __block NSString *path;
    __block BOOL onFolderTile = NO;
    __block SDFolderRects *frames;
    [self read:^(id<SDDockReader> reader) {
        // Tile frames first: the Dock starts sliding tiles as soon as the drag moves.
        frames = [reader tileFramesForFolders:folderIDs];
        path = [reader appPathAtPoint:dockPoint];
        onFolderTile = path.length && [reader isFolderTile:path];
    } then:^{
        [weakSelf foundPath:path onFolderTile:onFolderTile frames:frames token:token];
    }];
}

- (void)foundPath:(NSString *)path onFolderTile:(BOOL)onFolderTile frames:(SDFolderRects *)frames token:(NSUInteger)token {
    if (token != _token) return;
    _initialFrames = frames;
    if (!_frames.count) _frames = frames;
    _path = path;
    _onFolderTile = onFolderTile;
    _lookupDone = YES;
    if (path.length && !onFolderTile) {
        _lastPath = path;
        _lastPathAt = _clock();
    }
    if (!_waitingForLookup) return;
    _waitingForLookup = NO;
    [self dropAt:_dropPoint];
}

- (BOOL)moveTo:(NSPoint)point {
    if (!_active) return NO;
    NSTimeInterval now = _clock();
    if (!_moved && hypot(point.x - _start.x, point.y - _start.y) >= kDragThreshold) {
        _moved = YES;
        [self refreshFrames];
    } else if (_moved && now - _framesAt >= kFrameRefresh) {
        [self refreshFrames];
    }
    if (!_moved || _onFolderTile || !(_frames.count || _initialFrames.count)) return YES;

    NSString *hovered = sd_dock_folder_drop_target(point, _frames, _initialFrames, nil, NSZeroRect, nil, 0);
    if (hovered) {
        BOOL switched = ![_hoverID isEqual:hovered];
        _hoverID = hovered;
        _hoverAt = now;
        if ((switched || !_spring) && ![[_host shownFolderID] isEqual:hovered]) [self springOpen:hovered];
    } else if (![_host shownFolderID] || !NSPointInRect(point, [_host shownPopupFrame])) {
        [self cancelSpring];
    }
    return YES;
}

- (BOOL)endAt:(NSPoint)point {
    if (!_active) return NO;
    [self cancelSpring];
    _active = NO;
    sd_logf("dock-drag", "end moved=%d folder=%d done=%d path=%s hover=%s pt=(%.0f,%.0f)", _moved, _onFolderTile,
            _lookupDone, _path.UTF8String ?: "", _hoverID.UTF8String ?: "", point.x, point.y);
    if (!_moved) {
        [_host dockClickedAt:point onFolderTile:_onFolderTile];
    } else if (_lookupDone) {
        [self dropAt:point];
    } else {
        _waitingForLookup = YES;
        _dropPoint = point;
    }
    return YES;
}

- (void)cancel {
    [self cancelSpring];
    _token++;
    _active = _moved = _onFolderTile = _lookupDone = _waitingForLookup = NO;
    _path = _hoverID = nil;
    _initialFrames = _frames = nil;
    _framesAt = _hoverAt = 0;
}

- (NSString *)recentAppPath {
    if (!_active && _clock() - _lastPathAt > kRecentApp) return nil;
    return _path.length ? _path : _lastPath;
}

- (void)refreshFrames {
    _framesAt = _clock();
    NSArray<NSString *> *folderIDs = [_host dockFolderIDs];
    if (!folderIDs.count) return;
    NSUInteger token = _token;
    __weak typeof(self) weakSelf = self;
    __block SDFolderRects *frames;
    [self read:^(id<SDDockReader> reader) { frames = [reader tileFramesForFolders:folderIDs]; } then:^{
        SDDockDrag *drag = weakSelf;
        if (drag && drag->_active && drag->_token == token) drag->_frames = frames;
    }];
}

- (void)dropAt:(NSPoint)point {
    NSString *path = _path, *hoverID = _hoverID;
    NSArray<NSString *> *folderIDs = [_host dockFolderIDs];
    if (!path.length || _onFolderTile || !folderIDs.count) return;
    NSTimeInterval hoverAge = hoverID ? _clock() - _hoverAt : INFINITY;
    SDFolderRects *initial = _initialFrames;
    NSMutableDictionary<NSString *, NSValue *> *frames = [NSMutableDictionary new];
    for (NSString *fid in folderIDs) frames[fid] = _frames[fid];
    __weak id<SDDockDragHost> weakHost = _host;
    [self read:^(id<SDDockReader> reader) {
        [frames addEntriesFromDictionary:[reader tileFramesForFolders:folderIDs]];
    } then:^{
        id<SDDockDragHost> host = weakHost;
        NSString *open = [host shownFromDock] ? [host shownFolderID] : nil;
        NSString *target = sd_dock_folder_drop_target(point, frames, initial, open, open ? [host shownPopupFrame] : NSZeroRect, hoverID, hoverAge);
        sd_logf("dock-drag", "drop path=%s pt=(%.0f,%.0f) frames=%lu open=%s target=%s hover=%s age=%.2f", path.UTF8String, point.x, point.y,
                (unsigned long)frames.count, open.UTF8String ?: "", target.UTF8String ?: "", hoverID.UTF8String ?: "", hoverAge);
        if (target) [host dropApp:path intoFolder:target aboveTile:(frames[target] ?: initial[target]).rectValue];
    }];
}

// Holding an app over a closed folder opens it.
- (void)springOpen:(NSString *)folderID {
    [self cancelSpring];
    __weak typeof(self) weakSelf = self;
    _spring = dispatch_block_create(0, ^{ [weakSelf springFired:folderID]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSpringDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), _spring);
}

- (void)springFired:(NSString *)folderID {
    _spring = nil;
    if (!_active || _onFolderTile || ![_hoverID isEqual:folderID]) return;
    [_host openFolder:folderID aboveTile:(_frames[folderID] ?: _initialFrames[folderID]).rectValue];
}

- (void)cancelSpring {
    if (_spring) dispatch_block_cancel(_spring);
    _spring = nil;
}
@end
