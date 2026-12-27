#import "menu_internal.h"
#import <CoreAudio/CoreAudio.h>
#include "../audio/hotkey.h"
#include <Carbon/Carbon.h>
#include <dlfcn.h>

BOOL sd_login_event(NSAppleEventDescriptor *event) {
    return event.eventID == kAEOpenApplication &&
        ([event paramDescriptorForKeyword:keyAELaunchedAsLogInItem] ||
         [event paramDescriptorForKeyword:keyAEPropData].enumCodeValue == keyAELaunchedAsLogInItem);
}

BOOL sd_shake(SDShake *g, NSPoint point, double seconds, BOOL draggingFile) {
    if (!draggingFile || !g->time || seconds-g->time > 0.50) {
        *g = (SDShake){.pivot=point,.time=draggingFile ? seconds : 0};
        return NO;
    }
    CGFloat dx = point.x-g->pivot.x, dy = point.y-g->pivot.y;
    if (MAX(fabs(dx),fabs(dy)) < 28) return NO;
    int axis = fabs(dx) >= fabs(dy) ? 1 : 2;
    int direction = (axis==1 ? dx : dy) > 0 ? 1 : -1;
    // Ignore minor perpendicular drift instead of resetting turns.
    if (g->axis && axis != g->axis) return NO;
    if (direction != g->direction && g->direction != 0) g->turns++;
    g->axis=axis; g->direction=direction; g->pivot=point; g->time=seconds;
    if (g->turns < 2) return NO;
    *g=(SDShake){0};
    return YES;
}

static BOOL gMicMuteHeld = NO;
static BOOL gMicListenerInstalled = NO;

static NSString *savedMicVolKey(AudioDeviceID device, AudioObjectPropertyElement elem) {
    return [NSString stringWithFormat:@"SDSavedMicVol.%u.%u", (unsigned)device, (unsigned)elem];
}

static int32_t apply_mute_prop(AudioDeviceID input, AudioObjectPropertyElement elem, int32_t request) {
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput, elem};
    Boolean writable = false;
    if (AudioObjectIsPropertySettable(input, &addr, &writable) || !writable) return -1;
    UInt32 muted = (request == 1) ? 1u : 0u;
    if (request >= 0 && AudioObjectSetPropertyData(input, &addr, 0, NULL, sizeof muted, &muted)) return -1;
    UInt32 size = sizeof muted;
    if (AudioObjectGetPropertyData(input, &addr, 0, NULL, &size, &muted)) return -1;
    return muted != 0;
}

static int32_t apply_volume_fallback(AudioDeviceID input, AudioObjectPropertyElement elem, int32_t request) {
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeInput, elem};
    Boolean writable = false;
    if (AudioObjectIsPropertySettable(input, &addr, &writable) || !writable) return -1;
    Float32 cur = 0.0f;
    UInt32 size = sizeof cur;
    if (AudioObjectGetPropertyData(input, &addr, 0, NULL, &size, &cur)) return -1;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *key = savedMicVolKey(input, elem);
    if (request == 1) {
        if (cur > 0.001f) [defaults setFloat:cur forKey:key];
        Float32 zero = 0.0f;
        if (AudioObjectSetPropertyData(input, &addr, 0, NULL, sizeof zero, &zero)) return -1;
        cur = zero;
    } else if (request == 0) {
        Float32 restore = [defaults objectForKey:key] ? [defaults floatForKey:key] : 1.0f;
        if (restore < 0.05f || restore > 1.0f) restore = 1.0f;
        if (AudioObjectSetPropertyData(input, &addr, 0, NULL, sizeof restore, &restore)) return -1;
        [defaults removeObjectForKey:key];
        cur = restore;
    }
    return cur <= 0.001f ? 1 : 0;
}

static int32_t apply_mic_mute_to_device(AudioDeviceID input, int32_t request) {
    // 1. Hardware mute on main element.
    int32_t res = apply_mute_prop(input, kAudioObjectPropertyElementMain, request);
    if (res >= 0) return res;
    // 2. Per-channel hardware mute fallback (channels 1, 2 for stereo USB/headset mics).
    int32_t ch1 = apply_mute_prop(input, 1, request);
    int32_t ch2 = apply_mute_prop(input, 2, request);
    if (ch1 >= 0 || ch2 >= 0) return (ch1 == 1 || ch2 == 1) ? 1 : 0;
    // 3. VolumeScalar fallback (saves previous gain in NSUserDefaults before setting 0.0).
    res = apply_volume_fallback(input, kAudioObjectPropertyElementMain, request);
    if (res >= 0) return res;
    ch1 = apply_volume_fallback(input, 1, request);
    ch2 = apply_volume_fallback(input, 2, request);
    if (ch1 >= 0 || ch2 >= 0) return (ch1 == 1 || ch2 == 1) ? 1 : 0;
    return -1;
}

