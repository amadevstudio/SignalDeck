#ifndef SD_HOTKEY_H
#define SD_HOTKEY_H

#include <stdint.h>

typedef void (*sd_hotkey_cb)(void);

// Standard Carbon RegisterEventHotKey wrapper for global mic-mute shortcut.
// Never requires Accessibility permission (unlike CGEventTap).
int32_t sd_hotkey_register(uint32_t keycode, uint32_t modifiers, sd_hotkey_cb cb);
void sd_hotkey_unregister(void);

#endif
