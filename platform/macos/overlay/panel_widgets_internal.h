#ifndef SD_PANEL_WIDGETS_INTERNAL_H
#define SD_PANEL_WIDGETS_INTERNAL_H

#import "menu_internal.h"
#import "quota.h"
#import "design.h"
#import "chart_hover.h"

@interface SDQuotaBarView : NSView
@property(nonatomic) double remaining;
@property(nonatomic) double pace; // -1 if unknown
@property(nonatomic) NSColor *fillColor;
@end

@interface SDPillBarView : NSView
@property(nonatomic) double percent;
@property(nonatomic) NSColor *fillColor;
@end

@interface SDTrackedChartView : NSView
- (NSUInteger)sampleAtX:(CGFloat)x;
- (NSString *)hoverTextAtX:(CGFloat)x;
- (NSUInteger)hoveredSample;
- (void)drawInspection:(NSString *)text at:(NSPoint)marker;
@end

@interface SDCoreBarsView : SDTrackedChartView
@property(nonatomic, copy) NSArray<NSString *> *loads;
@property(nonatomic) NSInteger eCores;
@end

@interface SDSparklineView : SDTrackedChartView
@property(nonatomic, copy) NSArray<NSString *> *samples;
@property(nonatomic, copy) NSArray<NSString *> *timestamps;
@property(nonatomic, copy) NSString *unit;
@property(nonatomic) NSColor *strokeColor;
@property(nonatomic) BOOL linkedHover;
@end

@interface SDHoverButton : NSButton
@property(nonatomic) BOOL hovered;
@end

@interface SDCardView : NSView
@property(nonatomic) CGFloat radius;
@property(nonatomic) NSColor *fillColor;
@end

@interface SDShelfDropView : NSView
@property CGFloat minimumHeight;
@property(nonatomic, strong) NSImageView *placeholderIcon;
@property(nonatomic, strong) NSTextField *placeholderHint;
@end

@interface SDShelfSource : NSView <NSDraggingSource>
@property(copy) NSArray<NSString *> *paths;
@end

@interface SDDashboardCard : SDCardView
@property(nonatomic,copy) NSArray<NSArray<NSView *> *> *items;
@end

@interface SDDashboardPair : NSView
@property(nonatomic,strong) NSImageView *iconView;
@property(nonatomic) pid_t iconPid;
@property(nonatomic,copy) NSString *iconName;
@property(nonatomic,strong) NSTextField *keyLabel;
@property(nonatomic,strong) NSTextField *valueLabel;
@property(nonatomic,strong) SDPillBarView *bar;
@property(nonatomic,strong) NSTextField *badge;
@end

@interface SDDashboardTriplet : NSView
@property(nonatomic,copy) NSArray<NSTextField *> *names;
@property(nonatomic,copy) NSArray<NSTextField *> *values;
@property(nonatomic,copy) NSArray<NSImageView *> *icons;
@end

@interface SDDashboardIdentityPair : NSView
@property(nonatomic,strong) NSTextField *keyLabel;
@property(nonatomic,strong) NSTextField *valueLabel;
@end

BOOL sd_dashboard_long_network_identity(NSArray *r);
NSColor *sd_pw_semantic_color(NSString *key);
NSView *sd_pw_make_card_tile(NSRect frame, NSString *title, NSString *value, NSString *symbolName);
NSMutableArray<NSString *> *sd_pw_shelf_paths(void);
void sd_pw_save_shelf_paths(NSArray<NSString *> *paths);
pid_t sd_pw_dashboard_pair_pid(NSArray *r);

#endif
