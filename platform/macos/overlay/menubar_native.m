#import "menubar_folders.h"
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

static NSString *const kSDNativeBookmarkKey = @"SDNativeMenuBarBookmark";
static NSString *const kSDNativeEnabledKey = @"SDMenuBarNativeHiding";
static NSString *const kSDControlCenterDomain = @"group.com.apple.controlcenter";
static NSString *const kSDTrackedAppsKey = @"trackedApplications";

typedef CFPropertyListRef (*SDCFPrefsCopyFn)(CFStringRef, CFStringRef, CFStringRef, CFStringRef, CFStringRef);
typedef void (*SDCFPrefsSetFn)(CFStringRef, CFPropertyListRef, CFStringRef, CFStringRef, CFStringRef, CFStringRef);
typedef Boolean (*SDCFPrefsSyncFn)(CFStringRef, CFStringRef, CFStringRef, CFStringRef);

typedef struct {
    BOOL checked;
    BOOL available;
    SDCFPrefsCopyFn copyFn;
    SDCFPrefsSetFn setFn;
    SDCFPrefsSyncFn syncFn;
} SDCFPrefsAPI;

static SDCFPrefsAPI *cf_prefs_api(void) {
    static SDCFPrefsAPI api;
    if (api.checked) return &api;
    api.checked = YES;
    void *h = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_NOW);
    if (!h) return &api;
    api.copyFn = (SDCFPrefsCopyFn)dlsym(h, "_CFPreferencesCopyValueWithContainer");
    api.setFn = (SDCFPrefsSetFn)dlsym(h, "_CFPreferencesSetValueWithContainer");
    api.syncFn = (SDCFPrefsSyncFn)dlsym(h, "_CFPreferencesSynchronizeWithContainer");
    api.available = (api.copyFn && api.setFn && api.syncFn);
    return &api;
}

static NSError *nativeError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:@"local.signaldeck.nativehider"
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"Unknown error" }];
}

static NSString *extractBundleID(id keyObj, BOOL *outMalformed) {
    if (![keyObj isKindOfClass:NSDictionary.class]) {
        if (outMalformed) *outMalformed = YES;
        return nil;
    }
    NSDictionary *keyDict = (NSDictionary *)keyObj;
    id bundle = keyDict[@"bundle"];
    if (!bundle) return nil;
    if (keyDict.count != 1 || ![bundle isKindOfClass:NSDictionary.class]) {
        if (outMalformed) *outMalformed = YES;
        return nil;
    }
    id raw = ((NSDictionary *)bundle)[@"_0"];
    if (![raw isKindOfClass:NSString.class]) {
        if (outMalformed) *outMalformed = YES;
        return nil;
    }
    NSString *bid = (NSString *)raw;
    return bid.length ? bid : nil;
}

