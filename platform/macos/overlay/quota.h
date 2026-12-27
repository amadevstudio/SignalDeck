#import <Foundation/Foundation.h>

@interface SDQuotaWindow : NSObject
@property(copy) NSString *name;
@property double remaining;
@property double durationSeconds;
@property(strong) NSDate *reset;
@end

double sd_pace_remaining_percent(SDQuotaWindow *window, NSDate *now);
NSArray<SDQuotaWindow *> *sd_parse_usage(NSString *provider, NSString *output);
NSArray<SDQuotaWindow *> *sd_fetch_usage_windows(NSDictionary *profile, NSString **outStatus);
NSArray<NSString *> *sd_fetch_usage(NSDictionary *profile);
void sd_set_usage_observer(void (^observer)(void));
NSArray<SDQuotaWindow *> *sd_usage_windows(NSDictionary *profile, NSString **outStatus);
NSArray<NSString *> *sd_usage_lines(NSDictionary *profile);
void sd_refresh_usage(NSString *profileID);
