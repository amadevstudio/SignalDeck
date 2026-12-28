#pragma once
#import <AppKit/AppKit.h>

// Semantic defaults for both panels. Resolve dynamic colors when drawing.
static const CGFloat SDMenuRadius=13, SDCardRadius=12, SDCardInset=10;
static const NSTimeInterval SDHeadingFade=0.12, SDContentReveal=0.14, SDSelectionMove=0.16;
static inline NSColor *sd_card_fill(void) { return [NSColor.labelColor colorWithAlphaComponent:0.055]; }
static inline NSFont *sd_value_font(void) {
    return [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightSemibold];
}