static NSArray<NSDictionary *> *parseTrackedRecords(NSData *data, NSArray **outElements, NSError **outError) {
    if (!data.length) {
        if (outError) *outError = nativeError(1, @"Empty trackedApplications preference data.");
        return nil;
    }
    id plist = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil];
    if (![plist isKindOfClass:NSArray.class] || (((NSArray *)plist).count % 2) != 0) {
        if (outError) *outError = nativeError(2, @"Unsupported trackedApplications preference format.");
        return nil;
    }
    NSArray *elements = (NSArray *)plist;
    NSMutableArray<NSDictionary *> *records = [NSMutableArray array];
    NSMutableSet<NSString *> *owners = [NSMutableSet set];
    for (NSUInteger i = 0; i < elements.count; i += 2) {
        BOOL bad = NO;
        NSString *bid = extractBundleID(elements[i], &bad);
        if (bad) {
            if (outError) *outError = nativeError(3, @"Malformed trackedApplications key record.");
            return nil;
        }
        if (!bid) continue;
        if ([owners containsObject:bid]) {
            if (outError) *outError = nativeError(4, @"Duplicate owner in trackedApplications.");
            return nil;
        }
        [owners addObject:bid];

        id valObj = elements[i + 1];
        if (![valObj isKindOfClass:NSDictionary.class]) {
            if (outError) *outError = nativeError(3, @"Malformed trackedApplications value record.");
            return nil;
        }
        NSDictionary *val = (NSDictionary *)valObj;
        id allowedObj = val[@"isAllowed"];
        if (!allowedObj || CFGetTypeID((__bridge CFTypeRef)allowedObj) != CFBooleanGetTypeID()) {
            if (outError) *outError = nativeError(3, @"Malformed isAllowed flag in trackedApplications.");
            return nil;
        }
        if (val[@"location"]) {
            BOOL locBad = NO;
            NSString *locID = extractBundleID(val[@"location"], &locBad);
            if (locBad || ![locID isEqualToString:bid]) {
                if (outError) *outError = nativeError(3, @"Mismatched location owner in trackedApplications.");
                return nil;
            }
        }
        NSMutableSet<NSString *> *menuBundles = [NSMutableSet set];
        id menuLocs = val[@"menuItemLocations"];
        if (menuLocs) {
            if (![menuLocs isKindOfClass:NSArray.class]) {
                if (outError) *outError = nativeError(3, @"Malformed menuItemLocations in trackedApplications.");
                return nil;
            }
            for (id loc in (NSArray *)menuLocs) {
                BOOL mBad = NO;
                NSString *mBid = extractBundleID(loc, &mBad);
                if (mBad) {
                    if (outError) *outError = nativeError(3, @"Malformed menuItemLocation entry.");
                    return nil;
                }
                if (!mBid) continue;
                if ([menuBundles containsObject:mBid]) {
                    if (outError) *outError = nativeError(5, @"Ambiguous menuItemLocation owner.");
                    return nil;
                }
                [menuBundles addObject:mBid];
            }
        }
        [records addObject:@{
            @"bundleID": bid,
            @"allowed": @([(NSNumber *)allowedObj boolValue]),
            @"valueIndex": @(i + 1),
            @"menuBundles": menuBundles,
        }];
    }
    if (outElements) *outElements = elements;
    return records;
}

NSDictionary<NSString *, NSNumber *> *sd_tracked_apps_states(NSData *plistData, NSError **outError) {
    NSArray<NSDictionary *> *records = parseTrackedRecords(plistData, NULL, outError);
    if (!records) return nil;
    NSMutableDictionary<NSString *, NSNumber *> *states = [NSMutableDictionary dictionaryWithCapacity:records.count];
    for (NSDictionary *r in records) {
        states[r[@"bundleID"]] = r[@"allowed"];
    }
    return states;
}

NSString *sd_tracked_apps_owner(NSData *plistData, NSString *bundleID, NSError **outError) {
    if (!bundleID.length) return nil;
    NSArray<NSDictionary *> *records = parseTrackedRecords(plistData, NULL, outError);
    if (!records) return nil;
    NSString *match = nil;
    for (NSDictionary *r in records) {
        NSString *owner = r[@"bundleID"];
        NSSet<NSString *> *menus = r[@"menuBundles"];
        if ([owner isEqualToString:bundleID] || [menus containsObject:bundleID]) {
            if (match) {
                if (outError) *outError = nativeError(5, @"Bundle ID maps to multiple tracked owners.");
                return nil;
            }
            match = owner;
        }
    }
    return match;
}

