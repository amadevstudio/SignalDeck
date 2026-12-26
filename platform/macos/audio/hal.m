#import "hal.h"
#include <stdlib.h>

AudioObjectPropertyAddress address(AudioObjectPropertySelector selector,
                                           AudioObjectPropertyScope scope,
                                           AudioObjectPropertyElement element) {
    return (AudioObjectPropertyAddress){selector, scope, element};
}
bool read_value(AudioObjectID object, AudioObjectPropertyAddress a,
                       void *value, UInt32 length) {
    if (!AudioObjectHasProperty(object, &a)) return false;
    UInt32 actual = length;
    return AudioObjectGetPropertyData(object, &a, 0, NULL, &actual, value) == noErr && actual == length;
}
bool writable(AudioObjectID object, AudioObjectPropertyAddress a) {
    Boolean can_set = false;
    return AudioObjectHasProperty(object, &a) &&
        AudioObjectIsPropertySettable(object, &a, &can_set) == noErr && can_set;
}
void *read_array(AudioObjectID object, AudioObjectPropertyAddress a, UInt32 *length) {
    *length = 0;
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(object, &a, 0, NULL, &size) != noErr ||
        !size || size > MAX_PROPERTY_BYTES) return NULL;
    void *result = calloc(1, size);
    if (!result) return NULL;
    UInt32 actual = size;
    if (AudioObjectGetPropertyData(object, &a, 0, NULL, &actual, result) != noErr || actual > size) {
        free(result);
        return NULL;
    }
    *length = actual;
    return result;
}
UInt32 channel_count_scope(AudioObjectID device, AudioObjectPropertyScope scope) {
    UInt32 bytes = 0;
    AudioObjectPropertyAddress a = address(kAudioDevicePropertyStreamConfiguration, scope, MAIN);
    if (AudioObjectGetPropertyDataSize(device, &a, 0, NULL, &bytes) != noErr) return UINT32_MAX;
    if (!bytes) return 0;
    AudioBufferList *list = read_array(device, a, &bytes);
    UInt32 count = UINT32_MAX;
    if (list && bytes >= offsetof(AudioBufferList, mBuffers)) {
        size_t available = (bytes - offsetof(AudioBufferList, mBuffers)) / sizeof(AudioBuffer);
        if (list->mNumberBuffers <= available) {
            count = 0;
            for (UInt32 i = 0; i < list->mNumberBuffers; ++i) {
                UInt32 n = list->mBuffers[i].mNumberChannels;
                if (n > MAX_CHANNELS - count) { count = UINT32_MAX; break; }
                count += n;
            }
        }
    }
    free(list);
    return count;
}
UInt32 channel_count(AudioObjectID device) {
    UInt32 count = channel_count_scope(device, OUTPUT);
    return count == UINT32_MAX ? 0 : count;
}
bool alive(AudioObjectID device) {
    UInt32 value = 0;
    return read_value(device, address(kAudioDevicePropertyDeviceIsAlive, GLOBAL, MAIN), &value, sizeof(value)) && value != 0;
}
AudioObjectID *device_list(UInt32 *count) {
    UInt32 size = 0;
    AudioObjectID *list = read_array(SYSTEM, address(kAudioHardwarePropertyDevices, GLOBAL, MAIN), &size);
    if (size % sizeof(*list) != 0) { free(list); list = NULL; size = 0; }
    *count = size / (UInt32)sizeof(*list);
    return list;
}
bool known_output(AudioObjectID device) {
    UInt32 count;
    AudioObjectID *list = device_list(&count);
    bool found = false;
    for (UInt32 i = 0; i < count; ++i) if (list[i] == device) { found = true; break; }
    free(list);
    return found && alive(device) && channel_count(device) != 0;
}
AudioObjectID default_output(void) {
    AudioObjectID current = kAudioObjectUnknown;
    read_value(SYSTEM, address(kAudioHardwarePropertyDefaultOutputDevice, GLOBAL, MAIN), &current, sizeof(current));
    return current;
}
NSString *string_property(AudioObjectID object, AudioObjectPropertyAddress a) {
    CFStringRef result = NULL;
    if (!read_value(object, a, &result, sizeof(result)) || !result) return nil;
    return CFBridgingRelease(result);
}

bool sd_relay_output(AudioDeviceID output) {
    UInt32 transport=0;
    return output && alive(output) &&
        read_value(output,address(kAudioDevicePropertyTransportType,GLOBAL,MAIN),&transport,sizeof(transport)) &&
        sd_relay_layout(transport,channel_count_scope(output,INPUT),channel_count_scope(output,OUTPUT));
}
