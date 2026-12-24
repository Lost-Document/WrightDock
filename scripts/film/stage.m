// A display of its own to film on, there while this runs: 1200×750 at 2x, made
// the main one (the dock lives on the main display), with a plain backdrop over
// the desktop so no files or widgets are seen. Yours moves to its left,
// and is back where it was when this ends. Uses private CoreGraphics classes.
#import <Cocoa/Cocoa.h>

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)w height:(NSUInteger)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property (nonatomic) unsigned int hiDPI;
@property (nonatomic, retain) NSArray *modes;
@end
@interface CGVirtualDisplayDescriptor : NSObject
@property (nonatomic, retain) dispatch_queue_t queue;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide, maxPixelsHigh, productID, vendorID, serialNum;
@property (nonatomic) CGSize sizeInMillimeters;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@property (nonatomic, readonly) unsigned int displayID;
@end

@interface Backdrop : NSView
@end
@implementation Backdrop
- (void)drawRect:(NSRect)r {
    NSColor *(^c)(int) = ^(int h) { return [NSColor colorWithSRGBRed:(h >> 16) / 255.0 green:(h >> 8 & 255) / 255.0 blue:(h & 255) / 255.0 alpha:1]; };
    [[[NSGradient alloc] initWithColors:@[c(0x8FB8DE), c(0xC4D3EC), c(0xF2CDBE)]] drawInRect:self.bounds angle:60];
}
@end

// Says what the hand is doing (⌥-click, a key), low on the stage. "" takes it away.
static void say(NSString *text, NSRect screen) {
    static NSPanel *panel; static NSTextField *label;
    if (!panel) {
        panel = [[NSPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
        panel.level = NSStatusWindowLevel; panel.opaque = NO; panel.backgroundColor = NSColor.clearColor; panel.ignoresMouseEvents = YES; panel.hidesOnDeactivate = NO;
        panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary;
        NSView *v = [NSView new]; v.wantsLayer = YES; v.layer.cornerRadius = 14; v.layer.backgroundColor = [NSColor colorWithWhite:0.08 alpha:0.86].CGColor;
        label = [NSTextField labelWithString:@""]; label.font = [NSFont systemFontOfSize:24 weight:NSFontWeightSemibold]; label.textColor = NSColor.whiteColor;
        [v addSubview:label]; panel.contentView = v;
    }
    if (!text.length) { [panel orderOut:nil]; return; }
    label.stringValue = text; [label sizeToFit];
    NSSize n = label.frame.size;
    [panel setFrame:NSMakeRect(NSMidX(screen) - 75 - n.width / 2 - 22, NSMinY(screen) + 34, n.width + 44, n.height + 22) display:YES];
    [label setFrameOrigin:NSMakePoint(22, 11)];
    [panel orderFrontRegardless];
}

int main(int argc, char **argv) { @autoreleasepool {
    const int W = 1200, H = 750;
    NSApplication *app = NSApplication.sharedApplication;
    app.activationPolicy = NSApplicationActivationPolicyProhibited;
    CGDirectDisplayID old = CGMainDisplayID();

    CGVirtualDisplayDescriptor *d = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
    d.queue = dispatch_get_main_queue(); d.name = @"Stage";
    d.maxPixelsWide = W * 2; d.maxPixelsHigh = H * 2; d.sizeInMillimeters = CGSizeMake(300, 188);
    d.productID = d.vendorID = 0x5744; d.serialNum = 1;
    static CGVirtualDisplay *stage; // gone when it's let go, so it's kept
    stage = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
    CGVirtualDisplaySettings *s = [NSClassFromString(@"CGVirtualDisplaySettings") new];
    s.hiDPI = 1;
    s.modes = @[[[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:W height:H refreshRate:60]];
    if (!stage || ![stage applySettings:s]) { fprintf(stderr, "No stage: this macOS doesn't make virtual displays.\n"); return 1; }
    [NSThread sleepForTimeInterval:2];

    CGDisplayConfigRef change;
    CGBeginDisplayConfiguration(&change);
    CGConfigureDisplayOrigin(change, stage.displayID, 0, 0);
    bool right = argc > 1 && !strcmp(argv[1], "right"); // to try the dock with a display beyond it
    CGConfigureDisplayOrigin(change, old, right ? W : -(int)CGDisplayBounds(old).size.width, 0); // on the left: the dock's space is held at the right-hand edge of all of them
    if (CGCompleteDisplayConfiguration(change, kCGConfigureForAppOnly) || CGMainDisplayID() != stage.displayID) { fprintf(stderr, "The stage isn't the main display.\n"); return 1; }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        for (NSScreen *screen in NSScreen.screens) {
            if ([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue] != stage.displayID) continue;
            static NSWindow *w;
            w = [[NSWindow alloc] initWithContentRect:screen.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
            w.level = kCGNormalWindowLevel - 1; // over the desktop's files and widgets
            w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
            w.contentView = [Backdrop new];
            [w setFrame:screen.frame display:YES];
            [w orderFrontRegardless];
            [NSDistributedNotificationCenter.defaultCenter addObserverForName:@"wrightdock.stage.say" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { say(n.object, screen.frame); }];
        }
        puts("ready"); fflush(stdout);
    });
    [app run];
} }
