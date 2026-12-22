#import "BCLanguage.h"
#import "ClipRange.h"
#import <AVFoundation/AVFoundation.h>
#import <CommonCrypto/CommonDigest.h>

void BCPrepareClip(NSString *file, int64_t start, int64_t end, NSString *folder,
                   void (^done)(NSString *, NSString *))
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        void (^finish)(NSString *,NSString *) = ^(NSString *path,NSString *message){
            dispatch_async(dispatch_get_main_queue(),^{done(path,message);});
        };
        NSFileManager *fm=NSFileManager.defaultManager;
        NSDictionary *attributes=[fm attributesOfItemAtPath:file error:nil];
        AVURLAsset *asset=[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:file] options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}];
        CMTime duration=asset.duration;
        CMTime last=end ? CMTimeMake(end,1000) : duration;
        CMTime first=CMTimeMake(start,1000);
        if (!attributes || !CMTIME_IS_NUMERIC(duration) || start<0 || CMTimeCompare(last,first)<=0 || CMTimeCompare(last,duration)>0) {
            finish(nil,BCTr(@"Los puntos deben quedar dentro del archivo y la salida después de la entrada.")); return;
        }
        NSData *key=[NSPropertyListSerialization dataWithPropertyList:@[file,attributes[NSFileSize],attributes[NSFileModificationDate],@(start),@(end)] format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
        unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(key.bytes,(CC_LONG)key.length,digest);
        NSMutableString *name=[NSMutableString string]; for(int n=0;n<CC_SHA256_DIGEST_LENGTH;n++)[name appendFormat:@"%02x",digest[n]];
        NSString *path=[folder stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"mov"]];
        if ([fm fileExistsAtPath:path]) {finish(path,nil);return;}
        NSError *err=nil;
        if(![fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:&err]){finish(nil,err.localizedDescription);return;}
        AVAssetExportSession *job=[[AVAssetExportSession alloc] initWithAsset:asset presetName:AVAssetExportPresetPassthrough];
        if (![job.supportedFileTypes containsObject:AVFileTypeQuickTimeMovie]) {finish(nil,BCTr(@"Este archivo no admite recorte sin recodificación en macOS."));return;}
        NSURL *temp=[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mov"]]];
        job.outputURL=temp; job.outputFileType=AVFileTypeQuickTimeMovie; job.timeRange=CMTimeRangeFromTimeToTime(first,last);
        [job exportAsynchronouslyWithCompletionHandler:^{
            NSError *error=job.error;
            if(job.status==AVAssetExportSessionStatusCompleted && ([fm moveItemAtPath:temp.path toPath:path error:&error] || [fm fileExistsAtPath:path])) {
                [fm removeItemAtURL:temp error:nil];finish(path,nil);
            } else { [fm removeItemAtURL:temp error:nil];finish(nil,error.localizedDescription ?: BCTr(@"No se pudo preparar el recorte.")); }
        }];
    });
}
