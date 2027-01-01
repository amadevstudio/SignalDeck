#import "folders.h"

static NSString *const kSurfaceNames[] = { @"menubar", @"dock", @"both" };
static NSString *const kStyleNames[] = { @"grid2x2", @"grid3x3", @"stack", @"symbol" };

static SDFolderSurface surfaceFromString(NSString *s) {
    if ([s isEqual:@"dock"]) return SDFolderSurfaceDock;
    if ([s isEqual:@"both"]) return SDFolderSurfaceBoth;
    return SDFolderSurfaceMenuBar;
}

static SDFolderStyle styleFromString(NSString *s) {
    if ([s isEqual:@"grid3x3"]) return SDFolderStyleGrid3x3;
    if ([s isEqual:@"stack"]) return SDFolderStyleStack;
    if ([s isEqual:@"symbol"]) return SDFolderStyleSymbol;
    return SDFolderStyleGrid2x2;
}

static NSString *trimmedName(NSString *raw, NSString *fallback) {
    NSString *clean = [[raw ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
                       stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
    clean = [clean stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (clean.length > 48) clean = [clean substringToIndex:48];
    return clean.length ? clean : fallback;
}

@implementation SDFolderItem
- (instancetype)initWithPath:(NSString *)path bundleID:(NSString *)bundleID name:(NSString *)name {
    if ((self = [super init])) {
        _path = [path ?: @"" copy];
        _bundleID = [bundleID ?: @"" copy];
        _name = trimmedName(name, _path.lastPathComponent.stringByDeletingPathExtension ?: @"Item");
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    (void)zone;
    return [[SDFolderItem alloc] initWithPath:self.path bundleID:self.bundleID name:self.name];
}
- (NSDictionary *)toDictionary {
    return @{ @"path": self.path ?: @"", @"bundleID": self.bundleID ?: @"", @"name": self.name ?: @"" };
}
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:NSDictionary.class]) return nil;
    NSString *path = [dict[@"path"] isKindOfClass:NSString.class] ? dict[@"path"] : @"";
    NSString *bid = [dict[@"bundleID"] isKindOfClass:NSString.class] ? dict[@"bundleID"] : @"";
    NSString *name = [dict[@"name"] isKindOfClass:NSString.class] ? dict[@"name"] : @"";
    if (!path.length && !bid.length) return nil;
    if (path.length && !path.isAbsolutePath) return nil;
    return [[SDFolderItem alloc] initWithPath:path bundleID:bid name:name];
}
@end

@implementation SDFolder
- (instancetype)initWithID:(NSString *)folderID name:(NSString *)name surface:(SDFolderSurface)surface {
    if ((self = [super init])) {
        _folderID = [folderID copy];
        _name = trimmedName(name, @"Folder");
        _surface = (surface >= SDFolderSurfaceMenuBar && surface <= SDFolderSurfaceBoth) ? surface : SDFolderSurfaceMenuBar;
        _style = SDFolderStyleGrid2x2;
        _hideOriginals = NO;
        _useLiveIcons = YES;
        _items = [NSMutableArray new];
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    (void)zone;
    SDFolder *copy = [[SDFolder alloc] initWithID:self.folderID name:self.name surface:self.surface];
    copy.style = self.style;
    copy.hideOriginals = self.hideOriginals;
    copy.useLiveIcons = self.useLiveIcons;
    for (SDFolderItem *item in self.items) [copy.items addObject:[item copy]];
    return copy;
}
- (NSDictionary *)toDictionary {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:self.items.count];
    for (SDFolderItem *item in self.items) [arr addObject:[item toDictionary]];
    NSString *surf = (self.surface >= 0 && self.surface <= 2) ? kSurfaceNames[self.surface] : @"menubar";
    NSString *sty = (self.style >= 0 && self.style <= 3) ? kStyleNames[self.style] : @"grid2x2";
    return @{
        @"id": self.folderID ?: @"",
        @"name": self.name ?: @"Folder",
        @"surface": surf,
        @"style": sty,
        @"hideOriginals": @(self.hideOriginals),
        @"useLiveIcons": @(self.useLiveIcons),
        @"items": arr,
    };
}
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:NSDictionary.class]) return nil;
    NSString *fid = [dict[@"id"] isKindOfClass:NSString.class] ? dict[@"id"] : @"";
    if (![SDFolderStore isValidFolderID:fid]) return nil;
    NSString *name = [dict[@"name"] isKindOfClass:NSString.class] ? dict[@"name"] : @"Folder";
    SDFolderSurface surf = [dict[@"surface"] isKindOfClass:NSString.class] ? surfaceFromString(dict[@"surface"]) : SDFolderSurfaceMenuBar;
    SDFolder *folder = [[SDFolder alloc] initWithID:fid name:name surface:surf];
    if ([dict[@"style"] isKindOfClass:NSString.class]) folder.style = styleFromString(dict[@"style"]);
    folder.hideOriginals = [dict[@"hideOriginals"] boolValue];
    folder.useLiveIcons = dict[@"useLiveIcons"] ? [dict[@"useLiveIcons"] boolValue] : YES;
    if ([dict[@"items"] isKindOfClass:NSArray.class]) {
        for (id raw in dict[@"items"]) {
            SDFolderItem *item = [SDFolderItem fromDictionary:raw];
            if (item) [folder addItem:item];
        }
    }
    return folder;
}
- (BOOL)addItem:(SDFolderItem *)item {
    if (!item || (!item.path.length && !item.bundleID.length)) return NO;
    if (item.path.length && !item.path.isAbsolutePath) return NO;
    for (SDFolderItem *existing in self.items) {
        if (item.path.length && [existing.path isEqual:item.path]) return NO;
        if (!item.path.length && item.bundleID.length && [existing.bundleID isEqual:item.bundleID]) return NO;
    }
    [self.items addObject:item];
    return YES;
}
- (BOOL)removeItemAtPath:(NSString *)key {
    if (!key.length) return NO;
    for (NSUInteger i = 0; i < self.items.count; i++) {
        SDFolderItem *it = self.items[i];
        if ([it.path isEqual:key] || (!it.path.length && [it.bundleID isEqual:key])) {
            [self.items removeObjectAtIndex:i];
            return YES;
        }
    }
    return NO;
}
- (BOOL)moveItemFromIndex:(NSUInteger)from toIndex:(NSUInteger)to {
    if (from >= self.items.count || to >= self.items.count || from == to) return NO;
    SDFolderItem *item = self.items[from];
    [self.items removeObjectAtIndex:from];
    [self.items insertObject:item atIndex:to];
    return YES;
}
@end

