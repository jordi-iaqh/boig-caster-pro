#import "Highlights.m"
int main(int argc,char **argv){@autoreleasepool{
    [NSApplication sharedApplication];
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:@(argv[1])] options:nil];
    AVAssetExportSession *encoder=[[AVAssetExportSession alloc]initWithAsset:asset presetName:AVAssetExportPresetHighestQuality];
    AVMutableVideoComposition *render=(AVMutableVideoComposition *)BCClipRender(asset,@{});
    NSMutableArray *rows=[NSMutableArray array];
    for(int i=0;i<80;i++)[rows addObject:@{@"start":@(i*.1),@"end":@((i+1)*.1),@"text":[NSString stringWithFormat:@"Prueba %d · Microphone and camera",i%atoi(argv[3])]}];
    BCClipOverlay(render,rows,NSColor.whiteColor);
    encoder.videoComposition=render;
    encoder.outputURL=[NSURL fileURLWithPath:@(argv[2])];encoder.outputFileType=AVFileTypeMPEG4;
    [encoder exportAsynchronouslyWithCompletionHandler:^{exit(encoder.status==AVAssetExportSessionStatusCompleted?0:1);}];
    [NSRunLoop.currentRunLoop run];
}}
