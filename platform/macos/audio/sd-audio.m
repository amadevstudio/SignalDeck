#import <AppKit/AppKit.h>
#import <AudioToolbox/AudioHardwareService.h>
#import <CoreAudio/CoreAudio.h>
#include <libproc.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "audio_logic.h"
#include "mixer.h"
#include "../log.h"
#include <dispatch/dispatch.h>
#include <limits.h>

#import "hal.h"
#define SD_APP_IDENTITY
#include "identity.h"

typedef struct {
    AudioObjectPropertyAddress addresses[MAX_CHANNELS];
    float values[MAX_CHANNELS];
    UInt32 count;
    bool writable;
} Volume;

static void print_name(NSString *name) {
    // Do not truncate UTF-8 bytes mid-codepoint. Fall back only if conversion fails.
    const char *utf8 = name.UTF8String;
    char *copy = utf8 ? strdup(utf8) : NULL;
    if (copy) { sd_sanitize_tsv(copy); fputs(copy, stdout); free(copy); }
    else fputs("Unknown", stdout);
}
static Volume volume_for(AudioObjectID device) {
    Volume volume = {0};
    // Use native virtual main first; CoreAudio preserves the stereo balance.
    const AudioObjectPropertySelector selectors[] = {
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        kAudioDevicePropertyVolumeScalar
    };
    Volume readable = {0};
    for (size_t i = 0; i < sizeof(selectors) / sizeof(*selectors); ++i) {
        AudioObjectPropertyAddress a = address(selectors[i], OUTPUT, MAIN);
        float value;
        if (read_value(device, a, &value, sizeof(value)) && sd_percent(value) >= 0) {
            volume.count = 1;
            volume.addresses[0] = a;
            volume.values[0] = value;
            volume.writable = writable(device, a);
            if (volume.writable) return volume;
            if (!readable.count) readable = volume;
        }
    }
    // Digital or multichannel outputs may lack any software volume. Do not
    // report a partially controllable device as writable: every channel must
    // expose a readable and settable scalar before we modify any of them.
    volume = (Volume){0};
    UInt32 channels = channel_count(device);
    volume.writable = channels != 0;
    for (UInt32 i = 1; i <= channels; ++i) {
        AudioObjectPropertyAddress a = address(kAudioDevicePropertyVolumeScalar, OUTPUT, i);
        float value;
        if (!read_value(device, a, &value, sizeof(value)) || sd_percent(value) < 0) {
            volume.writable = false;
            continue;
        }
        volume.addresses[volume.count] = a;
        volume.values[volume.count++] = value;
        if (!writable(device, a)) volume.writable = false;
    }
    if (volume.count && volume.writable) return volume;
    return readable.count ? readable : (volume.count == channels ? volume : (Volume){0});
}
static int volume_percent(const Volume *volume) {
    if (!volume->count) return -1;
    float peak = 0.f;
    for (UInt32 i = 0; i < volume->count; ++i) if (volume->values[i] > peak) peak = volume->values[i];
    return sd_percent(peak);
}
static int error_status(const char *operation, OSStatus status) {
    fprintf(stderr, "%s failed (CoreAudio %d)\n", operation, (int)status);
    return 1;
}
static int list_outputs(void) {
    UInt32 count;
    AudioObjectID *list = device_list(&count);
    if (!list) { fputs("Cannot enumerate CoreAudio devices\n", stderr); return 1; }
    AudioObjectID current = default_output();
    for (UInt32 i = 0; i < count; ++i) {
        AudioObjectID device = list[i];
        if (!alive(device) || !channel_count(device)) continue;
        NSString *name = string_property(device, address(kAudioObjectPropertyName, GLOBAL, MAIN));
        if (!name.length) name = [NSString stringWithFormat:@"Output %u", device];
        Volume volume = volume_for(device);
        printf("%u\t", device);
        print_name(name);
        printf("\t%d\t%d\t%d\n", volume_percent(&volume), volume.writable, device == current);
    }
    free(list);
    return 0;
}
static int set_volume(AudioObjectID device, uint32_t percent) {
    if (!known_output(device)) { fputs("Output device is unavailable\n", stderr); return 1; }
    Volume volume = volume_for(device);
    if (!volume.writable || !volume.count) { fputs("Output has no writable volume control\n", stderr); return 1; }
    float values[MAX_CHANNELS];
    if (!sd_scale_channels(volume.values, values, volume.count, (float)percent / 100.f)) {
        fputs("Invalid volume state\n", stderr); return 1;
    }
    for (UInt32 i = 0; i < volume.count; ++i) {
        OSStatus status = AudioObjectSetPropertyData(device, &volume.addresses[i], 0, NULL, sizeof(values[i]), &values[i]);
        if (status != noErr) {
            // Restore any preceding successfully updated channels, best effort.
            bool rolled_back = true;
            for (UInt32 j = 0; j < i; ++j) {
                if (AudioObjectSetPropertyData(device, &volume.addresses[j], 0, NULL, sizeof(volume.values[j]), &volume.values[j]) != noErr) rolled_back = false;
            }
            if (!rolled_back) fputs("Warning: volume rollback incomplete\n", stderr);
            return error_status("Set volume", status);
        }
    }
    return 0;
}
static int select_output(AudioObjectID device) {
    if (!known_output(device)) { fputs("Output device is unavailable\n", stderr); return 1; }
    UInt32 can_default = 0;
    if (read_value(device, address(kAudioDevicePropertyDeviceCanBeDefaultDevice, OUTPUT, MAIN), &can_default, sizeof(can_default)) && !can_default) {
        fputs("Device cannot be a default output\n", stderr); return 1;
    }
    if (device == default_output()) return 0;
    AudioObjectPropertyAddress a = address(kAudioHardwarePropertyDefaultOutputDevice, GLOBAL, MAIN);
    if (!writable(SYSTEM, a)) { fputs("Default output cannot be changed\n", stderr); return 1; }
    OSStatus status = AudioObjectSetPropertyData(SYSTEM, &a, 0, NULL, sizeof(device), &device);
    return status == noErr ? 0 : error_status("Select output", status);
}
static bool mixer_supported(AudioObjectID process, AudioDeviceID output) {
    UInt32 size=0;
    if (!sd_relay_output(output)) return false;
    AudioDeviceID *devices=read_array(process,address(kAudioProcessPropertyDevices,OUTPUT,MAIN),&size);
    bool result=devices && size==sizeof(*devices) && devices[0]==output;
    free(devices);return result;
}
// The outer application owns its nested audio helpers. Standalone tools
// have no such owner and remain separate, even when their names coincide.
static int applications(pid_t owner, pid_t target, unsigned level) {
    UInt32 size=0;
    AudioObjectPropertyAddress a=address(kAudioHardwarePropertyProcessObjectList,GLOBAL,MAIN);
    AudioObjectID *list=read_array(SYSTEM,a,&size);
    if (!list || size%sizeof(*list)) {
        free(list);
        return !target && !size && AudioObjectGetPropertyDataSize(SYSTEM,&a,0,NULL,&size)==noErr && !size ? 0 : 1;
    }
    NSMutableDictionary<NSString *,NSMutableArray<NSNumber *> *> *groups=[NSMutableDictionary dictionary];
    NSMutableSet *unsupported=[NSMutableSet set];
    AudioDeviceID output=default_output();
    bool mixer_online = owner > 0;
    for (UInt32 i=0;i<size/sizeof(*list);i++) {
        pid_t pid=0;
        UInt32 running=0;
        if (!read_value(list[i],address(kAudioProcessPropertyPID,GLOBAL,MAIN),&pid,sizeof(pid)) ||
            !sd_allowed(pid,owner) || !sd_mixer_same_user(pid) ||
            !read_value(list[i],address(kAudioProcessPropertyIsRunningOutput,GLOBAL,MAIN),&running,sizeof(running))) continue;
        if (!running) {
            if (!mixer_online) continue;
            int gain=sd_mixer_gain(owner,pid);
            if (gain==-2) { mixer_online=false; continue; }
            if (gain==100) continue;
        }
        char path[PROC_PIDPATHINFO_MAXSIZE]={0};
        if (proc_pidpath(pid,path,sizeof(path))<=0) continue;
        NSString *root=sd_owner_path(pid,@(path));
        if (!root && !strncmp(path,"/System/",8) && !strstr(path,"/WebKit.framework/")) continue;
        NSString *key=root ?: @(pid).stringValue;
        if (!groups[key]) groups[key]=[NSMutableArray array];
        [groups[key] addObject:@(pid)];
        if (running && !mixer_supported(list[i],output)) [unsupported addObject:key];
    }
    free(list);
    for (NSString *key in [groups.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSArray<NSNumber *> *members=[groups[key] sortedArrayUsingSelector:@selector(compare:)];
        pid_t pid=members.firstObject.intValue;
        BOOL supported=![unsupported containsObject:key];
        if (target) {
            if (![members containsObject:@(target)]) continue;
            if (!supported && level!=100) return 1;
            for (NSNumber *member in members) {
                if (sd_mixer_set(owner,member.intValue,level)) {
                    for (NSNumber *rollback in members) sd_mixer_set(owner,rollback.intValue,100);
                    return 1;
                }
            }
            return 0;
        }
        NSString *name=[key hasPrefix:@"/"] ? key.lastPathComponent.stringByDeletingPathExtension : nil;
        if (!name.length) name=[NSRunningApplication runningApplicationWithProcessIdentifier:pid].localizedName;
        char proc[PROC_PIDPATHINFO_MAXSIZE]={0};
        if (!name.length && proc_name(pid,proc,sizeof(proc))>0) name=@(proc);
        printf("%d\t",pid);
        print_name(name.length ? name : @"Audio");
        if (!owner) { puts("\t-1\t1"); continue; }
        int gain=100;
        char status[128]="native";
        if (mixer_online) {
            enum { MAX_GROUP = 64 };
            int member_gains[MAX_GROUP];
            char member_status_buf[MAX_GROUP][128];
            const char *member_statuses[MAX_GROUP];
            size_t count=0;
            for (NSNumber *member in members) {
                if (count >= MAX_GROUP) break;
                int value=sd_mixer_gain(owner,member.intValue);
                if (value==-2) { mixer_online=false; count=0; break; }
                member_gains[count]=value;
                if (!sd_mixer_status_text(owner,member.intValue,member_status_buf[count],sizeof(member_status_buf[count]))) {
                    snprintf(member_status_buf[count],sizeof(member_status_buf[count]),"error status unavailable");
                }
                member_statuses[count]=member_status_buf[count];
                count++;
            }
            if (count > 0) sd_merge_app_members(member_gains, member_statuses, count, &gain, status, sizeof(status));
        }
        sd_sanitize_tsv(status);
        printf("\t%d\t1\t%s\n",supported?gain:-1,status);
    }
    return target ? 1 : 0;
}
static void timed_out(int sig) {
    (void)sig;
    const char message[] = "CoreAudio helper timed out; refresh device list\n";
    (void)write(STDERR_FILENO, message, sizeof(message) - 1);
    _exit(124);
}
static bool write_all(int fd, const void *buf, size_t len) {
    const uint8_t *p = buf;
    while (len > 0) {
        ssize_t n = write(fd, p, len);
        if (n > 0) { p += n; len -= (size_t)n; continue; }
        if (n < 0 && errno == EINTR) continue;
        return false;
    }
    return true;
}
static int run_audio_line(char *line) {
    char *tok[5] = {0};
    int n = 0;
    char *cur = line;
    while (n < 5) {
        while (*cur == ' ') cur++;
        if (!*cur) break;
        tok[n++] = cur;
        while (*cur && *cur != ' ') cur++;
        if (*cur) *cur++ = 0;
    }
    uint32_t id = 0, percent = 0, owner = 0;
    if (n == 1 && !strcmp(tok[0], "list")) return list_outputs();
    if (n == 2 && !strcmp(tok[0], "apps") && sd_parse_unsigned(tok[1], INT_MAX, &owner) && owner > 1)
        return applications((pid_t)owner, 0, 0);
    if (n == 3 && !strcmp(tok[0], "set") && sd_parse_unsigned(tok[1], UINT32_MAX, &id) && id && sd_parse_unsigned(tok[2], 100, &percent))
        return set_volume(id, percent);
    if (n == 2 && !strcmp(tok[0], "select") && sd_parse_unsigned(tok[1], UINT32_MAX, &id) && id)
        return select_output(id);
    if (n == 4 && !strcmp(tok[0], "app-set") && sd_parse_unsigned(tok[1], INT_MAX, &owner) && owner > 1 &&
        sd_parse_unsigned(tok[2], INT_MAX, &id) && id > 1 && sd_parse_unsigned(tok[3], 100, &percent))
        return applications((pid_t)owner, (pid_t)id, percent);
    if (n == 2 && !strcmp(tok[0], "mixer-stop") && sd_parse_unsigned(tok[1], INT_MAX, &owner) && owner > 1)
        return sd_mixer_stop((pid_t)owner);
    fputs("Invalid audio worker command\n", stderr);
    return 2;
}
// Warm on-demand worker: amortizes CoreAudio XPC init across rapid slider drags
// and auto-exits after 4s idle so zero memory is held at rest.
static int serve_audio(pid_t parent) {
    if (parent <= 1 || getppid() != parent) return 2;
    signal(SIGPIPE, SIG_IGN);
    struct sigaction action = {0};
    action.sa_handler = timed_out;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGALRM, &action, NULL) != 0) return 1;
    FILE *cap = tmpfile();
    if (!cap) return 1;
    int cap_fd = fileno(cap);
    int proto_fd = dup(STDOUT_FILENO);
    if (proto_fd < 0 || fcntl(proto_fd, F_SETFD, FD_CLOEXEC) < 0 || fcntl(cap_fd, F_SETFD, FD_CLOEXEC) < 0) {
        if (proto_fd >= 0) close(proto_fd);
        fclose(cap);
        return 1;
    }
    if (dup2(cap_fd, STDOUT_FILENO) < 0 || dup2(cap_fd, STDERR_FILENO) < 0) {
        close(proto_fd); fclose(cap); return 1;
    }
    char buf[256];
    size_t used = 0;
    for (;;) {
        if (getppid() != parent) break;
        struct pollfd p = { .fd = STDIN_FILENO, .events = POLLIN };
        int r = poll(&p, 1, 4000);
        if (r < 0) { if (errno == EINTR) continue; break; }
        if (r == 0 || !(p.revents & POLLIN)) break;
        char chunk[128];
        ssize_t n = read(STDIN_FILENO, chunk, sizeof(chunk));
        if (n <= 0) { if (n < 0 && errno == EINTR) continue; break; }
        for (ssize_t i = 0; i < n; ++i) {
            if (chunk[i] != '\n') {
                if (chunk[i] == 0 || used >= sizeof(buf) - 1) { close(proto_fd); fclose(cap); return 1; }
                buf[used++] = chunk[i];
                continue;
            }
            buf[used] = 0;
            used = 0;
            int rc = 1;
            @autoreleasepool {
                fflush(stdout); fflush(stderr);
                if (ftruncate(cap_fd, 0) == 0 && lseek(cap_fd, 0, SEEK_SET) == 0) {
                    alarm(5);
                    rc = run_audio_line(buf);
                    alarm(0);
                    fflush(stdout); fflush(stderr);
                }
            }
            off_t off = lseek(cap_fd, 0, SEEK_CUR);
            size_t len = (off > 0) ? (size_t)off : 0;
            if (len > 65535) len = 65535;
            char hdr[48];
            int hlen = snprintf(hdr, sizeof(hdr), "%d\t%zu\n", rc, len);
            if (hlen <= 0 || !write_all(proto_fd, hdr, (size_t)hlen)) { close(proto_fd); fclose(cap); return 0; }
            size_t sent = 0;
            while (sent < len) {
                char out[4096];
                size_t want = len - sent < sizeof(out) ? len - sent : sizeof(out);
                ssize_t got = pread(cap_fd, out, want, (off_t)sent);
                if (got <= 0) break;
                if (!write_all(proto_fd, out, (size_t)got)) { close(proto_fd); fclose(cap); return 0; }
                sent += (size_t)got;
            }
        }
    }
    close(proto_fd);
    fclose(cap);
    return 0;
}
// Event-driven CoreAudio watcher: zero-CPU idle sleep, emits "changed\n" within
// milliseconds when any app starts/stops audio or the default output changes.
static int watch_audio(pid_t parent) {
    if (parent <= 1 || getppid() != parent) return 2;
    signal(SIGPIPE, SIG_IGN);
    dispatch_queue_t queue = dispatch_queue_create("local.signaldeck.audio.watch", DISPATCH_QUEUE_SERIAL);
    dispatch_source_t guard = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)parent, DISPATCH_PROC_EXIT, queue);
    dispatch_source_set_event_handler(guard, ^{ _exit(0); });
    dispatch_resume(guard);
    if (getppid() != parent) return 0;

    __block BOOL pendingEmit = NO;
    void (^emitChange)(const char *) = ^(const char *reason) {
        if (pendingEmit) return;
        pendingEmit = YES;
        sd_logf("audio-watch", "change reason=%s", reason);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_MSEC), queue, ^{
            pendingEmit = NO;
            const char msg[] = "changed\n";
            if (!write_all(STDOUT_FILENO, msg, sizeof(msg) - 1)) _exit(0);
        });
    };

    AudioObjectPropertyAddress runningAddr = address(kAudioProcessPropertyIsRunningOutput, GLOBAL, MAIN);
    AudioObjectPropertyListenerBlock runningBlock = ^(__unused UInt32 n, __unused const AudioObjectPropertyAddress *addrs) {
        emitChange("process-running");
    };
    NSMutableSet<NSNumber *> *watched = [NSMutableSet set];
    void (^syncProcesses)(void) = ^{
        UInt32 bytes = 0;
        AudioObjectID *list = read_array(SYSTEM, address(kAudioHardwarePropertyProcessObjectList, GLOBAL, MAIN), &bytes);
        NSMutableSet<NSNumber *> *live = [NSMutableSet set];
        if (list && bytes % sizeof(*list) == 0) {
            for (UInt32 i = 0; i < bytes / sizeof(*list); i++) {
                NSNumber *key = @(list[i]);
                [live addObject:key];
                if (![watched containsObject:key]) {
                    AudioObjectAddPropertyListenerBlock(list[i], &runningAddr, queue, runningBlock);
                    [watched addObject:key];
                }
            }
        }
        free(list);
        for (NSNumber *old in [watched copy]) {
            if (![live containsObject:old]) {
                AudioObjectRemovePropertyListenerBlock(old.unsignedIntValue, &runningAddr, queue, runningBlock);
                [watched removeObject:old];
            }
        }
    };

    AudioObjectPropertyAddress procListAddr = address(kAudioHardwarePropertyProcessObjectList, GLOBAL, MAIN);
    AudioObjectPropertyAddress defaultOutAddr = address(kAudioHardwarePropertyDefaultOutputDevice, GLOBAL, MAIN);
    AudioObjectAddPropertyListenerBlock(SYSTEM, &procListAddr, queue, ^(__unused UInt32 n, __unused const AudioObjectPropertyAddress *addrs) {
        syncProcesses();
        emitChange("process-list");
    });
    AudioObjectAddPropertyListenerBlock(SYSTEM, &defaultOutAddr, queue, ^(__unused UInt32 n, __unused const AudioObjectPropertyAddress *addrs) {
        emitChange("default-output");
    });
    dispatch_sync(queue, ^{ syncProcesses(); });
    sd_logf("audio-watch", "started watching parent=%d procs=%lu", (int)parent, (unsigned long)watched.count);
    const char ready[] = "ready\n";
    if (!write_all(STDOUT_FILENO, ready, sizeof(ready) - 1)) return 0;
    dispatch_main();
    return 0;
}

