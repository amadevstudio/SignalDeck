#import "permissions.h"
#import "menu_internal.h"
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>

// Strictly read-only status checks: NEVER triggers a system TCC prompt.
// Status values: 0 = not determined / on demand, 1 = granted, 2 = denied.

static int32_t camera_status_readonly(void) {
    // Dynamically look up AVCaptureDevice so Stage 1 doesn't hard-link AVFoundation
    // and never triggers a camera access prompt.
    Class cls = NSClassFromString(@"AVCaptureDevice");
    if (!cls) {
        dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
        cls = NSClassFromString(@"AVCaptureDevice");
    }
    if (!cls) return 0;
    SEL sel = NSSelectorFromString(@"authorizationStatusForMediaType:");
    if (![cls respondsToSelector:sel]) return 0;
    typedef NSInteger (*AuthFn)(id, SEL, NSString *);
    AuthFn fn = (AuthFn)[cls methodForSelector:sel];
    NSInteger st = fn(cls, sel, @"vide");
    if (st == 3) return 1; // AVAuthorizationStatusAuthorized
    if (st == 1 || st == 2) return 2; // Restricted / Denied
    return 0; // NotDetermined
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
        case 1: { // Camera: real native AVFoundation prompt (lazy on user click)
            Class cls = NSClassFromString(@"AVCaptureDevice");
            if (!cls) {
                dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
                cls = NSClassFromString(@"AVCaptureDevice");
            }
            SEL sel = NSSelectorFromString(@"requestAccessForMediaType:completionHandler:");
            if (cls && [cls respondsToSelector:sel]) {
                typedef void (*ReqFn)(id, SEL, NSString *, void (^)(BOOL));
                ReqFn fn = (ReqFn)[cls methodForSelector:sel];
                fn(cls, sel, @"vide", ^(__unused BOOL granted) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        sd_ui_pump_blood();
                    });
                });
            } else {
                sd_perm_open_settings(1);
            }
            break;
        }
        case 2: { // Accessibility: native macOS prompt + jumps to Privacy -> Accessibility
            NSDictionary *opts = @{ (__bridge id)kAXTrustedCheckOptionPrompt : @YES };
            AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
            break;
        }
        case 3: { // Screen Recording: native macOS prompt
            CGRequestScreenCaptureAccess();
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
