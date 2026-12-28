#import "menu_internal.h"
#import <AVFoundation/AVFoundation.h>

#include <stdatomic.h>

static NSString *const cameraKey=@"SDCameraDeviceID";
static NSString *preferredID(void) {
    return [NSUserDefaults.standardUserDefaults stringForKey:cameraKey] ?: @"";
}

// All visible clients share one video-only session. Never change the system default.
@interface SDCameraView : NSView
@property AVCaptureVideoPreviewLayer *preview;
@property NSTextField *status;
+ (void)restart;
- (void)attach;
- (void)detach;
@end
@implementation SDCameraView
static NSHashTable<SDCameraView *> *clients;
static AVCaptureSession *session;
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
    NSString *uid=clients.count ? preferredID() : nil;
    dispatch_async(sessionQueue, ^{
        // Own the running session on this queue, including the interval before
        // main-thread publication. A late start cannot overlap the next input.
        static AVCaptureSession *running;
        [running stopRunning];
        running=nil;
        if (ticket!=generation || !uid) return;
        AVCaptureDevice *camera=uid.length ? [AVCaptureDevice deviceWithUniqueID:uid] :
            [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
        AVCaptureSession *candidate=[AVCaptureSession new];
        AVCaptureDeviceInput *input=[camera hasMediaType:AVMediaTypeVideo] ?
            [AVCaptureDeviceInput deviceInputWithDevice:camera error:NULL] : nil;
        if (input && [candidate canAddInput:input] && ticket==generation) {
            [candidate addInput:input];
            if ([candidate canSetSessionPreset:AVCaptureSessionPresetMedium]) candidate.sessionPreset=AVCaptureSessionPresetMedium;
            [candidate startRunning];
            running=candidate;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ticket!=generation || !clients.count) return;
            if (!candidate.running) {
                for (SDCameraView *v in clients) {
                    v.status.stringValue=@"Camera unavailable";
                    v.accessibilityLabel=v.status.stringValue;
                }
                return;
            }
            session=candidate;
            for (SDCameraView *v in clients) [v attach];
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
@end
NSView *sd_camera_preview(NSRect frame) { return [[SDCameraView alloc] initWithFrame:frame]; }

NSString *sd_camera_gravity(void) { return AVLayerVideoGravityResizeAspectFill; }

@interface SDCameraPicker : NSPopUpButton
- (void)reloadDevices;
@end

@implementation SDCameraPicker
static NSHashTable<SDCameraPicker *> *pickers;
+ (void)updateAll {
    for (SDCameraPicker *picker in pickers) [picker reloadDevices];
    [SDCameraView restart];
}
- (void)choose:(id)sender {
    NSString *uid=self.selectedItem.representedObject;
    if (!uid) return;
    if (uid.length) [NSUserDefaults.standardUserDefaults setObject:uid forKey:cameraKey];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:cameraKey];
    [SDCameraPicker updateAll];
}
- (void)reloadDevices {
    NSString *uid=preferredID();
    [self removeAllItems];
    [self addItemWithTitle:@"Automatic"];
    self.lastItem.representedObject=@"";
    AVCaptureDeviceDiscoverySession *discovery=[AVCaptureDeviceDiscoverySession
        discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeBuiltInWideAngleCamera,AVCaptureDeviceTypeExternal,AVCaptureDeviceTypeContinuityCamera]
        mediaType:AVMediaTypeVideo position:AVCaptureDevicePositionUnspecified];
    for (AVCaptureDevice *device in discovery.devices) {
        NSMenuItem *item=[[NSMenuItem alloc] initWithTitle:device.localizedName action:nil keyEquivalent:@""];
        item.representedObject=device.uniqueID;
        [self.menu addItem:item];
    }
    NSInteger index=[self indexOfItemWithRepresentedObject:uid];
    if (index<0) {
        // Never silently switch to another lens on disconnect.
        [self addItemWithTitle:@"Selected camera disconnected"];
        self.lastItem.representedObject=uid;
        index=self.numberOfItems-1;
    }
    [self selectItemAtIndex:index];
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
                        for (SDCameraPicker *picker in pickers) [picker reloadDevices];
                        if (!preferredID().length || [preferredID() isEqual:device.uniqueID]) [SDCameraView restart];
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
