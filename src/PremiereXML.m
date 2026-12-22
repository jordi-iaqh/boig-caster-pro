#import "PremiereXML.h"
#import "BCLanguage.h"
typedef NSXMLElement X;
static X *node(X *parent,NSString *tag,id value){
    X *child=[X elementWithName:tag];
    if(value){
        static NSCharacterSet *bad; static dispatch_once_t once;
        dispatch_once(&once,^{bad=NSCharacterSet.controlCharacterSet;});
        child.stringValue=[[[value description] componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@" "];
    }
    if(parent)[parent addChild:child];
    return child;
}
static void attr(X *x,NSString *key,NSString *value){
    [x addAttribute:[NSXMLNode attributeWithName:key stringValue:value]];
}
static NSString *flag(BOOL b){return b?@"TRUE":@"FALSE";}
static void rate(X *x,double fps){
    X *r=node(x,@"rate",nil);
    node(r,@"timebase",@(llround(fps)));node(r,@"ntsc",flag(fabs(fps-round(fps))>0.01));
}
static void picture(X *x,NSDictionary *f,double fps){
    X *spec=node(x,@"samplecharacteristics",nil);
    rate(spec,fps);node(spec,@"width",f[@"width"]);node(spec,@"height",f[@"height"]);
    node(spec,@"anamorphic",@"FALSE");node(spec,@"pixelaspectratio",@"square");node(spec,@"fielddominance",@"none");
}
static NSString *lane(NSDictionary *f){
    NSString *file=f[@"file"];
    return file.pathComponents.count>1?file.stringByDeletingLastPathComponent:file.stringByDeletingPathExtension;
}
static BOOL program(NSDictionary *f){return [lane(f) hasSuffix:@"_PGM"];}
static BOOL master(NSDictionary *f){return [lane(f) hasSuffix:@"_Bus-Master"];}
static BOOL portrait(NSDictionary *f){return [f[@"height"] intValue]>[f[@"width"] intValue];}
static void sequence(X *root,NSDictionary *d,NSString *dir,NSDictionary *ref,BOOL vertical,NSMutableDictionary *ids,NSUInteger *serial){
    double fps=[ref[@"fps"] doubleValue];
    long long length=llround([d[@"duration"] doubleValue]*fps);
    X *seq=node(root,@"sequence",nil);
    attr(seq,@"id",vertical?@"seq-v":@"seq-h");
    NSString *label=vertical?BCTr(@"Vertical"):BCTr(@"Horizontal");
    node(seq,@"name",[NSString stringWithFormat:@"%@ · %@",d[@"session"],label]);
    node(seq,@"duration",@(length));rate(seq,fps);
    X *tc=node(seq,@"timecode",nil);rate(tc,fps);node(tc,@"frame",@0);node(tc,@"displayformat",@"NDF");
    X *media=node(seq,@"media",nil),*video=node(media,@"video",nil),*audio=node(media,@"audio",nil);
    picture(node(video,@"format",nil),ref,fps);
    node(audio,@"numOutputChannels",@2);
    X *audioSpec=node(node(audio,@"format",nil),@"samplecharacteristics",nil);
    node(audioSpec,@"depth",@24);node(audioSpec,@"samplerate",@48000);
    NSArray *files=d[@"files"];
    // Prefer the continuous Program mix. Keep isolated sound editable without summing it.
    NSDictionary *mix=nil;
    for(NSDictionary *f in files){
        if(![f[@"audioSamples"] longLongValue])continue;
        if(!mix || (master(f)&&!program(mix)) || program(f))mix=f;
    }
    for(int pass=0;pass<2;pass++){
        NSMutableDictionary *lanes=[NSMutableDictionary dictionary];
        NSMutableArray *order=[NSMutableArray array];
        for(NSDictionary *f in files){
            if(pass ? ![f[@"audioSamples"] longLongValue] : (![f[@"frames"] longLongValue] || portrait(f)!=vertical))continue;
            NSString *key=lane(f);
            if(!lanes[key]){
                lanes[key]=[NSMutableArray array];
                if((pass && [key isEqual:lane(mix)]) || (!pass && !program(f)))[order insertObject:key atIndex:0];
                else [order addObject:key];
            }
            [lanes[key] addObject:f];
        }
        for(NSString *key in order){
            NSDictionary *head=[lanes[key] firstObject];
            int channels=pass && [head[@"channels"] intValue]!=1?2:1;
            // Premiere reconstructs one stereo lane from two indexed channel tracks.
            for(int ch=0;ch<channels;ch++){
                X *track=node(pass?audio:video,@"track",nil);
                if(pass){
                    attr(track,@"premiereTrackType",channels==2?@"Stereo":@"Mono");
                    attr(track,@"currentExplodedTrackIndex",@(ch).stringValue);
                    attr(track,@"totalExplodedTrackCount",@(channels).stringValue);
                }
                BOOL audible=!pass || [key isEqual:lane(mix)];
                long long previous=-1;
                for(NSDictionary *f in lanes[key]){
                    NSString *path=[dir stringByAppendingPathComponent:f[@"file"]];
                    double start=[f[@"start"] doubleValue],span=[f[@"duration"] doubleValue];
                    long long inFrame=llround(start*fps),end=llround((start+span)*fps);
                    if(previous>=0 && llabs(inFrame-previous)<=1)inFrame=previous;
                    end=MIN(end,length);
                    if(end<=inFrame)continue;
                    previous=end;
                    long long duration=MAX(end-inFrame,[f[@"frames"] longLongValue]);
                    X *clip=node(track,@"clipitem",nil);
                    if(pass)attr(clip,@"premiereChannelType",channels==2?@"stereo":@"mono");
                    attr(clip,@"id",[NSString stringWithFormat:@"clip-%lu",(unsigned long)++*serial]);
                    node(clip,@"name",f[@"file"]);node(clip,@"enabled",flag(audible));
                    node(clip,@"duration",@(duration));rate(clip,fps);
                    node(clip,@"start",@(inFrame));node(clip,@"end",@(end));node(clip,@"in",@0);node(clip,@"out",@(end-inFrame));
                    X *file=node(clip,@"file",nil);
                    BOOL first=!ids[path];
                    if(first)ids[path]=[NSString stringWithFormat:@"media-%lu",(unsigned long)ids.count+1];
                    attr(file,@"id",ids[path]);
                    if(first){
                        node(file,@"name",f[@"file"]);
                        node(file,@"pathurl",[NSURL fileURLWithPath:path].absoluteString);
                        rate(file,fps);node(file,@"duration",@(duration));
                        X *source=node(file,@"media",nil);
                        if([f[@"frames"] longLongValue])picture(node(source,@"video",nil),f,fps);
                        if([f[@"audioSamples"] longLongValue]){
                            X *a=node(source,@"audio",nil),*spec=node(a,@"samplecharacteristics",nil);
                            node(spec,@"samplerate",f[@"audioRate"]);node(a,@"channelcount",f[@"channels"]?:@2);
                        }
                    }
                    if(pass){
                        X *src=node(clip,@"sourcetrack",nil);
                        node(src,@"mediatype",@"audio");node(src,@"trackindex",@(ch+1));
                    }
                }
                node(track,@"enabled",flag(audible));node(track,@"locked",@"FALSE");
                if(pass)node(track,@"outputchannelindex",@(ch+1));
            }
        }
    }
    for(NSDictionary *m in d[@"markers"]){
        long long start=llround([m[@"start"] doubleValue]*fps),end=llround([m[@"end"] doubleValue]*fps);
        if(start>=length)continue;
        X *mark=node(seq,@"marker",nil);node(mark,@"name",BCTr(m[@"label"]));
        node(mark,@"comment",[NSString stringWithFormat:@"%@ · %@",m[@"source"]?:@"",m[@"note"]?:@""]);
        node(mark,@"in",@(start));node(mark,@"out",@(end>start?MIN(end,length):-1));
    }
}
BOOL BCWritePremiereXML(NSDictionary *d,NSString *dir,NSString *destination){
    NSDictionary *h=nil,*v=nil;
    double fps=0;
    for(NSDictionary *f in d[@"files"]){
        NSString *file=f[@"file"];
        if(![file length] || file.isAbsolutePath || [file.pathComponents containsObject:@".."] ||
           ![NSFileManager.defaultManager isReadableFileAtPath:[dir stringByAppendingPathComponent:file]] || ![f[@"bytes"] longLongValue])return NO;
        if(![f[@"frames"] longLongValue])continue;
        double rateValue=[f[@"fps"] doubleValue];
        if(!isfinite(rateValue)||rateValue<1 || (fps && fabs(fps-rateValue)>0.01))return NO;
        fps=rateValue;
        if(portrait(f)){if(!v)v=f;}else if(!h || program(f))h=f;
    }
    if(!h && !v)return NO;
    X *root=node(nil,@"xmeml",nil);attr(root,@"version",@"5");
    NSMutableDictionary *ids=[NSMutableDictionary dictionary];NSUInteger serial=0;
    if(h)sequence(root,d,dir,h,NO,ids,&serial);
    if(v)sequence(root,d,dir,v,YES,ids,&serial);
    NSString *xml=[NSString stringWithFormat:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE xmeml>\n%@\n",[root XMLStringWithOptions:NSXMLNodePrettyPrint]];
    return [xml writeToFile:destination atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
