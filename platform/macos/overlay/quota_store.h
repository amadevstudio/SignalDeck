#pragma once
#import "quota.h"
#import <CommonCrypto/CommonDigest.h>
#include <notify.h>
#define SD_STATUS_CHANGED "local.signaldeck.statusline.changed"

static inline NSURL *usageDirectory(void) {
    NSURL *base=[NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [base URLByAppendingPathComponent:@"SignalDeck/Usage" isDirectory:YES];
}

static inline NSURL *usageKeyURL(NSURL *cacheRoot, NSDictionary *profile, BOOL passive) {
    NSString *path=profile[@"path"] ?: @"";
    if (passive) path=sd_profile_folder(@"Claude",path);
    NSArray *key=passive ? @[@"statusLine-v1",path] :
        @[profile[@"id"],profile[@"provider"] ?: @"",path];
    NSData *identity=[NSJSONSerialization dataWithJSONObject:key options:0 error:nil];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(identity.bytes,(CC_LONG)identity.length,digest);
    NSMutableString *name=[NSMutableString string];
    for (NSUInteger i=0;i<sizeof digest;i++) [name appendFormat:@"%02x",digest[i]];
    return [cacheRoot URLByAppendingPathComponent:name];
}

static inline NSURL *usageURL(NSURL *cacheRoot, NSDictionary *profile) {
    return usageKeyURL(cacheRoot,profile,sd_claude_profile(profile));
}

// Keep the polled sample separate from statusLine's independently written file.
static inline NSURL *sdkUsageURL(NSURL *root, NSDictionary *profile) {
    NSURL *url=usageURL(root,profile);
    return sd_claude_profile(profile) ? [url URLByAppendingPathExtension:@"sdk"] : url;
}

// Move once, preserving sample age. A concurrent statusLine write always wins.
static inline void migrateUsage(NSURL *root, NSDictionary *profile) {
    if (!sd_claude_profile(profile) || !profile[@"id"]) return;
    NSURL *old=usageKeyURL(root,profile,NO);
    NSFileManager *fm=NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:old.path]) return;
    NSURL *target=usageURL(root,profile);
    if (![fm moveItemAtURL:old toURL:target error:nil] && [fm fileExistsAtPath:target.path])
        [fm removeItemAtURL:old error:nil];
}

static inline BOOL writeUsageAtURL(NSURL *cacheRoot, NSURL *url, NSArray *windows, NSDate *sampled) {
    NSMutableArray *values=[NSMutableArray new];
    for (SDQuotaWindow *w in windows)
        [values addObject:@[w.name,@(w.remaining),@(w.durationSeconds),@(w.reset.timeIntervalSince1970)]];
    [NSFileManager.defaultManager createDirectoryAtURL:cacheRoot withIntermediateDirectories:YES
        attributes:@{NSFilePosixPermissions:@0700} error:nil];
    // XML property lists round NSDate to seconds. A binary plist preserves
    // ordering across rapid updates and uses the same keys as legacy files.
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:@{@"at":sampled,@"windows":values}
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    return [data writeToURL:url options:NSDataWritingAtomic error:nil];
}
static inline BOOL writeUsage(NSURL *cacheRoot, NSDictionary *profile, NSArray *windows, NSDate *sampled) {
    return writeUsageAtURL(cacheRoot,usageURL(cacheRoot,profile),windows,sampled);
}
static inline BOOL writeFetchedUsage(NSURL *cacheRoot, NSDictionary *profile, NSArray *windows, NSDate *sampled) {
    return writeUsageAtURL(cacheRoot,sdkUsageURL(cacheRoot,profile),windows,sampled);
}
