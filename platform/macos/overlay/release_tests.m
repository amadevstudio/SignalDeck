#import "release_check.h"
#include <assert.h>
int main(void) {
    @autoreleasepool {
        NSString *base=@"https://github.com/amadevstudio/SignalDeck/releases/tag/";
        assert(sd_release_status(@"1.0.1",[base stringByAppendingString:@"v1.0.1"])==SDCurrent);
        assert(sd_release_status(@"1.0.9",[base stringByAppendingString:@"v1.0.10"])==SDAvailable);
        assert(sd_release_status(@"2.0.0",[base stringByAppendingString:@"1.99.99"])==SDCurrent);
        for (NSString *bad in @[@"v1.1.0-beta",@"v1.0",@"v1.0.2/other",@"v1.0.2?x",@"v1.0.2#x",@"v01.0.1",@""])
            assert(sd_release_status(@"1.0.1",[base stringByAppendingString:bad])==SDUnknown);
        assert(sd_release_status(@"1.0.1",@"https://github.com/other/SignalDeck/releases/tag/v9.0.0")==SDUnknown);
        assert(sd_release_status(nil,base)==SDUnknown);
        puts("Release tag, numeric ordering, source and malformed redirect checks passed");
    }
}
