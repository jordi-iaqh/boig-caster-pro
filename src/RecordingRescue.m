#include <arpa/inet.h>
#import "RecordingRescue.h"
#import "BCLanguage.h"
#import "VolumeSpace.h"
#import <AVFoundation/AVFoundation.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdatomic.h>
#ifndef BC_RESCUE_QA
#import "Assistant.h"
#import "Engine.h"
#endif

// Only track paths on the internal volume. Never store media or open the SSD during launch.
static NSMutableSet<NSString *> *pending;
static BOOL working,saveFailed;
static atomic_bool halted;
static NSString *root(void){
#ifdef BC_RESCUE_QA
    return NSProcessInfo.processInfo.environment[@"QA_RESCUE_DIR"];
#else
    return [MREngine.shared.supportDir stringByAppendingPathComponent:@"RecordingRescue"];
#endif
}
static BOOL active(void){
#ifdef BC_RESCUE_QA
    return NO;
#else
    return [BCAssistant productionIsLive];
#endif
}
static BOOL readAt(int fd,void *buf,size_t n,off_t at){
    return pread(fd,buf,n,at)==(ssize_t)n;
}
static uint32_t be32(const uint8_t *p){uint32_t n;memcpy(&n,p,4);return ntohl(n);}
static uint32_t le32(const uint8_t *p){uint32_t n;memcpy(&n,p,4);return CFSwapInt32LittleToHost(n);}

// OBS hybrid files start as fragments. A normal finalization wraps the fragments
// inside a single mdat. Only accept complete moof/mdat pairs after a valid moov.
static off_t videoEnd(int fd,off_t size){
    uint8_t h[16];off_t last=0;
    BOOL init=NO,pair=NO,media=NO;
    for(off_t p=0;p<=size-8 && !atomic_load(&halted);){
        if(!readAt(fd,h,8,p))return 0;
        uint64_t n=be32(h);int header=8;
        if(!p && memcmp(h+4,"ftyp",4))return 0;
        if(n==1){
            if(size-p<16)break;
            if(!readAt(fd,h+8,8,p+8))return 0;
            n=((uint64_t)be32(h+8)<<32)|be32(h+12);header=16;
        }
        if(n<header || n>(uint64_t)(size-p))break;
        if(!memcmp(h+4,"moov",4))init=YES;
        if(!memcmp(h+4,"moof",4)){if(!init || pair)break;pair=YES;}
        if(!memcmp(h+4,"mdat",4)){
            if(n==header)break;
            media=YES;
            if(pair){last=p+n;pair=NO;}
        }
        p+=n;
        if(p==size && init && media && !pair)return p;
    }
    return last;
}
// Pro writes 48 kHz stereo packed PCM24. A crash can leave data length at zero.
static off_t waveEnd(int fd,off_t size,off_t *field){
    uint8_t h[24];
    if(size<44 || size>UINT32_MAX || !readAt(fd,h,12,0) || memcmp(h,"RIFF",4) || memcmp(h+8,"WAVE",4))return 0;
    BOOL pcm=NO;
    for(off_t p=12;p<=size-8 && p<1048576;){
        if(!readAt(fd,h,8,p))return 0;
        off_t n=le32(h+4);
        if(!memcmp(h,"fmt ",4) && n>=16 && readAt(fd,h+8,16,p+8))
            pcm=le32(h+8)==0x20001 && le32(h+12)==48000 && le32(h+20)==0x180006;
        else if(!memcmp(h,"data",4) && pcm){
            *field=p+4;
            off_t available=size-p-8;
            if(n>0 && n<=available && n%6==0 && p+8+n<size && readAt(fd,h,8,0) && le32(h+4)==size-8)available=n;
            return available>=6?p+8+available/6*6:0;
        }
        p+=8+n+(n&1);
    }
    return 0;
}
static BOOL readable(NSString *file,BOOL wav){
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:file] options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}];
    AVAssetReader *r=[[AVAssetReader alloc]initWithAsset:asset error:nil];
    NSMutableArray *outs=[NSMutableArray array];
    BOOL video=NO,audio=NO;
    for(AVAssetTrack *track in asset.tracks){
        if([track.mediaType isEqual:AVMediaTypeVideo])video=YES;
        else if([track.mediaType isEqual:AVMediaTypeAudio])audio=YES;
        else continue;
        AVAssetReaderTrackOutput *out=[[AVAssetReaderTrackOutput alloc]initWithTrack:track outputSettings:nil];
        out.alwaysCopiesSampleData=NO;
        if(![r canAddOutput:out])return NO;
        [r addOutput:out];[outs addObject:out];
    }
    if((wav?!audio:!video) || ![r startReading])return NO;
    for(AVAssetReaderTrackOutput *out in outs){
        BOOL any=NO;CMSampleBufferRef s;
        while((s=[out copyNextSampleBuffer])){
            any|=CMSampleBufferGetNumSamples(s)>0;CFRelease(s);
            if(atomic_load(&halted)){[r cancelReading];return NO;}
        }
        if(!any)return NO;
    }
    return r.status==AVAssetReaderStatusCompleted;
}
static BOOL rescue(NSString *path,NSString *directory,NSString **result){
    NSString *ext=path.pathExtension.lowercaseString;
    if(![@[@"wav",@"mp4",@"mov"] containsObject:ext] || atomic_load(&halted))return NO;
    BOOL wav=[ext isEqual:@"wav"];
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK);
    if(fd<0)return NO;
    struct stat st,after;
    if(fstat(fd,&st) || !S_ISREG(st.st_mode)){close(fd);return NO;}
    off_t field=0,end=wav?waveEnd(fd,st.st_size,&field):videoEnd(fd,st.st_size);
    NSNumber *freeSpace=BCFreeBytes(directory);
    if(!end || !freeSpace || freeSpace.longLongValue<end+16777216){close(fd);return NO;}
    NSString *tmp=[directory stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.%@",NSUUID.UUID.UUIDString,ext]];
    int dest=open(tmp.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL,0600);
    if(dest<0){close(fd);return NO;}
    NSMutableData *buf=[NSMutableData dataWithLength:1024*1024];
    off_t pos=0;
    while(pos<end && !atomic_load(&halted)){
        size_t n=MIN((off_t)buf.length,end-pos);
        if(!readAt(fd,buf.mutableBytes,n,pos) || write(dest,buf.bytes,n)!=(ssize_t)n)break;
        pos+=n;
    }
    BOOL ok=pos==end && !fstat(fd,&after) && after.st_size==st.st_size &&
        st.st_mtimespec.tv_sec==after.st_mtimespec.tv_sec && st.st_mtimespec.tv_nsec==after.st_mtimespec.tv_nsec;
    if(ok && wav){
        uint32_t riff=CFSwapInt32HostToLittle((uint32_t)(end-8)),data=CFSwapInt32HostToLittle((uint32_t)(end-field-4));
        ok=pwrite(dest,&riff,4,4)==4 && pwrite(dest,&data,4,field)==4;
    }
    if(ok && fsync(dest))ok=NO;
    if(close(dest))ok=NO;close(fd);
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *name=[NSString stringWithFormat:@"%@-%@-%@",path.stringByDeletingLastPathComponent.lastPathComponent,NSUUID.UUID.UUIDString,path.lastPathComponent];
    NSString *out=[directory stringByAppendingPathComponent:name];
    if(ok && !atomic_load(&halted) && readable(tmp,wav) && !atomic_load(&halted) && [fm moveItemAtPath:tmp toPath:out error:nil]){
        *result=name;return YES;
    }
    [fm removeItemAtPath:tmp error:nil];return NO;
}

