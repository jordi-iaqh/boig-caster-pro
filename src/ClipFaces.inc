#import <Vision/Vision.h>

// Samples are relative to the edited timeline. Keep only coordinates, never images.
static NSArray *BCFacePath(AVComposition *asset,NSDictionary *cut,NSProgress *task,NSString **failure){
    AVAssetImageGenerator *generator=[[AVAssetImageGenerator alloc]initWithAsset:asset];
    generator.appliesPreferredTrackTransform=YES;
    generator.maximumSize=CGSizeMake(640,640);
    generator.requestedTimeToleranceBefore=generator.requestedTimeToleranceAfter=sec(.06);
    double duration=CMTimeGetSeconds(asset.duration);
    if(!isfinite(duration) || duration<=0){*failure=BCInvalidClipMedia();return nil;}
    NSMutableArray *samples=[NSMutableArray array];
    double lastX=0,lastY=0,lastWidth=0,seen=-10;
    NSInteger decoded=0;
    for(NSInteger i=0;i*.25<duration;i++){@autoreleasepool{
        if(task.cancelled)return nil;
        double t=i*.25;
        CGImageRef frame=[generator copyCGImageAtTime:sec(t) actualTime:NULL error:NULL];
        if(!frame)continue;
        double w=CGImageGetWidth(frame),h=CGImageGetHeight(frame);
        VNDetectFaceRectanglesRequest *request=[VNDetectFaceRectanglesRequest new];
        VNImageRequestHandler *handler=[[VNImageRequestHandler alloc]initWithCGImage:frame options:@{}];
        CGImageRelease(frame);
        NSError *error=nil;
        if(![handler performRequests:@[request] error:&error]){*failure=error.localizedDescription?:BCInvalidClipMedia();return nil;}
        decoded++;
        if(!samples.count){
            double scale=MAX(1080./w,1920./h)*[cut[@"zoom"] doubleValue];
            lastX=(540+(w*scale-1080)*[cut[@"x"] doubleValue])/(w*scale);
            lastY=(960+(h*scale-1920)*[cut[@"y"] doubleValue])/(h*scale);
        }
        CGRect best=CGRectZero;double cost=DBL_MAX;
        for(VNFaceObservation *face in request.results){
            CGRect r=face.boundingBox;
            if(face.confidence<.5 || r.size.width*w<20)continue;
            double dx=CGRectGetMidX(r)-lastX,dy=1-CGRectGetMidY(r)-lastY;
            double distance=hypot(dx,dy*h/w);
            if(t-seen<1.0 && distance>MAX(.18,lastWidth*1.6))continue;
            double score=distance+.35*fabs(r.size.width-lastWidth)*(samples.count>0)-.15*r.size.width;
            if(score<cost){cost=score;best=r;}
        }
        if(CGRectIsEmpty(best))continue;
        lastX=CGRectGetMidX(best);lastY=1-CGRectGetMidY(best);lastWidth=best.size.width;
        // Hold the previous framing through occlusions, then ease into the next detection.
        if(samples.count && t-seen>.5)[samples addObject:@[@(t-.25),samples.lastObject[1],samples.lastObject[2]]];
        [samples addObject:@[@(samples.count?t:0),@(lastX),@(lastY)]];
        seen=t;
    }}
    if(!decoded){*failure=BCInvalidClipMedia();return nil;}
    NSMutableArray *path=[NSMutableArray array];
    for(NSUInteger i=0;i<samples.count;i++){
        NSArray *r=samples[i],*a=i?samples[i-1]:r,*b=i+1<samples.count?samples[i+1]:r;
        double x=([a[1] doubleValue]+2*[r[1] doubleValue]+[b[1] doubleValue])/4;
        double y=([a[2] doubleValue]+2*[r[2] doubleValue]+[b[2] doubleValue])/4;
        if(path.count && fabs(x-[path.lastObject[1] doubleValue])<.008 && fabs(y-[path.lastObject[2] doubleValue])<.012){
            x=[path.lastObject[1] doubleValue];y=[path.lastObject[2] doubleValue];
        }
        [path addObject:@[r[0],@(x),@(y)]];
    }
    return path.copy;
}
static CGAffineTransform BCFaceMatrix(CGAffineTransform base,CGSize size,CGFloat scale,NSArray *sample){
    CGFloat w=size.width*scale,h=size.height*scale;
    base.tx+=MIN(0,MAX(1080-w,540-w*[sample[1] doubleValue]));
    base.ty+=MIN(0,MAX(1920-h,768-h*[sample[2] doubleValue]));
    return base;
}
