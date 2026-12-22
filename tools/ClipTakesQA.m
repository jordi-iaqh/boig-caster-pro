#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#define BC_CLIP_TEST 1
#include "../src/ClipCaptions.inc"
static NSArray *matches(NSArray *phrases){
    NSMutableArray *rows=[NSMutableArray array];
    double start=0;
    for(NSString *phrase in phrases){
        [rows addObject:@{@"text":phrase,@"start":@(start),@"end":@(start+2)}];start+=2;
    }
    return BCTakes(rows);
}
int main(void){@autoreleasepool{
    assert(!matches(@[@"Otra vez.",@"Vamos a empezar ahora mismo."]).count);
    assert(!matches(@[@"No no no",@"No no no"]).count);
    assert(!matches(@[@"La cámara cuesta diez dólares.",@"La cámara cuesta veinte dólares."]).count);
    assert(!matches(@[@"This is the first option.",@"This is the second option."]).count);
    assert(matches(@[@"Hoy te explico cómo grabar.",@"Hoy te explico cómo grabar."]).count==1);
    assert(matches(@[@"Today I will show you how.",@"Today I will show you how.",@"Today I will show you how."]).count==2);
    assert(matches(@[@"Vamos a explicar esto.",@"Me equivoqué.",@"Vamos a explicar eso."]).count==1);
    assert(matches(@[@"Today I explain this.",@"Let me start over.",@"Today I explain that."]).count==1);
    assert(BCIsFiller(@"¿Ehhh?") && BCIsFiller(@"Um...") && BCIsFiller(@"Ummm,") && BCIsFiller(@"Eeem…"));
    assert(!BCIsFiller(@"like") && !BCIsFiller(@"bueno") && !BCIsFiller(@"human"));
    assert(!BCIsolatedSound(@[],.5,.8,3));
    NSArray *gap=@[@[@.94,@1.13],@[@1.45,@3.05]];
    assert(BCIsolatedSound(gap,2,3.12,5));
    assert(!BCIsolatedSound(gap,2.8,3.12,5));
    puts("OK");
}}
