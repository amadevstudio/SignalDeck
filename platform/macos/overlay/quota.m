#import "quota.h"

@implementation SDQuotaWindow
@end

static NSDictionary *dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : @{}; }
static NSArray *list(id v) { return [v isKindOfClass:NSArray.class] ? v : @[]; }
static BOOL number(id v) {
    return [v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v)!=CFBooleanGetTypeID() && isfinite([v doubleValue]);
}
static NSDate *timestamp(id v) {
    if (number(v) && [v doubleValue]>0) return [NSDate dateWithTimeIntervalSince1970:[v doubleValue]];
    if (![v isKindOfClass:NSString.class]) return nil;
    NSISO8601DateFormatter *iso=[NSISO8601DateFormatter new];
    NSDate *date=[iso dateFromString:v];
    if (date) return date;
    iso.formatOptions|=NSISO8601DateFormatWithFractionalSeconds;
    return [iso dateFromString:v];
}
static void add(NSMutableArray *result, NSString *name, double left, double durationSeconds, NSDate *date) {
    if (!isfinite(left) || left<0 || left>100) return;
    SDQuotaWindow *w=[SDQuotaWindow new];
    w.name=name;
    w.remaining=left;
    w.durationSeconds=durationSeconds;
    w.reset=date;
    [result addObject:w];
}

double sd_pace_remaining_percent(SDQuotaWindow *window, NSDate *now) {
    if (!window || !window.reset || window.durationSeconds <= 0) return -1;
    double left = [window.reset timeIntervalSinceDate:now ?: NSDate.date];
    double pct = (left / window.durationSeconds) * 100.0;
    if (!isfinite(pct)) return -1;
    if (pct < 0) return 0;
    if (pct > 100) return 100;
    return pct;
}

NSArray<SDQuotaWindow *> *sd_parse_usage(NSString *provider, NSString *output) {
    if (!output.length) return @[];
    NSDictionary *root=dict([NSJSONSerialization JSONObjectWithData:[output dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]);
    NSMutableArray *result=[NSMutableArray new];
    if ([provider isEqual:@"claude"] || [provider isEqual:@"claude_sdk"]) {
        BOOL sdk=[provider isEqual:@"claude_sdk"];
        if (sdk && (![root[@"rate_limits_available"] isKindOfClass:NSNumber.class] ||
            CFGetTypeID((__bridge CFTypeRef)root[@"rate_limits_available"])!=CFBooleanGetTypeID() ||
            ![root[@"rate_limits_available"] boolValue])) return @[];
        NSString *field=sdk ? @"utilization" : @"used_percentage";
        NSDictionary *limits=dict(root[@"rate_limits"]);
        for (NSString *key in @[@"five_hour",@"seven_day"]) {
            NSDictionary *window=dict(limits[key]);
            if (!number(window[field])) continue;
            BOOL session=[key isEqual:@"five_hour"];
            add(result,session ? @"Session" : @"Week",100-[window[field] doubleValue],
                session ? 18000 : 604800,timestamp(window[@"resets_at"]));
        }
    } else if ([provider isEqual:@"codex"] && [root[@"id"] isEqual:@2] && !root[@"error"]) {
        NSDictionary *limits=dict(dict(root[@"result"])[@"rateLimits"]);
        for (NSString *key in @[@"primary",@"secondary"]) {
            NSDictionary *w=dict(limits[key]);
            if (!number(w[@"usedPercent"])) continue;
            id mins=w[@"windowDurationMins"];
            double dur=number(mins)?[mins doubleValue]*60.0:0;
            NSString *name=[mins isEqual:@10080]?@"Week":[mins isEqual:@300]?@"5 h":number(mins)?[NSString stringWithFormat:@"%@ min",mins]:key.capitalizedString;
            add(result,name,100-[w[@"usedPercent"] doubleValue],dur,timestamp(w[@"resetsAt"]));
        }
    } else if ([provider isEqual:@"agy"]) {
        for (id g in list(dict(dict(root[@"command"])[@"data"])[@"groups"])) {
            NSString *name=dict(g)[@"name"];
            if (![name isKindOfClass:NSString.class]) continue;
            if ([name isEqual:@"Gemini Models"]) name=@"Gemini";
            if ([name isEqual:@"Claude and GPT models"]) name=@"Claude/GPT";
            for (id bucket in list(dict(g)[@"buckets"])) {
                NSDictionary *b=dict(bucket);
                if (!number(b[@"remaining_fraction"]) || ![b[@"window"] isKindOfClass:NSString.class]) continue;
                NSString *label=[b[@"window"] isEqual:@"weekly"]?@"week":b[@"window"];
                double dur=[label isEqual:@"week"]?7*86400.0:([label isEqual:@"5h"]?5*3600.0:0);
                add(result,[NSString stringWithFormat:@"%@ · %@",name,label],100*[b[@"remaining_fraction"] doubleValue],dur,timestamp(b[@"reset_time"]));
            }
        }
    } else if ([provider isEqual:@"grok"] && [root[@"status"] isEqual:@"ok"] &&
               root[@"partialFailure"]==NSNull.null && number(root[@"usedPercent"])) {
        double dur=[root[@"period"] isEqual:@"weekly"]?7*86400.0:0;
        add(result,[root[@"period"] isEqual:@"weekly"]?@"Week":@"Grok",100-[root[@"usedPercent"] doubleValue],dur,timestamp(root[@"resetsAt"]));
    }
    return result;
}