NSData *sd_tracked_apps_setting_allowed(NSData *plistData,
                                        NSDictionary<NSString *, NSNumber *> *changes,
                                        NSError **outError) {
    if (!changes.count) return plistData;
    NSArray *elements = nil;
    NSArray<NSDictionary *> *records = parseTrackedRecords(plistData, &elements, outError);
    if (!records) return nil;
    NSMutableSet<NSString *> *owners = [NSMutableSet setWithCapacity:records.count];
    for (NSDictionary *r in records) [owners addObject:r[@"bundleID"]];
    for (NSString *key in changes) {
        if (![owners containsObject:key]) {
            if (outError) *outError = nativeError(6, [NSString stringWithFormat:@"Application %@ is not tracked by macOS.", key]);
            return nil;
        }
    }
    NSMutableArray *updated = [elements mutableCopy];
    BOOL changed = NO;
    for (NSDictionary *r in records) {
        NSString *owner = r[@"bundleID"];
        NSNumber *wantNum = changes[owner];
        if (!wantNum) continue;
        BOOL want = wantNum.boolValue;
        BOOL cur = [r[@"allowed"] boolValue];
        if (want == cur) continue;
        NSUInteger idx = [r[@"valueIndex"] unsignedIntegerValue];
        NSMutableDictionary *val = [(NSDictionary *)elements[idx] mutableCopy];
        val[@"isAllowed"] = (__bridge id)(want ? kCFBooleanTrue : kCFBooleanFalse);
        updated[idx] = val;
        changed = YES;
    }
    if (!changed) return plistData;
    return [NSPropertyListSerialization dataWithPropertyList:updated
                                                      format:NSPropertyListBinaryFormat_v1_0
                                                     options:0
                                                       error:outError];
}

NSURL *sd_native_journal_default_url(void) {
    return [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/SignalDeck/native-visibility.json"]];
}

NSSet<NSString *> *sd_native_journal_load(NSURL *url, NSError **outError) {
    NSError *readErr = nil;
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:&readErr];
    if (!data) {
        if ([readErr.domain isEqual:NSCocoaErrorDomain] && readErr.code == NSFileReadNoSuchFileError) {
            return [NSSet set];
        }
        if (outError) *outError = readErr;
        return nil;
    }
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:outError];
    if (![obj isKindOfClass:NSDictionary.class]) {
        if (outError && !*outError) *outError = nativeError(7, @"Malformed visibility journal.");
        return nil;
    }
    NSDictionary *dict = (NSDictionary *)obj;
    if ([dict[@"version"] integerValue] != 1 || ![dict[@"bundleIDs"] isKindOfClass:NSArray.class]) {
        if (outError) *outError = nativeError(8, @"Unsupported visibility journal version.");
        return nil;
    }
    NSMutableSet<NSString *> *ids = [NSMutableSet set];
    for (id item in (NSArray *)dict[@"bundleIDs"]) {
        if ([item isKindOfClass:NSString.class] && ((NSString *)item).length) {
            [ids addObject:item];
        }
    }
    return ids;
}

BOOL sd_native_journal_save(NSURL *url, NSSet<NSString *> *bundleIDs, NSError **outError) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *dir = url.URLByDeletingLastPathComponent;
    if (![fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:outError]) {
        return NO;
    }
    [fm setAttributes:@{ NSFilePosixPermissions: @0700 } ofItemAtPath:dir.path error:nil];
    NSArray<NSString *> *sorted = [bundleIDs.allObjects sortedArrayUsingSelector:@selector(compare:)];
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{ @"version": @1, @"bundleIDs": sorted }
                                                   options:NSJSONWritingSortedKeys
                                                     error:outError];
    if (!data) return NO;
    if (![data writeToURL:url options:NSDataWritingAtomic error:outError]) return NO;
    [fm setAttributes:@{ NSFilePosixPermissions: @0600 } ofItemAtPath:url.path error:nil];
    int fd = open(url.path.fileSystemRepresentation, O_RDONLY);
    if (fd >= 0) { fsync(fd); close(fd); }
    int dfd = open(dir.path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY);
    if (dfd >= 0) { fsync(dfd); close(dfd); }
    return YES;
}