static void install_mic_device_listener(void) {
    if (gMicListenerInstalled) return;
    gMicListenerInstalled = YES;
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyDefaultInputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &addr, dispatch_get_main_queue(),
        ^(UInt32 inNumberAddresses, const AudioObjectPropertyAddress *inAddresses) {
            (void)inNumberAddresses;
            (void)inAddresses;
            if (!gMicMuteHeld) return;
            AudioObjectPropertyAddress defAddr = {
                kAudioHardwarePropertyDefaultInputDevice,
                kAudioObjectPropertyScopeGlobal,
                kAudioObjectPropertyElementMain
            };
            AudioDeviceID next = kAudioObjectUnknown;
            UInt32 sz = sizeof next;
            if (!AudioObjectGetPropertyData(kAudioObjectSystemObject, &defAddr, 0, NULL, &sz, &next) && next) {
                apply_mic_mute_to_device(next, 1);
            }
            sd_refresh_panels();
        });
}

int32_t sd_menu_mic_mute(int32_t request) {
    AudioObjectPropertyAddress addr = {kAudioHardwarePropertyDefaultInputDevice,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    AudioDeviceID input = kAudioObjectUnknown;
    UInt32 size = sizeof input;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject,&addr,0,NULL,&size,&input) || !input) return -1;
    if (request == 1) {
        gMicMuteHeld = YES;
        install_mic_device_listener();
    } else if (request == 0) {
        gMicMuteHeld = NO;
    }
    return apply_mic_mute_to_device(input, request);
}

static void on_mic_hotkey(void) {
    int32_t cur = sd_menu_mic_mute(-1);
    if (cur >= 0) sd_menu_mic_mute(cur == 1 ? 0 : 1);
    sd_refresh_panels();
}

BOOL sd_mic_hotkey_enabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"SDMicHotkeyEnabled"];
}

void sd_mic_hotkey_set(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:@"SDMicHotkeyEnabled"];
    if (enabled) {
        sd_hotkey_register((uint32_t)kVK_ANSI_M, (uint32_t)(controlKey | optionKey), on_mic_hotkey);
    } else {
        sd_hotkey_unregister();
    }
}

NSString *sd_theme_command(NSInteger theme) {
    if (theme != 1 && theme != 2) return nil;
    return [NSString stringWithFormat:@"tell application \"System Events\" to tell appearance preferences to set dark mode to %@",theme==2?@"true":@"false"];
}

typedef bool (*sd_sls_get_bool_fn)(void);
typedef void (*sd_sls_set_bool_fn)(bool);

typedef struct {
    BOOL loaded;
    sd_sls_get_bool_fn get_auto;
    sd_sls_set_bool_fn set_auto;
    sd_sls_get_bool_fn get_dark;
    sd_sls_set_bool_fn set_dark;
} SDSkyLightTheme;

static SDSkyLightTheme *skylight_theme(void) {
    static SDSkyLightTheme sl;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        if (!h) return;
        sl.get_auto = (sd_sls_get_bool_fn)dlsym(h, "SLSGetAppearanceThemeSwitchesAutomatically");
        sl.set_auto = (sd_sls_set_bool_fn)dlsym(h, "SLSSetAppearanceThemeSwitchesAutomatically");
        sl.get_dark = (sd_sls_get_bool_fn)dlsym(h, "SLSGetAppearanceThemeLegacy");
        sl.set_dark = (sd_sls_set_bool_fn)dlsym(h, "SLSSetAppearanceThemeLegacy");
        sl.loaded = (sl.get_auto && sl.set_auto && sl.get_dark && sl.set_dark);
    });
    return &sl;
}

NSInteger sd_system_theme_mode(void) {
    SDSkyLightTheme *sl = skylight_theme();
    if (sl->loaded) {
        if (sl->get_auto()) return 0; // Auto
        return sl->get_dark() ? 2 : 1;
    }
    return sd_menu_appearance();
}

// Serialize explicit clicks. Uses SkyLight for true Auto/Light/Dark switching without osascript;
// falls back to System Events osascript for Light/Dark only if SkyLight symbols disappear.
void sd_change_theme(NSInteger theme) {
    static NSOperationQueue *queue;
    if (!queue) { queue=[NSOperationQueue new]; queue.maxConcurrentOperationCount=1; }
    NSInteger clamped = (theme >= 0 && theme <= 2) ? theme : 0;
    [queue addOperationWithBlock:^{
        BOOL ok = NO;
        SDSkyLightTheme *sl = skylight_theme();
        if (sl->loaded) {
            if (clamped == 0) {
                sl->set_auto(true);
            } else {
                sl->set_auto(false);
                sl->set_dark(clamped == 2);
            }
            ok = YES;
        } else {
            NSString *command = sd_theme_command(clamped);
            if (!command) {
                ok = YES;
            } else {
                NSTask *task = [NSTask new];
                task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/osascript"];
                task.arguments = @[@"-e", command];
                ok = [task launchAndReturnError:NULL];
                if (ok) { [task waitUntilExit]; ok = task.terminationStatus == 0; }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) {
                sd_ui_enqueue([NSString stringWithFormat:@"appearance\t0\t%ld", (long)clamped]);
                sd_ui_pump_blood();
            } else {
                NSAlert *alert = [NSAlert new];
                alert.messageText = @"Couldn’t change macOS appearance";
                alert.informativeText = @"Allow SignalDeck to control System Events in Privacy & Security → Automation.";
                [alert runModal];
            }
            sd_refresh_panels();
        });
    }];
}
