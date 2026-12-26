#ifndef SD_XDR_H
#define SD_XDR_H
#include <stdint.h>
int sd_xdr_list(void);
int sd_xdr_run(uint32_t id, unsigned boost, uint32_t parent_pid);
#endif
