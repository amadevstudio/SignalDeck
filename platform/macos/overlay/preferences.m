#import "menu_internal.h"
#import <ServiceManagement/ServiceManagement.h>
#include <libproc.h>
#include <unistd.h>
#include "../log.h"
#define SD_APP_IDENTITY
#import "../audio/identity.h"

static NSString *const gainsKey = @"SDAppGains";
static int32_t cachedHasGains = -1;

void sd_ui_reset_gain_cache(void) {
    cachedHasGains = -1;
}

static NSString *gainKey(pid_t pid) {
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (!sd_allowed(pid, getpid()) || proc_pidpath(pid, path, sizeof(path)) <= 0) return nil;
    NSString *root = sd_owner_path(pid, @(path));
    if (!root.length) return nil;
    NSString *identifier = [NSBundle bundleWithPath:root].bundleIdentifier;
    return identifier.length ? identifier : nil;
}

NSInteger sd_saved_gain(NSUserDefaults *store, NSString *key) {
    if (!key.length) return -1;
    NSNumber *value = [store dictionaryForKey:gainsKey][key];
    return [value isKindOfClass:NSNumber.class] && value.integerValue >= 0 && value.integerValue < 100 ? value.integerValue : -1;
}

void sd_save_gain(NSUserDefaults *store, NSString *key, NSInteger value) {
    if (!key.length || value < 0 || value > 100) return;
    NSMutableDictionary *gains = [[store dictionaryForKey:gainsKey] mutableCopy] ?: [NSMutableDictionary new];
    if (value == 100) [gains removeObjectForKey:key];
    else gains[key] = @(value);
    [store setObject:gains forKey:gainsKey];
    if (store == NSUserDefaults.standardUserDefaults) {
        cachedHasGains = gains.count > 0 ? 1 : 0;
        sd_logf("gain", "save %s=%ld total=%lu", key.UTF8String, (long)value, (unsigned long)gains.count);
    }
}

int32_t sd_menu_gain(int32_t pid) {
    return (int32_t)sd_saved_gain(NSUserDefaults.standardUserDefaults, gainKey(pid));
}

int32_t sd_menu_has_gains(void) {
    if (cachedHasGains < 0) {
        cachedHasGains = [NSUserDefaults.standardUserDefaults dictionaryForKey:gainsKey].count > 0 ? 1 : 0;
    }
    return cachedHasGains;
}

void sd_menu_save_gain(int32_t pid, int32_t value) {
    sd_save_gain(NSUserDefaults.standardUserDefaults, gainKey(pid), value);
}

void sd_menu_clear_gains(void) {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:gainsKey];
    cachedHasGains = 0;
}

int32_t sd_menu_pinned(int32_t section) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (section == 2) {
        return [defaults objectForKey:@"SDShowMainIcon"] ? [defaults boolForKey:@"SDShowMainIcon"] : YES;
    }
    return [defaults boolForKey:section ? @"SDPinAudio" : @"SDPinDisplays"];
}

void sd_menu_pin(int32_t displays, int32_t audio) {
    [NSUserDefaults.standardUserDefaults setBool:displays forKey:@"SDPinDisplays"];
    [NSUserDefaults.standardUserDefaults setBool:audio forKey:@"SDPinAudio"];
    sd_ui_set_pins(displays != 0, audio != 0);
}

void sd_menu_pin_main(int32_t show) {
    [NSUserDefaults.standardUserDefaults setBool:show != 0 forKey:@"SDShowMainIcon"];
    sd_ui_set_main_icon(show != 0);
}

int32_t sd_menu_appearance(void) {
    NSInteger value = [NSUserDefaults.standardUserDefaults integerForKey:@"SDTheme"];
    return value >= 0 && value <= 2 ? (int32_t)value : 0;
}

int32_t sd_menu_floating(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"SDKeepOnTop"];
}

int32_t sd_menu_autostart(void) {
    return SMAppService.mainAppService.status == SMAppServiceStatusEnabled ? 1 : 0;
}

