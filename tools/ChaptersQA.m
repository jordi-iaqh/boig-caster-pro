#import <Foundation/Foundation.h>
#import "../src/ClipMoments.inc"
#import "../src/ChapterPlan.inc"
int main(void){@autoreleasepool{
    NSString *valid=@"00:00 Start\n00:10 Audio\n00:20 Video";
    assert(BCChapterValid(valid,30));
    assert(!BCChapterValid(valid,29.99));
    assert(!BCChapterValid(@"00:00 A\n00:09 B\n00:20 C",35));
    assert(!BCChapterValid(@"00:00 A\n00:18 B\n00:17 C",40));
    assert(!BCChapterValid(@"00:01 A\n00:11 B\n00:21 C",40));
    assert(!BCChapterValid(@"00:00 A\n00:11 B\n00:21 ",40));
    assert(!BCChapterValid(@"00:00 A\n00:11 B",40));
    assert(BCChapterValid(@"00:00 A\n00:11 B\n01:00:00 C",3610));
    assert([BCChapterStamp(3600) isEqual:@"01:00:00"]);
    for(NSString *example in @[@"El estudio. El audio. La cámara.",@"The studio. The audio. The camera."]){
        NSMutableArray *rows=[NSMutableArray array];int t=0;
        for(NSString *s in [example componentsSeparatedByString:@". "]){
            [rows addObject:@{@"start":@(t),@"end":@(t+10),@"text":s}];t+=10;
        }
        NSString *plan=BCChapterPlan(rows,@[],0,@[@{@"inicio":@0,@"fin":@30}],30);
        NSLog(@"%@",plan);assert(BCChapterValid(plan,30));
    }
    puts("OK");
}}
