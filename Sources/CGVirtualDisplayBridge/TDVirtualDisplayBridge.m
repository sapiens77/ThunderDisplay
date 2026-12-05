#import "TDVirtualDisplayBridge.h"
#import <objc/message.h>

// Local protocol declarations matching verified macOS CoreGraphics runtime signatures.
// Classes are instantiated exclusively via NSClassFromString so there are zero private linker deps.
@protocol TDPrivateCGVirtualDisplayDescriptor <NSObject>
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) uint32_t vendorID;
@property (nonatomic, assign) uint32_t productID;
@property (nonatomic, assign) uint32_t serialNum;
@property (nonatomic, assign) uint32_t serialNumber;
@property (nonatomic, assign) uint32_t maxPixelsWide;
@property (nonatomic, assign) uint32_t maxPixelsHigh;
@property (nonatomic, assign) CGSize sizeInMillimeters;
@property (nonatomic, assign) CGPoint redPrimary;
@property (nonatomic, assign) CGPoint greenPrimary;
@property (nonatomic, assign) CGPoint bluePrimary;
@property (nonatomic, assign) CGPoint whitePoint;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy, nullable) void (^terminationHandler)(id display, id error);
@end

@protocol TDPrivateCGVirtualDisplayMode <NSObject>
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)refreshRate;
@end

@protocol TDPrivateCGVirtualDisplaySettings <NSObject>
@property (nonatomic, assign) uint32_t hiDPI;
@property (nonatomic, assign) uint32_t rotation;
@property (nonatomic, strong) NSArray *modes;
@end

@protocol TDPrivateCGVirtualDisplay <NSObject>
@property (nonatomic, readonly) CGDirectDisplayID displayID;
- (nullable instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@end

static NSString * const TDVirtualDisplayErrorDomain = @"com.thunderdisplay.virtualdisplay";

@implementation TDVirtualDisplayConfig

- (instancetype)init {
    self = [super init];
    if (self) {
        _name = @"ThunderDisplay Virtual";
        _vendorID = 0x5444; // "TD"
        _productID = 0x0001;
        _serialNumber = 1;
        _pixelWidth = 1920;
        _pixelHeight = 1080;
        _logicalWidth = 1920;
        _logicalHeight = 1080;
        _refreshRate = 60.0;
        _hiDPI = NO;
        _useDisplayP3 = YES;
        _sizeInMillimeters = CGSizeMake(597.0, 336.0); // ~27" 16:9 default
    }
    return self;
}

@end

@interface TDVirtualDisplayHandle ()
@property (nonatomic, strong, nullable) id<TDPrivateCGVirtualDisplay> virtualDisplay;
@property (nonatomic, strong) dispatch_queue_t displayQueue;
@property (nonatomic, assign) CGDirectDisplayID displayID;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, assign) uint32_t pixelWidth;
@property (nonatomic, assign) uint32_t pixelHeight;
@property (nonatomic, assign) BOOL isActive;
@end

@implementation TDVirtualDisplayHandle

+ (BOOL)isSupportedOnCurrentSystem {
    return NSClassFromString(@"CGVirtualDisplay") != nil &&
           NSClassFromString(@"CGVirtualDisplayDescriptor") != nil &&
           NSClassFromString(@"CGVirtualDisplaySettings") != nil &&
           NSClassFromString(@"CGVirtualDisplayMode") != nil;
}

