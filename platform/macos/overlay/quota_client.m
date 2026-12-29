#import "quota.h"
#include <fcntl.h>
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

static NSString *readUsage(NSTask *task, NSString *tool, NSTimeInterval timeout, NSString **failure) {
    *failure=@"Could not start CLI";
    BOOL codex=[tool isEqual:@"codex"], claude=[tool isEqual:@"claude"], rpc=codex || claude;
    NSFileHandle *reader=nil, *writer=nil;
    NSPipe *out=[NSPipe pipe];
    reader=out.fileHandleForReading;
    task.standardOutput=out;
    task.standardError=NSFileHandle.fileHandleWithNullDevice;
    if (rpc) {
        NSPipe *in=[NSPipe pipe];
        task.standardInput=in;
        writer=in.fileHandleForWriting;
    } else task.standardInput=NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:NULL]) return nil;
    *failure=@"Invalid CLI response";
    if (rpc) {
        int on=1;
        fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,on);
        NSString *request=claude ? @"{\"type\":\"control_request\",\"request_id\":\"sd-init\",\"request\":{\"subtype\":\"initialize\"}}\n" :
            @"{\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"signal_deck\",\"version\":\"1.0\"}}}\n";
        [writer writeData:[request dataUsingEncoding:NSUTF8StringEncoding] error:NULL];
    }
    NSMutableData *buffer=[NSMutableData data];
    struct pollfd fd={.fd=reader.fileDescriptor,.events=POLLIN};
    double deadline=NSProcessInfo.processInfo.systemUptime+timeout;
    NSUInteger total=0;
    NSString *answer=nil;
    BOOL initialized=NO, rejected=NO;
    while (!answer && !rejected && NSProcessInfo.processInfo.systemUptime<deadline) @autoreleasepool {
        int n=poll(&fd,1,200);
        if (!n) {
            if (!task.running) break;
            continue;
        }
        char bytes[16384];
        ssize_t count=n<0?-1:read(fd.fd,bytes,sizeof bytes);
        if (count<=0) break;
        total+=count;
        if (total>524288) { *failure=@"CLI response too large"; break; }
        [buffer appendBytes:bytes length:count];
        while (rpc && !answer && !rejected) {
            const char *lf=memchr(buffer.bytes,'\n',buffer.length);
            if (!lf) break;
            NSUInteger len=lf-(const char *)buffer.bytes;
            NSData *line=[buffer subdataWithRange:NSMakeRange(0,len)];
            [buffer replaceBytesInRange:NSMakeRange(0,len+1) withBytes:NULL length:0];
            id msg=[NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
            if (![msg isKindOfClass:NSDictionary.class]) continue;
            if (claude) {
                if (![msg[@"type"] isEqual:@"control_response"] || ![msg[@"response"] isKindOfClass:NSDictionary.class]) continue;
                NSDictionary *response=msg[@"response"];
                if ([response[@"request_id"] isEqual:@"sd-init"] && !initialized) {
                    NSDictionary *payload=[response[@"response"] isKindOfClass:NSDictionary.class] ? response[@"response"] : @{};
                    NSDictionary *account=[payload[@"account"] isKindOfClass:NSDictionary.class] ? payload[@"account"] : @{};
                    NSString *subscription=[account[@"subscriptionType"] isKindOfClass:NSString.class] ? account[@"subscriptionType"] : nil;
                    if (![response[@"subtype"] isEqual:@"success"] || !subscription.length) {
                        if ([response[@"subtype"] isEqual:@"success"] && [payload[@"account"] isKindOfClass:NSDictionary.class])
                            *failure=@"No subscription · Check CLI sign-in";
                        rejected=YES;
                        continue;
                    }
                    initialized=YES;
                    [writer writeData:[@"{\"type\":\"control_request\",\"request_id\":\"sd-usage\",\"request\":{\"subtype\":\"get_usage\",\"skip_behaviors\":true}}\n" dataUsingEncoding:NSUTF8StringEncoding] error:NULL];
                } else if (initialized && [response[@"request_id"] isEqual:@"sd-usage"]) {
                    if ([response[@"subtype"] isEqual:@"success"] && [response[@"response"] isKindOfClass:NSDictionary.class]) {
                        NSData *data=[NSJSONSerialization dataWithJSONObject:response[@"response"] options:0 error:nil];
                        answer=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                    } else { *failure=@"Usage request rejected"; rejected=YES; }
                }
                continue;
            }
            if ([msg[@"id"] isEqual:@1] && msg[@"result"]) {
                [writer writeData:[@"{\"method\":\"initialized\"}\n{\"id\":2,\"method\":\"account/rateLimits/read\",\"params\":{}}\n" dataUsingEncoding:NSUTF8StringEncoding] error:NULL];
            } else if ([msg[@"id"] isEqual:@2]) answer=[[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding];
        }
    }
    if (!answer && NSProcessInfo.processInfo.systemUptime>=deadline) *failure=@"Usage request timed out";
    [writer closeFile];
    if (reader!=writer) [reader closeFile];
    for (int i=0;i<20 && task.running;i++) usleep(10000);
    BOOL finished=!task.running;
    if (!finished) [task terminate];
    for (int i=0;i<40 && task.running;i++) usleep(10000);
    if (task.running) kill(task.processIdentifier,SIGKILL);
    [task waitUntilExit];
    if (!rpc && finished && !task.terminationStatus && total<=524288)
        answer=[[NSString alloc] initWithData:buffer encoding:NSUTF8StringEncoding];
    if (answer) *failure=nil;
    else if (finished && task.terminationStatus && !rejected && [*failure isEqual:@"Invalid CLI response"])
        *failure=@"CLI exited with an error";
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
    NSString *path=sd_profile_folder(profile[@"provider"],profile[@"path"]);
    NSString *cwd=@"/private/tmp";
    if ([tool isEqual:@"codex"]) {
        BOOL dir=NO;
        if (!path.isAbsolutePath || ![NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&dir] || !dir) {
            if (outStatus) *outStatus=@"Profile folder unavailable";
            return @[];
        }
        env[@"CODEX_HOME"]=path;
        task.arguments=@[@"app-server",@"--stdio"];
    } else if ([tool isEqual:@"claude"]) {
        NSString *defaultPath=sd_profile_folder(@"Claude",nil);
        BOOL dir=NO;
        if (!path.isAbsolutePath || ![NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&dir] || !dir) {
            if (outStatus) *outStatus=@"Profile folder unavailable";
            return @[];
        }
        // On macOS setting CLAUDE_CONFIG_DIR even to ~/.claude selects a
        // different Keychain identity. The primary account requires it unset.
        if (![path isEqual:defaultPath]) env[@"CLAUDE_CONFIG_DIR"]=path;
        env[@"ENABLE_CLAUDEAI_MCP_SERVERS"]=@"false";
        env[@"CLAUDE_CODE_AUTO_CONNECT_IDE"]=@"0";
        env[@"CLAUDE_CODE_IDE_SKIP_AUTO_INSTALL"]=@"1";
        env[@"CLAUDE_CODE_ENTRYPOINT"]=@"sdk-ts";
        // Control protocol only. No user messages, tools, MCP, hooks or sessions.
        task.arguments=@[@"--print",@"--output-format",@"stream-json",@"--input-format",@"stream-json",@"--verbose",
            @"--no-session-persistence",@"--strict-mcp-config",@"--setting-sources",@"",@"--settings",@"{\"disableAllHooks\":true}",@"--tools",@""];
    } else {
        NSString *folder=[tool isEqual:@"agy"]?@"~/.gemini/antigravity-cli":@"~/.grok";
        if (path.length && ![path isEqual:folder.stringByExpandingTildeInPath]) {
            if (outStatus) *outStatus=@"Only the active CLI account is supported";
            return @[];
        }
        if ([tool isEqual:@"agy"]) {
            // Go runtime soft heap target. Restricted to this child, not user settings.
            env[@"GOMEMLIMIT"]=@"48MiB";
            env[@"GOMAXPROCS"]=@"2";
        }
        task.arguments=@[@"usage",@"--json"];
    }
    task.currentDirectoryURL=[NSURL fileURLWithPath:cwd];
    task.environment=env;
    NSString *failure=nil;
    NSString *answer=readUsage(task,tool,15,&failure);
    NSArray<SDQuotaWindow *> *windows=sd_parse_usage([tool isEqual:@"claude"] ? @"claude_sdk" : tool,answer);
    if (!windows.count) {
        if (outStatus) *outStatus=failure ?: @"No limits in CLI response";
        return @[];
    }
    if (outStatus) *outStatus=@"";
    return windows;
}

static NSArray<NSString *> *formatWindows(NSArray<SDQuotaWindow *> *windows) {
    static NSString *const kFmtKey = @"SDQuotaResetFormatter";
    NSMutableDictionary *td = NSThread.currentThread.threadDictionary;
    NSDateFormatter *fmt = td[kFmtKey];
    if (!fmt) {
        fmt = [NSDateFormatter new];
        [fmt setLocalizedDateFormatFromTemplate:@"MMMdjm"];
        td[kFmtKey] = fmt;
    }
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

NSArray<NSString *> *sd_usage_lines(NSDictionary *profile) {
    NSString *status=nil;
    NSArray *windows=sd_usage_windows(profile,&status);
    return windows.count ? formatWindows(windows) : @[status ?: @"Usage unavailable"];
}
