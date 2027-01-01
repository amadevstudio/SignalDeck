#ifndef SD_MENU_INTERNAL_H
#define SD_MENU_INTERNAL_H

#import <AppKit/AppKit.h>
#include <stdint.h>
#include <stddef.h>

@interface SDPopupBackdrop : NSVisualEffectView
@end

// Public C ABI called from Blood FFI (platform/macos/jobs.blood)
int32_t sd_menu_install(void);
void sd_menu_snapshot(const uint8_t *bytes, size_t n);
int32_t sd_menu_poll(uint8_t *out, size_t cap);
void sd_menu_raise(void);
void sd_menu_remove(void);
void sd_menu_wait(int32_t ms, uint64_t pump_box);
int32_t sd_menu_audio_visible(void);
int32_t sd_menu_system_visible(void);
int32_t sd_menu_network_visible(void);
int32_t sd_menu_disks_visible(void);
int32_t sd_menu_ports_visible(void);

int32_t sd_menu_gain(int32_t pid);
int32_t sd_menu_has_gains(void);
void sd_menu_save_gain(int32_t pid, int32_t value);
void sd_menu_clear_gains(void);
int32_t sd_menu_pinned(int32_t section);
void sd_menu_pin(int32_t displays, int32_t audio);
void sd_menu_pin_main(int32_t show);
int32_t sd_menu_appearance(void);
int32_t sd_menu_floating(void);
int32_t sd_menu_autostart(void);
int32_t sd_menu_set_autostart(int32_t enabled);
int32_t sd_menu_hide_dock(void);
void sd_menu_set_hide_dock(int32_t hide);
int32_t sd_menu_module_enabled(int32_t id, int32_t default_val);
void sd_menu_set_module_enabled(int32_t id, int32_t enabled);
int32_t sd_menu_telemetry_interval(void);
int32_t sd_menu_set_telemetry_interval(int32_t ms);
void sd_menu_preferences(int32_t theme, int32_t floating);

// View classes (panel_view.m)
@interface SDMenuPanel : NSPanel
@end

@interface SDSlider : NSSlider
@property(nonatomic) BOOL dragging;
@property NSTextField *percent;
@property NSTextField *waiting;
- (void)change:(double)value;
@end

@class SDPanel;
@interface SDSurfaceView : NSView <NSDraggingDestination>
@property(nonatomic, weak) SDPanel *shelfPanel;
@end

@interface SDList : NSView
@end

@interface SDNavigationCell : NSButtonCell
@end

@interface SDTabCache : NSObject
@property SDList *body;
@property NSArray *structure;
@property NSMutableArray<SDSlider *> *sliders;
@property NSMutableArray<NSButton *> *outputs;
@property CGFloat measuredHeight;
@end

@interface SDPanel : NSViewController
@property NSViewController *sidebarController;
@property NSMutableArray<NSButton *> *tabs;
@property NSInteger selected;
@property NSView *selection;
@property NSView *navigation;
@property NSMutableArray<NSButton *> *outputs;
@property NSScrollView *scroll;
@property NSTextField *heading;
@property NSButton *refresh;
@property NSButton *pinButton;
@property NSSwitch *moduleSwitch;
@property NSMutableArray<SDSlider *> *sliders;
@property NSArray *structure;
@property NSMutableArray<SDTabCache *> *caches;
@property BOOL compact;
@property BOOL switching;
@property BOOL needsRender;
- (instancetype)initCompact:(BOOL)compact;
- (void)clearContent;
- (void)releaseCamera;
- (void)render:(NSString *)data;
- (void)renderIfNeeded;
- (void)tab:(NSButton *)sender;
- (void)layoutPanel;
- (void)syncShelfDropRegistration;
- (void)cancelShelfDrop;
- (void)open:(id)sender;
@end

