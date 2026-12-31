#ifndef SD_DASHBOARD_ROWS_H
#define SD_DASHBOARD_ROWS_H
#import <AppKit/AppKit.h>

// Presentation-only transformation. Preserve every producer row in an
// always-expanded card, with technical details after the primary metrics.
// Header keys are stable across samples and both panel surfaces.
static inline BOOL sd_dashboard_is_section(NSString *section) {
    return [@[@"System",@"Network",@"Disks"] containsObject:section];
}
static inline NSString *sd_dash_field(NSArray *r, NSUInteger i) {
    return i<r.count && [r[i] isKindOfClass:NSString.class] ? r[i] : @"";
}
static inline void sd_dash_card(NSMutableArray *out, NSString *key, NSString *title,
                                NSArray *rows, NSArray *details) {
    if (!rows.count && !details.count) return;
    [out addObject:@[@"dashboardCard",key,title,[rows arrayByAddingObjectsFromArray:details]]];
}
static inline BOOL sd_dash_kind(NSArray *r, NSString *kind) { return [sd_dash_field(r,0) isEqual:kind]; }
static inline BOOL sd_dash_named(NSArray *r, NSString *label) { return [sd_dash_field(r,1) isEqual:label]; }
static inline NSArray *sd_dashboard_rows(NSString *section, NSArray *rows) {
    if (!sd_dashboard_is_section(section)) return rows;
    NSMutableArray *out=[NSMutableArray array], *other=[NSMutableArray array];
    if ([section isEqual:@"System"]) {
        NSMutableArray *perf=[NSMutableArray array], *perfDetails=[NSMutableArray array], *temp=[NSMutableArray array],
            *memory=[NSMutableArray array], *memoryDetails=[NSMutableArray array], *power=[NSMutableArray array],
            *rank=[NSMutableArray array], *coverage=[NSMutableArray array];
        NSString *rankTitle=nil;
        NSUInteger rankIndex=0;
        for (NSArray *r in rows) {
            NSString *label=sd_dash_field(r,1);
            if (sd_dash_kind(r,@"info") && [label hasPrefix:@"Top "]) {
                if (rankTitle) sd_dash_card(other,[NSString stringWithFormat:@"system-rank-%lu",(unsigned long)rankIndex++],rankTitle,rank,@[]);
                rankTitle=label; [rank removeAllObjects]; continue;
            }
            if (sd_dash_kind(r,@"info") && [label hasPrefix:@"No-root reading"]) { [coverage addObject:r]; continue; }
            if (rankTitle) { [rank addObject:r]; continue; }
            if (sd_dash_kind(r,@"tiles")) [temp addObject:r];
            else if (sd_dash_kind(r,@"cores") || sd_dash_named(r,@"E / P Cores")) [perfDetails addObject:r];
            else if (sd_dash_named(r,@"CPU") || sd_dash_named(r,@"CPU Total") || sd_dash_named(r,@"GPU") || [label hasPrefix:@"CPU History"]) [perf addObject:r];
            else if (sd_dash_named(r,@"Memory") || sd_dash_named(r,@"RAM")) [memory addObject:r];
            else if (sd_dash_named(r,@"Compressed") || sd_dash_named(r,@"Swap used")) [memoryDetails addObject:r];
            else if ([label hasPrefix:@"Battery"] || [label hasPrefix:@"Power"] || sd_dash_named(r,@"Charging") || sd_dash_named(r,@"Adapter")) [power addObject:r];
            else [other addObject:r];
        }
        if (rankTitle) sd_dash_card(other,[NSString stringWithFormat:@"system-rank-%lu",(unsigned long)rankIndex],rankTitle,rank,@[]);
        sd_dash_card(out,@"system-performance",@"Performance",perf,perfDetails);
        sd_dash_card(out,@"system-temperatures",@"Temperatures",temp,@[]);
        sd_dash_card(out,@"system-memory",@"Memory",memory,memoryDetails);
        sd_dash_card(out,@"system-power",@"Battery & power",power,@[]);
        [out addObjectsFromArray:other];
        // Coverage remains visible as a subtle footnote, not a heavy card.
        [out addObjectsFromArray:coverage];
    } else if ([section isEqual:@"Network"]) {
        NSMutableArray *status=[NSMutableArray array], *activity=[NSMutableArray array], *details=[NSMutableArray array],
            *coverage=[NSMutableArray array], *rank=[NSMutableArray array], *rankCards=[NSMutableArray array];
        NSString *rankTitle=nil;
        NSUInteger rankIndex=0;
        BOOL inProcesses=NO;
        for (NSArray *r in rows) {
            NSString *label=sd_dash_field(r,1);
            if (sd_dash_kind(r,@"info") && [label hasPrefix:@"Process / app traffic"]) inProcesses=YES;
            if (sd_dash_kind(r,@"info") && [label hasPrefix:@"Top process / app"]) {
                if (rankTitle) sd_dash_card(rankCards,[NSString stringWithFormat:@"network-rank-%lu",(unsigned long)rankIndex++],rankTitle,rank,@[]);
                rankTitle=label; [rank removeAllObjects]; continue;
            }
            if (sd_dash_kind(r,@"tiles")) { [status addObject:r]; continue; }
            if (sd_dash_kind(r,@"lookupNetwork") || [label hasPrefix:@"Public IP"] || [label hasSuffix:@"· IPinfo"]) { [details addObject:r]; continue; }
            if (rankTitle) { [rank addObject:r]; continue; }
            if (inProcesses) [coverage addObject:r];
            else if (sd_dash_named(r,@"Connection")) [status addObject:r];
            else [activity addObject:r];
        }
        if (rankTitle) sd_dash_card(rankCards,[NSString stringWithFormat:@"network-rank-%lu",(unsigned long)rankIndex],rankTitle,rank,@[]);
        // Network identity is useful at a glance. Keep the explicit IPinfo
        // action and its results visible by default; no disclosure state.
        [status addObjectsFromArray:details];
        sd_dash_card(out,@"network-connection",@"Network status",status,@[]);
        sd_dash_card(out,@"network-activity",@"Traffic",activity,@[]);
        [out addObjectsFromArray:rankCards];
        [out addObjectsFromArray:coverage];
    } else {
        NSMutableArray *capacity=[NSMutableArray array], *activity=[NSMutableArray array], *external=[NSMutableArray array],
            *smartStatus=[NSMutableArray array], *smartCards=[NSMutableArray array], *drive=[NSMutableArray array], *driveDetails=[NSMutableArray array];
        NSString *driveTitle=nil; BOOL inSmart=NO;
        NSSet *smartDetails=[NSSet setWithArray:@[@"Spare / threshold",@"Available spare",@"Spare threshold",@"Lifetime host read",@"Lifetime host written",@"Power-on hours",@"Power cycles",@"Unsafe shutdowns",@"Controller busy (min)"]];
        for (NSArray *r in rows) {
            NSString *label=sd_dash_field(r,1);
            if (sd_dash_kind(r,@"info") && [label isEqual:@"NVMe SMART"]) { inSmart=YES; [smartStatus addObject:r]; continue; }
            if (sd_dash_kind(r,@"info") && [label hasPrefix:@"NVMe drive "]) {
                if (driveTitle) {
                    if (drive.count || driveDetails.count) sd_dash_card(smartCards,[@"disk-smart-" stringByAppendingString:driveTitle],driveTitle,drive,driveDetails);
                    else [smartStatus addObject:@[@"info",driveTitle]];
                }
                driveTitle=label; [drive removeAllObjects]; [driveDetails removeAllObjects]; continue;
            }
            if (sd_dash_kind(r,@"info") && [label hasPrefix:@"Additional NVMe"]) { [smartStatus addObject:r]; continue; }
            if (driveTitle) {
                // Critical warnings, errors and unavailable states stay visible.
                NSMutableArray *bucket=(sd_dash_kind(r,@"kv") && [smartDetails containsObject:label]) ? driveDetails : drive;
                [bucket addObject:r];
                continue;
            }
            if (inSmart) [smartStatus addObject:r];
            else if (sd_dash_kind(r,@"tiles") || sd_dash_named(r,@"Macintosh HD") || sd_dash_named(r,@"Purgeable")) [capacity addObject:r];
            else if (sd_dash_kind(r,@"eject")) [external addObject:r];
            else [activity addObject:r];
        }
        if (driveTitle) sd_dash_card(smartCards,[@"disk-smart-" stringByAppendingString:driveTitle],driveTitle,drive,driveDetails);
        // Keep even unavailable-drive titles with an explanatory primary row.
        if (driveTitle && !drive.count && !driveDetails.count) [smartStatus addObject:@[@"info",driveTitle]];
        sd_dash_card(out,@"disk-capacity",@"Storage",capacity,@[]);
        sd_dash_card(out,@"disk-activity",@"Disk activity",activity,@[]);
        sd_dash_card(out,@"disk-external",@"External volumes",external,@[]);
        sd_dash_card(out,@"disk-smart-status",@"SSD health",smartStatus,@[]);
        [out addObjectsFromArray:smartCards];
    }
    return out;
}
#endif
