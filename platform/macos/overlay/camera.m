#import "menu_internal.h"
#import <AVFoundation/AVFoundation.h>

#include <stdatomic.h>

static NSString *const cameraKey=@"SDCameraDeviceID";
static NSString *preferredID(void) {
    return [NSUserDefaults.standardUserDefaults stringForKey:cameraKey] ?: @"";
}

static NSArray<AVCaptureDevice *> *connectedCameras(void) {
    return [AVCaptureDeviceDiscoverySession
        discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeBuiltInWideAngleCamera,AVCaptureDeviceTypeExternal,AVCaptureDeviceTypeContinuityCamera]
        mediaType:AVMediaTypeVideo position:AVCaptureDevicePositionUnspecified].devices;
}

NSArray<NSString *> *sd_camera_order(NSString *preferred, NSString *systemDefault, NSArray<NSString *> *available) {
    NSMutableOrderedSet<NSString *> *order=[NSMutableOrderedSet new];
    for (NSString *uid in @[preferred ?: @"",systemDefault ?: @""]) if ([available containsObject:uid]) [order addObject:uid];
    [order addObjectsFromArray:available];
    return order.array;
}

NSString *sd_camera_first_working(NSArray<NSString *> *order, BOOL (^open)(NSString *uid)) {
    for (NSString *uid in order) if (open(uid)) return uid;
    return nil;
}

// A camera under a closed lid is connected but suspended, so it goes last.
static NSArray<NSString *> *cameraOrder(void) {
    NSMutableArray<NSString *> *ready=[NSMutableArray new], *suspended=[NSMutableArray new];
    for (AVCaptureDevice *device in connectedCameras()) [device.suspended ? suspended : ready addObject:device.uniqueID];
    NSString *system=[AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo].uniqueID;
    NSArray *order=sd_camera_order(preferredID(),system,ready);
    return [order arrayByAddingObjectsFromArray:suspended];
}

@interface SDCameraPicker : NSPopUpButton
+ (void)reloadAll;
- (void)reloadDevices;
@end

// All visible clients share one video-only session. Never change the system default.
@interface SDCameraView : NSView
@property AVCaptureVideoPreviewLayer *preview;
@property NSTextField *status;
+ (void)restart;
+ (void)devicesChanged;
- (void)attach;
- (void)detach;
@end
@implementation SDCameraView
static NSHashTable<SDCameraView *> *clients;
static AVCaptureSession *session;
static NSString *activeID; // camera behind `session`, main thread only
static atomic_ulong generation;
static dispatch_queue_t sessionQueue;
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        if (!clients) {
            clients=NSHashTable.weakObjectsHashTable;
            sessionQueue=dispatch_queue_create("local.signaldeck.camera",DISPATCH_QUEUE_SERIAL);
        }
        self.wantsLayer=YES;
        self.layer.cornerRadius=12;
        self.layer.masksToBounds=YES;
        self.layer.backgroundColor=NSColor.blackColor.CGColor;
        _status=[NSTextField labelWithString:@"Starting camera…"];
        _status.textColor=NSColor.whiteColor;
        _status.alignment=NSTextAlignmentCenter;
        _status.frame=NSMakeRect(0,NSMidY(self.bounds)-10,NSWidth(self.bounds),20);
        _status.autoresizingMask=NSViewWidthSizable;
        [self addSubview:_status];
    }
    return self;
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
    [center removeObserver:self];
    if (self.window) [center addObserver:self selector:@selector(update:) name:NSWindowDidChangeOcclusionStateNotification object:self.window];
    [self update:nil];
}
- (void)update:(NSNotification *)note {
    BOOL show=self.window && (self.window.occlusionState & NSWindowOcclusionStateVisible) && sd_perm_status(1)==1;
    if (show == [clients containsObject:self]) return;
    if (!show) {
        [clients removeObject:self];
        [self detach];
        if (!clients.count) [SDCameraView restart];
        return;
    }
    [clients addObject:self];
    if (session) [self attach];
    else if (clients.count==1) [SDCameraView restart];
}
- (void)detach {
    [self.preview removeFromSuperlayer];
    self.preview.session=nil;
    self.preview=nil;
    self.status.hidden=NO;
    self.status.stringValue=@"Starting camera…";
    self.accessibilityLabel=self.status.stringValue;
}
+ (void)restart {
    if (!sessionQueue) return;
    NSUInteger ticket=++generation;
    for (SDCameraView *view in clients) [view detach];
    session=nil;
    activeID=nil;
    NSArray<NSString *> *order=clients.count ? cameraOrder() : nil;
    dispatch_async(sessionQueue, ^{
        // Own the running session on this queue, including the interval before
        // main-thread publication. A late start cannot overlap the next input.
        static AVCaptureSession *running;
        [running stopRunning];
        running=nil;
        if (ticket!=generation || !order) return;
        __block AVCaptureSession *started=nil;
        NSString *uid=sd_camera_first_working(order,^BOOL(NSString *candidateID) {
            if (ticket!=generation) return NO;
            AVCaptureDevice *camera=[AVCaptureDevice deviceWithUniqueID:candidateID];
            AVCaptureDeviceInput *input=[camera hasMediaType:AVMediaTypeVideo] ?
                [AVCaptureDeviceInput deviceInputWithDevice:camera error:NULL] : nil;
            AVCaptureSession *candidate=[AVCaptureSession new];
            if (!input || ![candidate canAddInput:input]) return NO;
            [candidate addInput:input];
            if ([candidate canSetSessionPreset:AVCaptureSessionPresetMedium]) candidate.sessionPreset=AVCaptureSessionPresetMedium;
            [candidate startRunning];
            if (candidate.running) started=candidate;
            return candidate.running;
        });
        running=started;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ticket!=generation || !clients.count) return;
            if (!uid) {
                for (SDCameraView *v in clients) {
                    v.status.stringValue=@"Camera unavailable";
                    v.accessibilityLabel=v.status.stringValue;
                }
                return;
            }
            session=started;
            activeID=uid;
            for (SDCameraView *v in clients) [v attach];
            [SDCameraPicker reloadAll];
        });
    });
}
- (void)attach {
    self.preview=[AVCaptureVideoPreviewLayer layerWithSession:session];
    self.preview.videoGravity=sd_camera_gravity();
    self.preview.frame=self.bounds;
    self.preview.autoresizingMask=kCALayerWidthSizable|kCALayerHeightSizable;
    [self.layer addSublayer:self.preview];
    self.status.hidden=YES;
    AVCaptureDeviceInput *source=(AVCaptureDeviceInput *)session.inputs.firstObject;
    self.accessibilityElement=YES;
    self.accessibilityRole=NSAccessibilityImageRole;
    self.accessibilityLabel=[@"Live preview · " stringByAppendingString:source.device.localizedName];
}
// Restart only when another camera is now the best one.
+ (void)devicesChanged {
    if (![activeID isEqual:cameraOrder().firstObject]) [self restart];
}
@end
NSView *sd_camera_preview(NSRect frame) { return [[SDCameraView alloc] initWithFrame:frame]; }

