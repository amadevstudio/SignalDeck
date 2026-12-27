#import "menu_internal.h"
#import <CoreAudio/CoreAudio.h>

BOOL sd_login_event(NSAppleEventDescriptor *event) {
    return event.eventID == kAEOpenApplication &&
        ([event paramDescriptorForKeyword:keyAELaunchedAsLogInItem] ||
         [event paramDescriptorForKeyword:keyAEPropData].enumCodeValue == keyAELaunchedAsLogInItem);
}

BOOL sd_shake(SDShake *g, NSPoint point, double seconds, BOOL draggingFile) {
    if (!draggingFile || !g->time || seconds-g->time > .34) {
        *g = (SDShake){.pivot=point,.time=draggingFile ? seconds : 0};
        return NO;
    }
    CGFloat dx = point.x-g->pivot.x, dy = point.y-g->pivot.y;
    if (MAX(fabs(dx),fabs(dy)) < 36) return NO;
    int axis = fabs(dx)>fabs(dy) ? 1:2;
    int direction = (axis==1 ? dx:dy)>0 ? 1:-1;
    if (axis != g->axis) g->turns=0;
    else if (direction != g->direction) g->turns++;
    g->axis=axis; g->direction=direction; g->pivot=point; g->time=seconds;
    if (g->turns < 3) return NO;
    *g=(SDShake){0};
    return YES;
}

int32_t sd_menu_mic_mute(int32_t request) {
    AudioObjectPropertyAddress addr = {kAudioHardwarePropertyDefaultInputDevice,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    AudioDeviceID input = kAudioObjectUnknown;
    UInt32 size = sizeof input;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject,&addr,0,NULL,&size,&input) || !input) return -1;
    addr = (AudioObjectPropertyAddress){kAudioDevicePropertyMute,kAudioDevicePropertyScopeInput,kAudioObjectPropertyElementMain};
    Boolean writable = false;
    if (AudioObjectIsPropertySettable(input,&addr,&writable) || !writable) return -1;
    UInt32 muted = request == 1;
    if (request >= 0 && AudioObjectSetPropertyData(input,&addr,0,NULL,sizeof muted,&muted)) return -1;
    size = sizeof muted;
    if (AudioObjectGetPropertyData(input,&addr,0,NULL,&size,&muted)) return -1;
    return muted != 0;
}

NSString *sd_theme_command(NSInteger theme) {
    if (theme != 1 && theme != 2) return nil;
    return [NSString stringWithFormat:@"tell application \"System Events\" to tell appearance preferences to set dark mode to %@",theme==2?@"true":@"false"];
}

// Serialize explicit clicks. Never change macOS appearance at login or on a preference reload.
void sd_change_theme(NSInteger theme) {
    static NSOperationQueue *queue;
    if (!queue) { queue=[NSOperationQueue new]; queue.maxConcurrentOperationCount=1; }
    NSString *command=sd_theme_command(theme);
    [queue addOperationWithBlock:^{
        BOOL ok=YES;
        if (command) {
            NSTask *task=[NSTask new];
            task.executableURL=[NSURL fileURLWithPath:@"/usr/bin/osascript"];
            task.arguments=@[@"-e",command];
            ok=[task launchAndReturnError:NULL];
            if (ok) { [task waitUntilExit]; ok=task.terminationStatus==0; }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) {
                sd_ui_enqueue([NSString stringWithFormat:@"appearance\t0\t%ld",(long)theme]);
                sd_ui_pump_blood();
            } else {
                NSAlert *alert=[NSAlert new];
                alert.messageText=@"Couldn’t change macOS appearance";
                alert.informativeText=@"Allow SignalDeck to control System Events in Privacy & Security → Automation.";
                [alert runModal];
            }
            sd_refresh_panels();
        });
    }];
}