- (nullable instancetype)initWithConfig:(TDVirtualDisplayConfig *)config
                     terminationHandler:(nullable void (^)(void))terminationHandler
                                  error:(NSError * _Nullable * _Nullable)error {
    self = [super init];
    if (!self) {
        return nil;
    }

    Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");

    if (!descriptorClass || !displayClass || !settingsClass || !modeClass) {
        if (error) {
            *error = [NSError errorWithDomain:TDVirtualDisplayErrorDomain
                                         code:1001
                                     userInfo:@{NSLocalizedDescriptionKey: @"CGVirtualDisplay runtime classes are unavailable on this macOS version."}];
        }
        return nil;
    }

    _displayQueue = dispatch_queue_create("com.thunderdisplay.virtualdisplay.queue", DISPATCH_QUEUE_SERIAL);
    _displayName = [config.name copy];
    _pixelWidth = config.pixelWidth;
    _pixelHeight = config.pixelHeight;

    id<TDPrivateCGVirtualDisplayDescriptor> descriptor = [[descriptorClass alloc] init];
    descriptor.name = config.name;
    descriptor.vendorID = config.vendorID;
    descriptor.productID = config.productID;
    if ([descriptor respondsToSelector:@selector(setSerialNumber:)]) {
        descriptor.serialNumber = config.serialNumber;
    }
    if ([descriptor respondsToSelector:@selector(setSerialNum:)]) {
        descriptor.serialNum = config.serialNumber;
    }
    descriptor.maxPixelsWide = config.pixelWidth;
    descriptor.maxPixelsHigh = config.pixelHeight;
    descriptor.sizeInMillimeters = config.sizeInMillimeters;

    // Display P3 (D65) or sRGB / Rec.709 chromaticity coordinates
    if (config.useDisplayP3) {
        descriptor.redPrimary = CGPointMake(0.6800, 0.3200);
        descriptor.greenPrimary = CGPointMake(0.2650, 0.6900);
        descriptor.bluePrimary = CGPointMake(0.1500, 0.0600);
        descriptor.whitePoint = CGPointMake(0.3127, 0.3290);
    } else {
        descriptor.redPrimary = CGPointMake(0.6400, 0.3300);
        descriptor.greenPrimary = CGPointMake(0.3000, 0.6000);
        descriptor.bluePrimary = CGPointMake(0.1500, 0.0600);
        descriptor.whitePoint = CGPointMake(0.3127, 0.3290);
    }
    descriptor.queue = _displayQueue;

    __weak typeof(self) weakSelf = self;
    descriptor.terminationHandler = ^(id _Nullable disp, id _Nullable err) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf) {
            strongSelf.isActive = NO;
        }
        if (terminationHandler) {
            terminationHandler();
        }
    };

    id<TDPrivateCGVirtualDisplay> vDisplay = [(id<TDPrivateCGVirtualDisplay>)[displayClass alloc] initWithDescriptor:descriptor];
    if (!vDisplay || vDisplay.displayID == kCGNullDirectDisplay) {
        if (error) {
            *error = [NSError errorWithDomain:TDVirtualDisplayErrorDomain
                                         code:1002
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to instantiate CGVirtualDisplay."}];
        }
        return nil;
    }

    NSMutableArray *modes = [NSMutableArray array];
    double rate = config.refreshRate > 0 ? config.refreshRate : 60.0;

    if (config.hiDPI && config.logicalWidth > 0 && config.logicalHeight > 0) {
        id<TDPrivateCGVirtualDisplayMode> logicalMode =
            [(id<TDPrivateCGVirtualDisplayMode>)[modeClass alloc] initWithWidth:config.logicalWidth
                                                                         height:config.logicalHeight
                                                                    refreshRate:rate];
        if (logicalMode) {
            [modes addObject:logicalMode];
        }
    }

    if (config.pixelWidth != config.logicalWidth || config.pixelHeight != config.logicalHeight || modes.count == 0) {
        id<TDPrivateCGVirtualDisplayMode> nativeMode =
            [(id<TDPrivateCGVirtualDisplayMode>)[modeClass alloc] initWithWidth:config.pixelWidth
                                                                         height:config.pixelHeight
                                                                    refreshRate:rate];
        if (nativeMode) {
            [modes addObject:nativeMode];
        }
    }

    id<TDPrivateCGVirtualDisplaySettings> settings = [[settingsClass alloc] init];
    settings.hiDPI = config.hiDPI ? 1 : 0;
    settings.rotation = 0;
    settings.modes = modes;

    BOOL applied = [vDisplay applySettings:settings];
    if (!applied) {
        if (error) {
            *error = [NSError errorWithDomain:TDVirtualDisplayErrorDomain
                                         code:1003
                                     userInfo:@{NSLocalizedDescriptionKey: @"CGVirtualDisplay applySettings failed."}];
        }
        return nil;
    }

    _virtualDisplay = vDisplay;
    _displayID = vDisplay.displayID;
    _isActive = YES;
    return self;
}

- (void)invalidate {
    self.isActive = NO;
    self.virtualDisplay = nil;
}

- (void)dealloc {
    _virtualDisplay = nil;
}

@end
