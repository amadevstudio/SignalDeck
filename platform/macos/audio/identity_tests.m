#import "hal.h"
#import <AppKit/AppKit.h>
#include <assert.h>
#define SD_APP_IDENTITY
#include "identity.h"
int main(void) {
    @autoreleasepool {
        for (NSString *name in @[@"SignalDeck",@"sd-audio",@"sd-audio-tap",@"sd-displays"])
            assert(sd_internal(name.UTF8String));
        assert(!sd_internal("Player"));
        assert(sd_web_owner(@"Yandex Music Graphics and Media", @"Yandex Music"));
        assert(!sd_web_owner(@"Yandex Music Graphics and Media", @"Yandex"));
        assert(!sd_web_owner(@"Player Helper", @"Player"));
        assert(sd_relay_layout(kAudioDeviceTransportTypeDisplayPort,0,2));
        assert(sd_relay_layout(kAudioDeviceTransportTypeBuiltIn,0,2));
        assert(!sd_relay_layout(kAudioDeviceTransportTypeAggregate,0,2));
        assert(!sd_relay_layout(kAudioDeviceTransportTypeHDMI,2,2));
        assert(!sd_relay_layout(kAudioDeviceTransportTypeHDMI,0,6));
        assert(!sd_allowed(getpid(), getpid()));
        NSString *root = @"/Applications/Player.app";
        assert([sd_application([root stringByAppendingString:@"/Contents/Frameworks/Player Helper.app/Contents/MacOS/Helper"]) isEqual:root]);
        assert([sd_application(@"/usr/bin/afplay") length]==0);
    }
}
