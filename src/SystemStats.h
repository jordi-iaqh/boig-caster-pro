// Rendimiento del Mac: CPU, memoria, GPU, disco y temperatura, para la barra inferior.
#import <Foundation/Foundation.h>

@interface BCSystemStats : NSObject
+ (instancetype)shared;
@property (nonatomic, copy) NSString *volumePath;   // carpeta de grabación (disco libre)
@property (atomic, readonly) double cpuSystem;      // % de todo el Mac
@property (atomic, readonly) double cpuApp;         // % de todo el Mac: app + procesos auxiliares
@property (atomic, readonly) NSUInteger appProcesses; // procesos contados en cpuApp y appRamGB
@property (atomic, readonly) double ramUsedGB, ramTotalGB, appRamGB;   // appRamGB: huella de app + auxiliares
@property (atomic, readonly) double gpuPercent;     // -1 si no se puede leer
@property (atomic, readonly) double gpuMemGB;       // memoria unificada en uso por la GPU, -1 si no
@property (atomic, readonly) double diskFreeGB;
@property (atomic, readonly) double diskWriteMBs;
@property (atomic, readonly) NSInteger thermal;     // NSProcessInfoThermalState
@property (atomic, readonly) BOOL memoryPressure;
- (void)sampleIfNeeded;                             // como mucho una vez por segundo, en segundo plano
- (NSString *)summary;
- (BOOL)warning;
@end
