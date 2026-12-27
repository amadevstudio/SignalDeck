#import "menu_internal.h"
#import <AVFoundation/AVFoundation.h>

// All clients share the default camera. No microphone, file output or recording.
@interface SDCameraView : NSView
@property AVCaptureVideoPreviewLayer *preview;
@property NSTextField *status;
@end
@implementation SDCameraView
static NSHashTable<SDCameraView *> *clients;
static AVCaptureSession *session;
static NSUInteger generation;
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
        [self.preview removeFromSuperlayer];
        self.preview.session=nil;
        self.preview=nil;
        self.status.hidden=NO;
        if (!clients.count) {
            generation++;
            AVCaptureSession *old=session;
            session=nil;
            dispatch_async(sessionQueue, ^{ [old stopRunning]; });
        }
        return;
    }
    [clients addObject:self];
    if (session) { [self attach]; return; }
    if (clients.count>1) return;
    NSUInteger ticket=++generation;
    dispatch_async(sessionQueue, ^{
        AVCaptureSession *candidate=[AVCaptureSession new];
        AVCaptureDevice *camera=[AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
        AVCaptureDeviceInput *input=camera ? [AVCaptureDeviceInput deviceInputWithDevice:camera error:NULL] : nil;
        if (input && [candidate canAddInput:input]) {
            [candidate addInput:input];
            if ([candidate canSetSessionPreset:AVCaptureSessionPresetMedium]) candidate.sessionPreset=AVCaptureSessionPresetMedium;
            [candidate startRunning];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ticket!=generation || !clients.count || session || !candidate.running) {
                if (ticket==generation && !candidate.running) for (SDCameraView *v in clients) v.status.stringValue=@"Camera unavailable";
                dispatch_async(sessionQueue, ^{ [candidate stopRunning]; });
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
}
@end
NSView *sd_camera_preview(NSRect frame) { return [[SDCameraView alloc] initWithFrame:frame]; }

NSString *sd_camera_gravity(void) { return AVLayerVideoGravityResizeAspectFill; }
