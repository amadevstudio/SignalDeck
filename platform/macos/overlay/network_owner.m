#import "menu_internal.h"
#include <ifaddrs.h>
#include <arpa/inet.h>

// The lookup describes the public egress network, including VPN exits.
NSDictionary *sd_parse_network_owner(NSDictionary *response) {
    if (![response isKindOfClass:NSDictionary.class]) return nil;
    NSString *code=response[@"country"], *org=response[@"org"];
    if (![code isKindOfClass:NSString.class] || ![org isKindOfClass:NSString.class] ||
        code.length!=2 || org.length>256 ||
        [org rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return nil;
    NSString *country=[NSLocale.currentLocale localizedStringForCountryCode:code.uppercaseString];
    NSRange prefix=[org rangeOfString:@"^AS[0-9]+ +" options:NSRegularExpressionSearch];
    if (!country.length || !prefix.length) return nil;
    NSString *name=[[org substringFromIndex:NSMaxRange(prefix)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!name.length) return nil;
    NSMutableDictionary *result=[@{@"country":country,@"operator":name} mutableCopy];
    NSString *ip=response[@"ip"];
    struct in6_addr address;
    if ([ip isKindOfClass:NSString.class] &&
        (inet_pton(AF_INET,ip.UTF8String,&address)==1 || inet_pton(AF_INET6,ip.UTF8String,&address)==1))
        result[@"ip"]=ip;
    return result;
}

// Attribute this particular connection using its local socket address. The
// default route can be different with a split tunnel or proxy.
static NSString *interfaceForAddress(NSString *address) {
    if (!address.length) return nil;
    struct ifaddrs *list=NULL;
    if (getifaddrs(&list)) return nil;
    NSString *result=nil;
    for (struct ifaddrs *item=list;item;item=item->ifa_next) {
        struct sockaddr *sa=item->ifa_addr;
        if (!sa || !item->ifa_name) continue;
        char ip[INET6_ADDRSTRLEN];
        if (sa->sa_family==AF_INET) {
            if (!inet_ntop(AF_INET,&((struct sockaddr_in *)sa)->sin_addr,ip,sizeof(ip))) continue;
        } else if (sa->sa_family==AF_INET6) {
            if (!inet_ntop(AF_INET6,&((struct sockaddr_in6 *)sa)->sin6_addr,ip,sizeof(ip))) continue;
        } else continue;
        if ([address isEqualToString:@(ip)]) {
            if (result) { result=nil; break; }
            result=@(item->ifa_name);
        }
    }
    freeifaddrs(list);
    return result;
}

@interface SDLookupPath : NSObject <NSURLSessionTaskDelegate>
@property (copy) NSString *link;
@end
@implementation SDLookupPath
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)metrics {
    NSURLSessionTaskTransactionMetrics *last=metrics.transactionMetrics.lastObject;
    self.link=last.isProxyConnection ? @"Proxy" : interfaceForAddress(last.localAddress);
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completion {
    completion(nil);
}
@end

// Shared on the main queue. A route change also invalidates outstanding requests.
static NSArray *route;
static NSDictionary *owner;
static SDLookupPath *current;
static NSURLSessionDataTask *pending;
static NSDate *checked;
static NSString *failure;
NSArray *sd_network_owner_rows(NSArray *tiles) {
    if (![route isEqual:tiles] || (checked && -checked.timeIntervalSinceNow>=300)) {
        current=nil;
        [pending cancel];
        pending=nil;
        route=[tiles copy];
        checked=nil;
        owner=nil;
        failure=nil;
    }
    NSString *empty=pending ? @"…" : @"—";
    NSString *title=pending ? @"Checking…" : checked ? @"Check again via IPinfo" : @"Check public IP via IPinfo";
    NSString *label=current.link.length ? [@"Public IP · " stringByAppendingString:current.link] : @"Public IP";
    return @[@[@"kv",label,owner[@"ip"] ?: failure ?: empty],
             @[@"kv",@"Country · IPinfo",owner[@"country"] ?: empty],
             @[@"kv",@"Operator · IPinfo",owner[@"operator"] ?: empty],
             @[@"lookupNetwork",title,pending ? @"0" : @"1"]];
}

void sd_lookup_network_owner(void) {
    sd_start_network_check(NSURLSessionConfiguration.ephemeralSessionConfiguration);
}

static void requestOwner(NSURLSessionConfiguration *config, BOOL allowRetry);

void sd_start_network_check(NSURLSessionConfiguration *config) {
    if (pending || !route) return;
    config.timeoutIntervalForResource=5;
    config.HTTPShouldSetCookies=NO;
    config.URLCredentialStorage=nil;
    config.URLCache=nil;
    owner=nil;
    failure=nil;
    checked=nil;
    requestOwner(config,YES);
    sd_refresh_panels();
}

static void requestOwner(NSURLSessionConfiguration *config, BOOL allowRetry) {
    SDLookupPath *path=[SDLookupPath new];
    current=path;
    NSURLSession *session=[NSURLSession sessionWithConfiguration:config delegate:path delegateQueue:NSOperationQueue.mainQueue];
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://ipinfo.io/json"]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:5];
    [request setValue:@"no-cache" forHTTPHeaderField:@"Cache-Control"];
    pending=[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (current!=path) return;
        NSHTTPURLResponse *http=[response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        NSInteger code=http.statusCode;
        BOOL transient=code==502 || code==503 || code==504 ||
            error.code==NSURLErrorNetworkConnectionLost || error.code==NSURLErrorTimedOut;
        if (allowRetry && transient && ![http valueForHTTPHeaderField:@"Retry-After"]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,350*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                if (current==path) requestOwner(config,NO);
            });
            return;
        }
        if (!error && data.length && data.length<16384 && code==200 && [response.URL.host isEqual:@"ipinfo.io"])
            owner=sd_parse_network_owner([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]);
        if (!owner[@"ip"]) {
            owner=nil;
            failure=code==429 ? @"Rate limit reached" : error.code==NSURLErrorTimedOut ? @"Timed out" :
                error.code==NSURLErrorNotConnectedToInternet ? @"Offline" : @"Lookup failed";
        }
        pending=nil;
        checked=NSDate.date;
        sd_refresh_panels();
    }];
    [pending resume];
    [session finishTasksAndInvalidate];
}
