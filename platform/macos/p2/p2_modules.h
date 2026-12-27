#ifndef SD_P2_MODULES_H
#define SD_P2_MODULES_H

#import <Foundation/Foundation.h>

@interface SDShelfStore : NSObject
@property(nonatomic, readonly) NSArray<NSString *> *items;
- (void)addPath:(NSString *)path;
- (void)removePath:(NSString *)path;
- (void)clear;
@end

@interface SDP2Lifecycle : NSObject
@property(nonatomic, readonly) BOOL cameraActive;
@property(nonatomic, readonly) BOOL dockPreviewActive;
- (BOOL)enableCameraWithPermission:(int32_t)permStatus;
- (void)stopCamera;
- (BOOL)enableDockPreviewWithAccessibility:(int32_t)axStatus screen:(int32_t)screenStatus;
- (void)stopDockPreview;
@end

#endif
