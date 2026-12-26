#pragma once
#include <libproc.h>
#include <stdbool.h>
#include <string.h>
#include <unistd.h>

static inline bool sd_internal(const char *name) {
    return !strcmp(name,"SignalDeck") || !strcmp(name,"sd-audio") ||
           !strcmp(name,"sd-audio-tap") || !strcmp(name,"sd-displays");
}
static inline bool sd_allowed(pid_t pid, pid_t owner) {
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (pid<=1 || pid==getpid() || pid==owner || proc_pidpath(pid,path,sizeof(path))<=0) return false;
    const char *leaf=strrchr(path,'/');
    return leaf && !sd_internal(leaf+1) && !strstr(path,"/SignalDeck.app/Contents/");
}
#ifdef __OBJC__
static inline NSString *sd_application(NSString *path) {
    NSRange end=[path rangeOfString:@".app/Contents/" options:NSCaseInsensitiveSearch];
    return end.location==NSNotFound ? nil : [path substringToIndex:end.location+4];
}
#endif

#ifdef SD_APP_IDENTITY
static inline bool sd_web_owner(NSString *helper, NSString *name) {
    return name.length && [helper isEqual:[name stringByAppendingString:@" Graphics and Media"]];
}

// WebKit media XPCs live outside the web app. Never merge by a partial
// title or group unrelated web apps under the shared system executable.
static inline NSString *sd_owner_path(pid_t pid,NSString *path) {
    if (![path containsString:@"/WebKit.framework/"]) return sd_application(path);
    NSRunningApplication *client=[NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSString *match=nil;
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if (![app.bundleURL.pathExtension isEqual:@"app"] ||
            !sd_web_owner(client.localizedName,app.localizedName)) continue;
        if (match && ![match isEqual:app.bundleURL.path]) return nil;
        match=app.bundleURL.path;
    }
    return match;
}
#endif
