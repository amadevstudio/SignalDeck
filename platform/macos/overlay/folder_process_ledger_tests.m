#import "folder_process_ledger.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        SDProcessLedger *ledger = [SDProcessLedger new];
        // KVO and the workspace notification both report the same launch and exit.
        assert([ledger launched:10] && ![ledger launched:10]);
        assert(![ledger isGone:10]);
        assert([ledger terminated:10] && ![ledger terminated:10]);
        // The quitting app stays listed for a while and must not count as running.
        assert([ledger isGone:10]);
        [ledger keepListed:[NSSet setWithObject:@10]];
        assert([ledger isGone:10]);
        [ledger keepListed:[NSSet set]];
        assert(![ledger isGone:10]);
        // macOS reuses process numbers: a new app with an old number is a new launch.
        assert([ledger launched:10] && ![ledger isGone:10]);
        assert([ledger terminated:10]);
        assert([ledger launched:10] && ![ledger isGone:10]);
        // An app without a number is always reported.
        assert([ledger launched:-1] && [ledger launched:-1] && [ledger terminated:-1] && [ledger terminated:-1]);
        assert(![ledger isGone:-1]);
        // Memory stays bounded, and a gone app stays gone.
        assert([ledger terminated:10]);
        for (pid_t pid = 1000; pid < 2000; pid++) { assert([ledger terminated:pid]); assert([ledger launched:pid]); }
        assert([ledger isGone:10]);
        puts("folder_process_ledger_tests: ok");
    }
}
