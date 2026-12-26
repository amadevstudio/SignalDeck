#ifndef SD_AUDIO_HAL_H
#define SD_AUDIO_HAL_H
#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>
#define GLOBAL kAudioObjectPropertyScopeGlobal
#define OUTPUT kAudioDevicePropertyScopeOutput
#define INPUT kAudioDevicePropertyScopeInput
#define MAIN kAudioObjectPropertyElementMain
#define SYSTEM kAudioObjectSystemObject
#define MAX_CHANNELS 256u
#define MAX_PROPERTY_BYTES (1024u * 1024u)
AudioObjectPropertyAddress address(AudioObjectPropertySelector, AudioObjectPropertyScope, AudioObjectPropertyElement);
bool read_value(AudioObjectID, AudioObjectPropertyAddress, void *, UInt32);
bool writable(AudioObjectID, AudioObjectPropertyAddress);
void *read_array(AudioObjectID, AudioObjectPropertyAddress, UInt32 *);
// UINT32_MAX = unavailable or malformed configuration.
UInt32 channel_count_scope(AudioObjectID, AudioObjectPropertyScope);
UInt32 channel_count(AudioObjectID);
bool alive(AudioObjectID);
AudioObjectID *device_list(UInt32 *);
bool known_output(AudioObjectID);
AudioObjectID default_output(void);
NSString *string_property(AudioObjectID, AudioObjectPropertyAddress);
static inline bool sd_relay_layout(UInt32 transport, UInt32 inputs, UInt32 outputs) {
    return inputs==0 && outputs==2 &&
        (transport==kAudioDeviceTransportTypeBuiltIn ||
         transport==kAudioDeviceTransportTypeDisplayPort ||
         transport==kAudioDeviceTransportTypeHDMI);
}
bool sd_relay_output(AudioDeviceID output);
#endif