NSURL *sd_native_prefs_container_url(void) {
    return [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Group Containers/group.com.apple.controlcenter"]];
}

static NSURL *g_accessedContainerURL = nil;

static void ensure_bookmark_started(void) {
    if (g_accessedContainerURL) return;
    NSData *data = [NSUserDefaults.standardUserDefaults dataForKey:kSDNativeBookmarkKey];
    if (!data) return;
    BOOL stale = NO;
    NSURL *url = [NSURL URLByResolvingBookmarkData:data
                                           options:NSURLBookmarkResolutionWithSecurityScope
                                     relativeToURL:nil
                               bookmarkDataIsStale:&stale
                                             error:nil];
    if (!url) return;
    if (![url.URLByStandardizingPath.path isEqualToString:sd_native_prefs_container_url().URLByStandardizingPath.path]) return;
    if ([url startAccessingSecurityScopedResource]) {
        g_accessedContainerURL = url;
        if (stale) {
            NSData *fresh = [url bookmarkDataWithOptions:NSURLBookmarkCreationWithSecurityScope
                          includingResourceValuesForKeys:nil
                                           relativeToURL:nil
                                                   error:nil];
            if (fresh) [NSUserDefaults.standardUserDefaults setObject:fresh forKey:kSDNativeBookmarkKey];
        }
    }
}

static NSData *read_tracked_data(NSError **outError) {
    ensure_bookmark_started();
    SDCFPrefsAPI *api = cf_prefs_api();
    if (!api->available) {
        if (outError) *outError = nativeError(10, @"Container preference APIs unavailable on this macOS build.");
        return nil;
    }
    NSString *containerPath = sd_native_prefs_container_url().path;
    if (!containerPath.length) {
        if (outError) *outError = nativeError(11, @"Control Center container path unavailable.");
        return nil;
    }
    CFStringRef container = (__bridge CFStringRef)containerPath;
    if (!api->syncFn((__bridge CFStringRef)kSDControlCenterDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, container)) {
        if (outError) *outError = nativeError(11, @"Could not synchronize Control Center preferences.");
        return nil;
    }
    CFPropertyListRef val = api->copyFn((__bridge CFStringRef)kSDTrackedAppsKey,
                                        (__bridge CFStringRef)kSDControlCenterDomain,
                                        kCFPreferencesCurrentUser,
                                        kCFPreferencesAnyHost,
                                        container);
    if (!val) {
        if (outError) *outError = nativeError(12, @"Menu Bar settings access required.");
        return nil;
    }
    if (CFGetTypeID(val) != CFDataGetTypeID()) {
        CFRelease(val);
        if (outError) *outError = nativeError(13, @"trackedApplications preference is not binary data.");
        return nil;
    }
    return (__bridge_transfer NSData *)val;
}

static BOOL write_tracked_data(NSData *data, NSError **outError) {
    ensure_bookmark_started();
    SDCFPrefsAPI *api = cf_prefs_api();
    if (!api->available) {
        if (outError) *outError = nativeError(10, @"Container preference APIs unavailable on this macOS build.");
        return NO;
    }
    NSString *containerPath = sd_native_prefs_container_url().path;
    if (!containerPath.length) {
        if (outError) *outError = nativeError(14, @"Control Center container path unavailable.");
        return NO;
    }
    CFStringRef container = (__bridge CFStringRef)containerPath;
    api->setFn((__bridge CFStringRef)kSDTrackedAppsKey,
               (__bridge CFDataRef)data,
               (__bridge CFStringRef)kSDControlCenterDomain,
               kCFPreferencesCurrentUser,
               kCFPreferencesAnyHost,
               container);
    if (!api->syncFn((__bridge CFStringRef)kSDControlCenterDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, container)) {
        if (outError) *outError = nativeError(14, @"Could not persist Control Center preferences.");
        return NO;
    }
    return YES;
}

BOOL sd_native_prefs_has_access(void) {
    ensure_bookmark_started();
    if (!g_accessedContainerURL) return NO;
    NSData *data = read_tracked_data(NULL);
    return data && sd_tracked_apps_states(data, NULL) != nil;
}

BOOL sd_native_prefs_request_access(NSError **outError) {
    NSURL *target = sd_native_prefs_container_url();
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.title = @"Allow Access to Menu Bar Settings";
    panel.message = @"Select only the group.com.apple.controlcenter folder. Full Disk Access is not required.";
    panel.prompt = @"Allow Access";
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.allowsMultipleSelection = NO;
    panel.canCreateDirectories = NO;
    panel.directoryURL = target.URLByDeletingLastPathComponent;
    panel.nameFieldStringValue = target.lastPathComponent;
    if ([panel runModal] != NSModalResponseOK || !panel.URL) return NO;
    if (![panel.URL.URLByStandardizingPath.path isEqualToString:target.URLByStandardizingPath.path]) {
        if (outError) *outError = nativeError(15, @"Please select the group.com.apple.controlcenter folder.");
        return NO;
    }
    NSData *bookmark = [panel.URL bookmarkDataWithOptions:NSURLBookmarkCreationWithSecurityScope
                           includingResourceValuesForKeys:nil
                                            relativeToURL:nil
                                                    error:outError];
    if (!bookmark) return NO;
    if (g_accessedContainerURL) [g_accessedContainerURL stopAccessingSecurityScopedResource];
    g_accessedContainerURL = [panel.URL startAccessingSecurityScopedResource] ? panel.URL : nil;
    [NSUserDefaults.standardUserDefaults setObject:bookmark forKey:kSDNativeBookmarkKey];
    return sd_native_prefs_has_access();
}

static NSString *g_lastNativeError = nil;

NSString *sd_native_hider_last_error(void) { return g_lastNativeError; }

BOOL sd_native_hider_enabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:kSDNativeEnabledKey];
}