// Coordinator helpers (menu.m)
BOOL sd_ui_motion(void);
void sd_ui_enqueue(NSString *event);
void sd_ui_enqueue_coalesced(NSString *prefix, NSString *event);
void sd_ui_pump_blood(void);
void sd_ui_ensure_tracking_pump(void);
void sd_ui_stop_tracking_pump(void);
void sd_ui_flush_deferred_renders(void);
void sd_ui_close_menu_panel(void);
BOOL sd_ui_menu_panel_should_close_on_resign(NSTimeInterval openedAt, NSTimeInterval now);
void sd_ui_position_menu_panel(NSSize size);
void sd_ui_open_settings(void);
BOOL sd_ui_status_context_click(NSEvent *event);
BOOL sd_ui_route_status_context_event(NSEvent *event, BOOL present);
NSMenu *sd_ui_status_context_menu(void);
NSStatusItem *sd_ui_status_item_for_button(NSStatusBarButton *button);
NSString *sd_ui_snapshot(void);
void sd_ui_set_snapshot(NSString *s);
void sd_ui_set_pins(BOOL displays, BOOL audio);
void sd_ui_set_main_icon(BOOL show);
void sd_ui_set_shelf_pinned(BOOL show);
void sd_ui_show_shelf_for_drag(BOOL leftButtonPressed, BOOL hasFile);
BOOL sd_ui_status_window(NSWindow *window);
NSStatusItem *sd_ui_section_item(NSString *section);
BOOL sd_ui_section_pinned(NSString *section);
void sd_ui_set_section_pinned(NSString *section, BOOL show);

// Accessors shared with preferences.m and menu_tests.m
SDPanel *sd_ui_main_panel(void);
SDPanel *sd_ui_small_panel(void);
NSWindow *sd_ui_window(void);
NSPanel *sd_ui_menu_panel(void);
NSStatusItem *sd_ui_main_item(void);
NSStatusItem *sd_ui_display_item(void);
NSStatusItem *sd_ui_audio_item(void);

// Canonical section/tab registry shared by panel_view.m and menu.m (DRY).
static inline NSArray<NSArray<NSString *> *> *sd_ui_sections(BOOL includeWindowOnly) {
    static NSArray<NSArray<NSString *> *> *compact;
    static NSArray<NSArray<NSString *> *> *full;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        compact = @[
            @[@"Displays", @"display"],
            @[@"Audio", @"speaker.wave.2"],
            @[@"System", @"cpu"],
            @[@"Network", @"network"],
            @[@"Disks", @"internaldrive"],
            @[@"Ports", @"dot.radiowaves.left.and.right"],
            @[@"AI Agents", @"sparkles"],
            @[@"Quick Toggles", @"switch.2"],
            @[@"Shelf", @"tray"],
            @[@"Camera", @"video"],
            @[@"Dock Preview", @"dock.rectangle"],
        ];
        full = [compact arrayByAddingObjectsFromArray:@[
            @[@"Folders", @"folder"],
            @[@"Settings", @"gearshape"],
        ]];
    });
    return includeWindowOnly ? full : compact;
}

static inline NSString *sd_ui_section_symbol(NSString *name) {
    for (NSArray<NSString *> *entry in sd_ui_sections(YES)) {
        if ([entry[0] isEqualToString:name]) return entry[1];
    }
    return nil;
}

// View helpers (panel_view.m / panel_rows.m)
void sd_ui_clear_icon_cache(void);
NSImage *sd_ui_icon_for_path(NSString *path, NSString *fallbackSymbol);
NSImage *sd_ui_icon_for_path_size(NSString *path, NSString *fallbackSymbol, CGFloat size);
NSImage *sd_ui_icon_for_pid(pid_t pid, NSString *fallbackSymbol);
NSImage *sd_ui_brand_status_icon(void);
NSColor *sd_ui_slider_fill(BOOL translucent, BOOL reduceTransparency);
BOOL sd_update_dashboard(NSView *body, NSArray *old, NSArray *rows);
CGFloat sd_ui_dynamic_row_height(NSArray<NSString *> *p);
void sd_ui_layout_shelf_drop(NSView *body, CGFloat viewportHeight);
// Shared validation and append-only reference handling for both Shelf surfaces.
NSArray<NSString *> *sd_shelf_drag_paths(id<NSDraggingInfo> sender, BOOL requireExisting);
BOOL sd_shelf_stage_paths(NSArray<NSString *> *paths);
BOOL sd_ui_add_dynamic_row(NSView *body, NSArray<NSString *> *p, CGFloat y, CGFloat width, id target, SEL action);

