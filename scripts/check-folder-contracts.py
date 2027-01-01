"""Cross-binary and UI integration guards. Run from repository root."""
from pathlib import Path
import unittest

root = Path("platform/macos/overlay")
# The coordinator is one class with a file per surface, plus the objects it connects.
# The guards must hold wherever a method lives.
files = {name: (root / f"{name}.m").read_text() for name in (
    "folders_panel", "folder_running_apps", "folder_live_icons", "folder_icon_updates", "folder_status_items",
    "folder_dock_sync", "folder_drag_tap", "folder_popup_view", "folder_tile_actions")}
pure = ("folder_rules", "folder_dock_drag", "folder_cmd_drag", "folder_process_ledger", "folder_live_icons")
panel = "\n".join(files.values())
dock = (root / "dock_folder_helper.m").read_text()
helper = (root / "folder_helper_main.m").read_text()

def method(name):
    """Body of the coordinator method whose selector starts with `name`."""
    bodies = [p for p in panel.split(")" + name)[1:] if p.split("\n", 1)[0].rstrip().endswith("{")]
    assert len(bodies) == 1, name
    return bodies[0].split("\n}")[0]

class FolderContracts(unittest.TestCase):
    def test_rules_stay_pure(self):
        for name in pure:
            source = (root / f"{name}.h").read_text() + (root / f"{name}.m").read_text()
            for outside in ("AppKit", "ApplicationServices", "NSWorkspace", "AXUIElement", "CGPreflight",
                            "sd_menubar_", "sd_spacer_", "folders_panel"):
                self.assertNotIn(outside, source, name)

    def test_parts_do_not_know_the_coordinator(self):
        for name in (*pure, "folder_running_apps", "folder_drag_tap"):
            self.assertNotIn("SDFoldersCoordinator *", files.get(name) or (root / f"{name}.m").read_text(), name)

    def test_every_coordinator_file_is_built(self):
        package = Path("package.blood").read_text()
        for name in {*files, *pure}:
            self.assertIn(f"overlay/{name}.m", package)

    def test_dock_refresh_is_debounced_in_helper_only(self):
        self.assertNotIn("killall", panel)
        self.assertIn("dispatch_block_cancel", dock)
        self.assertIn("dispatch_after", dock)
        self.assertIn("sd_dock_refresh_icon_cache", dock)

    def test_dock_tile_plugin_wired(self):
        plugin = (root / "folder_dock_tile_plugin.m").read_text()
        self.assertIn("NSDockTilePlugIn", plugin)
        self.assertIn("NSDockTilePlugIn", dock)
        self.assertIn("sd_dock_folder_write_live_icon", panel)

    def test_shared_hover_dispatch(self):
        hider = (root / "menubar_hider.m").read_text()
        self.assertEqual((panel + hider).count("NSEventMaskMouseMoved"), 1)
        self.assertIn("sd_menubar_set_folder_hover_handler", panel)

    def test_icon_refresh_never_unhides_originals(self):
        for name in ("folder_live_icons", "folder_icon_updates", "folder_drag_tap", "folder_status_items"):
            self.assertNotIn("sd_spacer_reveal(", files[name])
            self.assertNotIn("sd_menubar_reveal_only(", files[name])

    def test_clicks_share_icon_reveal_event(self):
        hider = (root / "menubar_hider.m").read_text()
        service = (root / "menubar_service_menu.m").read_text()
        self.assertIn(".revealOnly = sd_menubar_reveal_only", service)
        for name in ("showServiceMenu:", "activateStatusItem:"):
            self.assertIn("sd_menubar_reveal_only(bid)", method(name))
        reveal = hider.split("void sd_menubar_reveal_only(")[1].split("\n}")[0]
        self.assertIn("SDMenuBarItemsRevealed", reveal)

    def test_orientation(self):
        self.assertTrue("sd_dock_popup_origin(" in panel)

    def test_running_helpers_survive_host_upgrade(self):
        events = (root / "folder_events.h").read_text()
        self.assertIn('@"local.signaldeck.host.ready"', events)

    def test_helper_handshake(self):
        for source in (panel, helper):
            self.assertTrue('kSDFolderReady' in source and 'kSDHostReady' in source)

    def test_hidden_items_keep_receiving_badges(self):
        self.assertFalse("BOOL allCached" in panel)

    def test_helper_generation_is_queued(self):
        self.assertTrue("dispatch_queue_create" in panel and "sd_dock_folder_write_bundle" in panel)

    def test_picker_does_not_scan_in_menu_builder(self):
        body = (root / "folder_manager_ui.m").read_text().split("- (void)showDockAddMenuForFolder:")[1].split("- (void)presentDockPicker:")[0]
        self.assertLess(body.index("dispatch_get_global_queue"), body.index("installedAppsExcluding:"))

    def test_service_menu_uses_async_fetch(self):
        body = method("showServiceMenu:")
        self.assertIn("sd_service_menu_fetch_async(", body)
        self.assertNotIn("sd_service_menu_or_native_for_pid(", body)

    def test_dock_unpin_verifies_persistent_apps_after_ax(self):
        # UI coordinator delegates Dock unpinning to dock_folder_helper (no direct CFPreferences in the coordinator).
        self.assertIn("sd_dock_unpin_app_without_blink(", panel)
        self.assertNotIn("CFPreferencesCopyAppValue(CFSTR(\"persistent-apps\")", panel)
        unpin_fn = dock.split("void sd_dock_unpin_app_without_blink(")[1].split("BOOL sd_dock_folder_remove_bundle(")[0]
        self.assertIn("sd_dock_unpin_app_via_ax(", unpin_fn)
        self.assertIn("sd_dock_live_pin_state(", unpin_fn)
        self.assertIn("sd_dock_needs_fallback_after_ax_outcome(", unpin_fn)
        self.assertIn("sd_dock_enqueue_unpin", unpin_fn)
        self.assertLess(unpin_fn.index("sd_dock_unpin_app_via_ax("), unpin_fn.index("sd_dock_is_app_pinned_now("))
        ax_body = dock.split("static AXUIElementRef sd_ax_find_dock_menu(")[1].split("void sd_dock_unpin_app_without_blink(")[0]
        self.assertIn("AXShownMenuUIElement", ax_body)
        self.assertIn("AXUIElementSetMessagingTimeout", ax_body)
        self.assertIn("sd_dock_ax_show_menu_triggered", ax_body)
        self.assertIn("KEEP_IN_DOCK", ax_body)
        self.assertIn("sd_dock_ax_keep_item_is_checked", ax_body)
        self.assertIn("AXSeparatorDockItem", dock)
        self.assertIn("sd_dock_refresh_should_restart(", dock)

if __name__ == "__main__":
    unittest.main()
