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

static NSArray *match(NSString *s, NSString *pattern) {
    NSRegularExpression *re=[NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:NULL];
    NSTextCheckingResult *m=[re firstMatchInString:s options:0 range:NSMakeRange(0,s.length)];
    NSMutableArray *parts=[NSMutableArray new];
    for (NSUInteger i=1;i<m.numberOfRanges;i++) {
        NSRange r=[m rangeAtIndex:i];
        [parts addObject:r.location==NSNotFound ? @"" : [s substringWithRange:r]];
    }
    return parts;
}
static NSDate *claudeReset(NSString *s) {
    NSArray *p=match(s,@"Resets?(?:([a-z]{3})(\\d{1,2})(?:,(\\d{4}))?at)?(\\d{1,2})(?::(\\d{2}))?(am|pm)\\(([^()]+)\\)");
    if (!p.count) return nil;
    NSTimeZone *tz=[NSTimeZone timeZoneWithName:p[6]];
    if (!tz || [p[3] integerValue]>12 || [p[4] integerValue]>59) return nil;
    NSCalendar *cal=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone=tz;
    cal.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    NSDateComponents *c=[cal components:NSCalendarUnitYear|NSCalendarUnitMonth|NSCalendarUnitDay fromDate:NSDate.date];
    if ([p[0] length]) {
        NSUInteger month=[cal.shortMonthSymbols indexOfObject:[p[0] capitalizedString]];
        if (month==NSNotFound) return nil;
        c.month=month+1; c.day=[p[1] integerValue];
    }
    if ([p[2] length]) c.year=[p[2] integerValue];
    c.hour=[p[3] integerValue]%12+([[p[5] lowercaseString] isEqual:@"pm"]?12:0);
    c.minute=[p[4] integerValue];
    if (![c isValidDateInCalendar:cal]) return nil;
    NSDate *date=[cal dateFromComponents:c];
    if (date.timeIntervalSinceNow<0 && ![p[2] length])
        date=[cal dateByAddingUnit:[p[0] length]?NSCalendarUnitYear:NSCalendarUnitDay value:1 toDate:date options:0];
    return date;
}
static NSArray *claude(NSString *output) {
    NSString *s=[output stringByReplacingOccurrencesOfString:@"\\x1b\\[[0-9;?<>:]*[a-zA-Z~@]|\\s+" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0,output.length)];
    NSRange week=[s rangeOfString:@"currentweek(allmodels)" options:NSCaseInsensitiveSearch];
    if (week.location==NSNotFound) return @[];
    NSString *session=[s substringToIndex:week.location];
    NSString *weekly=[s substringFromIndex:NSMaxRange(week)];
    NSMutableArray *result=[NSMutableArray new];
    for (NSString *part in @[session,weekly]) {
        NSString *section=part;
        for (NSString *end in @[@"usagecredits",@"what'scontributing",@"currentweek",@"extrausage"]) {
            NSRange r=[section rangeOfString:end options:NSCaseInsensitiveSearch];
            if (r.location!=NSNotFound) section=[section substringToIndex:r.location];
        }
        NSArray *m=match(section,@"(?<![0-9.-])(\\d{1,3}(?:\\.\\d+)?)%used");
        if (m.count) add(result,part==session?@"Session":@"Week",100-[m[0] doubleValue],part==session?5*3600.0:7*86400.0,claudeReset(section));
    }
    return result;
}
NSArray<SDQuotaWindow *> *sd_parse_usage(NSString *provider, NSString *output) {
    if (!output.length) return @[];
    if ([provider isEqual:@"claude"]) return claude(output);
    NSDictionary *root=dict([NSJSONSerialization JSONObjectWithData:[output dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]);
    NSMutableArray *result=[NSMutableArray new];
    if ([provider isEqual:@"codex"] && [root[@"id"] isEqual:@2] && !root[@"error"]) {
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
