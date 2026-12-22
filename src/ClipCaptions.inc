#import "BCLanguage.h"
#import <QuartzCore/QuartzCore.h>
#import "AIModels.h"
#include "ClipTakes.inc"

// Private, short-lived inference worker. No dependency on voice commands or their language.
// Use low-amplitude boundaries in the actual recording, not guessed word lengths.
static NSArray *BCQuiet(const int16_t *samples, NSInteger n) {
    NSMutableArray *ranges=[NSMutableArray array];
    NSInteger start=-1;
    for(NSInteger i=0;i<n;i+=160){
        int peak=0;
        for(NSInteger j=i;j<MIN(n,i+160);j++)peak=MAX(peak,abs(samples[j]));
        if(peak<=130 && start<0)start=i;
        if(start>=0 && (peak>130 || i+160>=n)){
            NSInteger end=peak>130?i:n;
            if(end-start>=960)[ranges addObject:@[@(start/16000.),@(end/16000.)]];
            start=-1;
        }
    }
    return ranges;
}
static BOOL BCIsFiller(NSString *text){
    NSString *word=[text.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.punctuationCharacterSet];
    if(word.length<2 || word.length>7)return NO;
    static NSRegularExpression *hesitation;
    static dispatch_once_t once;
    dispatch_once(&once,^{hesitation=[NSRegularExpression regularExpressionWithPattern:@"^(?:e+h+|e+m+|u+m+|u+h+|u+h+m+|erm+|m{3,}|eh+m+)$" options:0 error:NULL];});
    return [hesitation firstMatchInString:word options:0 range:NSMakeRange(0,word.length)]!=nil;
}
static NSArray *BCIsolatedSound(NSArray *quiet,double a,double b,double duration){
    if(b<a || b-a>2.5)return nil;
    double left=0;
    for(NSUInteger i=0;i<=quiet.count;i++){
        double right=i<quiet.count?[quiet[i][0] doubleValue]:duration;
        if(left>b+.32)break;
        // A hesitation just before a long pause may have a zero-length or
        // stretched token. Require a separate short burst and two clear gaps.
        if(i>0 && i<quiet.count && right-left>=.1 && right-left<=.55 &&
           left-[quiet[i-1][0] doubleValue]>=.09 && [quiet[i][1] doubleValue]-right>=.7 &&
           (fabs(a-left)<.39 || (a>=right && a-right<.65 && b-a<=1.5)) &&
           b>=left-.15 && b<=[quiet[i][1] doubleValue]+.10)return @[@(left),@(right)];
        double overlap=MIN(right,b)-MAX(left,a);
        if(b-a<=1.0 && right-left>=.09 && right-left<=.8 && overlap>=.08 && overlap>=.3*(right-left)
           && fabs(left-a)<.23 && fabs(right-b)<.32)return @[@(left),@(right)];
        if(i<quiet.count)left=[quiet[i][1] doubleValue];
    }
    return nil;
}
static NSArray *BCTranscriptWords(NSArray *segments,NSArray *quiet,double origin,double duration){
    NSMutableArray *rows=[NSMutableArray array];
    NSMutableString *line=[NSMutableString string];
    __block double start=0,end=0;
    void (^flush)(double,BOOL)=^(double limit,BOOL filler){
        if(!line.length)return;
        double a=MAX(start,[rows.lastObject[@"end"] doubleValue]),b=MIN(end,limit);
        if(b>a+.001)[rows addObject:@{@"text":line.copy,@"start":@(a),@"end":@(b),@"filler":@(filler)}];
        else if(rows.count && ![rows.lastObject[@"filler"] boolValue]){
            NSMutableDictionary *r=[rows.lastObject mutableCopy];
            r[@"text"]=[r[@"text"] stringByAppendingFormat:@" %@",line];rows[rows.count-1]=r;
        }
        [line setString:@""];
    };
    NSMutableIndexSet *boundaries=[NSMutableIndexSet indexSet];
    for(NSDictionary *match in BCTakes(segments)){
        [boundaries addIndex:[match[@"first"] unsignedIntegerValue]];
        [boundaries addIndex:[match[@"next"] unsignedIntegerValue]];
    }
    NSUInteger tokenIndex=0;
    for(NSDictionary *seg in segments){
        BOOL split=[boundaries containsIndex:tokenIndex++];
        if(![seg isKindOfClass:NSDictionary.class] || ![seg[@"text"] isKindOfClass:NSString.class])continue;
        NSString *word=[seg[@"text"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        double a=origin+[seg[@"start"] doubleValue],b=MIN(duration,origin+[seg[@"end"] doubleValue]);
        if(!word.length || !isfinite(a) || !isfinite(b) || a>duration)continue;
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
        if(getenv("QA_CLEAN"))fprintf(stderr,"WORD %.3f %.3f %s\n",a,b,word.UTF8String);
#endif
        if(split && line.length && a>start+.04){
            // Prefer a nearby pause so that the restart keeps its first consonant.
            double best=.48,edge=a;
            for(NSArray *gap in quiet){
                double l=[gap[0] doubleValue],r=[gap[1] doubleValue];
                if(r-l<.15 || r<=start+.1 || l>b)continue;
                double distance=fabs(a-r);
                if(distance<best){best=distance;edge=r-.07;}
            }
            if(edge>start+.04 && edge<b)a=edge;
            flush(a,NO);
        }
        NSArray *span=BCIsFiller(word)?BCIsolatedSound(quiet,a,b,duration):nil;
        if(span && [span[0] doubleValue]>=[rows.lastObject[@"end"] doubleValue]){
            double left=[span[0] doubleValue];
            flush(left,NO);
            start=left;end=[span[1] doubleValue];[line appendString:word];flush(duration,YES);
            continue;
        }
        if(line.length && end>start && (line.length+word.length>45 || a-end>.65))flush(duration,NO);
        if(!line.length){
            start=a;
            for(NSArray *gap in quiet){
                double l=[gap[0] doubleValue],r=[gap[1] doubleValue];
                if(l>a+.01)break;
                if(r-l>=.7 && a>=l-.01 && a<r && r<duration)start=MAX(a,r-.06);
            }
        }
        if(line.length && ![NSCharacterSet.punctuationCharacterSet characterIsMember:[word characterAtIndex:0]])[line appendString:@" "];
        [line appendString:word];end=b;
    }
    // Retain the end of the last syllable if Whisper stopped inside speech.
    if(line.length){
        double tail=duration;
        if(quiet.count && [quiet.lastObject[1] doubleValue]>=duration-.01)
            tail=MIN(duration,[quiet.lastObject[0] doubleValue]+.06);
        if(tail>end && tail-end<.5)end=tail;
    }
    flush(duration,NO);
    return rows;
}

@interface BCClipSpeech : NSObject
@property(atomic) BOOL cancelled;
@property(nonatomic) int port;
@property(nonatomic) BOOL trimAtPause;
@property(nonatomic) BOOL fullText;
@property(nonatomic,copy) NSArray *quiet;
@property(nonatomic) double processed;
@property(atomic,strong) NSTask *worker;
@property(atomic,strong) NSURLSession *session;
@end
@implementation BCClipSpeech
- (void)cancel {
    self.cancelled=YES;
    [self.session invalidateAndCancel];
    NSTask *task=self.worker;
    if(task.running)[task terminate];
}
#ifndef BC_CLIP_TEST
- (NSData *)request:(NSMutableURLRequest *)r {
    dispatch_semaphore_t sem=dispatch_semaphore_create(0);
    __block NSData *result=nil;
    if(self.cancelled)return nil;
    NSURLSessionDataTask *task=[self.session dataTaskWithRequest:r completionHandler:^(NSData *data,NSURLResponse *res,NSError *err){
        if(!err && [(NSHTTPURLResponse *)res statusCode]==200)result=data;
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    while(dispatch_semaphore_wait(sem,dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC)))if(self.cancelled)return nil;
    return result;
}
- (NSArray *)recognize:(AVComposition *)mix error:(NSString **)reason {
    NSString *model=BCAIModels.whisperPath,*bin=[BCAIModels binary:@"whisper-server"];
    if(!model || !bin){*reason=BCTr(@"Falta Whisper. Revisa la IA local en Asistente.");return nil;}
    AVAssetTrack *track=[mix tracksWithMediaType:AVMediaTypeAudio].firstObject;
    if(!track){*reason=BCTr(@"La fuente elegida no tiene audio.");return nil;}
    *reason=BCTr(@"No se pudo leer el audio del clip.");
    AVAssetReader *reader=[[AVAssetReader alloc]initWithAsset:mix error:nil];
    AVAssetReaderAudioMixOutput *out=[AVAssetReaderAudioMixOutput assetReaderAudioMixOutputWithAudioTracks:@[track] audioSettings:@{AVFormatIDKey:@(kAudioFormatLinearPCM),AVSampleRateKey:@16000,AVNumberOfChannelsKey:@1,AVLinearPCMBitDepthKey:@16,AVLinearPCMIsFloatKey:@NO,AVLinearPCMIsBigEndianKey:@NO}];
    if(![reader canAddOutput:out])return nil;
    [reader addOutput:out];
    if(![reader startReading])return nil;
    double duration=CMTimeGetSeconds(mix.duration);
    if(!isfinite(duration) || duration<=0 || duration>91)return nil;
    self.processed=duration;
    NSMutableData *wav=[NSMutableData dataWithLength:44+2*ceil(duration*16000)];
    int peak=0;
    while(!self.cancelled){
        CMSampleBufferRef s=[out copyNextSampleBuffer];if(!s)break;
        CMBlockBufferRef b=CMSampleBufferGetDataBuffer(s);
        int64_t pos=llround(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(s))*16000)*2;
        size_t len=b?CMBlockBufferGetDataLength(b):0;
        size_t skip=pos<0?MIN(len,(size_t)-pos):0;
        size_t offset=44+MAX(0,pos);
        if(offset<wav.length && len>skip){
            len=MIN(len-skip,wav.length-offset);
            int16_t *dst=(int16_t *)((char *)wav.mutableBytes+offset);
            if(CMBlockBufferCopyDataBytes(b,skip,len,dst)){CFRelease(s);return nil;}
            for(size_t i=0;i<len/2;i++)peak=MAX(peak,abs(dst[i]));
        }
        CFRelease(s);
    }
    if(self.cancelled || reader.status!=AVAssetReaderStatusCompleted)return nil;
    if(self.fullText)self.quiet=BCQuiet((const int16_t *)((const uint8_t *)wav.bytes+44),(wav.length-44)/2);
    if(peak<16){*reason=BCTr(@"No se detectó voz. Comprueba el audio.");return @[];}
    // For long recordings, prefer a quiet boundary in the final five seconds.
    if(self.trimAtPause && duration>10){
        const int16_t *samples=(const int16_t *)((const uint8_t *)wav.bytes+44);
        NSInteger n=(wav.length-44)/2,edge=n;double best=DBL_MAX;
        for(NSInteger i=n-80000;i+1600<=n;i+=320){
            double energy=0;
            for(int j=0;j<1600;j++)energy+=(double)samples[i+j]*samples[i+j];
            if(energy<=best){best=energy;edge=i+800;}
        }
        if(best<1600.*500*500){
            wav.length=44+edge*2;
            duration=self.processed=edge/16000.;
        }
    }
    // Keep the session clock intact while avoiding language detection on digital silence.
    int16_t *pcm=(int16_t *)((uint8_t *)wav.mutableBytes+44);
    NSInteger n=(wav.length-44)/2,first=0,lastSample=n;
    while(first<n && abs(pcm[first])<16)first++;
    while(lastSample>first && abs(pcm[lastSample-1])<16)lastSample--;
    if(first==lastSample)return @[];
    first=first>8000?first-4000:0;
    lastSample=n-lastSample>8000?lastSample+4000:n;
    double origin=first/16000.;
    if(first)memmove(pcm,pcm+first,(lastSample-first)*2);
    wav.length=44+(lastSample-first)*2;
    duration=MIN(duration,lastSample/16000.);
    uint32_t header[]={0x46464952,(uint32_t)wav.length-8,0x45564157,0x20746d66,16,65537,16000,32000,1048578,0x61746164,(uint32_t)wav.length-44};
    memcpy(wav.mutableBytes,header,44);
    *reason=BCTr(@"Whisper no pudo generar los subtítulos.");
    if(!self.worker){
        self.port=BCAIModels.availablePort;
        if(!self.port || self.cancelled)return nil;
        self.worker=[BCAIModels launchServer:bin arguments:@[@"-m",model,@"--host",@"127.0.0.1",@"--port",@(self.port).stringValue,@"-t",@"4",@"-l",@"auto"]];
        NSURLSessionConfiguration *cfg=NSURLSessionConfiguration.ephemeralSessionConfiguration;
        cfg.URLCache=nil;cfg.connectionProxyDictionary=@{};
        self.session=[NSURLSession sessionWithConfiguration:cfg];
        NSString *base=[NSString stringWithFormat:@"http://127.0.0.1:%d",self.port];
        BOOL ready=NO;
        for(int i=0;i<100 && !self.cancelled && self.worker.running;i++){
            NSMutableURLRequest *r=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:@"/health"]]];
            r.timeoutInterval=.5;
            if([self request:r]){ready=YES;break;}
            [NSThread sleepForTimeInterval:.2];
        }
        if(!ready || !self.worker.running || self.cancelled)return nil;
    }
    if(!self.worker.running || self.cancelled)return nil;
    NSString *base=[NSString stringWithFormat:@"http://127.0.0.1:%d",self.port];
    NSString *sep=NSUUID.UUID.UUIDString;
    NSMutableData *body=[NSMutableData data];
    void (^append)(NSString *)=^(NSString *s){[body appendData:[s dataUsingEncoding:NSUTF8StringEncoding]];};
    if(self.fullText)for(NSString *field in @[@"max_len",@"split_on_word",@"token_timestamps"])
        append([NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"%@\"\r\n\r\n%@\r\n",sep,field,[field isEqual:@"max_len"]?@"1":@"true"]);
    append([NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"response_format\"\r\n\r\nverbose_json\r\n--%@\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\nauto\r\n--%@\r\nContent-Disposition: form-data; name=\"file\"; filename=\"clip.wav\"\r\nContent-Type: audio/wav\r\n\r\n",sep,sep,sep]);
    [body appendData:wav];append([NSString stringWithFormat:@"\r\n--%@--\r\n",sep]);
    NSMutableURLRequest *r=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:@"/inference"]]];
    r.HTTPMethod=@"POST";r.HTTPBody=body;r.timeoutInterval=180;
    [r setValue:[@"multipart/form-data; boundary=" stringByAppendingString:sep] forHTTPHeaderField:@"Content-Type"];
    NSData *raw=[self request:r];
    NSDictionary *json=raw?[NSJSONSerialization JSONObjectWithData:raw options:0 error:nil]:nil;
    if(![json isKindOfClass:NSDictionary.class] || ![json[@"segments"] isKindOfClass:NSArray.class])return nil;
    NSMutableArray *rows=[NSMutableArray array];
    if(self.fullText)return BCTranscriptWords(json[@"segments"],self.quiet,origin,duration);
    double last=0;
    for(NSDictionary *seg in json[@"segments"]){
        if(![seg isKindOfClass:NSDictionary.class] || ![seg[@"text"] isKindOfClass:NSString.class])continue;
        NSString *text=[seg[@"text"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        double a=MAX(last,origin+[seg[@"start"] doubleValue]),b=MIN(duration,origin+[seg[@"end"] doubleValue]);
        if(!text.length || !isfinite(a) || !isfinite(b) || b<=a)continue;
        // Reject segments contained entirely in an internal silent gap.
        const int16_t *signal=(const int16_t *)((const uint8_t *)wav.bytes+44);
        NSInteger k=MAX(0,(NSInteger)floor((a-origin)*16000));
        NSInteger stop=MIN(lastSample-first,(NSInteger)ceil((b-origin)*16000));
        while(k<stop && abs(signal[k])<16)k++;
        if(k>=stop)continue;
        NSUInteger p=0;
        while(p<text.length){
            NSUInteger q=MIN(p+46,text.length);
            if(q<text.length){
                NSRange gap=[text rangeOfString:@" " options:NSBackwardsSearch range:NSMakeRange(p,q-p)];
                if(gap.location!=NSNotFound && gap.location>p+15)q=gap.location+1;
                else q=NSMaxRange([text rangeOfComposedCharacterSequenceAtIndex:q-1]);
            }
            NSString *part=[[text substringWithRange:NSMakeRange(p,q-p)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            [rows addObject:@{@"text":part,@"start":@(a+(b-a)*p/text.length),@"end":@(a+(b-a)*q/text.length)}];p=q;
        }
        last=b;
    }
    if(!rows.count)*reason=BCTr(@"No se detectó voz. Comprueba el audio.");
    return rows;
}
#else
- (NSArray *)recognize:(AVComposition *)mix error:(NSString **)reason {return nil;}
#endif
@end

static void BCClipOverlay(AVMutableVideoComposition *render,NSArray *rows,NSColor *ink){
    if(!rows.count)return;
    CGSize size=render.renderSize;
    CALayer *root=[CALayer layer],*video=[CALayer layer];
    root.frame=video.frame=(CGRect){CGPointZero,size};[root addSublayer:video];
    // One raster per distinct string, scoped to this render (same size and ink).
    NSMutableDictionary<NSString *,CALayer *> *rasters=[NSMutableDictionary dictionary];
    for(NSDictionary *row in rows){@autoreleasepool{
        NSString *text=row[@"text"];if(!text.length)continue;
        CALayer *label=[CALayer layer],*existing=rasters[text];
        if(existing){
            label.frame=existing.frame;label.contents=existing.contents;
        }else{
            CGFloat fs=MIN(size.width,size.height)*.052,w=size.width*.84,h=0;
            NSFont *font;
            do {
                font=[NSFont boldSystemFontOfSize:fs];
                h=ceil([text boundingRectWithSize:CGSizeMake(w-20,CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin|NSStringDrawingUsesFontLeading attributes:@{NSFontAttributeName:font}].size.height)+fs*.45;
                fs*=.92;
            }while(h>size.height*.25 && fs>10);
            label.frame=CGRectMake((size.width-w)/2,size.height*.23,w,h);
            // AVFoundation may export only the background of an unrendered CATextLayer.
            NSBitmapImageRep *bitmap=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:ceil(w) pixelsHigh:ceil(h) bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
            [[NSColor colorWithWhite:0 alpha:.76] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0,0,w,h) xRadius:10 yRadius:10] fill];
            NSMutableParagraphStyle *paragraph=[NSMutableParagraphStyle new];
            paragraph.alignment=NSTextAlignmentCenter;
            [text drawWithRect:NSMakeRect(10,0,w-20,h-font.pointSize*.18)
                       options:NSStringDrawingUsesLineFragmentOrigin|NSStringDrawingUsesFontLeading
                    attributes:@{NSFontAttributeName:font,NSForegroundColorAttributeName:ink,NSParagraphStyleAttributeName:paragraph}];
            [NSGraphicsContext restoreGraphicsState];
            label.contents=(__bridge id)bitmap.CGImage;
            rasters[text]=label;
        }
        label.opacity=0;
        CABasicAnimation *show=[CABasicAnimation animationWithKeyPath:@"opacity"];
        show.fromValue=show.toValue=@1;show.beginTime=AVCoreAnimationBeginTimeAtZero+[row[@"start"] doubleValue];
        show.duration=[row[@"end"] doubleValue]-[row[@"start"] doubleValue];show.removedOnCompletion=NO;
        [label addAnimation:show forKey:@"caption"];[root addSublayer:label];
    }}
    render.animationTool=[AVVideoCompositionCoreAnimationTool videoCompositionCoreAnimationToolWithPostProcessingAsVideoLayer:video inLayer:root];
}
