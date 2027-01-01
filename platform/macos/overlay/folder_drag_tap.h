#pragma once
#import "folder_cmd_drag.h"
#import "folder_dock_drag.h"

// One listen-only mouse tap feeds two gestures: apps dragged out of the Dock,
// and status items Command-dragged in the menu bar. Main thread only.
@interface SDDragTap : NSObject
- (instancetype)initWithDockDrag:(SDDockDrag *)dockDrag cmdDrag:(SDCmdDrag *)cmdDrag;
- (void)start; // needs Accessibility; does nothing while already listening
- (void)stop;  // also ends a drag in progress
@end

// The real menu bar, read through Accessibility.
@interface SDLiveStatusItems : NSObject <SDStatusItemReader>
@end
