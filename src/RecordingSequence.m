#import "RecordingSequence.h"
#include <sys/stat.h>
#include <errno.h>

extern struct obs_output_info mp4_output_info, mov_output_info;
const char *BCFileText(const char *key) {
    if(!strcmp(key,"MP4Output.FilePath"))return "Archivo";
    if(!strcmp(key,"MP4Output.UnnamedChapter"))return "Capítulo";
    if(!strcmp(key,"MP4Output.StartChapter"))return "Inicio";
    return key;
}
void BCRegisterFileWriters(void) {
    mp4_output_info.id="boig_sequence_mp4";mov_output_info.id="boig_sequence_mov";
    obs_register_output(&mp4_output_info);obs_register_output(&mov_output_info);
}
NSArray<NSNumber *> *BCBlockMinutes(void) { return @[@0,@5,@10,@15,@30,@60]; }
NSString *BCSequencePart(NSString *firstPath, NSUInteger number) {
    NSString *name=[NSString stringWithFormat:@"%04lu.%@",(unsigned long)number,firstPath.pathExtension];
    return [firstPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:name];
}
NSString *BCSequenceStart(NSString *singlePath, NSUInteger seconds) {
    if (!seconds) return singlePath;
    NSString *base=singlePath.stringByDeletingPathExtension;
    for (NSUInteger i=1;i<=1000;i++) {
        NSString *dir=i==1 ? base : [base stringByAppendingFormat:@"-%lu",(unsigned long)i];
        if (mkdir(dir.fileSystemRepresentation,0755)==0)
            return [dir stringByAppendingPathComponent:[@"0001" stringByAppendingPathExtension:singlePath.pathExtension]];
        if (errno!=EEXIST) break;
    }
    return nil;
}
static void advancePart(void *output, calldata_t *args) {
    @autoreleasepool {
        NSString *next=@(calldata_string(args,"next_file"));
        NSUInteger number=next.lastPathComponent.stringByDeletingPathExtension.integerValue+1;
        obs_data_t *s=obs_data_create();
        obs_data_set_string(s,"format",[NSString stringWithFormat:@"%04lu",(unsigned long)number].UTF8String);
        obs_output_update(output,s);
        obs_data_release(s);
    }
}
NSUInteger BCBlockSeconds(NSUInteger seconds) {
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
        NSInteger probe=[NSProcessInfo.processInfo.environment[@"QA_SPLIT_SECONDS"] integerValue];
        if(probe>0 && probe<seconds) seconds=probe;
#endif
    return seconds;
}
obs_output_t *BCCreateFileOutput(NSString *path, NSUInteger seconds, const char *name) {
    if (!path) return NULL;
    obs_data_t *s=obs_data_create();
    obs_data_set_string(s,"path",path.fileSystemRepresentation);
    if (seconds) {

        obs_data_set_bool(s,"split_file",true);
        obs_data_set_int(s,"max_time_sec",seconds);
        obs_data_set_string(s,"directory",path.stringByDeletingLastPathComponent.fileSystemRepresentation);
        obs_data_set_string(s,"extension",path.pathExtension.UTF8String);
        obs_data_set_string(s,"format","0002");
    }
    BOOL mp4=[path.pathExtension isEqual:@"mp4"];
    const char *type=mp4?"boig_sequence_mp4":(seconds?"boig_sequence_mov":"mov_output");
    obs_output_t *out=obs_output_create(type,name,s,NULL);
    obs_data_release(s);
    if (out && seconds) signal_handler_connect(obs_output_get_signal_handler(out),"file_changed",advancePart,out);
    return out;
}
