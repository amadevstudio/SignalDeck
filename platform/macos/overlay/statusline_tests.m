#import "quota_store.h"
#include <assert.h>

NSArray *sd_fetch_usage_windows(NSDictionary *profile, NSString **status) {
    if (status) *status=@"Offline fixture";
    return @[]; // Simulates a failed SDK refresh without launching a CLI.
}

static void sendLine(NSString *path, NSString *line) {
    NSTask *task=[NSTask new];
    task.executableURL=[NSURL fileURLWithPath:@"build/sd-statusline"];
    task.arguments=@[path];
    NSPipe *input=[NSPipe pipe], *output=[NSPipe pipe];
    task.standardInput=input;
    task.standardOutput=output;
    assert([task launchAndReturnError:nil]);
    NSData *bytes=[line dataUsingEncoding:NSUTF8StringEncoding];
    [input.fileHandleForWriting writeData:bytes];
    [input.fileHandleForWriting closeFile];
    assert([[output.fileHandleForReading readDataToEndOfFile] isEqual:bytes]);
    [task waitUntilExit];
    assert(!task.terminationStatus);
}

int main(void) {
    @autoreleasepool {
        NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSDictionary *profile=@{@"id":@"fixture",@"provider":@"Claude",@"path":path};
        NSURL *url=usageURL(usageDirectory(),profile);
        __block BOOL notified=NO;
        sd_set_usage_observer(^{ notified=YES; });
        assert(!sd_usage_windows(profile,NULL).count);
        NSDate *probeEnd=[NSDate dateWithTimeIntervalSinceNow:2];
        while (sd_usage_loading(@"fixture") && probeEnd.timeIntervalSinceNow>0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
        assert(!sd_usage_loading(@"fixture"));
        notified=NO;
        sendLine(path,@"{malformed");
        assert(![NSData dataWithContentsOfURL:url]);
        sendLine(path,@"{\"cwd\":\"PRIVATE\",\"rate_limits\":{\"five_hour\":{\"used_percentage\":12}}}\n");
        NSDate *end=[NSDate dateWithTimeIntervalSinceNow:2];
        while (!notified && end.timeIntervalSinceNow>0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
        assert(notified);
        assert(sd_usage_windows(profile,NULL).firstObject.remaining==88);
        NSDictionary *saved=[NSDictionary dictionaryWithContentsOfURL:url error:nil];
        assert(saved.count==2 && ![saved.description containsString:@"PRIVATE"]);
        sendLine(path,@"{}");
        assert([[NSDictionary dictionaryWithContentsOfURL:url error:nil] isEqual:saved]);
        sd_forget_usage(@"fixture");
        assert(![NSData dataWithContentsOfURL:url]);
        puts("statusLine pass-through, notification, privacy and empty sample passed");
    }
}
