#pragma once
#import <Foundation/Foundation.h>

// macOS reports one launch or exit several times, and lists a quitting app for a
// while longer. The ledger answers each report once. Main thread only.
@interface SDProcessLedger : NSObject
// Both return NO when this launch or exit is already known.
- (BOOL)launched:(pid_t)pid;
- (BOOL)terminated:(pid_t)pid;
- (BOOL)isGone:(pid_t)pid; // has exited, even if macOS still lists it
- (void)keepListed:(NSSet<NSNumber *> *)pids; // forgets exits macOS no longer lists
@end
