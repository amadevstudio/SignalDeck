// Experimental, explicitly started one-process tap. Not enabled by SignalDeck by default.
#import <Foundation/Foundation.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import "hal.h"
#include "audio_logic.h"
#include "identity.h"
#include "tap_logic.h"
#include "../log.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <libproc.h>
#include <limits.h>
#include <math.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <sys/event.h>
#include <sys/proc_info.h>
#include <unistd.h>

static volatile sig_atomic_t stopping = 0;
static void *watch_parent(void *arg) {
    pid_t parent=(pid_t)(intptr_t)arg;
    int kq=kqueue();
    if(kq>=0){
        struct kevent ev;
        EV_SET(&ev,parent,EVFILT_PROC,EV_ADD|EV_ONESHOT,NOTE_EXIT,0,NULL);
        if(kevent(kq,&ev,1,NULL,0,NULL)==0){
            if(getppid()!=parent)_exit(125);
            struct kevent out;
            for(;;){
                int n=kevent(kq,NULL,0,&out,1,NULL);
                if(n>0)_exit(125);
                if(n<0 && errno==EINTR)continue;
                break;
            }
        }
        close(kq);
    }
    for(;;){if(getppid()!=parent)_exit(125);usleep(250000);}
    return NULL;
}
static void stop_requested(int signal_number) { (void)signal_number; stopping = 1; }
static void hard_timeout(int signal_number) {
    (void)signal_number;
    const char message[] = "Audio tap timed out; terminating isolated process\n";
    (void)write(STDERR_FILENO, message, sizeof(message) - 1);
    _exit(124);
}

typedef struct {
    atomic_int target_percent;
    atomic_bool failed;
    atomic_uint callbacks;
    float current_gain; // only the realtime callback reads or writes this after start
    float gain_step;
} RenderState;

typedef struct {
    AudioObjectID tap;
    AudioDeviceID aggregate;
    AudioDeviceIOProcID io;
    bool started;
} Tap;

