#ifndef SD_PERMISSIONS_H
#define SD_PERMISSIONS_H

#include <stdint.h>

// Permission IDs shared between Blood and native overlay.
// 0 = System Audio Recording
// 1 = Camera
// 2 = Accessibility
// 3 = Screen Recording
int32_t sd_perm_status(int32_t perm_id);
const char *sd_perm_status_label(int32_t perm_id);
void sd_perm_request(int32_t perm_id);
void sd_perm_open_settings(int32_t perm_id);

#endif
