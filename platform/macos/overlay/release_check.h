#pragma once
#import <Foundation/Foundation.h>

#define SD_RELEASES @"https://github.com/amadevstudio/SignalDeck/releases/"
typedef NS_ENUM(NSInteger, SDReleaseStatus) { SDUnknown, SDCurrent, SDAvailable };

// SignalDeck publishes stable tags as vMAJOR.MINOR.PATCH.
static inline NSString *sd_release_version(NSString *location) {
    NSString *prefix=SD_RELEASES @"tag/";
    if (![location hasPrefix:prefix]) return nil;
    NSString *tag=[location substringFromIndex:prefix.length];
    return [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag;
}
static inline SDReleaseStatus sd_release_status(NSString *installed, NSString *location) {
    NSString *latest=sd_release_version(location);
    if (!installed.length || !latest.length) return SDUnknown;
    for (NSString *version in @[installed,latest]) {
        NSArray *parts=[version componentsSeparatedByString:@"."];
        if (parts.count!=3) return SDUnknown;
        for (NSString *part in parts) {
            if (!part.length || part.length>9 || (part.length>1 && [part hasPrefix:@"0"])) return SDUnknown;
            for (NSUInteger i=0;i<part.length;i++) {
                unichar c=[part characterAtIndex:i];
                if (c<'0' || c>'9') return SDUnknown;
            }
        }
    }
    return [latest compare:installed options:NSNumericSearch]==NSOrderedDescending ? SDAvailable : SDCurrent;
}
