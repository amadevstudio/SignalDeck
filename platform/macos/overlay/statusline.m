#import "quota_store.h"
#include <errno.h>
#include <unistd.h>

// Pass every byte to the existing renderer, even for invalid or oversized JSON.
// Retain at most one bounded input in memory. Persist parsed quota fields only.
int main(int argc, const char **argv) {
    @autoreleasepool {
        NSMutableData *payload=[NSMutableData data];
        unsigned char bytes[16384];
        for (;;) {
            ssize_t n=read(STDIN_FILENO,bytes,sizeof bytes);
            if (n<0 && errno==EINTR) continue;
            if (n<=0) {
                if (n<0) return 1;
                break;
            }
            for (ssize_t pos=0;pos<n;) {
                ssize_t sent=write(STDOUT_FILENO,bytes+pos,n-pos);
                if (sent<0 && errno==EINTR) continue;
                if (sent<=0) return 1;
                pos+=sent;
            }
            if (payload.length+n>1024*1024) payload=nil;
            [payload appendBytes:bytes length:n];
        }
        close(STDOUT_FILENO);
        if (!payload.length || argc!=2) return 0;
        NSString *json=[[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding];
        NSArray *windows=sd_parse_usage(@"claude",json);
        NSString *folder=[NSString stringWithUTF8String:argv[1]];
        if (windows.count && folder.isAbsolutePath &&
            writeUsage(usageDirectory(),@{@"provider":@"Claude",@"path":folder},windows,NSDate.date))
            notify_post(SD_STATUS_CHANGED);
    }
    return 0;
}
