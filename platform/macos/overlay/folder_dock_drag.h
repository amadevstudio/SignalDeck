#pragma once
#import "folder_rules.h"

// What a drag needs from the folders feature. SDFoldersCoordinator is the live one.
@protocol SDDockDragHost <NSObject>
- (NSArray<NSString *> *)dockFolderIDs;
- (NSString *)shownFolderID; // nil when no popup is open
- (BOOL)shownFromDock;
- (NSRect)shownPopupFrame;
- (void)openFolder:(NSString *)folderID aboveTile:(NSRect)tile;
- (void)dropApp:(NSString *)path intoFolder:(NSString *)folderID aboveTile:(NSRect)tile;
- (void)dockClickedAt:(NSPoint)point onFolderTile:(BOOL)onFolderTile;
@end

// Reads Dock.app. Every call may block, so the drag makes them off the main thread.
@protocol SDDockReader <NSObject>
- (NSString *)appPathAtPoint:(CGPoint)point; // top-left origin, nil when not an app
- (BOOL)isFolderTile:(NSString *)path;
- (SDFolderRects *)tileFramesForFolders:(NSArray<NSString *> *)folderIDs;
@end

// Follows one press in the Dock: a click, or an app dragged into a folder. Main thread only.
@interface SDDockDrag : NSObject
@property(nonatomic, copy) NSTimeInterval (^clock)(void);
- (instancetype)initWithHost:(id<SDDockDragHost>)host reader:(id<SDDockReader>)reader;
- (void)beginAt:(NSPoint)point dockPoint:(CGPoint)dockPoint;
// Both return NO when no Dock press is being followed.
- (BOOL)moveTo:(NSPoint)point;
- (BOOL)endAt:(NSPoint)point;
- (void)cancel;
// The app being dragged, or dragged within the last 15 seconds.
- (NSString *)recentAppPath;
@end
