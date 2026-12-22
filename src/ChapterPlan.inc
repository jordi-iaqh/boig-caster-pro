// All chapter times are whole seconds relative to the exported timeline.
static NSString *BCChapterStamp(NSInteger t){
    if(t>=3600)return [NSString stringWithFormat:@"%02ld:%02ld:%02ld",(long)t/3600,(long)t/60%60,(long)t%60];
    return [NSString stringWithFormat:@"%02ld:%02ld",(long)t/60,(long)t%60];
}
static NSString *BCChapterTitle(id raw){
    if(![raw isKindOfClass:NSString.class])return @"";
    NSMutableArray *words=[NSMutableArray array];NSUInteger length=0;
    for(NSString *word in [raw componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]){
        if(!word.length)continue;
        if(length+word.length>74 && words.count)break;
        [words addObject:word];length+=word.length+1;
        if([word hasSuffix:@"."] || [word hasSuffix:@"?"] || [word hasSuffix:@"!"])break;
    }
    NSString *s=[[words componentsJoinedByString:@" "] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" .,;:…-"]];
    return [[s stringByReplacingOccurrencesOfString:@"<" withString:@"‹"] stringByReplacingOccurrencesOfString:@">" withString:@"›"];
}
static double BCChapterMap(NSArray *ranges,double t){
    double total=0;
    for(NSDictionary *range in ranges){
        double a=[range[@"inicio"] doubleValue],b=[range[@"fin"] doubleValue];
        if(t<a)break;
        if(t<b)return total+t-a;
        total+=b-a;
    }
    return -1;
}
static NSString *BCChapterPlan(NSArray *rows,NSArray *markers,double origin,NSArray *ranges,double duration){
    if(duration<30 || !isfinite(duration))return @"";
    NSMutableArray *options=[NSMutableArray array];
    NSString *last=@"";
    double previousEnd=0;
    for(NSUInteger i=0;i<rows.count;i++){@autoreleasepool{
        NSDictionary *row=rows[i];
        if([row[@"filler"] boolValue])continue;
        double mapped=BCChapterMap(ranges,[row[@"start"] doubleValue]-origin);
        if(mapped<0)continue;
        NSString *text=row[@"text"],*name=BCChapterTitle(text);
        if(!name.length)continue;
        // Prefer a new sentence over a continuation near the mathematical midpoint.
        NSString *first=[[name componentsSeparatedByString:@" "] firstObject].lowercaseString;
        BOOL continuation=[@[@"y",@"o",@"pero",@"de",@"del",@"que",@"con",@"and",@"or",@"but",@"of",@"that",@"with"] containsObject:first];
        BOOL boundary=[last hasSuffix:@"."] || [last hasSuffix:@"?"] || [last hasSuffix:@"!"];
        double score=(boundary?5:0)+(mapped-previousEnd>.8?5:0)+(BCMomentSignal(text)?2:0)-(continuation?5:0);
        if(i+1<rows.count && name.length<42 && ![text hasSuffix:@"."] && ![text hasSuffix:@"?"]){
            NSDictionary *next=rows[i+1];
            double after=BCChapterMap(ranges,[next[@"start"] doubleValue]-origin);
            if(after>mapped && after-mapped<6 && ![next[@"filler"] boolValue])
                name=BCChapterTitle([text stringByAppendingFormat:@" %@",next[@"text"]]);
        }
        [options addObject:@{@"s":@(floor(mapped)),@"title":name,@"score":@(score)}];
        last=text;previousEnd=mapped+[row[@"end"] doubleValue]-[row[@"start"] doubleValue];
    }}
    NSMutableDictionary *chosen=[NSMutableDictionary dictionary];
    if(options.count)chosen[@0]=options.firstObject[@"title"];
    NSMutableArray *explicit=[NSMutableArray array];
    for(NSDictionary *m in markers){
        if(![m[@"type"] isEqual:@"chapter"] && ![m[@"kind"] isEqual:@4])continue;
        NSNumber *time=m[@"start"]?:m[@"end"];
        if(![time isKindOfClass:NSNumber.class])continue;
        double t=BCChapterMap(ranges,time.doubleValue-origin);
        if(t<0 || t>duration-10)continue;
        NSString *title=BCChapterTitle(m[@"note"]);
        if(!title.length){
            for(NSDictionary *item in options)if([item[@"s"] doubleValue]>=floor(t)){title=item[@"title"];break;}
        }
        if(title.length)[explicit addObject:@{@"s":@(floor(t)),@"title":title}];
    }
    [explicit sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"s" ascending:YES]]];
    NSInteger previous=0;
    for(NSDictionary *item in explicit){
        NSInteger t=[item[@"s"] integerValue];
        if(t==0 || t-previous>=10){chosen[@(t)]=item[@"title"];previous=t;}
    }
    // Fill the longest sections first, favoring natural pauses and complete sentences.
    NSUInteger target=MIN(32,MAX(3,(NSUInteger)ceil(duration/100.)));
    if(chosen.count>=3)target=chosen.count;
    while(chosen.count<target){
        NSArray *points=[chosen.allKeys sortedArrayUsingSelector:@selector(compare:)];
        if(!points.count)break;
        double best=-DBL_MAX;NSDictionary *pick=nil;
        NSUInteger k=0;
        for(NSDictionary *item in options){
            NSInteger t=[item[@"s"] integerValue];
            while(k+1<points.count && [points[k+1] integerValue]<=t)k++;
            double lo=[points[k] doubleValue],hi=k+1<points.count?[points[k+1] doubleValue]:duration;
            if(t-lo<10 || hi-t<10)continue;
            double balance=MIN(t-lo,hi-t);
            double rank=balance+MAX(1.5,MIN(5.,(hi-lo)/50.))*[item[@"score"] doubleValue];
            if(chosen.count==1 && duration<40 && t<20 && duration-t<20)continue;
            if(rank>best){best=rank;pick=item;}
        }
        if(!pick)break;
        chosen[pick[@"s"]]=pick[@"title"];
    }
    NSMutableArray *lines=[NSMutableArray array];
    for(NSNumber *time in [chosen.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [lines addObject:[NSString stringWithFormat:@"%@ %@",BCChapterStamp(time.integerValue),chosen[time]]];
    return [lines componentsJoinedByString:@"\n"];
}
static BOOL BCChapterValid(NSString *text,double duration){
    static NSRegularExpression *format;
    static dispatch_once_t once;
    dispatch_once(&once,^{format=[NSRegularExpression regularExpressionWithPattern:@"^([0-9]{2,5}:[0-5][0-9](?::[0-5][0-9])?)[ \\t]+([^<>]+)$" options:0 error:NULL];});
    NSInteger last=-10,n=0;
    if(!isfinite(duration) || duration<30)return NO;
    for(NSString *raw in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]){
        NSString *line=[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if(!line.length)continue;
        NSTextCheckingResult *match=[format firstMatchInString:line options:0 range:NSMakeRange(0,line.length)];
        if(!match)return NO;
        NSString *stamp=[line substringWithRange:[match rangeAtIndex:1]];
        NSInteger value=0;
        for(NSString *field in [stamp componentsSeparatedByString:@":"])value=value*60+field.integerValue;
        if((!n && ![stamp isEqual:@"00:00"]) || value-last<10 || duration-value<10)return NO;
        n++;last=value;
    }
    return n>=3;
}