@implementation SDFolderStore {
    BOOL _readFailed;
}
+ (NSURL *)defaultFileURL {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    return [[support URLByAppendingPathComponent:@"SignalDeck" isDirectory:YES]
            URLByAppendingPathComponent:@"folders.json"];
}
+ (NSURL *)defaultHelpersDirectory {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    return [[support URLByAppendingPathComponent:@"SignalDeck" isDirectory:YES]
            URLByAppendingPathComponent:@"Folders" isDirectory:YES];
}
+ (BOOL)isValidFolderID:(NSString *)folderID {
    if (![folderID isKindOfClass:NSString.class] || !folderID.length || folderID.length > 64) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"];
    return [folderID rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}
- (instancetype)initWithFileURL:(NSURL *)fileURL {
    if ((self = [super init])) {
        _fileURL = fileURL;
        _folders = [NSMutableArray new];
    }
    return self;
}
- (BOOL)load {
    _readFailed = YES;
    NSError *error = nil;
    NSData *data = [NSData dataWithContentsOfURL:self.fileURL options:0 error:&error];
    if (!data && [error.domain isEqual:NSCocoaErrorDomain] && error.code == NSFileReadNoSuchFileError && !self.folders.count) {
        _readFailed = NO; // First launch
        return YES;
    }
    if (!data) return NO;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![json isKindOfClass:NSDictionary.class] || ![json[@"folders"] isKindOfClass:NSArray.class]) return NO;
    if (json[@"version"] && ![json[@"version"] isEqual:@1]) return NO;
    NSMutableSet *seen = [NSMutableSet new];
    NSMutableArray *loaded = [NSMutableArray new];
    for (id raw in json[@"folders"]) {
        if (![raw isKindOfClass:NSDictionary.class]) return NO;
        for (NSString *flag in @[@"hideOriginals", @"useLiveIcons"])
            if (raw[flag] && ![raw[flag] isKindOfClass:NSNumber.class]) return NO;
        SDFolder *f = [SDFolder fromDictionary:raw];
        if (!f || [seen containsObject:f.folderID] ||
            ![raw[@"items"] isKindOfClass:NSArray.class] || f.items.count != [raw[@"items"] count]) return NO;
        [seen addObject:f.folderID];
        [loaded addObject:f];
    }
    [self.folders setArray:loaded];
    _readFailed = NO;
    return YES;
}
- (BOOL)transferItem:(NSString *)key from:(SDFolder *)src to:(SDFolder *)dst {
    if (!key.length || src==dst || !src || !dst ||
        ![self.folders containsObject:src] || ![self.folders containsObject:dst]) return NO;
    for (NSUInteger i=0; i<src.items.count; i++) {
        SDFolderItem *item=src.items[i];
        if (![(item.path.length ? item.path : item.bundleID) isEqual:key]) continue;
        if (![dst addItem:item]) return NO;
        [src.items removeObjectAtIndex:i];
        if ([self save]) return YES;
        [dst.items removeLastObject];
        [src.items insertObject:item atIndex:i];
        return NO;
    }
    return NO;
}
- (BOOL)save {
    if (_readFailed) return NO;
    NSURL *dir = self.fileURL.URLByDeletingLastPathComponent;
    if (![NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil])
        return NO;
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:self.folders.count];
    for (SDFolder *f in self.folders) [arr addObject:[f toDictionary]];
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{ @"version": @1, @"folders": arr }
                                                   options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                     error:nil];
    if (!data) return NO;
    return [data writeToURL:self.fileURL options:NSDataWritingAtomic error:nil];
}
- (nullable SDFolder *)folderWithID:(NSString *)folderID {
    if (!folderID.length) return nil;
    for (SDFolder *f in self.folders) {
        if ([f.folderID isEqual:folderID]) return f;
    }
    return nil;
}
- (SDFolder *)createFolderNamed:(NSString *)name surface:(SDFolderSurface)surface {
    NSString *fid = [[NSUUID.UUID.UUIDString substringToIndex:12] lowercaseString];
    SDFolder *folder = [[SDFolder alloc] initWithID:fid name:name surface:surface];
    [self.folders addObject:folder];
    return folder;
}
- (BOOL)deleteFolderWithID:(NSString *)folderID {
    SDFolder *f = [self folderWithID:folderID];
    if (!f) return NO;
    [self.folders removeObject:f];
    return YES;
}
- (NSSet<NSString *> *)hiddenMenuBarBundleIDs {
    NSMutableSet *hidden = [NSMutableSet new];
    for (SDFolder *f in self.folders) {
        if (!f.hideOriginals) continue;
        if (f.surface != SDFolderSurfaceMenuBar && f.surface != SDFolderSurfaceBoth) continue;
        for (SDFolderItem *item in f.items) {
            if (item.bundleID.length && ![item.bundleID isEqual:@"local.signaldeck.app"])
                [hidden addObject:item.bundleID];
        }
    }
    return hidden;
}
@end