static int usage(void) {
    fputs("usage: sd-audio list | apps [parent-pid] | mixer-set <parent-pid> <pid> <0..100> | mixer-stop <parent-pid> | set <id> <0..100> | select <id>\n", stderr);
    return 2;
}
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) return usage();
        enum { LIST, APPS, SET, SELECT } command;
        uint32_t id = 0, percent = 0, owner=0;
        if(argc==3 && !strcmp(argv[1],"watch") && sd_parse_unsigned(argv[2],INT_MAX,&owner) && owner>1) return watch_audio((pid_t)owner);
        if(argc==3 && !strcmp(argv[1],"serve") && sd_parse_unsigned(argv[2],INT_MAX,&owner) && owner>1) return serve_audio((pid_t)owner);
        if(argc==5 && !strcmp(argv[1],"app-set") && sd_parse_unsigned(argv[2],INT_MAX,&owner) && owner>1 && sd_parse_unsigned(argv[3],INT_MAX,&id) && id>1 && sd_parse_unsigned(argv[4],100,&percent)) return applications((pid_t)owner,(pid_t)id,percent);
        if(argc==5 && !strcmp(argv[1],"mixer-set") && sd_parse_unsigned(argv[2],INT_MAX,&owner) && owner>1 && sd_parse_unsigned(argv[3],INT_MAX,&id) && id>1 && sd_parse_unsigned(argv[4],100,&percent)) return sd_mixer_set((pid_t)owner,(pid_t)id,percent);
        if(argc==3 && !strcmp(argv[1],"mixer-stop") && sd_parse_unsigned(argv[2],INT_MAX,&owner) && owner>1) return sd_mixer_stop((pid_t)owner);
        if(argc==4 && !strcmp(argv[1],"mixer-status") && sd_parse_unsigned(argv[2],INT_MAX,&owner) && owner>1 && sd_parse_unsigned(argv[3],INT_MAX,&id) && id>1) return sd_mixer_status((pid_t)owner,(pid_t)id);
        if(argc==4 && !strcmp(argv[1],"mixer-gain") && sd_parse_unsigned(argv[2],INT_MAX,&owner) && owner>1 && sd_parse_unsigned(argv[3],INT_MAX,&id) && id>1){ int g=sd_mixer_gain((pid_t)owner,(pid_t)id); printf("%d\n",g == -2 ? 100 : g); return 0; }
        if(argc==3 && !strcmp(argv[1],"mixer-serve") && sd_parse_unsigned(argv[2],INT_MAX,&owner) && owner>1) return sd_mixer_serve((pid_t)owner);
        if (argc == 2 && strcmp(argv[1], "list") == 0) command = LIST;
        else if ((argc == 2 || (argc==3 && sd_parse_unsigned(argv[2],INT_MAX,&owner)&&owner>1)) && strcmp(argv[1], "apps") == 0) command = APPS;
        else if (argc == 4 && strcmp(argv[1], "set") == 0 && sd_parse_unsigned(argv[2], UINT32_MAX, &id) && id && sd_parse_unsigned(argv[3], 100, &percent)) command = SET;
        else if (argc == 3 && strcmp(argv[1], "select") == 0 && sd_parse_unsigned(argv[2], UINT32_MAX, &id) && id) command = SELECT;
        else return usage();
        // Each CLI invocation is isolated. HAL may wedge; never stall the caller indefinitely.
        struct sigaction action = {0};
        action.sa_handler = timed_out;
        sigemptyset(&action.sa_mask);
        if (sigaction(SIGALRM, &action, NULL) != 0) { perror("sigaction"); return 1; }
        alarm(5);
        switch (command) {
            case LIST: return list_outputs();
            case APPS: return applications((pid_t)owner,0,0);
            case SET: return set_volume(id, percent);
            case SELECT: return select_output(id);
        }
        return usage();
    }
}
