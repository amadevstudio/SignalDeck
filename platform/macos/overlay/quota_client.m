#import "quota.h"
#include <fcntl.h>
#include <util.h>
#include <poll.h>
#include <signal.h>
#include <unistd.h>

static NSString *binary(NSString *name) {
    for (NSString *dir in @[@"/opt/homebrew/bin",@"/usr/local/bin",@"~/.local/bin",@"~/.grok/bin"]) {
        NSString *path=[dir.stringByExpandingTildeInPath stringByAppendingPathComponent:name];
        if ([NSFileManager.defaultManager isExecutableFileAtPath:path]) return path;
    }
    return nil;
}

// The terminal client requires a trusted working directory. Never answer a trust prompt.
static NSString *workspace(NSString *folder) {
    NSString *prefs=[folder isEqual:@"~/.claude".stringByExpandingTildeInPath] ?
        @"~/.claude.json".stringByExpandingTildeInPath : [folder stringByAppendingPathComponent:@".claude.json"];
    NSData *data=[NSData dataWithContentsOfFile:prefs];
    id root=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![root isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *projects=root[@"projects"];
    if (![projects isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *path in [@[folder] arrayByAddingObjectsFromArray:projects.allKeys]) {
        BOOL dir=NO;
        if ([path hasPrefix:[NSHomeDirectory() stringByAppendingString:@"/"]] &&
            [projects[path] isKindOfClass:NSDictionary.class] &&
            [projects[path][@"hasTrustDialogAccepted"] isEqual:@YES] &&
            [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&dir] && dir) return path;
    }
    return nil;
}

static NSString *readUsage(NSTask *task, NSString *tool) {
    BOOL terminal=[tool isEqual:@"claude"], rpc=[tool isEqual:@"codex"];
    NSFileHandle *reader=nil, *writer=nil;
    if (terminal) {
        int master,slave;
        struct winsize size={.ws_row=55,.ws_col=130};
        if (openpty(&master,&slave,NULL,NULL,&size)) return nil;
        reader=writer=[[NSFileHandle alloc] initWithFileDescriptor:master closeOnDealloc:YES];
        task.standardInput=task.standardOutput=task.standardError=[[NSFileHandle alloc] initWithFileDescriptor:slave closeOnDealloc:YES];
    } else {
        NSPipe *out=[NSPipe pipe];
        reader=out.fileHandleForReading;
        task.standardOutput=out;
        task.standardError=NSFileHandle.fileHandleWithNullDevice;
        if (rpc) {
            NSPipe *in=[NSPipe pipe];
            task.standardInput=in;
            writer=in.fileHandleForWriting;
        } else task.standardInput=NSFileHandle.fileHandleWithNullDevice;
    }
    if (![task launchAndReturnError:NULL]) return nil;
    if (terminal) [task.standardInput closeFile];
    if (rpc) {
        int on=1;
        fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,on);
        [writer writeData:[@"{\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"signal_deck\",\"version\":\"1.0\"}}}\n" dataUsingEncoding:NSUTF8StringEncoding] error:NULL];
    }
    NSMutableData *buffer=[NSMutableData data];
    struct pollfd fd={.fd=reader.fileDescriptor,.events=POLLIN};
    double deadline=NSProcessInfo.processInfo.systemUptime+15;
    NSData *cursor=[@"\033[6n" dataUsingEncoding:NSUTF8StringEncoding];
    NSUInteger total=0;
    NSString *answer=nil;
    while (!answer && NSProcessInfo.processInfo.systemUptime<deadline) @autoreleasepool {
        int n=poll(&fd,1,200);
        if (!n) {
            if (terminal && buffer.length) {
                NSString *screen=[[NSString alloc] initWithData:buffer encoding:NSUTF8StringEncoding];
                NSArray<SDQuotaWindow *> *windows=sd_parse_usage(tool,screen);
                if (windows.count==2 && (windows.lastObject.reset || windows.lastObject.remaining==100)) answer=screen;
            }
            if (!task.running) break;
            continue;
        }
        char bytes[16384];
        ssize_t count=n<0?-1:read(fd.fd,bytes,sizeof bytes);
        if (count<=0) break;
        total+=count;
        if (total>524288) break;
        [buffer appendBytes:bytes length:count];
        if (terminal) {
            NSRange r=[buffer rangeOfData:cursor options:0 range:NSMakeRange(0,buffer.length)];
            if (r.location!=NSNotFound) {
                [writer writeData:[@"\033[1;1R" dataUsingEncoding:NSUTF8StringEncoding] error:NULL];
                [buffer replaceBytesInRange:r withBytes:NULL length:0];
            }
        }
        while (rpc && !answer) {
            const char *lf=memchr(buffer.bytes,'\n',buffer.length);
            if (!lf) break;
            NSUInteger len=lf-(const char *)buffer.bytes;
            NSData *line=[buffer subdataWithRange:NSMakeRange(0,len)];
            [buffer replaceBytesInRange:NSMakeRange(0,len+1) withBytes:NULL length:0];
            id msg=[NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
            if (![msg isKindOfClass:NSDictionary.class]) continue;
            if ([msg[@"id"] isEqual:@1] && msg[@"result"]) {
                [writer writeData:[@"{\"method\":\"initialized\"}\n{\"id\":2,\"method\":\"account/rateLimits/read\",\"params\":{}}\n" dataUsingEncoding:NSUTF8StringEncoding] error:NULL];
            } else if ([msg[@"id"] isEqual:@2]) answer=[[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding];
        }
    }
    [writer closeFile];
    if (reader!=writer) [reader closeFile];
    for (int i=0;i<20 && task.running;i++) usleep(10000);
    BOOL finished=!task.running;
    if (!finished) [task terminate];
    for (int i=0;i<40 && task.running;i++) usleep(10000);
    if (task.running) kill(task.processIdentifier,SIGKILL);
    [task waitUntilExit];
    if (!rpc && !terminal && finished && !task.terminationStatus && total<=524288)
        answer=[[NSString alloc] initWithData:buffer encoding:NSUTF8StringEncoding];
    return answer;
}

NSArray<SDQuotaWindow *> *sd_fetch_usage_windows(NSDictionary *profile, NSString **outStatus) {
    NSString *tool=@{@"Claude":@"claude",@"ChatGPT · Codex":@"codex",@"Codex":@"codex",@"ChatGPT":@"codex",
                     @"Antigravity":@"agy",@"Grok":@"grok",@"Grok Build":@"grok"}[profile[@"provider"]];
    if (!tool) { if (outStatus) *outStatus=@"Unsupported provider"; return @[]; }
    NSString *exe=binary(tool);
    if (!exe) { if (outStatus) *outStatus=[NSString stringWithFormat:@"Install %@ and sign in",tool]; return @[]; }
    NSTask *task=[NSTask new];
    task.executableURL=[NSURL fileURLWithPath:exe];
    NSMutableDictionary *env=[@{@"HOME":NSHomeDirectory(),@"USER":NSUserName(),@"TMPDIR":NSTemporaryDirectory(),
        @"PATH":@"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",@"TERM":@"xterm-256color",
        @"LANG":@"en_US.UTF-8",@"DISABLE_AUTOUPDATER":@"1",@"DISABLE_TELEMETRY":@"1"} mutableCopy];
    NSString *path=profile[@"path"];
    NSString *cwd=@"/private/tmp";
    if ([tool isEqual:@"codex"] || [tool isEqual:@"claude"]) {
        BOOL dir=NO;
        if (!path.isAbsolutePath || ![NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&dir] || !dir) {
            if (outStatus) *outStatus=@"Profile folder unavailable";
            return @[];
        }
        if ([tool isEqual:@"codex"]) {
            env[@"CODEX_HOME"]=path;
            task.arguments=@[@"app-server",@"--stdio"];
        } else {
            if (![path isEqual:@"~/.claude".stringByExpandingTildeInPath]) env[@"CLAUDE_CONFIG_DIR"]=path;
            cwd=workspace(path);
            if (!cwd) { if (outStatus) *outStatus=@"Open Claude Code in a trusted project first"; return @[]; }
            task.arguments=@[@"--safe-mode",@"--strict-mcp-config",@"/usage"];
        }
    } else {
        NSString *folder=[tool isEqual:@"agy"]?@"~/.gemini/antigravity-cli":@"~/.grok";
        if (path.length && ![path isEqual:folder.stringByExpandingTildeInPath]) {
            if (outStatus) *outStatus=@"Only the active CLI account is supported";
            return @[];
        }
        task.arguments=@[@"usage",@"--json"];
    }
    task.currentDirectoryURL=[NSURL fileURLWithPath:cwd];
    task.environment=env;
    NSArray<SDQuotaWindow *> *windows=sd_parse_usage(tool,readUsage(task,tool));
    if (!windows.count) {
        if (outStatus) *outStatus=@"Usage unavailable · Check CLI sign-in";
        return @[];
    }
    if (outStatus) *outStatus=@"";
    return windows;
}

static NSArray<NSString *> *formatWindows(NSArray<SDQuotaWindow *> *windows) {
    NSDateFormatter *fmt=[NSDateFormatter new];
    [fmt setLocalizedDateFormatFromTemplate:@"MMMdjm"];
    NSMutableArray *lines=[NSMutableArray new];
    for (SDQuotaWindow *w in windows) {
        NSString *date=w.reset?[NSString stringWithFormat:@" · Resets %@",[fmt stringFromDate:w.reset]]:@"";
        [lines addObject:[NSString stringWithFormat:@"%@   %.0f%% left%@",w.name,w.remaining,date]];
    }
    return lines;
}

NSArray<NSString *> *sd_fetch_usage(NSDictionary *profile) {
    NSString *status = nil;
    NSArray<SDQuotaWindow *> *windows = sd_fetch_usage_windows(profile, &status);
    if (!windows.count) return @[status ?: @"Usage unavailable"];
    return formatWindows(windows);
}

static const NSTimeInterval kQuotaCacheTTL = 300.0;
static const NSTimeInterval kQuotaErrorTTL = 30.0;
static NSMutableDictionary<NSString *, NSArray<SDQuotaWindow *> *> *usageWindowCache;
static NSMutableDictionary<NSString *, NSString *> *usageStatusCache;
static NSMutableDictionary<NSString *, NSDate *> *usageFetchedAt;
static NSMutableDictionary<NSString *, NSDictionary *> *usageProfiles;
static NSMutableSet<NSString *> *usageInFlight;
static dispatch_queue_t usageQueue;
static void (^usageObserver)(void);

static void usageInit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        usageWindowCache = [NSMutableDictionary new];
        usageStatusCache = [NSMutableDictionary new];
        usageFetchedAt = [NSMutableDictionary new];
        usageProfiles = [NSMutableDictionary new];
        usageInFlight = [NSMutableSet new];
        usageQueue = dispatch_queue_create("com.signaldeck.quota", DISPATCH_QUEUE_SERIAL);
    });
}