BOOL sd_folder_holds_app(SDFolder *_Nullable folder, NSString *_Nullable bundleID, NSString *_Nullable path) {
    path = path.stringByStandardizingPath;
    for (SDFolderItem *item in folder.items) {
        if (bundleID.length && [item.bundleID isEqual:bundleID]) return YES;
        if (path.length && item.path.length && [item.path.stringByStandardizingPath isEqual:path]) return YES;
    }
    return NO;
}

NSArray<SDFolderItem *> *sd_folder_visible_menubar_items(NSArray<SDFolderItem *> *items,
                                                         NSSet<NSString *> *runningBundleIDs,
                                                         NSSet<NSString *> *runningAppPaths) {
    if (!items.count) return @[];
    NSMutableArray<SDFolderItem *> *visible = [NSMutableArray arrayWithCapacity:items.count];
    for (SDFolderItem *item in items) {
        if (item.bundleID.length) {
            if ([runningBundleIDs containsObject:item.bundleID]) [visible addObject:item];
            continue;
        }
        if (item.path.length && [item.path.pathExtension.lowercaseString isEqualToString:@"app"]) {
            if ([runningAppPaths containsObject:[item.path stringByStandardizingPath]]) [visible addObject:item];
            continue;
        }
        [visible addObject:item];
    }
    return visible;
}