static NSString *latest(NSString *first,BOOL blocks){
    if(!blocks)return first;
    NSString *dir=first.stringByDeletingLastPathComponent,*best=first;
    NSInteger max=1;
    for(NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]){
        NSInteger n=file.integerValue;
        if(n>max && n<=100000 && [file isEqual:[NSString stringWithFormat:@"%04ld.%@",(long)n,first.pathExtension]]){
            best=[dir stringByAppendingPathComponent:file];max=n;
        }
    }
    return best;
}

@implementation BCRecordingRescue
+ (void)scan {
    if(pending)return;
    pending=[NSMutableSet set];
    for(NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:root() error:nil]){
        if(![file.pathExtension isEqual:@"plist"])continue;
        NSString *ticket=[root() stringByAppendingPathComponent:file];
        NSDictionary *doc=[NSDictionary dictionaryWithContentsOfFile:ticket];
        int pid=[doc[@"pid"] intValue];
        if(pid>0 && pid!=getpid() && kill(pid,0)==0)continue;
        if([doc[@"paths"] isKindOfClass:NSArray.class] && [doc[@"paths"] count])[pending addObject:ticket];
    }
}
+ (void)interrupt {atomic_store(&halted,true);}
+ (NSString *)begin:(NSArray *)paths blocks:(BOOL)blocks {
    [self scan];[self interrupt];
    NSString *dir=root();
    NSString *ticket=[dir stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"plist"]];
    NSDictionary *doc=@{@"paths":paths,@"blocks":@(blocks),@"pid":@(getpid())};
    saveFailed=![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil] ||
        ![doc writeToFile:ticket atomically:YES];
    return saveFailed?nil:ticket;
}
+ (void)finish:(NSString *)ticket failed:(BOOL)failed {
    if(!ticket)return;
    if(failed)[pending addObject:ticket];
    else {
        NSError *err=nil;
        if([NSFileManager.defaultManager removeItemAtPath:ticket error:&err] ||
           ([err.domain isEqual:NSCocoaErrorDomain] && err.code==NSFileNoSuchFileError))[pending removeObject:ticket];
    }
}
+ (NSString *)notice {
    if(working)return BCTr(@"Recuperando grabaciones en copias separadas…");
    if(saveFailed)return BCTr(@"No se pudo guardar el registro de recuperación. Revisa el disco interno.");
    return pending.count?BCTr(@"Grabaciones pendientes · Paneles → Recuperar grabaciones…"):nil;
}
+ (NSArray *)recoverTickets:(NSArray *)tickets directory:(NSString *)directory {
    NSMutableArray *results=[NSMutableArray array];
    for(NSString *ticket in tickets){@autoreleasepool{
        if(atomic_load(&halted))break;
        NSDictionary *doc=[NSDictionary dictionaryWithContentsOfFile:ticket];
        NSArray *paths=doc[@"paths"];
        if(![paths isKindOfClass:NSArray.class])continue;
        NSMutableArray *remaining=[NSMutableArray array];
        for(NSString *first in paths){@autoreleasepool{
            if(![first isKindOfClass:NSString.class] || !first.isAbsolutePath)continue;
            NSString *name=nil;
            if(!atomic_load(&halted) && rescue(latest(first,[doc[@"blocks"] boolValue]),directory,&name))
                [results addObject:name];
            else [remaining addObject:first];
        }}
        if(!remaining.count)[NSFileManager.defaultManager removeItemAtPath:ticket error:nil];
        else if(remaining.count!=paths.count)[@{@"paths":remaining,@"blocks":doc[@"blocks"]?:@NO,@"pid":@0} writeToFile:ticket atomically:YES];
    }}
    return results;
}
+ (void)show {
    [self scan];
    NSAlert *a=[NSAlert new];a.messageText=BCTr(@"Recuperar grabaciones");
    if(active() || working || !pending.count){
        a.informativeText=active()?BCTr(@"Disponible al terminar de grabar y emitir."):self.notice?:BCTr(@"No hay grabaciones pendientes.");
        [a runModal];return;
    }
    a.informativeText=BCTr(@"Conecta el disco original y elige una carpeta con espacio. Se copiará el último bloque legible de cada pista. El final puede faltar. Los originales se conservan.");
    [a addButtonWithTitle:BCTr(@"Elegir destino…")];[a addButtonWithTitle:BCTr(@"Cancelar")];
    [a addButtonWithTitle:BCTr(@"Olvidar avisos…")];
    NSArray *tickets=pending.allObjects;
    NSModalResponse choice=[a runModal];
    if(choice==NSAlertThirdButtonReturn){
        NSAlert *confirm=[NSAlert new];confirm.messageText=BCTr(@"¿Descartar todos los avisos pendientes?");confirm.informativeText=BCTr(@"Solo se borrarán los registros de recuperación. Se conservarán los archivos de grabación.");
        [confirm addButtonWithTitle:BCTr(@"Cancelar")];[confirm addButtonWithTitle:BCTr(@"Descartar avisos")];
        if([confirm runModal]==NSAlertSecondButtonReturn)for(NSString *t in tickets)[self finish:t failed:NO];
        return;
    }
    if(choice!=NSAlertFirstButtonReturn || active())return;
    NSOpenPanel *p=[NSOpenPanel openPanel];p.canChooseDirectories=YES;p.canChooseFiles=NO;p.canCreateDirectories=YES;
    if([p runModal]!=NSModalResponseOK || active() || working)return;
    NSString *dest=p.URL.path;
    working=YES;atomic_store(&halted,false);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        NSArray *names=[self recoverTickets:tickets directory:dest];
        dispatch_async(dispatch_get_main_queue(),^{
            working=NO;
            for(NSString *t in tickets)if(![NSFileManager.defaultManager fileExistsAtPath:t])[pending removeObject:t];
            if(active())return;
            NSAlert *done=[NSAlert new];
            done.messageText=[NSString stringWithFormat:BCTr(@"Copias recuperadas: %ld"),(long)names.count];
            done.informativeText=pending.count?BCTr(@"Quedan pistas pendientes. Comprueba el disco original y el espacio disponible. Si no hay fragmentos completos, la recuperación puede ser imposible."):BCTr(@"Revisa el final de cada copia antes de editar. La duración puede variar entre pistas.");
            [done addButtonWithTitle:BCTr(@"Cerrar")];
            if(names.count)[done addButtonWithTitle:BCTr(@"Ver en Finder")];
            if([done runModal]==NSAlertSecondButtonReturn)[NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:dest]];
        });
    });
}
@end