void sd_native_hider_set_enabled(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kSDNativeEnabledKey];
}

BOOL sd_native_hider_apply(NSSet<NSString *> *hiddenBundleIDs,
                           NSSet<NSString *> *visibleBundleIDs,
                           NSError **outError) {
    NSError *err = nil;
    NSData *data = read_tracked_data(&err);
    if (!data) { g_lastNativeError = err.localizedDescription; if (outError) *outError = err; return NO; }
    NSDictionary<NSString *, NSNumber *> *states = sd_tracked_apps_states(data, &err);
    if (!states) { g_lastNativeError = err.localizedDescription; if (outError) *outError = err; return NO; }

    NSMutableSet<NSString *> *desiredOwners = [NSMutableSet set];
    for (NSString *bid in hiddenBundleIDs) {
        if (!bid.length) continue;
        NSString *owner = sd_tracked_apps_owner(data, bid, &err);
        if (err) { g_lastNativeError = err.localizedDescription; if (outError) *outError = err; return NO; }
        if (owner) [desiredOwners addObject:owner];
    }
    NSMutableSet<NSString *> *protectedOwners = [NSMutableSet set];
    for (NSString *bid in visibleBundleIDs) {
        if (!bid.length) continue;
        NSString *owner = sd_tracked_apps_owner(data, bid, &err);
        if (err) { g_lastNativeError = err.localizedDescription; if (outError) *outError = err; return NO; }
        if (owner) [protectedOwners addObject:owner];
    }
    if ([desiredOwners intersectsSet:protectedOwners]) {
        err = nativeError(16, @"A hidden icon shares its macOS Menu Bar switch with a visible icon.");
        g_lastNativeError = err.localizedDescription;
        if (outError) *outError = err;
        return NO;
    }

    NSURL *jURL = sd_native_journal_default_url();
    NSSet<NSString *> *owned = sd_native_journal_load(jURL, &err);
    if (!owned) { g_lastNativeError = err.localizedDescription; if (outError) *outError = err; return NO; }

    NSMutableSet<NSString *> *newOwnership = [NSMutableSet set];
    for (NSString *o in desiredOwners) {
        if ([states[o] boolValue]) [newOwnership addObject:o];
    }
    NSMutableSet<NSString *> *nextOwnership = [newOwnership mutableCopy];
    NSMutableSet<NSString *> *keptOwned = [owned mutableCopy];
    [keptOwned intersectSet:desiredOwners];
    [nextOwnership unionSet:keptOwned];

    NSMutableDictionary<NSString *, NSNumber *> *changes = [NSMutableDictionary dictionary];
    for (NSString *o in owned) {
        if (![desiredOwners containsObject:o] && states[o] && ![states[o] boolValue]) {
            changes[o] = @YES;
        }
    }
    for (NSString *o in desiredOwners) {
        if (states[o] && [states[o] boolValue]) {
            changes[o] = @NO;
        }
    }

    NSMutableSet<NSString *> *pendingRecovery = [owned mutableCopy];
    [pendingRecovery unionSet:newOwnership];
    if (![pendingRecovery isEqual:owned]) {
        if (!sd_native_journal_save(jURL, pendingRecovery, &err)) {
            g_lastNativeError = err.localizedDescription;
            if (outError) *outError = err;
            return NO;
        }
    }

    if (changes.count) {
        NSData *updated = sd_tracked_apps_setting_allowed(data, changes, &err);
        if (!updated || !write_tracked_data(updated, &err)) {
            g_lastNativeError = err.localizedDescription;
            if (outError) *outError = err;
            return NO;
        }
        NSData *verifyData = read_tracked_data(&err);
        NSDictionary<NSString *, NSNumber *> *verified = verifyData ? sd_tracked_apps_states(verifyData, &err) : nil;
        if (!verified) { g_lastNativeError = err.localizedDescription; if (outError) *outError = err; return NO; }
        for (NSString *k in changes) {
            if ([verified[k] boolValue] != [changes[k] boolValue]) {
                err = nativeError(17, @"Menu Bar setting change could not be verified.");
                g_lastNativeError = err.localizedDescription;
                if (outError) *outError = err;
                return NO;
            }
        }
    }

    if (![pendingRecovery isEqual:nextOwnership]) {
        if (!sd_native_journal_save(jURL, nextOwnership, &err)) {
            g_lastNativeError = err.localizedDescription;
            if (outError) *outError = err;
            return NO;
        }
    }
    g_lastNativeError = nil;
    return YES;
}

