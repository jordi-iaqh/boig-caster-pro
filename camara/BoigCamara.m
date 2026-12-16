// Cámara virtual propia «Boig Caster Pro» (extensión de cámara de macOS, CoreMediaIO).
// Un dispositivo con dos flujos:
//   · entrada (sink): solo la app Boig Caster Pro le envía el Programa (NV12),
//   · salida (source): lo que ven Zoom, Meet, Teams, el navegador…
// Sin Programa (la app cerrada o la salida detenida) se muestra un cartel propio.
#import <Foundation/Foundation.h>
#import <CoreMediaIO/CMIOExtension.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <IOKit/audio/IOAudioTypes.h>
#import <os/log.h>
#import <Security/Security.h>

static const int32_t kW = 1920, kH = 1080, kFPS = 30;
static NSString *const kNombre = @"Boig Caster Pro";
// Identificadores fijos: así Zoom y compañía recuerdan la cámara entre versiones.
static NSString *const kDeviceID = @"6B1C4F8E-2D3A-4E5B-9C7D-8A1B2C3D4E5F";
static NSString *const kSourceID = @"7C2D5A9F-3E4B-4F6C-8D9E-9B2C3D4E5F60";
static NSString *const kSinkID   = @"8D3E6BA0-4F5C-4A7D-9EAF-AC3D4E5F6071";
// Firma de la app (para el registro de quién envía imagen).
static NSString *const kAppSigningID = @"com.iahoraquehago.mesa";

// ¿El proceso que envía imagen es Boig Caster Pro firmada por nuestro Team (o por el certificado local de pruebas)?
static BOOL clienteEsLaApp(pid_t pid) {
    if (pid <= 0) return NO;
    SecCodeRef code = NULL;
    NSDictionary *attrs = @{(id)kSecGuestAttributePid: @(pid)};
    if (SecCodeCopyGuestWithAttributes(NULL, (__bridge CFDictionaryRef)attrs, kSecCSDefaultFlags, &code) != errSecSuccess || !code) return NO;
    SecRequirementRef req = NULL;
    NSString *r = [NSString stringWithFormat:@"identifier \"%@\" and anchor apple generic and certificate leaf[subject.OU] = \"%@\"", kAppSigningID, @"6L625VNVRB"];
    BOOL ok = NO;
    if (SecRequirementCreateWithString((__bridge CFStringRef)r, kSecCSDefaultFlags, &req) == errSecSuccess) {
        ok = SecCodeCheckValidity(code, kSecCSDefaultFlags, req) == errSecSuccess;
        CFRelease(req);
    }
    CFRelease(code);
    return ok;
}
static os_log_t LOG(void) { static os_log_t l; static dispatch_once_t o; dispatch_once(&o, ^{ l = os_log_create("com.iahoraquehago.mesa.camara", "camara"); }); return l; }
static uint64_t nowNs(void) { return (uint64_t)(CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) * 1e9); }

@class BCDevice;

#pragma mark - Flujos

@interface BCStream : NSObject <CMIOExtensionStreamSource>
@property(nonatomic, strong) CMIOExtensionStream *stream;
@property(nonatomic, weak) BCDevice *owner;
@property(nonatomic) BOOL sink;
@property(nonatomic, strong) CMIOExtensionStreamFormat *format;
@property(nonatomic, strong) CMIOExtensionClient *client;
@end

@interface BCDevice : NSObject <CMIOExtensionDeviceSource>
@property(nonatomic, strong) CMIOExtensionDevice *device;
@property(nonatomic, strong) BCStream *source, *sinkStream;
- (void)startSource; - (void)stopSource;
- (void)startSink:(CMIOExtensionClient *)client; - (void)stopSink;
@end

