#ifndef SD_CHART_HOVER_H
#define SD_CHART_HOVER_H

#import <AppKit/AppKit.h>
#include <math.h>
#include <stdio.h>
#include <time.h>

// Data and geometry shared by drawing, hit-testing and accessibility.
// A sample is a decimal string from the producer, not a percent of graph height.
static inline NSArray<NSString *> *sd_chart_samples(NSString *csv) {
    if (!csv.length) return @[];
    NSArray<NSString *> *samples = [csv componentsSeparatedByString:@","];
    for (NSString *sample in samples) {
        NSScanner *scanner = [NSScanner scannerWithString:sample];
        scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        scanner.charactersToBeSkipped = nil;
        double value;
        if (![scanner scanDouble:&value] || !scanner.isAtEnd || !isfinite(value) || value < 0)
            return @[];
    }
    return samples;
}
static inline NSString *sd_chart_unit(NSArray<NSString *> *p) {
    if (p.count >= 5 && [@[@"%", @"W", @"B/s"] containsObject:p[4]]) return p[4];
    // Compatibility with old producers, without claiming their normalised
    // network samples were raw rates. Other unknown units remain unlabelled.
    if ([p[1] isEqual:@"CPU History"]) return @"%";
    if ([p[1] isEqual:@"Power (W)"]) return @"W";
    if ([p[1] hasPrefix:@"Download speed"]) return @"% of scale";
    return @"";
}
static inline NSString *sd_chart_value(NSString *sample, NSString *unit) {
    if (!unit.length) return sample;
    if ([unit isEqual:@"%"]) return [sample stringByAppendingString:@"%"];
    return [NSString stringWithFormat:@"%@ %@", sample, unit];
}
// A producer may supply a matching CSV of wall-clock epoch seconds. Missing,
// malformed or incomplete timestamps never imply an artificial sample time.
static inline NSArray<NSString *> *sd_chart_timestamps(NSArray *row, NSUInteger count) {
    if (row.count<6 || !count) return @[];
    NSArray *times=sd_chart_samples(row[5]);
    if (times.count!=count) return @[];
    double previous=0;
    for (NSString *t in times) {
        double v=t.doubleValue;
        if (v<=previous || v>253402300799.0) return @[];
        previous=v;
    }
    return times;
}
static inline NSString *sd_chart_sample_text(NSArray<NSString *> *values, NSString *unit, NSArray<NSString *> *times, NSUInteger i) {
    if (i>=values.count) return @"";
    NSString *value=sd_chart_value(values[i],unit);
    if (i>=times.count) return value;
    double ts = times[i].doubleValue;
    time_t sec = (time_t)floor(ts);
    int ms = (int)llround((ts - (double)sec) * 1000.0);
    if (ms >= 1000) { sec += 1; ms -= 1000; }
    if (ms < 0) ms = 0;
    struct tm local;
    localtime_r(&sec, &local);
    char buf[32];
    snprintf(buf, sizeof(buf), "%02d:%02d:%02d.%03d", local.tm_hour, local.tm_min, local.tm_sec, ms);
    return [NSString stringWithFormat:@"%@ · %s", value, buf];
}
static inline CGFloat sd_chart_x(NSUInteger i, NSUInteger count, CGFloat width) {
    if (count < 2) return MAX(0, width - 6);
    return 2 + ((CGFloat)i / (CGFloat)(count - 1)) * MAX(1, width - 8);
}
static inline NSUInteger sd_chart_nearest(CGFloat x, NSUInteger count, CGFloat width) {
    if (!count) return NSNotFound;
    if (count == 1) return 0;
    CGFloat fraction = MAX(0, MIN(1, (x - sd_chart_x(0,count,width)) / MAX(1,width-8)));
    return (NSUInteger)round(fraction * (count - 1));
}
static inline CGFloat sd_chart_timed_x(NSUInteger i, NSUInteger count, CGFloat width, NSArray<NSString *> *times) {
    if (count<2 || times.count!=count) return sd_chart_x(i,count,width);
    double start=times.firstObject.doubleValue, span=times.lastObject.doubleValue-start;
    if (!(span>0)) return sd_chart_x(i,count,width);
    return 2+(CGFloat)((times[i].doubleValue-start)/span)*MAX(1,width-8);
}
static inline NSUInteger sd_chart_timed_nearest(CGFloat x, NSUInteger count, CGFloat width, NSArray<NSString *> *times) {
    if (count<2 || times.count!=count) return sd_chart_nearest(x,count,width);
    NSUInteger best=0;
    CGFloat distance=fabs(x-sd_chart_timed_x(0,count,width,times));
    for (NSUInteger i=1;i<count;i++) {
        CGFloat d=fabs(x-sd_chart_timed_x(i,count,width,times));
        if (d<distance) {distance=d;best=i;}
    }
    return best;
}
// Linked charts inspect the closest real sample time, even when their history
// lengths or sampling intervals differ. Equal distances keep the earlier point.
static inline NSUInteger sd_chart_nearest_epoch(double epoch, NSArray<NSString *> *times) {
    if (!times.count || !isfinite(epoch)) return NSNotFound;
    NSUInteger best=0;
    double distance=fabs(times[0].doubleValue-epoch);
    for (NSUInteger i=1;i<times.count;i++) {
        double d=fabs(times[i].doubleValue-epoch);
        if (d<distance) {distance=d;best=i;}
    }
    return best;
}
static inline CGFloat sd_chart_bar_gap(NSUInteger count, CGFloat width) {
    return count ? MIN(4, width / count * 0.15) : 0;
}
static inline NSUInteger sd_chart_nearest_bar(CGFloat x, NSUInteger count, CGFloat width) {
    if (!count) return NSNotFound;
    CGFloat gap = sd_chart_bar_gap(count,width);
    CGFloat step = MAX(0.01, (width + gap) / count);
    return (NSUInteger)MAX(0, MIN((CGFloat)count-1, floor((x + gap/2) / step)));
}
static inline NSRect sd_chart_tooltip_rect(NSRect bounds, NSPoint marker, NSSize textSize) {
    CGFloat w = MIN(NSWidth(bounds), ceil(textSize.width) + 10);
    CGFloat h = MIN(NSHeight(bounds), ceil(textSize.height) + 4);
    CGFloat x = marker.x + 7;
    if (x + w > NSMaxX(bounds)) x = marker.x - 7 - w;
    x = MAX(NSMinX(bounds), MIN(NSMaxX(bounds)-w,x));
    CGFloat y = NSMaxY(bounds) - h;
    if (marker.y > NSMidY(bounds)) y = NSMinY(bounds);
    return NSMakeRect(x,y,w,h);
}

#endif
