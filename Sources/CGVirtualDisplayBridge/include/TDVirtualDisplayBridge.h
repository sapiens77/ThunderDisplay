#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Configuration for creating a macOS virtual display via CoreGraphics CGVirtualDisplay.
@interface TDVirtualDisplayConfig : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) uint32_t vendorID;
@property (nonatomic, assign) uint32_t productID;
@property (nonatomic, assign) uint32_t serialNumber;
@property (nonatomic, assign) uint32_t pixelWidth;
@property (nonatomic, assign) uint32_t pixelHeight;
@property (nonatomic, assign) uint32_t logicalWidth;
@property (nonatomic, assign) uint32_t logicalHeight;
@property (nonatomic, assign) double refreshRate;
@property (nonatomic, assign) BOOL hiDPI;
@property (nonatomic, assign) BOOL useDisplayP3;
@property (nonatomic, assign) CGSize sizeInMillimeters;
@end

/// Safe runtime wrapper around Apple's private CGVirtualDisplay API.
/// Uses NSClassFromString so there are no private link-time symbol dependencies.
@interface TDVirtualDisplayHandle : NSObject

@property (nonatomic, readonly) CGDirectDisplayID displayID;
@property (nonatomic, readonly, copy) NSString *displayName;
@property (nonatomic, readonly) uint32_t pixelWidth;
@property (nonatomic, readonly) uint32_t pixelHeight;
@property (nonatomic, readonly) BOOL isActive;

+ (BOOL)isSupportedOnCurrentSystem;

- (nullable instancetype)initWithConfig:(TDVirtualDisplayConfig *)config
                     terminationHandler:(nullable void (^)(void))terminationHandler
                                  error:(NSError * _Nullable * _Nullable)error;

- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
