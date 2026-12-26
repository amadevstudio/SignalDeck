#ifndef SD_JOB_H
#define SD_JOB_H
#include <stdint.h>
#include <stddef.h>
// 0=running, 1=success, -1=failed or cancelled, -2=idle. Every completed result is consumed.
// sd_job_step advances the slot without copying: -2=idle, 0=running, >0=required output buffer size.
int32_t sd_job_start(uint32_t slot, const uint8_t *path, size_t pn,
                    const uint8_t *op, size_t on, uint64_t id, int32_t value);
int32_t sd_job_step(uint32_t slot);
int32_t sd_job_poll(uint32_t slot, uint8_t *out, size_t cap);
void sd_job_cancel(uint32_t slot);
void sd_job_shutdown(void);
void sd_job_set_wake(void (*cb)(void));
#endif