// Preferences helpers (preferences.m)
void sd_ui_reset_gain_cache(void);
void sd_ui_apply_preferences(int32_t theme, int32_t floating);
void sd_ui_apply_hide_dock(int32_t hide);
NSInteger sd_saved_gain(NSUserDefaults *store, NSString *key);
void sd_save_gain(NSUserDefaults *store, NSString *key, NSInteger value);

// Permissions helpers (permissions.m)
int32_t sd_perm_status(int32_t perm_id);
void sd_perm_request(int32_t perm_id);
void sd_perm_open_settings(int32_t perm_id);

BOOL sd_login_event(NSAppleEventDescriptor *event);
typedef struct { NSPoint pivot; double time; int axis, direction, turns; } SDShake;
BOOL sd_shake(SDShake *g, NSPoint point, double seconds, BOOL draggingFile);
NSString *sd_theme_command(NSInteger theme);
NSInteger sd_system_theme_mode(void);
void sd_change_theme(NSInteger theme);
int32_t sd_menu_mic_mute(int32_t request);
BOOL sd_mic_hotkey_enabled(void);
void sd_mic_hotkey_set(BOOL enabled);
NSArray<NSDictionary *> *sd_profiles(NSUserDefaults *store, BOOL discover);
BOOL sd_profile_add(NSUserDefaults *store, NSString *provider, NSString *name, NSString *path);
void sd_profile_remove(NSUserDefaults *store, NSString *key);
void sd_manage_profile(NSString *command);
NSString *sd_camera_gravity(void);
NSArray *sd_shelf_remaining(NSArray *paths, NSArray *dragged, NSDragOperation operation);
int sd_permission_wait(int ms, BOOL visible);
NSPopUpButton *sd_camera_picker(NSRect frame);
// Cameras to try, best first: the chosen one, the macOS default, then any other.
NSArray<NSString *> *sd_camera_order(NSString *preferred, NSString *systemDefault, NSArray<NSString *> *available);
NSString *sd_camera_first_working(NSArray<NSString *> *order, BOOL (^open)(NSString *uid));
NSView *sd_camera_preview(NSRect frame);
BOOL sd_dock_hit_strip(NSPoint mouse, NSRect screenFrame, NSRect visibleFrame);
BOOL sd_dock_strip_contains(NSPoint point); // on the screen under `point`
BOOL sd_dock_hit_strip_for_orientation(NSPoint mouse, NSRect screenFrame, NSRect visibleFrame, NSString *orientation);
NSPoint sd_dock_popup_origin(NSRect iconFrame, NSSize popupSize, NSRect screenFrame, NSRect visibleFrame);
NSPoint sd_dock_popup_origin_for_orientation(NSRect iconFrame, NSSize popupSize, NSRect screenFrame, NSRect visibleFrame, NSString *orientation);
NSPoint sd_dock_popup_origin_for_orientation_gap(NSRect iconFrame, NSSize popupSize, NSRect screenFrame, NSRect visibleFrame, NSString *orientation, CGFloat bottomGap);
void sd_dock_preview_set_enabled(BOOL enabled);
void sd_dock_preview_show_for_pid(pid_t pid, NSRect anchorRect);
void sd_dock_preview_hide_soon(void);
void sd_refresh_panels(void);
NSArray *sd_release_row(void);
void sd_check_release(void);

BOOL sd_recent_login(BOOL enabled, NSTimeInterval elapsed);
NSDictionary *sd_parse_network_owner(NSDictionary *response);
NSArray *sd_network_owner_rows(NSArray *tiles);
void sd_lookup_network_owner(void);
void sd_start_network_check(NSURLSessionConfiguration *config);
NSArray *sd_group_ports(NSArray *rows, NSString *tag);
#endif