int32_t sd_menu_set_autostart(int32_t enabled) {
    @autoreleasepool {
        SMAppService *service = SMAppService.mainAppService;
        NSError *error = nil;
        BOOL ok = enabled ? [service registerAndReturnError:&error] : [service unregisterAndReturnError:&error];
        SMAppServiceStatus status = service.status;
        if (!ok || error) {
            sd_logf("autostart", "set=%d ok=%d status=%ld err=%s",
                    enabled, ok, (long)status, error ? error.localizedDescription.UTF8String : "none");
        }
        if (enabled && status == SMAppServiceStatusRequiresApproval) {
            [SMAppService openSystemSettingsLoginItems];
            return 0;
        }
        if (enabled && status != SMAppServiceStatusEnabled && error) {
            NSAlert *alert = [NSAlert new];
            alert.messageText = @"Couldn’t enable Launch at login";
            alert.informativeText = [NSString stringWithFormat:@"%@\n\nIf an older copy of SignalDeck is registered in Login Items, remove it or open SignalDeck from /Applications.", error.localizedDescription ?: @"Registration rejected by macOS."];
            [alert addButtonWithTitle:@"Open Login Items"];
            [alert addButtonWithTitle:@"OK"];
            if ([alert runModal] == NSAlertFirstButtonReturn) {
                [SMAppService openSystemSettingsLoginItems];
            }
        }
        return status == SMAppServiceStatusEnabled ? 1 : 0;
    }
}

void sd_ui_apply_hide_dock(int32_t hide) {
    NSApplicationActivationPolicy policy = hide ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular;
    if (NSApp.activationPolicy != policy) {
        NSWindow *win = sd_ui_window();
        BOOL wasVisible = win && win.visible;
        [NSApp setActivationPolicy:policy];
        // Switching activation policy on macOS deactivates the app and can hide an open window.
        if (wasVisible) {
            [win makeKeyAndOrderFront:nil];
            [NSApp activate];
        }
    }
}

int32_t sd_menu_hide_dock(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"SDHideDock"] ? 1 : 0;
}

void sd_menu_set_hide_dock(int32_t hide) {
    [NSUserDefaults.standardUserDefaults setBool:hide != 0 forKey:@"SDHideDock"];
    sd_ui_apply_hide_dock(hide != 0 ? 1 : 0);
}

static NSString *moduleKey(int32_t id) {
    return [NSString stringWithFormat:@"SDModuleEnabled_%d", id];
}

int32_t sd_menu_module_enabled(int32_t id, int32_t default_val) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *key = moduleKey(id);
    return [defaults objectForKey:key] ? ([defaults boolForKey:key] ? 1 : 0) : (default_val ? 1 : 0);
}

void sd_menu_set_module_enabled(int32_t id, int32_t enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled != 0 forKey:moduleKey(id)];
}

int32_t sd_menu_telemetry_interval(void) {
    NSInteger val = [NSUserDefaults.standardUserDefaults integerForKey:@"SDTelemetryIntervalMs"];
    if (val < 500 || val > 60000) return 2000;
    return (int32_t)val;
}

int32_t sd_menu_set_telemetry_interval(int32_t ms) {
    int32_t clamped = ms < 500 ? 500 : (ms > 60000 ? 60000 : ms);
    [NSUserDefaults.standardUserDefaults setInteger:clamped forKey:@"SDTelemetryIntervalMs"];
    return clamped;
}

void sd_ui_apply_preferences(int32_t theme, int32_t floating) {
    NSAppearance *appAppearance = theme == 0 ? nil : [NSAppearance appearanceNamed:theme == 1 ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua];
    NSApp.appearance = appAppearance;
    sd_ui_window().appearance = appAppearance;
    sd_ui_menu_panel().appearance = appAppearance;
    sd_ui_window().level = floating ? NSFloatingWindowLevel : NSNormalWindowLevel;
    SDPanel *main = sd_ui_main_panel();
    SDPanel *small = sd_ui_small_panel();
    main.view.needsDisplay = YES;
    small.view.needsDisplay = YES;
    [main.view.effectiveAppearance performAsCurrentDrawingAppearance:^{
        if (main.selection.layer) main.selection.layer.backgroundColor = NSColor.controlAccentColor.CGColor;
    }];
    [small.view.effectiveAppearance performAsCurrentDrawingAppearance:^{
        if (small.selection.layer) small.selection.layer.backgroundColor = NSColor.controlAccentColor.CGColor;
    }];
}

void sd_menu_preferences(int32_t theme, int32_t floating) {
    [NSUserDefaults.standardUserDefaults setInteger:theme forKey:@"SDTheme"];
    [NSUserDefaults.standardUserDefaults setBool:floating forKey:@"SDKeepOnTop"];
    sd_ui_apply_preferences(theme, floating);
}
