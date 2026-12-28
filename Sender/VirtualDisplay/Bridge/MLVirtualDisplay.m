#import <AppKit/AppKit.h>
#import "MLVirtualDisplay.h"

NSErrorDomain const MLVirtualDisplayErrorDomain = @"MonitorLink.VirtualDisplay";

// Assinaturas conferidas no runtime do macOS 26.6.2 (25G83). Ver Documentation/01-Diagnostico.md.
@protocol MLDescriptor <NSObject>
@property (strong) dispatch_queue_t queue;
@property (strong) NSString *name;
@property uint32_t maxPixelsWide, maxPixelsHigh, vendorID, productID, serialNum;
@property CGSize sizeInMillimeters;
@property CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property (copy) void (^terminationHandler)(id, id);
@end
@protocol MLMode <NSObject>
- (id)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)rate;
@end
@protocol MLSettings <NSObject>
@property (strong) NSArray *modes;
@property uint32_t hiDPI;
@end
@protocol MLDisplay <NSObject>
- (id)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@property (readonly) uint32_t displayID;
@end

static BOOL Has(Class cls, NSArray<NSString *> *selectors) {
    if (!cls) return NO;
    for (NSString *name in selectors)
        if (![cls instancesRespondToSelector:NSSelectorFromString(name)]) return NO;
    return YES;
}

static NSError *MakeError(MLVirtualDisplayError code, NSString *message) {
    return [NSError errorWithDomain:MLVirtualDisplayErrorDomain code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation MLVirtualDisplay {
    id<MLDisplay> _display;
}

+ (BOOL)isAPIAvailable {
    return Has(NSClassFromString(@"CGVirtualDisplay"),
               @[@"initWithDescriptor:", @"applySettings:", @"displayID"])
        && Has(NSClassFromString(@"CGVirtualDisplayDescriptor"),
               @[@"setQueue:", @"setName:", @"setMaxPixelsWide:", @"setMaxPixelsHigh:",
                 @"setVendorID:", @"setProductID:", @"setSerialNum:", @"setSizeInMillimeters:",
                 @"setRedPrimary:", @"setGreenPrimary:", @"setBluePrimary:", @"setWhitePoint:",
                 @"setTerminationHandler:"])
        && Has(NSClassFromString(@"CGVirtualDisplayMode"), @[@"initWithWidth:height:refreshRate:"])
        && Has(NSClassFromString(@"CGVirtualDisplaySettings"), @[@"setModes:", @"setHiDPI:"]);
}

- (instancetype)initWithName:(NSString *)name
                  pixelSizes:(NSArray<NSValue *> *)pixelSizes
                 refreshRate:(double)refreshRate
           sizeInMillimeters:(CGSize)size
                serialNumber:(uint32_t)serial
               onTermination:(void (^)(void))onTermination
                       error:(NSError **)error {
    if (!(self = [super init])) return nil;
    if (!MLVirtualDisplay.isAPIAvailable) {
        if (error) *error = MakeError(MLVirtualDisplayErrorAPIUnavailable,
            @"Esta versão do macOS não oferece a API de monitor virtual que o MonitorLink usa.");
        return nil;
    }

    NSMutableArray *modes = [NSMutableArray array];
    uint32_t maxWidth = 0, maxHeight = 0;
    for (NSValue *value in pixelSizes) {
        uint32_t w = (uint32_t)value.sizeValue.width, h = (uint32_t)value.sizeValue.height;
        maxWidth = MAX(maxWidth, w);
        maxHeight = MAX(maxHeight, h);
        [modes addObject:[(id<MLMode>)[NSClassFromString(@"CGVirtualDisplayMode") alloc]
                             initWithWidth:w height:h refreshRate:refreshRate]];
    }

    id<MLDescriptor> descriptor = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
    descriptor.queue = dispatch_get_main_queue();
    descriptor.name = name;
    descriptor.maxPixelsWide = maxWidth;
    descriptor.maxPixelsHigh = maxHeight;
    descriptor.sizeInMillimeters = size;
    descriptor.vendorID = 0x4D4C; // "ML"
    descriptor.productID = 0x0001;
    descriptor.serialNum = serial;
    // Primárias sRGB, iguais às do vídeo Rec.709 que será transmitido.
    descriptor.redPrimary = CGPointMake(0.640, 0.330);
    descriptor.greenPrimary = CGPointMake(0.300, 0.600);
    descriptor.bluePrimary = CGPointMake(0.150, 0.060);
    descriptor.whitePoint = CGPointMake(0.3127, 0.3290);
    descriptor.terminationHandler = ^(id a, id b) {
        dispatch_async(dispatch_get_main_queue(), onTermination);
    };

    _display = [(id<MLDisplay>)[NSClassFromString(@"CGVirtualDisplay") alloc]
                   initWithDescriptor:descriptor];
    if (!_display) {
        if (error) *error = MakeError(MLVirtualDisplayErrorCreationFailed,
                                      @"O macOS recusou a criação do monitor virtual.");
        return nil;
    }

    id<MLSettings> settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
    settings.hiDPI = 0; // 1 pixel lógico = 1 pixel transmitido
    settings.modes = modes;
    if (![_display applySettings:settings] || _display.displayID == kCGNullDirectDisplay) {
        if (error) *error = MakeError(MLVirtualDisplayErrorSettingsRejected,
                                      @"O macOS recusou a resolução do monitor virtual.");
        return nil;
    }
    _displayID = _display.displayID;
    return self;
}

@end
