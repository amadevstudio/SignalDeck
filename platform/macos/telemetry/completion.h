#pragma once
// Workers publish under their own lock, then signal without touching AppKit.
// The consumer reads the latest snapshot on the main thread.
enum { SD_NETWORK_READY=1, SD_DISKS_READY=2 };
void sd_telemetry_ready(int section);
