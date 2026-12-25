// Pretends a monitor is plugged in until it's stopped, so e2e.swift can test docking without one.
// Uses CoreGraphics' private virtual-display classes: for testing only, never part of the app.
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)rate;
@end
@interface CGVirtualDisplaySettings : NSObject
@property (nonatomic, retain) NSArray *modes;
@property (nonatomic) unsigned int hiDPI;
@end
@interface CGVirtualDisplayDescriptor : NSObject
@property (nonatomic, retain) dispatch_queue_t queue;
@property (nonatomic, retain) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide, maxPixelsHigh, productID, vendorID, serialNum;
@property (nonatomic) CGSize sizeInMillimeters;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property (nonatomic, readonly) unsigned int displayID;
@end

int main(void) {
    @autoreleasepool {
        CGVirtualDisplayDescriptor *descriptor = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
        CGVirtualDisplaySettings *settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
        if (!descriptor || !settings) { puts("not available"); return 1; }
        descriptor.queue = dispatch_get_main_queue();
        descriptor.name = @"Test Monitor";
        // The same numbers every time, so macOS and Tiles see the same monitor come back.
        descriptor.vendorID = 0x7113; descriptor.productID = 0x0001; descriptor.serialNum = 1;
        descriptor.maxPixelsWide = 1920; descriptor.maxPixelsHigh = 1080;
        descriptor.sizeInMillimeters = CGSizeMake(600, 340);
        CGVirtualDisplay *display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
        settings.hiDPI = 0;
        settings.modes = @[[[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:1920 height:1080 refreshRate:60]];
        if (!display || ![display applySettings:settings]) { puts("refused"); return 1; }
        printf("connected as %u\n", display.displayID);
        fflush(stdout);
        [[NSRunLoop mainRunLoop] runUntilDate:NSDate.distantFuture];
    }
    return 0;
}
