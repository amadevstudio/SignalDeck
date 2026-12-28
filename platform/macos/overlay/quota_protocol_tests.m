#import "quota_client.m"
#include <assert.h>

// Exercise the real transport without contacting any provider.
NSArray<SDQuotaWindow *> *sd_usage_windows(NSDictionary *profile, NSString **status) { return @[]; }
static NSString *failure;
static NSString *fixture(NSString *mode) {
    NSTask *task=[NSTask new];
    task.executableURL=[NSURL fileURLWithPath:@"/usr/bin/python3"];
    task.arguments=@[@"-u",@"-c",(@
        "import json,sys\n"
        "mode=sys.argv[1]\n"
        "init=json.loads(sys.stdin.readline())\n"
        "assert init=={'type':'control_request','request_id':'sd-init','request':{'subtype':'initialize'}}\n"
        "if mode=='hang': import time; time.sleep(30)\n"
        "if mode=='broken': print('bad response'); sys.exit(0)\n"
        "def reply(id,data):\n"
        " print(json.dumps({'type':'control_response','response':{'request_id':id,'subtype':'success','response':data}}),flush=True)\n"
        "reply('sd-init',{'account':{'subscriptionType':'Claude Pro'} if mode!='unauth' else {}})\n"
        "if mode=='unauth':\n"
        " assert not sys.stdin.readline(); sys.exit(0)\n"
        "usage=json.loads(sys.stdin.readline())\n"
        "assert usage=={'type':'control_request','request_id':'sd-usage','request':{'subtype':'get_usage','skip_behaviors':True}}\n"
        "reply('wrong-id',{'rate_limits_available':True,'rate_limits':{'five_hour':{'utilization':99}}})\n"
        "reply('sd-usage',{'rate_limits_available':True,'rate_limits':{'five_hour':{'utilization':16},'seven_day':{'utilization':6}}})\n"
        "assert not sys.stdin.readline()\n"), mode];
    failure=nil;
    NSString *status=nil;
    NSString *answer=readUsage(task,@"claude",[mode isEqual:@"hang"] ? 0.3 : 15,&status);
    failure=status;
    return answer;
}
int main(void) {
    @autoreleasepool {
        NSArray<SDQuotaWindow *> *windows=sd_parse_usage(@"claude_sdk",fixture(@"ok"));
        assert(windows.count==2 && windows[0].remaining==84 && windows[1].remaining==94);
        assert(!fixture(@"unauth") && [failure containsString:@"sign-in"]);
        assert(!fixture(@"broken") && [failure containsString:@"response"]);
        assert(!fixture(@"hang") && [failure containsString:@"timed out"]);
        puts("Claude control transport: initialize/get_usage only, skip_behaviors, wrong ID and unauthenticated failure passed");
    }
}
