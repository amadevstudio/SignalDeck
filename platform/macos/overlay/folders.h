#ifndef SD_FOLDERS_H
#define SD_FOLDERS_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SDFolderSurface) {
    SDFolderSurfaceMenuBar = 0,
    SDFolderSurfaceDock = 1,
    SDFolderSurfaceBoth = 2,
};

typedef NS_ENUM(NSInteger, SDFolderStyle) {
    SDFolderStyleGrid2x2 = 0,
    SDFolderStyleGrid3x3 = 1,
    SDFolderStyleStack = 2,
    SDFolderStyleSymbol = 3,
};

@interface SDFolderItem : NSObject <NSCopying>
@property(nonatomic, copy) NSString *path;
@property(nonatomic, copy) NSString *bundleID;
@property(nonatomic, copy) NSString *name;
- (instancetype)initWithPath:(NSString *)path bundleID:(NSString *)bundleID name:(NSString *)name;
- (NSDictionary *)toDictionary;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface SDFolder : NSObject <NSCopying>
@property(nonatomic, copy) NSString *folderID;
@property(nonatomic, copy) NSString *name;
@property(nonatomic) SDFolderSurface surface;
@property(nonatomic) SDFolderStyle style;
@property(nonatomic) BOOL hideOriginals;
@property(nonatomic) BOOL useLiveIcons;
@property(nonatomic, strong) NSMutableArray<SDFolderItem *> *items;
- (instancetype)initWithID:(NSString *)folderID name:(NSString *)name surface:(SDFolderSurface)surface;
- (NSDictionary *)toDictionary;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
- (BOOL)addItem:(SDFolderItem *)item;
- (BOOL)removeItemAtPath:(NSString *)path;
- (BOOL)moveItemFromIndex:(NSUInteger)from toIndex:(NSUInteger)to;
@end

@interface SDFolderStore : NSObject
@property(nonatomic, readonly, strong) NSURL *fileURL;
@property(nonatomic, readonly, strong) NSMutableArray<SDFolder *> *folders;
+ (NSURL *)defaultFileURL;
+ (NSURL *)defaultHelpersDirectory;
+ (BOOL)isValidFolderID:(NSString *)folderID;
- (instancetype)initWithFileURL:(NSURL *)fileURL;
- (BOOL)load;
- (BOOL)save;
- (BOOL)transferItem:(NSString *)key from:(SDFolder *)source to:(SDFolder *)destination;
- (nullable SDFolder *)folderWithID:(NSString *)folderID;
- (SDFolder *)createFolderNamed:(NSString *)name surface:(SDFolderSurface)surface;
- (BOOL)deleteFolderWithID:(NSString *)folderID;
- (NSSet<NSString *> *)hiddenMenuBarBundleIDs;
@end

// Pure domain filter for menu bar folders: keeps apps currently running (matched by bundleID,
// or by standardized .app path when bundleID is empty) and non-app file/folder items.
// By bundle ID, or by standardized path.
BOOL sd_folder_holds_app(SDFolder *_Nullable folder, NSString *_Nullable bundleID, NSString *_Nullable path);
NSArray<SDFolderItem *> *sd_folder_visible_menubar_items(NSArray<SDFolderItem *> *items,
                                                         NSSet<NSString *> *runningBundleIDs,
                                                         NSSet<NSString *> *runningAppPaths);

NS_ASSUME_NONNULL_END

#endif