@implementation BCStream
- (NSArray<CMIOExtensionStreamFormat *> *)formats { return @[self.format]; }
- (NSSet<CMIOExtensionProperty> *)availableProperties {
    NSMutableSet *s = [NSMutableSet setWithObjects:CMIOExtensionPropertyStreamActiveFormatIndex, CMIOExtensionPropertyStreamFrameDuration, nil];
    if (self.sink) [s addObjectsFromArray:@[CMIOExtensionPropertyStreamSinkBufferQueueSize, CMIOExtensionPropertyStreamSinkBuffersRequiredForStartup,
                                            CMIOExtensionPropertyStreamSinkBufferUnderrunCount, CMIOExtensionPropertyStreamSinkEndOfData]];
    return s;
}
- (CMIOExtensionStreamProperties *)streamPropertiesForProperties:(NSSet<CMIOExtensionProperty> *)properties error:(NSError **)outError {
    CMIOExtensionStreamProperties *p = [CMIOExtensionStreamProperties streamPropertiesWithDictionary:@{}];
    if ([properties containsObject:CMIOExtensionPropertyStreamActiveFormatIndex]) p.activeFormatIndex = @0;
    if ([properties containsObject:CMIOExtensionPropertyStreamFrameDuration])
        p.frameDuration = CFBridgingRelease(CMTimeCopyAsDictionary(CMTimeMake(1, kFPS), NULL));
    if (self.sink) {
        if ([properties containsObject:CMIOExtensionPropertyStreamSinkBufferQueueSize]) p.sinkBufferQueueSize = @1;
        if ([properties containsObject:CMIOExtensionPropertyStreamSinkBuffersRequiredForStartup]) p.sinkBuffersRequiredForStartup = @1;
        if ([properties containsObject:CMIOExtensionPropertyStreamSinkBufferUnderrunCount]) p.sinkBufferUnderrunCount = @0;
        if ([properties containsObject:CMIOExtensionPropertyStreamSinkEndOfData]) p.sinkEndOfData = @0;
    }
    return p;
}
- (BOOL)setStreamProperties:(CMIOExtensionStreamProperties *)streamProperties error:(NSError **)outError { return YES; }
- (BOOL)authorizedToStartStreamForClient:(CMIOExtensionClient *)client {
    if (!self.sink) return YES;
    // El sandbox de la extensión no deja leer la firma de otros procesos (EPERM), y macOS no pasa el signingID
    // del cliente (llega «unknown»). Igual que la cámara de OBS, se acepta la entrada de cualquier proceso del Mac;
    // se intenta verificar y se deja constancia en el registro.
    BOOL nuestra = [client.signingID isEqualToString:kAppSigningID] || clienteEsLaApp(client.pid);
    os_log(LOG(), "entrada de pid %d (%{public}@)%{public}s", client.pid, client.signingID ?: @"?", nuestra ? ": Boig Caster Pro verificada" : "");
    self.client = client;
    return YES;
}
- (BOOL)startStreamAndReturnError:(NSError **)outError {
    if (self.sink) { if (self.client) [self.owner startSink:self.client]; } else [self.owner startSource];
    return YES;
}
- (BOOL)stopStreamAndReturnError:(NSError **)outError {
    if (self.sink) [self.owner stopSink]; else [self.owner stopSource];
    return YES;
}
@end

#pragma mark - Dispositivo

