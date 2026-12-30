#pragma once
#import <Foundation/Foundation.h>

// Both processes subscribe before announcing readiness. A new helper needs
// the current badge even when its label hasn't changed since the last launch.
static NSString *const kSDFolderReady = @"local.signaldeck.folder.ready";
static NSString *const kSDHostReady = @"local.signaldeck.host.ready";
static NSString *const kClickedNotification = @"local.signaldeck.folder.clicked";
static NSString *const kDroppedNotification = @"local.signaldeck.folder.dropped";
