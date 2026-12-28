#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const MLVirtualDisplayErrorDomain;

typedef NS_ERROR_ENUM(MLVirtualDisplayErrorDomain, MLVirtualDisplayError) {
    MLVirtualDisplayErrorAPIUnavailable = 1,
    MLVirtualDisplayErrorCreationFailed = 2,
    MLVirtualDisplayErrorSettingsRejected = 3,
};

/// Dono de um CGVirtualDisplay (API privada do CoreGraphics).
/// O monitor existe enquanto este objeto existir e o processo estiver vivo.
/// As classes são procuradas em tempo de execução: se a Apple removê-las, o app
/// continua abrindo e recebe um erro em vez de falhar na inicialização.
@interface MLVirtualDisplay : NSObject

@property (class, readonly, getter=isAPIAvailable) BOOL APIAvailable;
@property (readonly) CGDirectDisplayID displayID;

/// `pixelSizes`: NSValue com NSSize; o primeiro é o preferido.
/// `onTermination` é chamado na fila principal se o sistema encerrar o monitor.
- (nullable instancetype)initWithName:(NSString *)name
                           pixelSizes:(NSArray<NSValue *> *)pixelSizes
                          refreshRate:(double)refreshRate
                    sizeInMillimeters:(CGSize)size
                         serialNumber:(uint32_t)serial
                        onTermination:(void (^)(void))onTermination
                                error:(NSError **)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