void sd_set_usage_observer(void (^observer)(void)) {
    usageInit();
    usageObserver = [observer copy];
}

static void startUsageFetch(NSString *key, NSDictionary *profile) {
    if (!key.length || !profile || [usageInFlight containsObject:key]) return;
    [usageInFlight addObject:key];
    NSDictionary *copy = [profile copy];
    dispatch_async(usageQueue, ^{
        NSString *status = nil;
        NSArray<SDQuotaWindow *> *windows = sd_fetch_usage_windows(copy, &status);
        dispatch_async(dispatch_get_main_queue(), ^{
            [usageInFlight removeObject:key];
            if (windows.count > 0) {
                usageWindowCache[key] = windows;
                usageStatusCache[key] = @"";
                usageFetchedAt[key] = NSDate.date;
            } else {
                // Keep prior good windows on transient failure; shorten retry window.
                if (!usageWindowCache[key].count) usageWindowCache[key] = @[];
                usageStatusCache[key] = status ?: @"Usage unavailable";
                usageFetchedAt[key] = [NSDate dateWithTimeIntervalSinceNow:-(kQuotaCacheTTL - kQuotaErrorTTL)];
            }
            if (usageObserver) usageObserver();
        });
    });
}

NSArray<SDQuotaWindow *> *sd_usage_windows(NSDictionary *profile, NSString **outStatus) {
    usageInit();
    NSString *key = profile[@"id"];
    if (![key isKindOfClass:NSString.class] || !key.length) {
        if (outStatus) *outStatus = @"Usage unavailable";
        return @[];
    }
    usageProfiles[key] = profile;
    NSArray<SDQuotaWindow *> *cached = usageWindowCache[key];
    NSDate *fetched = usageFetchedAt[key];
    BOOL stale = !fetched || -fetched.timeIntervalSinceNow > kQuotaCacheTTL;
    if (stale && ![usageInFlight containsObject:key]) {
        startUsageFetch(key, profile);
    }
    if (!fetched) {
        if (outStatus) *outStatus = @"Checking usage...";
        return @[];
    }
    if (outStatus) *outStatus = usageStatusCache[key] ?: @"";
    return cached ?: @[];
}

NSArray<NSString *> *sd_usage_lines(NSDictionary *profile) {
    NSString *status = nil;
    NSArray<SDQuotaWindow *> *windows = sd_usage_windows(profile, &status);
    if (!windows.count) return @[status ?: @"Usage unavailable"];
    return formatWindows(windows);
}

void sd_refresh_usage(NSString *profileID) {
    usageInit();
    if (!profileID.length) return;
    [usageFetchedAt removeObjectForKey:profileID];
    NSDictionary *profile = usageProfiles[profileID];
    if (profile) startUsageFetch(profileID, profile);
}