static bool stereo_f32(AudioStreamBasicDescription fmt) {
    return isfinite(fmt.mSampleRate) && fmt.mSampleRate >= 8000 && fmt.mSampleRate <= 192000 &&
        fmt.mFormatID == kAudioFormatLinearPCM &&
        (fmt.mFormatFlags & kAudioFormatFlagIsFloat) && (fmt.mFormatFlags & kAudioFormatFlagIsPacked) &&
        !(fmt.mFormatFlags & (kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsBigEndian)) &&
        fmt.mFramesPerPacket == 1 && fmt.mChannelsPerFrame == 2 && fmt.mBitsPerChannel == 32 &&
        fmt.mBytesPerFrame == 2 * sizeof(float) && fmt.mBytesPerPacket == fmt.mBytesPerFrame;
}
static bool read_stream_format(AudioObjectID device, AudioObjectPropertyScope scope,
                               AudioStreamBasicDescription *format) {
    // Insist on exactly one stream; no implicit remapping or sampling conversion.
    UInt32 size = 0;
    AudioStreamID *streams = read_array(device, address(kAudioDevicePropertyStreams, scope, MAIN), &size);
    bool ok = streams && size == sizeof(*streams) &&
        read_value(streams[0], address(kAudioStreamPropertyVirtualFormat, GLOBAL, MAIN), format, sizeof(*format));
    free(streams);
    return ok;
}
static bool same_owner(pid_t pid, struct proc_bsdinfo *result) {
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, result, sizeof(*result)) == sizeof(*result) &&
        result->pbi_uid == getuid();
}
static bool same_process(pid_t pid, const struct proc_bsdinfo *original) {
    struct proc_bsdinfo now = {0};
    return same_owner(pid, &now) && now.pbi_start_tvsec == original->pbi_start_tvsec &&
        now.pbi_start_tvusec == original->pbi_start_tvusec;
}
static AudioObjectID process_for(pid_t pid) {
    AudioObjectPropertyAddress a = address(kAudioHardwarePropertyTranslatePIDToProcessObject, GLOBAL, MAIN);
    AudioObjectID process = kAudioObjectUnknown;
    UInt32 size = sizeof(process);
    if (AudioObjectGetPropertyData(SYSTEM, &a, sizeof(pid), &pid, &size, &process) != noErr || size != sizeof(process)) return kAudioObjectUnknown;
    return process;
}
static bool using_output(AudioObjectID process, AudioDeviceID output) {
    UInt32 bytes = 0;
    AudioDeviceID *devices = read_array(process, address(kAudioProcessPropertyDevices, OUTPUT, MAIN), &bytes);
    bool ok = devices && bytes == sizeof(*devices) && devices[0] == output;
    free(devices);
    return ok;
}
// Prevent concurrent experimental relays, independent of how callers start us.
// This lock remains an inert file in the user's private temporary directory.
static int acquire_tap_lock(pid_t pid) {
    char path[PATH_MAX];
    size_t n = confstr(_CS_DARWIN_USER_TEMP_DIR, path, sizeof(path));
    if (!n || n > sizeof(path)) return -1;
    int directory = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (directory < 0) return -1;
    struct stat ds;
    if (fstat(directory, &ds) || ds.st_uid != getuid() || (ds.st_mode & 0022)) {
        close(directory); return -1;
    }
    char filename[64];
    snprintf(filename, sizeof(filename), "signaldeck-audio-%d.lock", pid);
    int lock = openat(directory, filename, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
    close(directory);
    if (lock < 0) return -1;
    struct stat fs;
    if (fstat(lock, &fs) || fs.st_uid != getuid() || !S_ISREG(fs.st_mode) || fs.st_nlink != 1 ||
        (fs.st_mode & 0077) || flock(lock, LOCK_EX | LOCK_NB)) { close(lock); return -1; }
    return lock;
}
static int fail(const char *reason, OSStatus status) {
    fprintf(stderr, "%s (CoreAudio %d)\n", reason, (int)status);
    return 1;
}
static OSStatus render(AudioObjectID device, const AudioTimeStamp *now,
                      const AudioBufferList *input, const AudioTimeStamp *in_time,
                      AudioBufferList *output, const AudioTimeStamp *out_time, void *data) {
    (void)device; (void)now; (void)in_time; (void)out_time;
    RenderState *state = data;
    // Output buffers are prezeroed by HAL. Refuse any unexpected layout.
    if (!input || !output || input->mNumberBuffers != 1 || output->mNumberBuffers != 1 ||
        input->mBuffers[0].mNumberChannels != 2 || output->mBuffers[0].mNumberChannels != 2 ||
        input->mBuffers[0].mDataByteSize != output->mBuffers[0].mDataByteSize ||
        input->mBuffers[0].mDataByteSize % (2 * sizeof(float)) != 0 || !input->mBuffers[0].mData ||
        !output->mBuffers[0].mData) {
        atomic_store_explicit(&state->failed, true, memory_order_relaxed);
        return noErr;
    }
    float target = (float)atomic_load_explicit(&state->target_percent, memory_order_relaxed) / 100.f;
    if (!sd_render_stereo(input->mBuffers[0].mData, output->mBuffers[0].mData,
                          input->mBuffers[0].mDataByteSize / (2 * sizeof(float)),
                          target, &state->current_gain, state->gain_step)) {
        atomic_store_explicit(&state->failed, true, memory_order_relaxed);
    }
    atomic_fetch_add_explicit(&state->callbacks, 1, memory_order_relaxed);
    return noErr;
}
static int close_tap(Tap *tap) {
    // If HAL teardown wedges, alarm kills this process. Private objects do not
    // persist across process launches; native audio should resume on release.
    alarm(5);
    OSStatus status = noErr;
    if (tap->started) {
        OSStatus e = AudioDeviceStop(tap->aggregate, tap->io);
        if (e != noErr) status = e;
    }
    if (tap->io) {
        OSStatus e = AudioDeviceDestroyIOProcID(tap->aggregate, tap->io);
        if (e != noErr) status = e;
    }
    if (tap->aggregate != kAudioObjectUnknown) {
        OSStatus e = AudioHardwareDestroyAggregateDevice(tap->aggregate);
        if (e != noErr) status = e;
    }
    if (tap->tap != kAudioObjectUnknown) {
        OSStatus e = AudioHardwareDestroyProcessTap(tap->tap);
        if (e != noErr) status = e;
    }
    alarm(0);
    return status == noErr ? 0 : fail("Tap teardown failed; exiting", status);
}
static int create_tap(Tap *tap, AudioObjectID process, NSString *uid,
                      AudioStreamBasicDescription original_format, RenderState *state) {
    CATapDescription *description = [[CATapDescription alloc] initWithProcesses:@[@(process)] andDeviceUID:uid withStream:0];
    description.name = @"SignalDeck experimental process tap";
    description.privateTap = YES;
    // Do not mute native audio unless the tap has an actual active reader.
    description.muteBehavior = CATapMutedWhenTapped;
    if (@available(macOS 26.0, *)) description.processRestoreEnabled = NO;
    OSStatus status = AudioHardwareCreateProcessTap(description, &tap->tap);
    if (status != noErr) return fail("Create tap", status);
    AudioStreamBasicDescription format = {0};
    if (!read_value(tap->tap, address(kAudioTapPropertyFormat, GLOBAL, MAIN), &format, sizeof(format)) ||
        !stereo_f32(format) || format.mSampleRate != original_format.mSampleRate) return fail("Unsupported tap format", -1);
    NSString *tap_uid = string_property(tap->tap, address(kAudioTapPropertyUID, GLOBAL, MAIN));
    if (!tap_uid.length) return fail("Missing tap UID", -1);
    NSDictionary *config = @{
        @kAudioAggregateDeviceNameKey: @"SignalDeck private experimental audio relay",
        @kAudioAggregateDeviceUIDKey: NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceIsPrivateKey: @YES,
        @kAudioAggregateDeviceSubDeviceListKey: @[@{@kAudioSubDeviceUIDKey:uid}],
        @kAudioAggregateDeviceMainSubDeviceKey: uid,
        @kAudioAggregateDeviceTapListKey: @[@{@kAudioSubTapUIDKey:tap_uid, @kAudioSubTapDriftCompensationKey:@YES}]
    };
    status = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)config, &tap->aggregate);
    if (status != noErr) return fail("Create private aggregate", status);
    AudioStreamBasicDescription input = {0}, output = {0};
    if (channel_count_scope(tap->aggregate, INPUT) != 2 || channel_count_scope(tap->aggregate, OUTPUT) != 2 ||
        !read_stream_format(tap->aggregate, INPUT, &input) || !read_stream_format(tap->aggregate, OUTPUT, &output) ||
        !stereo_f32(input) || !stereo_f32(output) || input.mSampleRate != format.mSampleRate || output.mSampleRate != format.mSampleRate) {
        return fail("Aggregate format unsupported (must contain exactly one stereo tap and output)", -1);
    }
    state->gain_step = 1.f / (float)(format.mSampleRate * .01); // approx 10ms full-scale ramp
    if (!atomic_is_lock_free(&state->target_percent) || !atomic_is_lock_free(&state->failed) || !atomic_is_lock_free(&state->callbacks)) return fail("Required realtime atomics not lock-free", -1);
    status = AudioDeviceCreateIOProcID(tap->aggregate, render, state, &tap->io);
    if (status != noErr) return fail("Create audio relay callback", status);
    if (stopping) return 1;
    status = AudioDeviceStart(tap->aggregate, tap->io);
    if (status != noErr) return fail("Start audio relay (permission may be missing)", status);
    tap->started = true;
    return 0;
}
static int run_commands(RenderState *state, pid_t pid, const struct proc_bsdinfo *identity,
                        AudioDeviceID output, AudioObjectID process) {
    char line[16] = {0};
    size_t used = 0;
    bool ready = false;
    unsigned last_callbacks = 0;
    uint64_t last_progress = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    while (!stopping) {
        // Periodic read-only check; kill this process if a HAL call hangs.
        alarm(5);
        if (!sd_allowed(pid,getppid()) || !same_process(pid, identity) || !using_output(process,output) || process_for(pid) != process || default_output() != output || !alive(output)) {
            fputs("Process exited or output changed; restoring native audio\n", stderr);
            return 0;
        }
        if (atomic_load_explicit(&state->failed, memory_order_relaxed)) return fail("Unsupported runtime buffer layout; restoring native audio", -1);
        if (!ready && atomic_load_explicit(&state->callbacks, memory_order_relaxed)) {
            printf("gain %d\n", atomic_load_explicit(&state->target_percent, memory_order_relaxed));
            fflush(stdout);
            ready = true;
        }
        unsigned callbacks=atomic_load_explicit(&state->callbacks,memory_order_relaxed);
        uint64_t now=clock_gettime_nsec_np(CLOCK_MONOTONIC);
        if (callbacks!=last_callbacks) { last_callbacks=callbacks; last_progress=now; }
        if (now-last_progress > 2000000000ull) return fail("No audio callback; restoring native audio", -1);
        struct pollfd fd = { .fd = STDIN_FILENO, .events = POLLIN };
        int result = poll(&fd, 1, 200);
        if (result < 0) { if (errno == EINTR) continue; perror("poll"); return 1; }
        if (result == 0) continue;
        if (!(fd.revents & POLLIN)) return 0; // EOF or closed parent
        char bytes[64];
        ssize_t n = read(STDIN_FILENO, bytes, sizeof(bytes));
        if (n <= 0) { if (n < 0 && errno == EINTR) continue; return n == 0 ? 0 : 1; }
        for (ssize_t i = 0; i < n; ++i) {
            if (bytes[i] != '\n') {
                if (bytes[i] == '\0' || used >= sizeof(line)-1) return fail("Invalid command; restoring native audio", -1);
                line[used++] = bytes[i]; continue;
            }
            line[used] = '\0';
            if (!strcmp(line,"stop")) return 0;
            uint32_t percent;
            if (!sd_parse_unsigned(line, 100, &percent)) return fail("Invalid gain; restoring native audio", -1);
            if (percent == 100) return 0; // 100 = no interception, not a bypassing relay
            atomic_store_explicit(&state->target_percent, (int)percent, memory_order_relaxed);
            printf("gain %u\n", percent);
            fflush(stdout);
            used = 0;
        }
    }
    return 0;
}
int main(int argc, char **argv) {
    @autoreleasepool {
        uint32_t pid_value, percent;
        if (argc != 4 || strcmp(argv[1], "--experimental") ||
            !sd_parse_unsigned(argv[2], INT_MAX, &pid_value) || pid_value <= 1 || pid_value == (uint32_t)getpid() ||
            !sd_parse_unsigned(argv[3], 99, &percent)) {
            fputs("usage: sd-audio-tap --experimental <active-pid> <0..99>; stdin gain or 'stop', EOF restores native audio\n", stderr);
            return 2;
        }
        // Never start without a live command input. This helper is not a daemon.
        struct pollfd in = { .fd = STDIN_FILENO, .events = POLLIN };
        if (poll(&in, 1, 0) < 0 || (in.revents & (POLLERR | POLLHUP | POLLNVAL))) return fail("Control channel unavailable", -1);
        signal(SIGINT, stop_requested);
        signal(SIGTERM, stop_requested);
        signal(SIGHUP, stop_requested);
        signal(SIGALRM, hard_timeout);
        signal(SIGPIPE, SIG_IGN);
        // Permit an explicit user permission prompt; no persistent capture by default.
        alarm(60);
        pid_t parent=getppid(); pthread_t guard;
        if(parent<=1 || pthread_create(&guard,NULL,watch_parent,(void *)(intptr_t)parent)!=0) return fail("Cannot guard relay owner",-1);
        pthread_detach(guard);
        pid_t pid = (pid_t)pid_value;
        struct proc_bsdinfo identity = {0};
        if (!sd_allowed(pid,parent) || !same_owner(pid, &identity)) return fail("Process must be owned by this user", -1);
        AudioObjectID process = process_for(pid);
        AudioDeviceID output = default_output();
        UInt32 running = 0;
        if (process == kAudioObjectUnknown || !output || !alive(output) || !using_output(process, output) ||
            !read_value(process, address(kAudioProcessPropertyIsRunningOutput, GLOBAL, MAIN), &running, sizeof(running)) || !running ||
            !sd_relay_output(output)) return fail("Requires active playback to a compatible stereo output", -1);
        NSString *uid = string_property(output, address(kAudioDevicePropertyDeviceUID, GLOBAL, MAIN));
        AudioStreamBasicDescription format = {0};
        if (!uid.length || !read_stream_format(output, OUTPUT, &format) || !stereo_f32(format)) return fail("Unsupported output format", -1);
        // Start already at the requested target gain so restored playback never
        // blasts at 100% before ramping down; smooth ramp still applies on changes.
        RenderState state = { .target_percent = (int)percent, .failed = false, .callbacks = 0, .current_gain = (float)percent / 100.f };
        sd_logf("tap", "start target=%d gain=%u", (int)pid, percent);
        Tap tap = { .tap = kAudioObjectUnknown, .aggregate = kAudioObjectUnknown };
        if (stopping || !sd_allowed(pid,parent) || !same_process(pid, &identity) || process_for(pid) != process) return 1;
        int lock = acquire_tap_lock(pid);
        if (lock < 0) return fail("Another experimental relay may already be running (or lock unavailable)", -1);
        int result = create_tap(&tap, process, uid, format, &state);
        if (result == 0) result = run_commands(&state, pid, &identity, output, process);
        if (!result && tap.started) {
        atomic_store(&state.target_percent,100);
        usleep(20000);
    }
    int cleanup = close_tap(&tap);
        close(lock);
        return result ? result : cleanup;
    }
}