@implementation BCDevice {
    dispatch_queue_t _q;
    dispatch_source_t _sourceTimer, _sinkTimer;
    NSInteger _sourceUsers;
    BOOL _sinking, _consuming;
    uint64_t _lastSinkNs, _sequence;
    CVPixelBufferRef _cartel;
    CMFormatDescriptionRef _cartelFormat;
}
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _q = dispatch_queue_create("com.iahoraquehago.mesa.camara.video", DISPATCH_QUEUE_SERIAL);
    _device = [CMIOExtensionDevice deviceWithLocalizedName:kNombre deviceID:[[NSUUID alloc] initWithUUIDString:kDeviceID] legacyDeviceID:nil source:self];
    CMFormatDescriptionRef fd = NULL;
    CMVideoFormatDescriptionCreate(kCFAllocatorDefault, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kW, kH, NULL, &fd);
    CMIOExtensionStreamFormat *format = [CMIOExtensionStreamFormat streamFormatWithFormatDescription:fd maxFrameDuration:CMTimeMake(1, kFPS) minFrameDuration:CMTimeMake(1, kFPS) validFrameDurations:nil];
    if (fd) CFRelease(fd);
    _source = [BCStream new]; _source.owner = self; _source.format = format;
    _source.stream = [CMIOExtensionStream streamWithLocalizedName:kNombre streamID:[[NSUUID alloc] initWithUUIDString:kSourceID]
                                                       direction:CMIOExtensionStreamDirectionSource clockType:CMIOExtensionStreamClockTypeHostTime source:_source];
    _sinkStream = [BCStream new]; _sinkStream.owner = self; _sinkStream.sink = YES; _sinkStream.format = format;
    _sinkStream.stream = [CMIOExtensionStream streamWithLocalizedName:[kNombre stringByAppendingString:@" · Entrada"] streamID:[[NSUUID alloc] initWithUUIDString:kSinkID]
                                                           direction:CMIOExtensionStreamDirectionSink clockType:CMIOExtensionStreamClockTypeHostTime source:_sinkStream];
    NSError *e = nil;
    if (![_device addStream:_source.stream error:&e] || ![_device addStream:_sinkStream.stream error:&e]) os_log_error(LOG(), "addStream: %{public}@", e);
    [self dibujarCartel];
    return self;
}
- (NSSet<CMIOExtensionProperty> *)availableProperties { return [NSSet setWithObjects:CMIOExtensionPropertyDeviceTransportType, CMIOExtensionPropertyDeviceModel, nil]; }
- (CMIOExtensionDeviceProperties *)devicePropertiesForProperties:(NSSet<CMIOExtensionProperty> *)properties error:(NSError **)outError {
    CMIOExtensionDeviceProperties *p = [CMIOExtensionDeviceProperties devicePropertiesWithDictionary:@{}];
    if ([properties containsObject:CMIOExtensionPropertyDeviceTransportType]) p.transportType = @(kIOAudioDeviceTransportTypeVirtual);
    if ([properties containsObject:CMIOExtensionPropertyDeviceModel]) p.model = kNombre;
    return p;
}
- (BOOL)setDeviceProperties:(CMIOExtensionDeviceProperties *)deviceProperties error:(NSError **)outError { return YES; }

