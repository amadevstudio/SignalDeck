#import "menu_internal.h"
#import "release_check.h"

// Stop at GitHub's redirect. A check never visits an asset or third-party URL.
@interface SDReleaseRedirect : NSObject <NSURLSessionTaskDelegate>
@end
@implementation SDReleaseRedirect
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completion { completion(nil); }
@end

static NSString *installedVersion(void) {
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
}

static NSURLSessionDataTask *pending;
static NSString *message;
static NSURL *releasePage;
NSArray *sd_release_row(void) {
    NSString *label=message ?: [@"SignalDeck " stringByAppendingString:installedVersion() ?: @""];
    NSString *action=pending ? @"Checking…" : releasePage ? @"View Release…" : @"Check for Updates";
    return @[@"release",label,action,@(!pending)];
}

void sd_check_release(void) {
    if (pending) return;
    if (releasePage) {
        [NSWorkspace.sharedWorkspace openURL:releasePage];
        releasePage=nil;
        message=nil;
        sd_refresh_panels();
        return;
    }
    NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForResource=10;
    config.HTTPShouldSetCookies=NO;
    config.URLCredentialStorage=nil;
    config.URLCache=nil;
    NSURLSession *session=[NSURLSession sessionWithConfiguration:config delegate:[SDReleaseRedirect new]
        delegateQueue:NSOperationQueue.mainQueue];
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:SD_RELEASES @"latest"]];
    request.HTTPMethod=@"HEAD";
    message=nil;
    pending=[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        pending=nil;
        NSHTTPURLResponse *http=[response isKindOfClass:NSHTTPURLResponse.class] ? (id)response : nil;
        NSString *location=(!error && http.statusCode>=300 && http.statusCode<400) ?
            [http valueForHTTPHeaderField:@"Location"] : nil;
        switch (sd_release_status(installedVersion(),location)) {
            case SDAvailable:
                releasePage=[NSURL URLWithString:location];
                message=[NSString stringWithFormat:@"Version %@ available",sd_release_version(location)];
                break;
            case SDCurrent:
                message=[NSString stringWithFormat:@"Up to date · %@",installedVersion()];
                break;
            case SDUnknown:
                message=error.code==NSURLErrorNotConnectedToInternet ? @"Offline" :
                    error.code==NSURLErrorTimedOut ? @"Check timed out" : @"Couldn’t check GitHub";
                break;
        }
        sd_refresh_panels();
    }];
    [pending resume];
    [session finishTasksAndInvalidate];
    sd_refresh_panels();
}
