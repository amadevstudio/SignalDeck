#pragma once
#import "folders.h"
#import "folder_rules.h"

BOOL sd_cmd_drag_meets_threshold(CGPoint startCG, CGPoint endCG);
NSString *sd_folder_id_at_point(SDFolderRects *frames, NSPoint appKitPoint);

// One drag whose status item may be recognized before or after the mouse is released. Thread safe.
@interface SDCmdDragState : NSObject
@property(nonatomic, readonly) BOOL active;
@property(nonatomic, readonly) NSUInteger token;
@property(nonatomic, copy) void (^onDrop)(NSString *folderID, NSString *bundleID, NSString *name, NSString *path);
- (NSUInteger)beginAtPoint:(CGPoint)startCG;
- (void)resolveToken:(NSUInteger)token bundleID:(NSString *)bid name:(NSString *)name path:(NSString *)path;
- (void)cancelToken:(NSUInteger)token;
- (BOOL)endAtPoint:(CGPoint)endCG targetFolderID:(NSString *)folderID;
@end

// What a drag needs from the folders feature. SDFoldersCoordinator is the live one.
@protocol SDCmdDragHost <NSObject>
- (SDFolderRects *)statusItemFrames; // empty when no folder is in the menu bar
- (void)highlightFolder:(NSString *)folderID on:(BOOL)on;
- (void)pickedUpBundle:(NSString *)bundleID; // may be dropped soon
- (void)dropItem:(SDFolderItem *)item intoFolder:(NSString *)folderID;
@end

// Reads the menu bar. The call may block, so the drag makes it off the main thread.
@protocol SDStatusItemReader <NSObject>
- (SDFolderItem *)itemAtPoint:(CGPoint)point; // top-left origin, nil for system items
@end

// Follows a status item Command-dragged onto a folder in the menu bar. Main thread only.
@interface SDCmdDrag : NSObject
- (instancetype)initWithHost:(id<SDCmdDragHost>)host reader:(id<SDStatusItemReader>)reader;
- (void)beginAt:(CGPoint)eventPoint;
- (void)moveTo:(NSPoint)point;
- (void)endAt:(NSPoint)point eventPoint:(CGPoint)eventPoint;
- (void)cancel;
@end
