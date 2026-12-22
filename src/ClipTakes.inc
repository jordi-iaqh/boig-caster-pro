// Compare adjacent attempts, irrespective of UI language. A cue on its own
// never discards speech. Only entire timed rows can be removed.
static NSArray *BCTakes(NSArray *rows){
    static NSArray *cues;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        NSMutableArray *list=[NSMutableArray array];
        for(NSString *s in @[@"no espera otra vez",@"no vamos de nuevo",@"me he equivocado",@"vamos de nuevo",@"esto lo cortamos",@"desde el principio",@"vuelvo a empezar",@"otra vez",@"me equivoque",@"let me try again",@"let me start again",@"let me start over",@"i made a mistake",@"from the beginning",@"start over",@"try again",@"cut that",@"take two"])
            [list addObject:[s componentsSeparatedByString:@" "]];
        cues=list.copy;
    });
    NSMutableArray *words=[NSMutableArray array],*indices=[NSMutableArray array],*found=[NSMutableArray array];
    NSCharacterSet *breaks=NSCharacterSet.alphanumericCharacterSet.invertedSet;
    NSLocale *locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    for(NSUInteger i=0;i<rows.count;i++){@autoreleasepool{
        NSString *text=rows[i][@"text"];
        if(![text isKindOfClass:NSString.class])continue;
        NSString *fold=[text.lowercaseString stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:locale];
        for(NSString *w in [fold componentsSeparatedByCharactersInSet:breaks])
            if(w.length){[words addObject:w];[indices addObject:@(i)];}
    }}
    NSUInteger floorIndex=0;
    for(NSUInteger j=3;j+2<words.count;j++){@autoreleasepool{
        if([indices[j] isEqual:indices[j-1]])continue;
        NSUInteger restart=[indices[j] unsignedIntegerValue],cue=0;
        for(NSArray *phrase in cues){
            if(j<phrase.count+3 || ![words[j-1] isEqual:phrase.lastObject])continue;
            if([[words subarrayWithRange:NSMakeRange(j-phrase.count,phrase.count)] isEqual:phrase]){cue=phrase.count;break;}
        }
        NSUInteger stop=j-cue;
        NSUInteger limit=MAX(floorIndex,stop>36?stop-36:0);
        for(NSUInteger k=limit;k+3<=stop;k++){
            if(![words[k] isEqual:words[j]] || (k && [indices[k] isEqual:indices[k-1]]))continue;
            NSUInteger start=[indices[k] unsignedIntegerValue];
            double elapsed=[rows[restart][@"start"] doubleValue]-[rows[start][@"start"] doubleValue];
            if(elapsed<.45 || elapsed>18)continue;
            NSUInteger same=0;
            while(k+same<stop && j+same<words.count && [words[k+same] isEqual:words[j+same]])same++;
            if(cue?(same<3 || stop-k-same>2):(same<5 || same!=stop-k))continue;
            if([indices[j+same-1] unsignedIntegerValue]>=rows.count)continue;
            BOOL gap=NO;
            for(NSUInteger z=start+1;z<=[indices[j+same-1] unsignedIntegerValue];z++)
                if([rows[z][@"start"] doubleValue]-[rows[z-1][@"end"] doubleValue]>3){gap=YES;break;}
            if(gap)continue;
            [found addObject:@{@"first":@(start),@"next":@(restart),@"through":indices[j+same-1],@"cue":@(cue>0)}];
            floorIndex=j;break;
        }
    }}
    return found.copy;
}
