#import "VolumeSpace.h"
#import "BCLanguage.h"
#import "SystemStats.h"
#import <mach/mach.h>
#import <mach/mach_host.h>
#import <sys/sysctl.h>
#import <IOKit/IOKitLib.h>
#import <libproc.h>
#import <mach/mach_time.h>

@implementation BCSystemStats {
    processor_cpu_load_info_t _prevLoad; mach_msg_type_number_t _prevCount;
    uint64_t _prevWall, _prevWritten;
    NSMutableDictionary<NSNumber*,NSNumber*> *_prevProcTime;   // pid → ns de CPU acumulados
    double _lastSample; BOOL _busy;
    dispatch_queue_t _q;
}
+ (instancetype)shared { static BCSystemStats *s; static dispatch_once_t o; dispatch_once(&o,^{ s=[self new]; }); return s; }
- (instancetype)init {
    if((self=[super init])) { _q=dispatch_queue_create("boig.stats",DISPATCH_QUEUE_SERIAL); _gpuPercent=-1; _gpuMemGB=-1; _diskFreeGB=-1; }
    return self;
}
- (void)dealloc {
    if(_prevLoad)vm_deallocate(mach_task_self(),(vm_address_t)_prevLoad,_prevCount*sizeof(integer_t));
}
- (void)sampleIfNeeded {
    double now=NSProcessInfo.processInfo.systemUptime;
    if(_busy || now-_lastSample<1.0) return;
    _busy=YES; _lastSample=now;
    NSString *path=self.volumePath;
    dispatch_async(_q,^{ [self sample:path]; dispatch_async(dispatch_get_main_queue(),^{ self->_busy=NO; }); });
}

