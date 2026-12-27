#include "hotkey.h"
#include <Carbon/Carbon.h>

static EventHotKeyRef g_hotkey_ref = NULL;
static EventHandlerRef g_handler_ref = NULL;
static sd_hotkey_cb g_cb = NULL;

static OSStatus hotkey_handler(EventHandlerCallRef next, EventRef event, void *user) {
    (void)next; (void)event; (void)user;
    if (g_cb) g_cb();
    return noErr;
}

int32_t sd_hotkey_register(uint32_t keycode, uint32_t modifiers, sd_hotkey_cb cb) {
    sd_hotkey_unregister();
    g_cb = cb;
    EventTypeSpec spec = { kEventClassKeyboard, kEventHotKeyPressed };
    if (InstallApplicationEventHandler(&hotkey_handler, 1, &spec, NULL, &g_handler_ref) != noErr) {
        g_handler_ref = NULL;
        return -1;
    }
    EventHotKeyID hk_id = { 'SDMK', 1 };
    if (RegisterEventHotKey(keycode, modifiers, hk_id, GetApplicationEventTarget(), 0, &g_hotkey_ref) != noErr) {
        sd_hotkey_unregister();
        return -1;
    }
    return 0;
}

void sd_hotkey_unregister(void) {
    if (g_hotkey_ref) {
        UnregisterEventHotKey(g_hotkey_ref);
        g_hotkey_ref = NULL;
    }
    if (g_handler_ref) {
        RemoveEventHandler(g_handler_ref);
        g_handler_ref = NULL;
    }
    g_cb = NULL;
}