// Cartel cuando no llega Programa: fondo negro, botón amarillo y el nombre.
- (void)dibujarCartel {
    size_t w = kW, h = kH;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!c) return;
    CGContextSetRGBFillColor(c, 0.04, 0.04, 0.045, 1); CGContextFillRect(c, CGRectMake(0, 0, w, h));
    CGFloat r = 120, cx = w / 2.0, cy = h / 2.0 + 90;
    CGContextSetRGBFillColor(c, 0.12, 0.12, 0.13, 1); CGContextFillEllipseInRect(c, CGRectMake(cx - r - 22, cy - r - 22, 2 * (r + 22), 2 * (r + 22)));
    CGContextSetRGBFillColor(c, 0.965, 0.95, 0.0, 1); CGContextFillEllipseInRect(c, CGRectMake(cx - r, cy - r, 2 * r, 2 * r));
    void (^texto)(NSString *, CGFloat, CGFloat, CGFloat) = ^(NSString *s, CGFloat size, CGFloat y, CGFloat gris) {
        CTFontRef f = CTFontCreateWithName(CFSTR("Helvetica-Bold"), size, NULL);
        CGColorRef col = CGColorCreateGenericRGB(gris, gris, gris, 1);
        NSDictionary *a = @{(id)kCTFontAttributeName: (__bridge id)f, (id)kCTForegroundColorAttributeName: (__bridge id)col};
        CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef)[[NSAttributedString alloc] initWithString:s attributes:a]);
        double lw = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
        CGContextSetTextPosition(c, (w - lw) / 2.0, y);
        CTLineDraw(line, c);
        CFRelease(line); CGColorRelease(col); CFRelease(f);
    };
    texto(kNombre, 76, cy - r - 150, 0.96);
    texto(@"Abre Boig Caster Pro y elige esta cámara en «Cámara virtual · Programa»", 30, cy - r - 210, 0.6);
    const uint8_t *rgba = CGBitmapContextGetData(c);
    NSDictionary *attrs = @{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}};
    if (CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, (__bridge CFDictionaryRef)attrs, &_cartel) == kCVReturnSuccess) {
        CVPixelBufferLockBaseAddress(_cartel, 0);
        uint8_t *Y = CVPixelBufferGetBaseAddressOfPlane(_cartel, 0), *UV = CVPixelBufferGetBaseAddressOfPlane(_cartel, 1);
        size_t yp = CVPixelBufferGetBytesPerRowOfPlane(_cartel, 0), uvp = CVPixelBufferGetBytesPerRowOfPlane(_cartel, 1);
        // CGBitmapContext tiene el origen abajo; el búfer de vídeo, arriba.
        for (size_t y = 0; y < h; y++) {
            const uint8_t *row = rgba + (h - 1 - y) * w * 4;
            for (size_t x = 0; x < w; x++) {
                double R = row[4 * x], G = row[4 * x + 1], B = row[4 * x + 2];
                Y[y * yp + x] = (uint8_t)(16 + 0.1826 * R + 0.6142 * G + 0.0620 * B);
                if (!(y & 1) && !(x & 1)) {
                    UV[(y / 2) * uvp + x] = (uint8_t)(128 - 0.1006 * R - 0.3386 * G + 0.4392 * B);
                    UV[(y / 2) * uvp + x + 1] = (uint8_t)(128 + 0.4392 * R - 0.3989 * G - 0.0403 * B);
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(_cartel, 0);
        CVBufferSetAttachment(_cartel, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(_cartel, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(_cartel, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, _cartel, &_cartelFormat);
    }
    CGContextRelease(c);
}

- (void)enviar:(CVPixelBufferRef)pix formato:(CMFormatDescriptionRef)fmt {
    uint64_t t = nowNs();
    CMSampleTimingInfo timing = {CMTimeMake(1, kFPS), CMTimeMake((int64_t)t, 1000000000), kCMTimeInvalid};
    CMSampleBufferRef sb = NULL;
    if (CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pix, fmt, &timing, &sb) == noErr && sb) {
        [_source.stream sendSampleBuffer:sb discontinuity:CMIOExtensionStreamDiscontinuityFlagNone hostTimeInNanoseconds:t];
        CFRelease(sb);
    }
}

- (void)startSource {
    dispatch_async(_q, ^{
        if (++self->_sourceUsers > 1 || self->_sourceTimer) return;
        self->_sourceTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_q);
        dispatch_source_set_timer(self->_sourceTimer, DISPATCH_TIME_NOW, NSEC_PER_SEC / kFPS, NSEC_PER_MSEC);
        dispatch_source_set_event_handler(self->_sourceTimer, ^{
            // Si el Programa deja de llegar más de medio segundo, se ve el cartel (no una imagen congelada).
            if (self->_cartel && nowNs() - self->_lastSinkNs > 500000000ull) [self enviar:self->_cartel formato:self->_cartelFormat];
        });
        dispatch_resume(self->_sourceTimer);
    });
}
- (void)stopSource {
    dispatch_async(_q, ^{
        if (self->_sourceUsers > 0) self->_sourceUsers--;
        if (self->_sourceUsers == 0 && self->_sourceTimer) { dispatch_source_cancel(self->_sourceTimer); self->_sourceTimer = nil; }
    });
}

- (void)consumir:(CMIOExtensionClient *)client {
    if (!_sinking || _consuming) return;
    _consuming = YES;
    [_sinkStream.stream consumeSampleBufferFromClient:client completionHandler:^(CMSampleBufferRef sb, uint64_t seq, CMIOExtensionStreamDiscontinuityFlags disc, BOOL more, NSError *err) {
        if (sb) CFRetain(sb);
        dispatch_async(self->_q, ^{
            self->_consuming = NO;
            if (!sb) return;
            uint64_t t = nowNs();
            CVImageBufferRef pix = CMSampleBufferGetImageBuffer(sb);
            CMFormatDescriptionRef fmt = CMSampleBufferGetFormatDescription(sb);
            if (pix && fmt && self->_sourceUsers > 0) [self enviar:pix formato:fmt];
            if (pix) self->_lastSinkNs = t;
            [self->_sinkStream.stream notifyScheduledOutputChanged:[CMIOExtensionScheduledOutput scheduledOutputWithSequenceNumber:seq hostTimeInNanoseconds:t]];
            CFRelease(sb);
            if (more) [self consumir:client];
        });
    }];
}
- (void)startSink:(CMIOExtensionClient *)client {
    dispatch_async(_q, ^{
        if (self->_sinkTimer) { dispatch_source_cancel(self->_sinkTimer); self->_sinkTimer = nil; }
        self->_sinking = YES; self->_consuming = NO;
        os_log(LOG(), "entrada iniciada");
        self->_sinkTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_q);
        dispatch_source_set_timer(self->_sinkTimer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 120, NSEC_PER_MSEC);
        dispatch_source_set_event_handler(self->_sinkTimer, ^{ [self consumir:client]; });
        dispatch_resume(self->_sinkTimer);
    });
}
- (void)stopSink {
    dispatch_async(_q, ^{
        self->_sinking = NO; self->_lastSinkNs = 0;
        if (self->_sinkTimer) { dispatch_source_cancel(self->_sinkTimer); self->_sinkTimer = nil; }
        self->_sinkStream.client = nil;
        os_log(LOG(), "entrada detenida");
    });
}
@end

#pragma mark - Proveedor

@interface BCProvider : NSObject <CMIOExtensionProviderSource>
@property(nonatomic, strong) CMIOExtensionProvider *provider;
@property(nonatomic, strong) BCDevice *device;
@end
@implementation BCProvider
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _provider = [CMIOExtensionProvider providerWithSource:self clientQueue:nil];
    _device = [BCDevice new];
    NSError *e = nil;
    if (![_provider addDevice:_device.device error:&e]) os_log_error(LOG(), "addDevice: %{public}@", e);
    return self;
}
- (BOOL)connectClient:(CMIOExtensionClient *)client error:(NSError **)outError { return YES; }
- (void)disconnectClient:(CMIOExtensionClient *)client {}
- (NSSet<CMIOExtensionProperty> *)availableProperties { return [NSSet setWithObjects:CMIOExtensionPropertyProviderManufacturer, CMIOExtensionPropertyProviderName, nil]; }
- (CMIOExtensionProviderProperties *)providerPropertiesForProperties:(NSSet<CMIOExtensionProperty> *)properties error:(NSError **)outError {
    CMIOExtensionProviderProperties *p = [CMIOExtensionProviderProperties providerPropertiesWithDictionary:@{}];
    if ([properties containsObject:CMIOExtensionPropertyProviderManufacturer]) p.manufacturer = @"IAhoraQuéHago";
    if ([properties containsObject:CMIOExtensionPropertyProviderName]) p.name = kNombre;
    return p;
}
- (BOOL)setProviderProperties:(CMIOExtensionProviderProperties *)providerProperties error:(NSError **)outError { return YES; }
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        BCProvider *p = [BCProvider new];
        [CMIOExtensionProvider startServiceWithProvider:p.provider];
        CFRunLoopRun();
    }
    return 0;
}