static uint64_t nowNs(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

- (void)sample:(NSString *)path {
    // CPU del sistema: diferencia de ticks entre muestras.
    mach_port_t host=mach_host_self();
    natural_t ncpu=0; processor_info_array_t info; mach_msg_type_number_t count;
    if(host_processor_info(host,PROCESSOR_CPU_LOAD_INFO,&ncpu,&info,&count)==KERN_SUCCESS) {
        processor_cpu_load_info_t load=(processor_cpu_load_info_t)info;
        if(_prevLoad && _prevCount==count) {
            uint64_t busy=0,total=0;
            for(natural_t i=0;i<ncpu;i++) for(int s=0;s<CPU_STATE_MAX;s++) {
                uint64_t d=load[i].cpu_ticks[s]-_prevLoad[i].cpu_ticks[s];
                total+=d; if(s!=CPU_STATE_IDLE) busy+=d;
            }
            _cpuSystem= total? 100.0*busy/total : 0;
            vm_deallocate(mach_task_self(),(vm_address_t)_prevLoad,_prevCount*sizeof(integer_t));
        } else if(_prevLoad) vm_deallocate(mach_task_self(),(vm_address_t)_prevLoad,_prevCount*sizeof(integer_t));
        _prevLoad=load; _prevCount=count;
    }
    // CPU y memoria de la app: proceso principal más sus auxiliares (CEF de fuentes web e invitados, BoigMaster…).
    static mach_timebase_info_data_t tb; if(!tb.denom) mach_timebase_info(&tb);
    NSMutableArray<NSNumber*> *pids=[NSMutableArray arrayWithObject:@(getpid())];
    for(NSUInteger k=0;k<pids.count && k<256;k++) {
        pid_t kids[256]; int n=proc_listchildpids(pids[k].intValue,kids,sizeof kids);
        for(int j=0;j<n && j<256;j++) if(kids[j]>0) [pids addObject:@(kids[j])];
    }
    uint64_t wall=nowNs(), footprint=0, deltaNs=0;
    NSMutableDictionary *procTime=[NSMutableDictionary dictionary];
    for(NSNumber *pid in pids) {
        struct rusage_info_v2 ri;
        if(proc_pid_rusage(pid.intValue,RUSAGE_INFO_V2,(rusage_info_t *)&ri)!=0) continue;
        uint64_t ns=(ri.ri_user_time+ri.ri_system_time)*tb.numer/tb.denom;   // en arm64 vienen en ticks de mach
        footprint+=ri.ri_phys_footprint; procTime[pid]=@(ns);
        NSNumber *prev=_prevProcTime[pid];
        if(prev && ns>=prev.unsignedLongLongValue) deltaNs+=ns-prev.unsignedLongLongValue;
    }
    // Porcentaje de todo el Mac, comparable con la CPU total.
    if(_prevWall && wall>_prevWall && ncpu) _cpuApp=100.0*(double)deltaNs/((double)(wall-_prevWall)*ncpu);
    _prevProcTime=procTime; _appProcesses=procTime.count;
    _appRamGB=footprint/1073741824.0;
    double dt=_prevWall&&wall>_prevWall?(wall-_prevWall)/1e9:0;

    // Memoria del sistema (como Monitor de Actividad: app + cableada + comprimida).
    uint64_t memsize=0; size_t sz=sizeof(memsize); sysctlbyname("hw.memsize",&memsize,&sz,NULL,0);
    vm_statistics64_data_t vm; mach_msg_type_number_t vc=HOST_VM_INFO64_COUNT;
    vm_size_t page=0; host_page_size(host,&page);
    if(host_statistics64(host,HOST_VM_INFO64,(host_info64_t)&vm,&vc)==KERN_SUCCESS) {
        uint64_t appPages=vm.internal_page_count>vm.purgeable_count?vm.internal_page_count-vm.purgeable_count:0;
        uint64_t used=(appPages+vm.wire_count+vm.compressor_page_count)*(uint64_t)page;
        _ramUsedGB=used/1073741824.0;
    }
    mach_port_deallocate(mach_task_self(),host);
    _ramTotalGB=memsize/1073741824.0;
    int level=0; sz=sizeof(level);
    if(sysctlbyname("kern.memorystatus_vm_pressure_level",&level,&sz,NULL,0)==0) _memoryPressure=level>=2; // 2=aviso, 4=crítico

    // GPU (Apple Silicon: estadísticas del acelerador).
    double gpu=-1, gmem=-1;
    io_iterator_t it=0;
    if(IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("IOAccelerator"),&it)==KERN_SUCCESS) {
        io_object_t svc;
        while((svc=IOIteratorNext(it))) {
            CFTypeRef ps=IORegistryEntryCreateCFProperty(svc,CFSTR("PerformanceStatistics"),kCFAllocatorDefault,0);
            if(ps && CFGetTypeID(ps)==CFDictionaryGetTypeID()) {
                NSDictionary *d=(__bridge NSDictionary*)ps;
                NSNumber *u=d[@"Device Utilization %"]; if(u) gpu=MAX(gpu,u.doubleValue);
                NSNumber *m=d[@"In use system memory"]; if(m) gmem=MAX(gmem,m.doubleValue/1073741824.0);
            }
            if(ps) CFRelease(ps);
            IOObjectRelease(svc);
        }
        IOObjectRelease(it);
    }
    _gpuPercent=gpu; _gpuMemGB=gmem;

    // Disco: espacio libre en la carpeta de grabación y bytes escritos por los discos.
    NSNumber *free=BCFreeBytes(path.length ? path : NSHomeDirectory());
    _diskFreeGB=free?free.doubleValue/1e9:-1;
    uint64_t written=0;
    if(IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("IOBlockStorageDriver"),&it)==KERN_SUCCESS) {
        io_object_t svc;
        while((svc=IOIteratorNext(it))) {
            CFTypeRef st=IORegistryEntryCreateCFProperty(svc,CFSTR("Statistics"),kCFAllocatorDefault,0);
            if(st && CFGetTypeID(st)==CFDictionaryGetTypeID()) written+=[((__bridge NSDictionary*)st)[@"Bytes (Write)"] unsignedLongLongValue];
            if(st) CFRelease(st);
            IOObjectRelease(svc);
        }
        IOObjectRelease(it);
    }
    if(dt>0)_diskWriteMBs=0;
    if(_prevWritten && dt>0 && written>=_prevWritten) _diskWriteMBs=(written-_prevWritten)/dt/1e6;
    _prevWritten=written; _prevWall=wall;
    _thermal=NSProcessInfo.processInfo.thermalState;
}

- (NSString *)summary {
    NSMutableArray *p=[NSMutableArray array];
    [p addObject:[NSString stringWithFormat:@"CPU %2.0f%% (app %.0f%%)",self.cpuSystem,self.cpuApp]];
    [p addObject:[NSString stringWithFormat:@"RAM %.1f/%.0f GB (app %.1f)%@",self.ramUsedGB,self.ramTotalGB,self.appRamGB,self.memoryPressure?@" ⚠︎":@""]];
    if(self.gpuPercent>=0) [p addObject:self.gpuMemGB>=0?[NSString stringWithFormat:@"GPU %.0f%% · %.1f GB",self.gpuPercent,self.gpuMemGB]:[NSString stringWithFormat:@"GPU %.0f%%",self.gpuPercent]];
    if(self.diskFreeGB>=0) [p addObject:[NSString stringWithFormat:BCTr(@"Disco %.0f GB libres · %.0f MB/s"),self.diskFreeGB,self.diskWriteMBs]];
    static NSString *const th[]={@"Térmico normal",@"Térmico alto",@"Térmico muy alto ⚠︎",@"Térmico crítico ⚠︎"};
    NSInteger t=MAX(0,MIN(3,self.thermal)); [p addObject:BCTr(th[t])];
    return [p componentsJoinedByString:@"   "];
}
- (BOOL)warning { return self.cpuSystem>85 || self.memoryPressure || self.gpuPercent>90 || self.thermal>=2 || (self.diskFreeGB>=0&&self.diskFreeGB<20); }
@end
