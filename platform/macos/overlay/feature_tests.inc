// Closed transport. No lookup can leave the test process.
@interface SDIPFixture : NSURLProtocol
@end
static int responseCode, attempts;
@implementation SDIPFixture
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    assert([self.request.URL.host isEqual:@"ipinfo.io"] && !self.request.URL.query);
    assert(self.request.cachePolicy==NSURLRequestReloadIgnoringLocalCacheData);
    NSString *json=@"{\"ip\":\"203.0.113.1\",\"country\":\"NL\",\"org\":\"AS123 Example\"}";
    attempts++;
    int status=responseCode==503 && attempts>1 ? 200 : responseCode;
    NSHTTPURLResponse *http=[[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:nil];
    [self.client URLProtocol:self didReceiveResponse:http cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:[json dataUsingEncoding:NSUTF8StringEncoding]];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end

static void checkLookup(void) {
    NSArray *path=@[@"tiles",@"Local IP",@"192.0.2.1",@"network",@"Default route",@"utun4",@"lock.shield",@"Interface",@"en0",@"wifi"];
    NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.protocolClasses=@[SDIPFixture.class];
    for (NSNumber *code in @[@200,@429,@503,@200]) {
        responseCode=code.intValue;
        attempts=0;
        sd_network_owner_rows(path);
        sd_start_network_check(config);
        assert(![[sd_network_owner_rows(path) description] containsString:@"203.0.113.1"]);
        NSDate *end=[NSDate dateWithTimeIntervalSinceNow:2];
        while ([[sd_network_owner_rows(path) description] containsString:@"Checking"] && end.timeIntervalSinceNow>0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        NSString *result=[sd_network_owner_rows(path) description];
        assert(attempts==(responseCode==503 ? 2 : 1));
        assert([result containsString:responseCode==429 ? @"Rate limit" : @"203.0.113.1"]);
    }
    sd_start_network_check(config);
    sd_network_owner_rows(@[@"changed"]);
    sd_network_owner_rows(path);
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    assert(![[sd_network_owner_rows(path) description] containsString:@"203.0.113.1"]);
}

// Use the real dynamic rows as well as deterministic geometry; no system
// mouse movement, live hardware, or extra network queries needed.
#import "chart_hover.h"
@interface NSView (SDChartInspectionTest)
- (NSUInteger)sampleAtX:(CGFloat)x;
- (NSString *)hoverTextAtX:(CGFloat)x;
- (NSUInteger)hoveredSample;
@end
@interface SDChartTestWindow : NSWindow
@property(nonatomic) NSPoint testPointer;
@end
@implementation SDChartTestWindow
- (BOOL)isVisible { return YES; }
- (NSPoint)mouseLocationOutsideOfEventStream { return self.testPointer; }
@end
static void chartChecks(void) {
    assert(sd_chart_nearest(10,0,320)==NSNotFound);
    assert(sd_chart_nearest(-10,1,320)==0);
    assert(sd_chart_nearest(-1,5,320)==0);
    assert(sd_chart_nearest(999,5,320)==4);
    for (CGFloat w=80; w<=500; w+=70)
        for (NSUInteger i=0; i<24; i++)
            assert(sd_chart_nearest(sd_chart_x(i,24,w),24,w)==i);
    assert(sd_chart_nearest(sd_chart_x(1,3,200)-1,3,200)==1);
    assert(sd_chart_nearest_bar(-3,4,320)==0 && sd_chart_nearest_bar(400,4,320)==3);
    CGFloat step=(240+sd_chart_bar_gap(64,240))/64;
    assert(sd_chart_nearest_bar(63*step+1,64,240)==63);
    NSRect b=NSMakeRect(0,0,120,34);
    for (NSUInteger i=0;i<2;i++) {
        NSRect tip=sd_chart_tooltip_rect(b,NSMakePoint(i ? 120 : 0,i ? 32 : 0),NSMakeSize(90,14));
        assert(NSContainsRect(b,tip));
    }
    assert(sd_chart_samples(@"").count==0 && sd_chart_samples(@"10,invalid").count==0);
    assert(sd_chart_samples(@"1.0,NaN").count==0 && sd_chart_samples(@"1,,2").count==0);
    assert([sd_chart_unit(@[@"spark",@"Download speed (1 KB/s)",@"50,100",@"gpu"]) isEqual:@"% of scale"]);
    assert([sd_chart_value(@"12.0",@"W") isEqual:@"12.0 W"]);
    assert([sd_chart_value(@"12345678",@"B/s") isEqual:@"12345678 B/s"]);
    for (CGFloat width=260;width<=480;width+=220) {
        NSView *body=[[NSView alloc] initWithFrame:NSMakeRect(0,0,width,150)];
        NSArray *row=@[@"spark",@"CPU History",@"10.0,25.5,50.0",@"cpu",@"%"];
        assert(sd_ui_add_dynamic_row(body,row,0,width,nil,NULL));
        NSView *chart=body.subviews.lastObject;
        assert([chart hoverTextAtX:-1] && [[chart hoverTextAtX:-1] isEqual:@"10.0%"]);
        assert([[chart hoverTextAtX:sd_chart_x(1,3,chart.bounds.size.width)] isEqual:@"25.5%"]);
        assert([[chart hoverTextAtX:999] isEqual:@"50.0%"]);
        assert([[chart accessibilityValue] isEqual:@"Latest: 50.0%"]);
        [chart setFrameSize:NSMakeSize(width+55,34)];
        assert([[chart hoverTextAtX:sd_chart_x(1,3,chart.bounds.size.width)] isEqual:@"25.5%"]);
        [chart updateTrackingAreas];
        assert(chart.trackingAreas.count==1);
        assert(chart.trackingAreas.firstObject.options & NSTrackingMouseMoved);
        assert(sd_ui_add_dynamic_row(body,@[@"spark",@"Download speed (1.2 KB/s)",@"1230",@"gpu",@"B/s"],60,width,nil,NULL));
        assert([[body.subviews.lastObject hoverTextAtX:0] isEqual:@"1230 B/s"]);
        assert(sd_ui_add_dynamic_row(body,@[@"cores",@"2",@"2",@"0.0,2.4,50.3,100.0"],110,width,nil,NULL));
        NSView *bars=body.subviews.lastObject;
        assert([[bars hoverTextAtX:0] isEqual:@"Core 1: 0.0%"]);
        assert([[bars hoverTextAtX:999] isEqual:@"Core 4: 100.0%"]);
        // A visible panel can redraw while the cursor is stationary. A new
        // dynamic row must recover the same nearest position from the window,
        // not wait for another mouse event to recreate the inspection.
        SDChartTestWindow *window=[[SDChartTestWindow alloc] initWithContentRect:NSMakeRect(0,0,width,150)
            styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        window.contentView=body;
        body.subviews=@[];
        assert(sd_ui_add_dynamic_row(body,row,0,width,nil,NULL));
        NSView *before=body.subviews.lastObject;
        window.testPointer=[before convertPoint:NSMakePoint(sd_chart_x(1,3,NSWidth(before.bounds)),16) toView:nil];
        assert([before hoveredSample]==1);
        NSBitmapImageRep *bitmap=[before bitmapImageRepForCachingDisplayInRect:before.bounds];
        assert(bitmap);
        [before cacheDisplayInRect:before.bounds toBitmapImageRep:bitmap];
        body.subviews=@[];
        NSArray *newRow=@[@"spark",@"CPU History",@"25.5,50.0,63.4",@"cpu",@"%"];
        assert(sd_ui_add_dynamic_row(body,newRow,0,width,nil,NULL));
        NSView *after=body.subviews.lastObject;
        assert(after!=before && [after hoveredSample]==1);
        assert([[after hoverTextAtX:sd_chart_x(1,3,NSWidth(after.bounds))] isEqual:@"50.0%"]);
        window.testPointer = NSMakePoint(-10,-10);
        assert([after hoveredSample]==NSNotFound);
        window.contentView=nil;
    }
}

#import "dashboard_rows.h"
static NSView *dashboardFind(NSView *view, NSString *identifier) {
    if ([view.identifier isEqual:identifier]) return view;
    for (NSView *child in view.subviews) { NSView *result=dashboardFind(child,identifier); if (result) return result; }
    return nil;
}
static BOOL dashboardHasText(NSView *view,NSString *text) {
    if ([view isKindOfClass:NSTextField.class] && [[(NSTextField *)view stringValue] isEqual:text]) return YES;
    for (NSView *child in view.subviews) if (dashboardHasText(child,text)) return YES;
    return NO;
}
static void dashboardAssertBounds(NSView *view) {
    if ([view isKindOfClass:NSControl.class]) return; // AppKit-owned control internals may extend outside their native frame.
    for (NSView *child in view.subviews) {
        if (!NSContainsRect(NSInsetRect(view.bounds,-1,-1),child.frame)) NSLog(@"Bounds failure %@ %@ parent %@ %@",child.className,NSStringFromRect(child.frame),view.className,NSStringFromRect(view.bounds));
        assert(NSContainsRect(NSInsetRect(view.bounds,-1,-1),child.frame));
        dashboardAssertBounds(child);
    }
}
static NSArray<NSView *> *dashboardSparks(NSView *card) {
    NSMutableArray *charts=[NSMutableArray array];
    for (NSView *view in card.subviews) if ([view.className isEqual:@"SDSparklineView"]) [charts addObject:view];
    return charts;
}
static void dashboardLinkedHoverChecks(void) {
    NSArray *a=@[@"spark",@"Download speed (8 B/s)",@"2,8,4",@"gpu",@"B/s",@"10,45,50"];
    NSArray *b=@[@"spark",@"Upload speed (0 B/s)",@"0,1,7,0",@"cpu",@"B/s",@"1,20,45,100"];
    NSArray *card=@[@"dashboardCard",@"fixture-linked",@"Linked",@[a,b]];
    NSArray *separate=@[@"dashboardCard",@"fixture-independent",@"Independent",@[a]];
    CGFloat width=310,h=sd_ui_dynamic_row_height(card),otherH=sd_ui_dynamic_row_height(separate);
    SDList *body=[[SDList alloc] initWithFrame:NSMakeRect(0,0,width,h+otherH)];
    SDChartTestWindow *window=[[SDChartTestWindow alloc] initWithContentRect:body.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.contentView=body;
    NSEvent *event=[NSEvent mouseEventWithType:NSEventTypeMouseMoved location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:0 pressure:0];
    assert(event);
    assert(sd_ui_add_dynamic_row(body,card,0,width,nil,NULL));
    assert(sd_ui_add_dynamic_row(body,separate,h,width,nil,NULL));
    NSArray *pair=dashboardSparks(body.subviews[0]);
    assert(pair.count==2);
    NSView *first=pair[0],*second=pair[1],*other=dashboardSparks(body.subviews[1]).firstObject;
    CGFloat sourceX=sd_chart_timed_x(1,3,NSWidth(first.bounds),[a[5] componentsSeparatedByString:@","]);
    window.testPointer=[first convertPoint:NSMakePoint(sourceX,16) toView:nil];
    for (NSView *v in @[first,second,other]) v.needsDisplay=NO;
    [first mouseMoved:event];
    assert(first.needsDisplay && second.needsDisplay); // AppKit may also dirty other views during layout.
    assert([first hoveredSample]==1 && [second hoveredSample]==2 && [other hoveredSample]==NSNotFound);
    window.testPointer=[second convertPoint:NSMakePoint(sd_chart_timed_x(1,4,NSWidth(second.bounds),[b[5] componentsSeparatedByString:@","]),16) toView:nil];
    [second mouseEntered:event];
    assert([first hoveredSample]==0 && [second hoveredSample]==1);
    // Rebuild while stationary; the new views recover both samples from pointer.
    body.subviews=@[];
    assert(sd_ui_add_dynamic_row(body,card,0,width,nil,NULL));
    pair=dashboardSparks(body.subviews.firstObject);
    first=pair[0];second=pair[1];
    assert([first hoveredSample]==0 && [second hoveredSample]==1);
    first.needsDisplay=NO;second.needsDisplay=NO;
    window.testPointer=NSMakePoint(-10,-10);[second mouseExited:event];
    assert(first.needsDisplay && second.needsDisplay);
    assert([first hoveredSample]==NSNotFound && [second hoveredSample]==NSNotFound);
    // Legacy normalized position is synchronized but has no invented timestamp.
    NSArray *legacy=@[@"dashboardCard",@"fixture-legacy",@"Legacy",@[[a subarrayWithRange:NSMakeRange(0,5)],[b subarrayWithRange:NSMakeRange(0,5)]]];
    body.subviews=@[];assert(sd_ui_add_dynamic_row(body,legacy,0,width,nil,NULL));
    pair=dashboardSparks(body.subviews.firstObject);first=pair[0];second=pair[1];
    window.testPointer=[first convertPoint:NSMakePoint(sd_chart_x(1,3,NSWidth(first.bounds)),16) toView:nil];
    [first mouseMoved:event];
    assert([first hoveredSample]==1 && [second hoveredSample]==2);
    window.contentView=nil;
}
static void dashboardChecks(void) {
    dashboardLinkedHoverChecks();
    NSArray *network=@[@[@"kvbadge",@"Connection",@"Reachable",@"Online",@"green"],
        @[@"tiles",@"Local IP",@"192.0.2.1",@"network",@"Default route",@"utun4",@"lock.shield",@"Interface",@"en0",@"cable.connector"],
        @[@"kv",@"Country · IPinfo",@"Example"],@[@"lookupNetwork",@"Check public IP via IPinfo",@"1"],
        @[@"spark",@"Download speed (8 B/s)",@"2,8,4",@"gpu",@"B/s",@"1800000000.1,1800000001.3,1800000010.9"],
        @[@"spark",@"Upload speed (0 B/s)",@"0,1,0",@"cpu",@"B/s",@"1800000000.1,1800000001.3,1800000010.9"],
        @[@"info",@"Non-tunnel interface totals (exclude loopback/tunnels)"],@[@"kv",@"Download (total)",@"1.25 GB"],
        @[@"info",@"Process / app traffic (TCP/UDP; includes loopback)"],@[@"info",@"VPN/proxy traffic may overlap; not additive to interface totals"],
        @[@"info",@"Top process / app download"],@[@"pillbar",@"App",@"8 B/s",@"20",@"gpu",@(getpid()).stringValue],
        @[@"info",@"Top process / app upload"],@[@"pillbar",@"App",@"4 B/s",@"10",@"cpu",@(getpid()).stringValue]];
    NSArray *disks=@[@[@"tiles",@"Free",@"205 GB",@"internaldrive",@"Read",@"0 B/s",@"arrow.down.circle",@"Write",@"1 MB/s",@"arrow.up.circle"],
        @[@"pillbar",@"Macintosh HD",@"205 / 900 GB free",@"77",@"bat"],@[@"kv",@"Read / Write (total)",@"10.2 / 4.3 GB"],
        @[@"spark",@"Disk Read (0 B/s)",@"0,1200,0",@"gpu",@"B/s"],@[@"spark",@"Disk Write (1 MB/s)",@"0,1000,1048576",@"cpu",@"B/s"],
        @[@"eject",@"/Volumes/Fixture",@"Fixture"],@[@"info",@"NVMe SMART"],@[@"info",@"Sampled 2 s ago"],
        @[@"info",@"NVMe drive 1"],@[@"kv",@"Temperature",@"35 °C"],@[@"kvbadge",@"Critical",@"0x01",@"Warning",@"red"],
        @[@"info",@"Spare below threshold"],@[@"kv",@"Media errors",@"7"],@[@"kv",@"Error log entries",@"2"],@[@"kv",@"Lifetime host written",@"58.897 TB"]];
    NSArray *system=@[@[@"tiles",@"CPU",@"35 °C",@"cpu",@"GPU",@"n/a",@"memorychip",@"Battery",@"32 °C",@"battery.100"],
        @[@"pillbar",@"CPU",@"25% (8P/2E)",@"25",@"cpu"],@[@"cores",@"2",@"2",@"1,2,3,4"],
        @[@"spark",@"CPU History",@"10.0,12.0,25.0",@"cpu",@"%",@"1800000000.1,1800000001.3,1800000010.9"],
        @[@"kvbadge",@"Memory",@"16 / 32 GB",@"Normal",@"green"],@[@"kv",@"Compressed",@"2 GB"],@[@"kv",@"Swap used",@"1 GB"],@[@"pillbar",@"E / P Cores",@"E 74% · P 31%",@"31",@"cpu"],
        @[@"kv",@"Power",@"12 W"],@[@"kv",@"Charging",@"30.0 W"],@[@"kv",@"Adapter",@"45 W"],@[@"spark",@"Power (W)",@"4,7,12",@"gpu",@"W"],
        @[@"info",@"Top CPU (1 core = 100%)"],@[@"pillbar",@"App",@"12.2%",@"12.2",@"cpu",@(getpid()).stringValue],
        @[@"info",@"Top resident memory (sum of RSS)"],@[@"kv",@"App",@"256 MB",@(getpid()).stringValue],
        @[@"info",@"No-root reading · ~ means some helper processes just started"]];
    NSArray *names=@[@"Network",@"Disks",@"System"],*fixtures=@[network,disks,system];
    for (NSUInteger i=0;i<fixtures.count;i++) {
        NSString *name=names[i]; NSArray *raw=fixtures[i];
        NSArray *opened=sd_dashboard_rows(name,raw);
        assert(opened.count>=3);
        for (NSArray *card in opened) if ([card[1] isEqual:@"system-power"]) {
            NSMutableArray *labels=[NSMutableArray new];
            for (NSArray *row in card[3]) [labels addObject:row[1]];
            assert(([labels isEqual:@[@"Power",@"Charging",@"Adapter",@"Power (W)"]]));
        }
        // Every producer row is kept in the always-visible card payload or
        // promoted to the identically named ranking/drive heading.
        for (NSArray *source in raw) {
            BOOL found=NO;
            for (NSArray *card in opened) {
                if ([card[0] isEqual:@"dashboardCard"]) {
                    found |= [(NSArray *)card[3] containsObject:source];
                    if ([source[0] isEqual:@"info"]) found|=[card[2] isEqual:source[1]];
                } else found|=[card isEqual:source];
            }
            assert(found);
        }
        for (CGFloat width=310;width<=510;width+=200) {
            CGFloat h=0;for (NSArray *card in opened) h+=sd_ui_dynamic_row_height(card);
            SDList *body=[[SDList alloc] initWithFrame:NSMakeRect(0,0,width,h)];
            CGFloat top=0; for (NSArray *card in opened) { assert(sd_ui_add_dynamic_row(body,card,top,width,nil,NULL));top+=sd_ui_dynamic_row_height(card); }
            dashboardAssertBounds(body);
            for (NSArray *card in opened) if ([card[0] isEqual:@"dashboardCard"]) {
                assert(card.count==4);
                assert(![card[2] isEqual:@"Measurement scope"]);
                assert(!dashboardFind(body,[@"dashboardDetails\t" stringByAppendingString:card[1]]));
            }
            if (i==2) {
                assert(dashboardHasText(body,@"E / P Cores") && dashboardHasText(body,@"Compressed") && dashboardHasText(body,@"Swap used"));
                NSUInteger pairIcons=0;
                for (NSView *card in body.subviews) for (NSView *item in card.subviews)
                    if ([item isKindOfClass:NSClassFromString(@"SDDashboardPair")])
                        for (NSView *c in item.subviews) if ([c isKindOfClass:NSImageView.class] && ((NSImageView *)c).image) pairIcons++;
                assert(pairIcons==2);
            }
            if (i==0) {
                assert(dashboardFind(body,@"lookupNetwork") && dashboardHasText(body,@"Country · IPinfo") && dashboardHasText(body,@"VPN/proxy traffic may overlap; not additive to interface totals"));
                NSUInteger pairIcons=0;
                for (NSView *card in body.subviews) for (NSView *item in card.subviews)
                    if ([item isKindOfClass:NSClassFromString(@"SDDashboardPair")])
                        for (NSView *c in item.subviews) if ([c isKindOfClass:NSImageView.class] && ((NSImageView *)c).image) pairIcons++;
                assert(pairIcons==2);
            }
            if (i==1) assert(dashboardFind(body,@"ejectDisk\t/Volumes/Fixture\t0") && dashboardHasText(body,@"Media errors") && dashboardHasText(body,@"Spare below threshold") && dashboardHasText(body,@"Lifetime host written") && dashboardHasText(body,@"58.897 TB"));
            [body setFrameSize:NSMakeSize(width+80,h)]; dashboardAssertBounds(body);
            if ([NSProcessInfo.processInfo.arguments containsObject:@"--dashboard-fixture"]) {
                for (NSString *appearance in @[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]) {
                    body.appearance=[NSAppearance appearanceNamed:appearance];
                    body.wantsLayer=YES; [body.appearance performAsCurrentDrawingAppearance:^{body.layer.backgroundColor=NSColor.windowBackgroundColor.CGColor;}];
                    NSBitmapImageRep *bitmap=[body bitmapImageRepForCachingDisplayInRect:body.bounds];
                    [body cacheDisplayInRect:body.bounds toBitmapImageRep:bitmap];
                    NSData *png=[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                    assert(([png writeToFile:[NSString stringWithFormat:@"build/dashboard-%@-%@-%.0f.png",name,[appearance isEqual:NSAppearanceNameAqua]?@"light":@"dark",width] atomically:YES]));
                }
            }
        }
    }
    NSArray *timestamped=network[4],*times=sd_chart_timestamps(timestamped,3);
    assert(times.count==3 && sd_chart_timestamps(timestamped,2).count==0);
    assert(sd_chart_timed_x(1,3,300,times)<80);
    assert(sd_chart_timed_nearest(40,3,300,times)==1);
    assert(sd_chart_timed_nearest(290,3,300,times)==2);
    assert([sd_chart_sample_text(@[@"2",@"8",@"4"],@"B/s",times,1) hasPrefix:@"8 B/s · "]);
    assert(sd_chart_timestamps(@[@"spark",@"Test",@"1,2",@"gpu",@"W",@"20,10"],2).count==0);
    puts("Dashboard group, raw field retention, irregular timestamp and responsive bounds checks passed");
}

static void featureChecks(void) {
    chartChecks();
    dashboardChecks();
    NSAppleEventDescriptor *event = [NSAppleEventDescriptor appleEventWithEventClass:kCoreEventClass eventID:kAEOpenApplication targetDescriptor:nil returnID:kAutoGenerateReturnID transactionID:kAnyTransactionID];
    assert(!sd_login_event(event));
    [event setParamDescriptor:[NSAppleEventDescriptor descriptorWithEnumCode:keyAELaunchedAsLogInItem] forKeyword:keyAEPropData];
    assert(sd_login_event(event));
    assert(sd_recent_login(YES, 2) && !sd_recent_login(NO, 2));
    assert(!sd_recent_login(YES, -1) && !sd_recent_login(YES, 300));
    NSDictionary *owner=sd_parse_network_owner(@{@"country":@"NL",@"org":@"AS123 Example Carrier"});
    assert([owner[@"operator"] isEqual:@"Example Carrier"] && [owner[@"country"] length]);
    NSDictionary *response=sd_parse_network_owner(@{@"country":@"NL",@"org":@"AS123 Example",@"ip":@"203.0.113.1"});
    assert([response[@"ip"] isEqual:@"203.0.113.1"]);
    assert(!sd_parse_network_owner(@{@"country":NSNull.null,@"org":@"unknown"}));
    assert(!sd_parse_network_owner(@{@"country":@"US",@"org":@"AS123"}));
    NSArray *grouped=sd_group_ports(@[
        @[@"port",@"1111",@"101",@"App",@"a",@"/Applications/App.app"],
        @[@"port",@"1112",@"102",@"Helper",@"b",@"/Applications/App.app"],
        @[@"port",@"1113",@"103",@"App",@"a",@"/Other/App.app"]],@"visible");
    assert(grouped.count==2 && [grouped[0][3] isEqual:@"101,102"] && [grouped[0][4] isEqual:@"1111,1112"]);
    assert([grouped[0][6] isEqual:@"App:1111,Helper:1112"]);
    assert(sd_ui_dynamic_row_height(@[@"portGroup",@"A",@"",@"1",@"1,2,3,4,5,6",@"visible"])>68);
    NSArray *hiddenDaemon=sd_group_ports(@[@[@"port",@"4512",@"104",@"rapportd",@"/",@""]],@"hidden").firstObject;
    NSView *body=[[NSView alloc] initWithFrame:NSMakeRect(0,0,320,90)];
    assert(sd_ui_add_dynamic_row(body,hiddenDaemon,0,320,nil,NULL));
    BOOL hasPID=NO;
    for (NSView *v in body.subviews.firstObject.subviews) {
        assert(![v.identifier hasPrefix:@"killPort"]);
        if ([v.identifier hasPrefix:@"openPort"]) assert(NSMinY(v.frame)>=8);
        if ([v isKindOfClass:NSTextField.class] && [[(NSTextField *)v stringValue] isEqual:@"PID 104"]) hasPID=YES;
    }
    assert(hasPID);
    assert(sd_ui_dynamic_row_height(@[@"spark",@"Download speed",@"0"])<=30);
    checkLookup();
    SDShake gesture = {0};
    for (int i=0;i<8;i++) assert(!sd_shake(&gesture,NSMakePoint(i*100,0),i*.05,NO));
    for (int i=0;i<8;i++) assert(!sd_shake(&gesture,NSMakePoint(i*100,0),1+i*.05,YES));
    // Single back-and-forth must NOT trigger Shelf.
    SDShake one = {0};
    assert(!sd_shake(&one, NSMakePoint(0,0), 1.0, YES));
    assert(!sd_shake(&one, NSMakePoint(60,0), 1.1, YES));
    assert(!sd_shake(&one, NSMakePoint(0,0), 1.2, YES));
    // Real shake (>= 2 full reversals) triggers Shelf.
    BOOL show = NO;
    for (int i=0;i<6;i++) show |= sd_shake(&gesture,NSMakePoint(i%2?700:620,0),1.4+i*.05,YES);
    assert(show);
    NSString *suite = NSUUID.UUID.UUIDString;
    NSUserDefaults *store = [[NSUserDefaults alloc] initWithSuiteName:suite];
    assert(!sd_profile_add(store,@"",@"Test",@"/tmp"));
    assert(sd_profile_add(store,@"Example",@"Test",@"/tmp"));
    assert(!sd_profile_add(store,@"Example",@"Duplicate",@"/tmp/"));
    assert(sd_profile_add(store,@"Example",@"Work",@"/var"));
    NSArray *profiles = sd_profiles(store,NO);
    assert(profiles.count==2);
    sd_profile_remove(store,profiles.firstObject[@"id"]);
    assert(sd_profiles(store,NO).count==1);
    for (NSString *provider in @[@"Claude",@"ChatGPT · Codex"]) {
        NSString *folder=[provider isEqual:@"Claude"] ? @".claude" : @".codex";
        NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:folder];
        assert(sd_profile_add(store,provider,@"Custom",@""));
        BOOL duplicate=sd_profile_add(store,provider,@"Alias",path);
        assert(!duplicate);
        NSUInteger count=0;
        for (NSDictionary *profile in sd_profiles(store,YES))
            if ([profile[@"provider"] isEqual:provider] && [profile[@"path"] isEqual:path]) count++;
        assert(count==1);
    }
    [store removePersistentDomainForName:suite];
    assert([sd_theme_command(2) containsString:@"true"] && !sd_theme_command(0));
}
