#import <Foundation/Foundation.h>

@interface SDQuotaWindow : NSObject
@property(copy) NSString *name;
@property double remaining;
@property double durationSeconds;
@property(strong) NSDate *reset;
@property(strong) NSDate *sampledAt;
@end

double sd_pace_remaining_percent(SDQuotaWindow *window, NSDate *now);
// Clients report windows in their own order. Rows read the same way for every
// provider: groups as reported, shortest window first, unknown durations last.
NSArray<SDQuotaWindow *> *sd_usage_ordered(NSArray<SDQuotaWindow *> *windows);
NSArray<SDQuotaWindow *> *sd_parse_usage(NSString *provider, NSString *output);
NSArray<SDQuotaWindow *> *sd_fetch_usage_windows(NSDictionary *profile, NSString **outStatus);
NSArray<NSString *> *sd_fetch_usage(NSDictionary *profile);
void sd_set_usage_observer(void (^observer)(void));
NSArray<SDQuotaWindow *> *sd_usage_windows(NSDictionary *profile, NSString **outStatus);
NSArray<NSString *> *sd_usage_lines(NSDictionary *profile);
void sd_refresh_usage(NSString *profileID);
BOOL sd_usage_loading(NSString *profileID);
void sd_forget_usage(NSString *profileID);

static inline BOOL sd_claude_profile(NSDictionary *profile) {
    return [profile[@"provider"] isEqual:@"Claude"];
}

// A missing folder and an explicit default directory select one CLI identity.
static inline NSString *sd_profile_folder(NSString *provider, NSString *path) {
    if (path.length) return path.stringByStandardizingPath;
    NSString *folder=@{@"Claude":@".claude", @"ChatGPT · Codex":@".codex",
                       @"Codex":@".codex", @"ChatGPT":@".codex"}[provider ?: @""];
    return folder ? [NSHomeDirectory() stringByAppendingPathComponent:folder] : @"";
}
