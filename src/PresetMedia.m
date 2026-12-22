#import "BCLanguage.h"
#import "PresetMedia.h"

@implementation BCPresetMedia
static NSArray *mediaFields(void) { return @[@"local_file",@"file",@"image_path",@"text_file",@"font_file",@"path"]; }
typedef NSString *(^MapFile)(NSString *);
static NSDictionary *mapFields(NSDictionary *d, MapFile map) {
    NSMutableDictionary *out=[d mutableCopy];
    for(NSString *key in mediaFields()) if([d[key] isKindOfClass:NSString.class] && [d[key] length]) {
        NSString *result=map(d[key]); if(!result) return nil; out[key]=result;
    }
    return out;
}
static NSDictionary *mapPreset(NSDictionary *p, MapFile map) {
    NSMutableArray *inputs=[NSMutableArray array];
    for(NSDictionary *entry in p[@"inputs"]) {
        NSMutableDictionary *input=[entry mutableCopy];
        for(NSString *key in @[@"obs_settings",@"filters",@"micFilters"]) {
            NSString *json=entry[key]; if(!json.length) continue;
            NSMutableDictionary *object=[NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingMutableContainers error:nil];
            if(![object isKindOfClass:NSDictionary.class]) return nil;
            if([key isEqual:@"obs_settings"]) {
                NSDictionary *mapped=mapFields(object,map); if(!mapped) return nil; object=[mapped mutableCopy];
            } else for(NSMutableDictionary *filter in object[@"filters"]) {
                if(![filter[@"settings"] isKindOfClass:NSDictionary.class]) continue;
                NSDictionary *mapped=mapFields(filter[@"settings"],map); if(!mapped) return nil; filter[@"settings"]=mapped;
            }
            NSData *data=[NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
            if(!data) return nil; input[key]=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        }
        NSMutableArray *files=[NSMutableArray array];
        for(NSString *file in entry[@"listFiles"]) { NSString *result=map(file); if(!result) return nil; [files addObject:result]; }
        input[@"listFiles"]=files; [inputs addObject:input];
    }
    NSMutableDictionary *buttons=[NSMutableDictionary dictionary];
    for(NSString *key in p[@"transitionButtons"]) {
        NSDictionary *button=mapFields(p[@"transitionButtons"][key],map); if(!button) return nil; buttons[key]=button;
    }
    NSMutableDictionary *out=[p mutableCopy]; out[@"inputs"]=inputs; out[@"transitionButtons"]=buttons; return out;
}
static NSError *issue(NSString *text) {
    return [NSError errorWithDomain:@"BoigCaster.Preset" code:1 userInfo:@{NSLocalizedDescriptionKey:text}];
}
+ (BOOL)packageAt:(NSURL *)staging destination:(NSURL *)destination error:(NSError **)error {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *file=[staging URLByAppendingPathComponent:@"Mesa.mesapreset"];
    NSData *snapshot=[NSData dataWithContentsOfURL:file options:0 error:error];
    if(!snapshot) return NO;
    NSDictionary *preset=[NSJSONSerialization JSONObjectWithData:snapshot options:0 error:error];
    if(!preset) return NO;
    NSURL *media=[staging URLByAppendingPathComponent:@"Medios" isDirectory:YES];
    if(![fm createDirectoryAtURL:media withIntermediateDirectories:NO attributes:nil error:error]) return NO;
    NSMutableDictionary *references=[NSMutableDictionary dictionary];
    __block NSError *copyError=nil;
    NSDictionary *mapped=mapPreset(preset,^NSString *(NSString *path){
        if(!path.isAbsolutePath) return path;
        NSString *original=path.stringByResolvingSymlinksInPath;
        if(references[original]) return references[original];
        BOOL dir=NO;
        if(![fm fileExistsAtPath:original isDirectory:&dir] || dir) { copyError=issue([BCTr(@"No se pudo incluir el archivo ") stringByAppendingString:path.lastPathComponent]); return nil; }
        NSString *name=[NSString stringWithFormat:@"%04lu-%@",(unsigned long)references.count+1,path.lastPathComponent];
        if(![fm copyItemAtURL:[NSURL fileURLWithPath:original] toURL:[media URLByAppendingPathComponent:name] error:&copyError]) return nil;
        return references[original]=[@"Medios" stringByAppendingPathComponent:name];
    });
    if(!mapped) { if(error) *error=copyError ?: issue(BCTr(@"No se pudo interpretar el preset.")); return NO; }
    NSMutableDictionary *portable=[mapped mutableCopy]; portable[@"portableMedia"]=@1;
    NSData *data=[NSJSONSerialization dataWithJSONObject:portable options:NSJSONWritingPrettyPrinted error:error];
    return data && [data writeToURL:file options:NSDataWritingAtomic error:error] && [fm moveItemAtURL:staging toURL:destination error:error];
}
+ (NSDictionary *)relativeIfNeeded:(NSDictionary *)preset directory:(NSString *)directory {
    NSString *dir=[directory stringByAppendingPathComponent:@"Medios"];
    if(![NSFileManager.defaultManager fileExistsAtPath:dir]) return preset;
    NSString *prefix=[dir stringByAppendingString:@"/"]; __block BOOL packed=NO;
    NSDictionary *mapped=mapPreset(preset,^NSString *(NSString *path){
        if(![path hasPrefix:prefix] || ![path.stringByDeletingLastPathComponent isEqual:dir]) return path;
        packed=YES; return [@"Medios" stringByAppendingPathComponent:path.lastPathComponent];
    });
    if(!mapped || !packed) return preset;
    NSMutableDictionary *out=[mapped mutableCopy]; out[@"portableMedia"]=@1; return out;
}
+ (NSDictionary *)resolve:(NSDictionary *)preset directory:(NSString *)directory {
    if(![preset[@"portableMedia"] isEqual:@1]) return preset;
    return mapPreset(preset,^NSString *(NSString *path){
        if(![path hasPrefix:@"Medios/"]) return path;
        if(path.pathComponents.count!=2 || [path.pathComponents containsObject:@".."]) return (NSString *)nil;
        NSString *absolute=[directory stringByAppendingPathComponent:path];
        return [NSFileManager.defaultManager isReadableFileAtPath:absolute]?absolute:nil;
    });
}
@end