NSString *sd_camera_gravity(void) { return AVLayerVideoGravityResizeAspectFill; }

@implementation SDCameraPicker
static NSHashTable<SDCameraPicker *> *pickers;
+ (void)reloadAll {
    for (SDCameraPicker *picker in pickers) [picker reloadDevices];
}
- (void)choose:(id)sender {
    NSString *uid=self.selectedItem.representedObject;
    if (!uid) return;
    if (uid.length) [NSUserDefaults.standardUserDefaults setObject:uid forKey:cameraKey];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:cameraKey];
    [SDCameraView restart];
    [SDCameraPicker reloadAll];
}
- (void)reloadDevices {
    NSString *uid=preferredID();
    [self removeAllItems];
    [self addItemWithTitle:@"Automatic"];
    self.lastItem.representedObject=@"";
    for (AVCaptureDevice *device in connectedCameras()) {
        NSMenuItem *item=[[NSMenuItem alloc] initWithTitle:device.localizedName action:nil keyEquivalent:@""];
        item.representedObject=device.uniqueID;
        [self.menu addItem:item];
    }
    // Name the camera on screen, not the choice it stands in for. The choice stays saved.
    NSString *shown=uid.length ? (activeID ?: cameraOrder().firstObject) : @"";
    [self selectItemAtIndex:MAX(0,[self indexOfItemWithRepresentedObject:shown ?: @""])];
    self.toolTip=[shown ?: @"" isEqual:uid] ? nil : @"Your selected camera is unavailable. SignalDeck will switch back when it returns.";
}
- (instancetype)initWithFrame:(NSRect)frame pullsDown:(BOOL)flag {
    if ((self=[super initWithFrame:frame pullsDown:flag])) {
        if (!pickers) {
            pickers=NSHashTable.weakObjectsHashTable;
            for (NSString *name in @[AVCaptureDeviceWasConnectedNotification,AVCaptureDeviceWasDisconnectedNotification])
                [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
                        AVCaptureDevice *device=note.object;
                        if (![device hasMediaType:AVMediaTypeVideo]) return;
                        [SDCameraView devicesChanged];
                        [SDCameraPicker reloadAll];
                    }];
        }
        [pickers addObject:self];
        self.identifier=@"cameraDevice";
        self.accessibilityLabel=@"Camera";
        self.target=self;
        self.action=@selector(choose:);
        [self reloadDevices];
    }
    return self;
}
@end

NSPopUpButton *sd_camera_picker(NSRect frame) {
    return [[SDCameraPicker alloc] initWithFrame:frame pullsDown:NO];
}