BOOL sd_native_hider_restore(NSError **outError) {
    NSURL *jURL = sd_native_journal_default_url();
    NSError *err = nil;
    NSSet<NSString *> *owned = sd_native_journal_load(jURL, &err);
    if (!owned) { g_lastNativeError = err.localizedDescription; if (outError) *outError = err; return NO; }
    if (!owned.count) { g_lastNativeError = nil; return YES; }

    NSData *data = read_tracked_data(&err);
    NSDictionary<NSString *, NSNumber *> *states = data ? sd_tracked_apps_states(data, &err) : nil;
    if (!states) { g_lastNativeError = err.localizedDescription; if (outError) *outError = err; return NO; }

    NSMutableDictionary<NSString *, NSNumber *> *restore = [NSMutableDictionary dictionary];
    for (NSString *o in owned) {
        if (states[o] && ![states[o] boolValue]) restore[o] = @YES;
    }
    if (restore.count) {
        NSData *updated = sd_tracked_apps_setting_allowed(data, restore, &err);
        if (!updated || !write_tracked_data(updated, &err)) {
            g_lastNativeError = err.localizedDescription;
            if (outError) *outError = err;
            return NO;
        }
        NSData *verifyData = read_tracked_data(&err);
        NSDictionary<NSString *, NSNumber *> *verified = verifyData ? sd_tracked_apps_states(verifyData, &err) : nil;
        if (!verified) { g_lastNativeError = err.localizedDescription; if (outError) *outError = err; return NO; }
        for (NSString *k in restore) {
            if (![verified[k] boolValue]) {
                err = nativeError(17, @"Could not verify restored Menu Bar setting.");
                g_lastNativeError = err.localizedDescription;
                if (outError) *outError = err;
                return NO;
            }
        }
    }
    if (!sd_native_journal_save(jURL, [NSSet set], &err)) {
        g_lastNativeError = err.localizedDescription;
        if (outError) *outError = err;
        return NO;
    }
    g_lastNativeError = nil;
    return YES;
}
