#import "permissions.h"
#import "menu_internal.h"
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#import <AVFoundation/AVFoundation.h>

// Strictly read-only status checks: NEVER triggers a system TCC prompt.
// Status values: 0 = not determined / on demand, 1 = granted, 2 = denied.

static int32_t camera_status_readonly(void) {
    AVAuthorizationStatus status=[AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status==AVAuthorizationStatusAuthorized) return 1;
    return status==AVAuthorizationStatusNotDetermined ? 0 : 2;

}

int32_t sd_perm_status(int32_t perm_id) {
    switch (perm_id) {
        case 0: // System Audio Recording (no public preflight API without creating tap)
            return 0;
        case 1: // Camera
            return camera_status_readonly();
        case 2: // Accessibility
            return AXIsProcessTrusted() ? 1 : 2;
        case 3: // Screen Recording
            return CGPreflightScreenCaptureAccess() ? 1 : 2;
        default:
            return 0;
    }
}

const char *sd_perm_status_label(int32_t perm_id) {
    int32_t st = sd_perm_status(perm_id);
    if (perm_id == 0) return "On demand";
    if (st == 1) return "Granted";
    if (st == 2) return "Not granted";
    return "Not requested";
}

void sd_perm_request(int32_t perm_id) {
    switch (perm_id) {
        case 0: // System Audio Recording: no standalone prompt API without starting tap
            sd_perm_open_settings(0);
            break;
        case 1: {
            if (camera_status_readonly()==2) { sd_perm_open_settings(1); break; }
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
                dispatch_async(dispatch_get_main_queue(), ^{ sd_ui_pump_blood(); });
            }];
            break;
        }
        case 2: { // Accessibility: native macOS prompt includes an Open System Settings button.
            NSDictionary *opts = @{ (__bridge id)kAXTrustedCheckOptionPrompt : @YES };
            AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
            break;
        }
        case 3: { // Screen Recording: macOS shows the system prompt only once; open Settings on repeat clicks.
            if (CGPreflightScreenCaptureAccess()) break;
            NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
            if ([defaults boolForKey:@"SDScreenCaptureRequested"]) {
                sd_perm_open_settings(3);
            } else {
                [defaults setBool:YES forKey:@"SDScreenCaptureRequested"];
                CGRequestScreenCaptureAccess();
            }
            break;
        }
        default:
            break;
    }
}

void sd_perm_open_settings(int32_t perm_id) {
    NSString *urlString = nil;
    switch (perm_id) {
        case 0:
            urlString = @"x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture";
            break;
        case 1:
            urlString = @"x-apple.systempreferences:com.apple.preference.security?Privacy_Camera";
            break;
        case 2:
            urlString = @"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility";
            break;
        case 3:
            urlString = @"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture";
            break;
        default:
            return;
    }
    NSURL *url = [NSURL URLWithString:urlString];
    if (url) [NSWorkspace.sharedWorkspace openURL:url];
}
