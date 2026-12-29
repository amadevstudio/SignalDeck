#ifndef SD_PORT_GROUPS_H
#define SD_PORT_GROUPS_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

NSArray *sd_group_ports(NSArray *rawRows, NSString *stateTag);
BOOL sd_is_system_port_process(NSString * _Nullable execPath, NSString *proc);
NSMutableSet<NSString *> *sd_hidden_ports_set(void);
void sd_save_hidden_ports_set(NSSet<NSString *> *set);

NS_ASSUME_NONNULL_END

#endif
