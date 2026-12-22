#import <CommonCrypto/CommonDigest.h>
#import "Highlights.h"
#include "ClipMoments.inc"
#include "ChapterPlan.inc"
#import "BrandKit.h"
#import <AVFoundation/AVFoundation.h>
#import "ClipCaptions.inc"
#import "BCLanguage.h"
#import <AVKit/AVKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *clockText(double seconds) {
    long long t=llround(seconds*1000);
    return [NSString stringWithFormat:@"%02lld:%02lld:%02lld.%03lld",t/3600000,t/60000%60,t/1000%60,t%1000];
}
static double readTime(NSString *value) {
    NSArray *fields=[[value stringByReplacingOccurrencesOfString:@"," withString:@"."] componentsSeparatedByString:@":"];
    if(fields.count>3)return NAN;
    double t=0;
    for(NSUInteger i=0;i<fields.count;i++){
        NSString *s=fields[i];
        NSScanner *scan=[NSScanner scannerWithString:s];
        double d;
        if(![scan scanDouble:&d] || !scan.isAtEnd || !isfinite(d) || d<0 ||
           (i+1<fields.count && floor(d)!=d) || (i>0 && d>=60))return NAN;
        t=t*60+d;
    }
    return t;
}
static CMTime sec(double t){return CMTimeMakeWithSeconds(t,600000);}
static NSString *laneName(NSString *path){
    return path.pathComponents.count>1 ? path.stringByDeletingLastPathComponent : path.stringByDeletingPathExtension;
}
static NSString *BCInvalidClipMedia(void){return BCTr(@"Falta vídeo en este intervalo. Revisa la fuente y el disco.");}

// Build only the overlapping slices. AVComposition references files without loading their frames.
static AVComposition *assemble(NSDictionary *cut,NSString **reason) {
    *reason=BCInvalidClipMedia();
    double start=[cut[@"in"] doubleValue],end=[cut[@"out"] doubleValue],cursor=start;
    if(!isfinite(start)||!isfinite(end)||start<0||end<=start)return nil;
    AVMutableComposition *mix=[AVMutableComposition composition];
    AVMutableCompositionTrack *video=[mix addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    AVMutableCompositionTrack *audio=nil;
    NSString *root=[cut[@"folder"] stringByResolvingSymlinksInPath];
    CGSize dimensions=CGSizeZero;
    for(NSDictionary *f in cut[@"files"]){
        double a=[f[@"start"] doubleValue],b=a+[f[@"duration"] doubleValue];
        if(b<=cursor || a>=end)continue;
        if(a>cursor+.001)return nil;
        NSString *file=[[root stringByAppendingPathComponent:f[@"file"]] stringByResolvingSymlinksInPath];
        if(![file hasPrefix:[root stringByAppendingString:@"/"]] || ![NSFileManager.defaultManager isReadableFileAtPath:file])return nil;
        AVURLAsset *asset=[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:file] options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}];
        AVAssetTrack *v=[asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
        if(!v || !CMTIMERANGE_IS_VALID(v.timeRange))return nil;
        if(CGSizeEqualToSize(dimensions,CGSizeZero)){dimensions=v.naturalSize;video.preferredTransform=v.preferredTransform;}
        if(!CGSizeEqualToSize(dimensions,v.naturalSize) || !CGAffineTransformEqualToTransform(video.preferredTransform,v.preferredTransform))return nil;
        CMTime from=CMTimeAdd(v.timeRange.start,sec(MAX(0,cursor-a)));
        CMTime to=CMTimeMinimum(CMTimeRangeGetEnd(v.timeRange),CMTimeAdd(v.timeRange.start,sec(MIN(end,b)-a)));
        if(CMTimeCompare(from,to)>=0 || MIN(end,b)-cursor-CMTimeGetSeconds(CMTimeSubtract(to,from))>.001)return nil;
        CMTimeRange range=CMTimeRangeFromTimeToTime(from,to);
        CMTime dest=video.segments.count ? CMTimeRangeGetEnd(video.timeRange) : kCMTimeZero;
        NSError *err=nil;
        if(![video insertTimeRange:range ofTrack:v atTime:dest error:&err]){*reason=err.localizedDescription?:BCInvalidClipMedia();return nil;}
        AVAssetTrack *sound=[asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
        if(!sound && [f[@"audioSamples"] isKindOfClass:NSNumber.class] && [f[@"audioSamples"] longLongValue]>0)return nil;
        if(sound){
            CMTimeRange r=CMTimeRangeGetIntersection(range,sound.timeRange);
            if(!CMTIMERANGE_IS_VALID(r)||CMTIMERANGE_IS_EMPTY(r))return nil;
            if(!audio)audio=[mix addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
            CMTime at=CMTimeAdd(dest,CMTimeSubtract(r.start,from));
            if(![audio insertTimeRange:r ofTrack:sound atTime:at error:&err]){*reason=err.localizedDescription?:BCInvalidClipMedia();return nil;}
        }
        cursor=MIN(b,end);
        if(cursor>=end)break;
    }
    if(cursor<end-.001 || !video.segments.count)return nil;
    *reason=nil;
    return mix;
}

#include "ClipFaces.inc"
#include "ClipAudio.inc"

// Preview and export share the same source orientation, crop and scale.
static AVVideoComposition *BCClipRender(AVAsset *mix,NSDictionary *cut) {
    AVAssetTrack *track=[mix tracksWithMediaType:AVMediaTypeVideo].firstObject;
    AVMutableVideoComposition *render=[AVMutableVideoComposition videoComposition];
    CGRect box=CGRectApplyAffineTransform((CGRect){CGPointZero,track.naturalSize},track.preferredTransform);
    BOOL vertical=[cut[@"portrait"] boolValue];
    render.renderSize=vertical ? CGSizeMake(1080,1920) : box.size;
    CMTime step=track.minFrameDuration;
    if(!CMTIME_IS_NUMERIC(step) || CMTimeGetSeconds(step)<=0 || CMTimeGetSeconds(step)>1)
        step=sec(1.0/(track.nominalFrameRate>0?track.nominalFrameRate:30));
    render.frameDuration=step;
    AVMutableVideoCompositionInstruction *instruction=[AVMutableVideoCompositionInstruction videoCompositionInstruction];
    instruction.timeRange=CMTimeRangeMake(kCMTimeZero,mix.duration);
    AVMutableVideoCompositionLayerInstruction *layer=[AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:track];
    CGAffineTransform matrix=track.preferredTransform;
    matrix.tx-=box.origin.x;matrix.ty-=box.origin.y;
    if(vertical){
        CGFloat scale=MAX(1080./box.size.width,1920./box.size.height)*[cut[@"zoom"] doubleValue];
        matrix=CGAffineTransformConcat(matrix,CGAffineTransformMakeScale(scale,scale));
        NSArray *path=cut[@"faces"];
        if(path.count){
            CGAffineTransform prev=BCFaceMatrix(matrix,box.size,scale,path.firstObject);
            CMTime start=kCMTimeZero;
            for(NSUInteger i=1;i<path.count;i++){
                CMTime end=sec([path[i][0] doubleValue]);
                CGAffineTransform next=BCFaceMatrix(matrix,box.size,scale,path[i]);
                [layer setTransformRampFromStartTransform:prev toEndTransform:next timeRange:CMTimeRangeFromTimeToTime(start,end)];
                start=end;prev=next;
            }
            [layer setTransform:prev atTime:start];
            instruction.layerInstructions=@[layer];render.instructions=@[instruction];return render;
        }
        matrix.tx+=(1080-box.size.width*scale)*[cut[@"x"] doubleValue];
        matrix.ty+=(1920-box.size.height*scale)*[cut[@"y"] doubleValue];
    }
    // On identity transforms AVFoundation can leave the Core Animation video
    // layer white. Force compositing below pixel precision only for overlays.
    if([cut[@"captions"] count] && CGAffineTransformIsIdentity(matrix))matrix.tx=0.0001;
    [layer setTransform:matrix atTime:kCMTimeZero];
    instruction.layerInstructions=@[layer];render.instructions=@[instruction];
    return render;
}

static BCHighlights *shared;
@interface BCHighlights () <NSWindowDelegate,NSTableViewDelegate,NSTableViewDataSource> {
    NSPanel *panel,*transcriptPanel,*chapterPanel;
    NSButton *chapterButton,*chapterCopy,*chapterSave;
    NSSegmentedControl *chapterScope;
    NSTextView *chapterText;
    NSTextField *chapterHint;
    NSString *chapterKey;
    double chapterDuration;
    NSUInteger chapterRevision;
    NSMutableDictionary *chapterDrafts;
    NSString *projectFile;
    NSTimer *projectTimer;
    dispatch_queue_t projectIO;
    NSUInteger writeRevision;
    BOOL dirty,restoring,writeFailed;
    NSButton *transcriptButton,*applyText,*playText,*saveText,*saveSRT,*abortText;
    NSTableView *paragraphs;
    NSPopUpButton *momentMenu;
    NSUInteger momentRevision;
    NSSearchField *searchText;
    NSTextField *transcriptInfo;
    NSMutableDictionary *transcripts;
    BOOL transcribing;
    NSButton *removeFiller,*removeQuiet,*removeTakes;
    NSPopUpButton *takeMenu;
    NSArray *takeMatches;
    NSMutableSet *protectedTakes;
    NSMutableDictionary *quietBySource;
    NSArray *cleanParts;
    NSString *lastTranscriptKey;

    NSButton *share;
    NSDictionary *grant;
    NSMutableDictionary *shortState;
    NSButton *generate,*captionOn;
    NSPopUpButton *cue;
    NSTextField *line,*subtitle;
    NSMutableArray *captions;
    BCClipSpeech *speech;
    id observer;
    AVPlayerView *viewer;
    NSButton *portrait,*center,*follow;
    NSArray *facePath;
    NSProgress *faceJob,*levelJob;
    NSButton *normalize,*creator;
    NSArray<NSButton *> *creatorChecks;
    NSDictionary *creatorDataSet;
    NSTextField *creatorSize;
    NSURL *creatorStage;
    BOOL reuseMainAudio;
    NSData *mainEnvelope;
    NSString *mainAudioNote;
    NSTextField *audioInfo;
    NSSlider *horizontal,*vertical,*zoom;
    NSTextField *cropInfo;
    NSTimer *adjustment;
    NSPopUpButton *marks,*sources,*lengths;
    NSTextField *begin,*finish,*status,*bounds,*count;
    NSButton *preview,*add,*save,*clear,*open,*cancel;
    NSArray *markers,*keys;
    NSDictionary *lanes;
    NSString *folder,*loaded;
    NSMutableArray *batch;
    NSArray *pending;
    NSURL *destination;
    NSUInteger index,serial;
    BOOL busy;
    AVAssetExportSession *job;
    NSTimer *watch;
    BOOL (^isLive)(void);
}
@end

@implementation BCHighlights
#include "Shorts.inc"
#include "ClipProject.inc"
+ (void)interrupt { [shared closeChapters:nil];[shared stop:nil];[shared revokeShort]; }
+ (void)present:(NSString *)report automatic:(BOOL)automatic live:(BOOL (^)(void))live {
    if(!shared)shared=[BCHighlights new];
    BCHighlights *h=shared;
    h->isLive=[live copy];
    if(live()){
        if(!automatic){
            NSAlert *alert=[NSAlert new];
            alert.messageText=BCTr(@"Disponible al terminar de grabar y emitir.");
            [alert beginSheetModalForWindow:NSApp.keyWindow completionHandler:nil];
        }
        return;
    }
    if(!h->panel)[h build];
    if(!automatic && !report && !h->loaded){
        NSString *last=[NSString stringWithContentsOfFile:[BCProjectRoot() stringByAppendingPathComponent:@"last"] encoding:NSUTF8StringEncoding error:NULL];
        if(last.length && [NSFileManager.defaultManager isReadableFileAtPath:last])report=last;
        else if(last.length)h->panel.subtitle=BCTr(@"Faltan archivos. Vuelve a abrir la grabación al conectar el disco.");
    }
    if(automatic && (h->busy || h->batch.count || h->panel.visible))return;
    if(!h->busy && !h->batch.count && report && ![report isEqual:h->loaded] && (automatic || !h->panel.visible)) [h loadReport:report];
    if(automatic){
        if(!h->busy && !h->batch.count && h->markers.count)[h->panel orderFront:nil];
    }else [h->panel makeKeyAndOrderFront:nil];
}
- (NSTextField *)label:(NSString *)s rect:(NSRect)r {
    NSTextField *f=[NSTextField labelWithString:s];f.frame=r;
    f.lineBreakMode=NSLineBreakByTruncatingTail;[panel.contentView addSubview:f];return f;
}
- (NSButton *)button:(NSString *)s action:(SEL)a rect:(NSRect)r {
    NSButton *b=[NSButton buttonWithTitle:s target:self action:a];b.frame=r;
    [panel.contentView addSubview:b];return b;
}
- (NSPopUpButton *)menu:(SEL)a rect:(NSRect)r {
    NSPopUpButton *m=[[NSPopUpButton alloc]initWithFrame:r pullsDown:NO];
    m.target=self;m.action=a;[panel.contentView addSubview:m];return m;
}
- (void)build {
    projectIO=dispatch_queue_create("pro.clips.autosave",DISPATCH_QUEUE_SERIAL);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(finishProject:) name:NSApplicationWillTerminateNotification object:nil];
    batch=[NSMutableArray array];
    panel=[[NSPanel alloc]initWithContentRect:NSMakeRect(0,0,780,548) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    panel.title=BCTr(@"Clips destacados");panel.delegate=self;panel.releasedWhenClosed=NO;
    panel.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];[panel center];
    [self label:BCTr(@"Marcador") rect:NSMakeRect(20,512,100,20)];
    marks=[self menu:@selector(markChanged:) rect:NSMakeRect(114,507,454,30)];
    open=[self button:BCTr(@"Abrir vídeo o informe…") action:@selector(browse:) rect:NSMakeRect(575,506,188,32)];
    [self label:BCTr(@"Fuente de vídeo") rect:NSMakeRect(20,475,135,20)];
    sources=[self menu:@selector(rangeChanged:) rect:NSMakeRect(151,470,406,30)];
    transcriptButton=[self button:BCTr(@"Transcripción…") action:@selector(showTranscript:) rect:NSMakeRect(562,469,202,32)];
    viewer=[[AVPlayerView alloc]initWithFrame:NSMakeRect(20,166,478,292)];
    viewer.controlsStyle=AVPlayerViewControlsStyleInline;viewer.showsFullScreenToggleButton=NO;
    [panel.contentView addSubview:viewer];
    [self label:BCTr(@"Antes del marcador") rect:NSMakeRect(520,434,236,22)];
    lengths=[self menu:@selector(rangeChanged:) rect:NSMakeRect(516,397,245,30)];
    for(NSNumber *n in @[@15,@30,@60,@90]){[lengths addItemWithTitle:[NSString stringWithFormat:@"%d s",n.intValue]];lengths.lastItem.tag=n.integerValue;}
    [lengths addItemWithTitle:BCTr(@"Grabación completa")];lengths.lastItem.tag=-1;
    [self label:BCTr(@"Punto de entrada") rect:NSMakeRect(520,363,230,21)];
    [self label:BCTr(@"Punto de salida") rect:NSMakeRect(520,298,230,21)];
    begin=[NSTextField textFieldWithString:@""];finish=[NSTextField textFieldWithString:@""];
    begin.frame=NSMakeRect(520,331,236,28);finish.frame=NSMakeRect(520,266,236,28);
    for(NSTextField *f in @[begin,finish]){
        f.font=[NSFont monospacedDigitSystemFontOfSize:15 weight:NSFontWeightRegular];
        f.placeholderString=@"00:00:00.000";[panel.contentView addSubview:f];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(edited:) name:NSControlTextDidChangeNotification object:f];
    }
    [begin setAccessibilityLabel:BCTr(@"Punto de entrada")];[finish setAccessibilityLabel:BCTr(@"Punto de salida")];
    [marks setAccessibilityLabel:BCTr(@"Marcador")];[sources setAccessibilityLabel:BCTr(@"Fuente de vídeo")];
    [lengths setAccessibilityLabel:BCTr(@"Antes del marcador")];
    preview=[self button:BCTr(@"Previsualizar") action:@selector(play:) rect:NSMakeRect(515,211,247,36)];
    add=[self button:BCTr(@"Añadir al lote") action:@selector(enqueue:) rect:NSMakeRect(515,170,247,36)];
    bounds=[self label:@"" rect:NSMakeRect(20,135,557,22)];
    share=[NSButton checkboxWithTitle:BCTr(@"Compartir MCP") target:self action:@selector(shareShort:)];
    share.frame=NSMakeRect(582,135,180,22);
    share.toolTip=BCTr(@"Permite a los asistentes conectados leer los subtítulos y tiempos y crear una copia vertical local.");
    [panel.contentView addSubview:share];
    count=[self label:@"" rect:NSMakeRect(20,91,196,25)];
    creator=[self button:BCTr(@"Preparar contenido…") action:@selector(prepareCreator:) rect:NSMakeRect(217,86,180,34)];
    clear=[self button:BCTr(@"Quitar último") action:@selector(removeLast:) rect:NSMakeRect(395,86,156,34)];
    save=[self button:BCTr(@"Exportar MP4…") action:@selector(export:) rect:NSMakeRect(551,86,214,34)];
    status=[self label:@"" rect:NSMakeRect(20,26,596,42)];status.maximumNumberOfLines=2;status.lineBreakMode=NSLineBreakByWordWrapping;
    cancel=[self button:BCTr(@"Cancelar") action:@selector(stop:) rect:NSMakeRect(620,33,145,34)];
    for(NSView *view in panel.contentView.subviews)if(view.frame.origin.y>=166)
        view.frame=NSOffsetRect(view.frame,0,74);
    [panel setContentSize:NSMakeSize(780,622)];[panel center];
    portrait=[NSButton checkboxWithTitle:BCTr(@"Vertical 9:16") target:self action:@selector(adjust:)];
    portrait.frame=NSMakeRect(20,201,158,28);[panel.contentView addSubview:portrait];
    center=[self button:BCTr(@"Centrar") action:@selector(recenter:) rect:NSMakeRect(647,199,116,32)];
    horizontal=[self slider:BCTr(@"Horizontal") x:174];
    vertical=[self slider:BCTr(@"Vertical") x:330];
    zoom=[self slider:BCTr(@"Zoom") x:486];zoom.maxValue=3;zoom.minValue=1;
    cropInfo=[self label:@"" rect:NSMakeRect(20,164,546,23)];
    follow=[self button:BCTr(@"Seguir rostro") action:@selector(trackFace:) rect:NSMakeRect(568,160,196,30)];
    follow.toolTip=BCTr(@"Analiza el clip en este Mac. Ajusta el encuadre inicial para elegir el rostro.");
    for(NSView *view in panel.contentView.subviews)if(view.frame.origin.y>=135)view.frame=NSOffsetRect(view.frame,0,42);
    [panel setContentSize:NSMakeSize(780,664)];[panel center];
    generate=[self button:BCTr(@"Subtitular") action:@selector(generate:) rect:NSMakeRect(14,129,125,34)];
    captionOn=[NSButton checkboxWithTitle:BCTr(@"Incluir") target:self action:@selector(displayCaption:)];
    captionOn.frame=NSMakeRect(143,132,90,28);[panel.contentView addSubview:captionOn];
    cue=[self menu:@selector(chooseCue:) rect:NSMakeRect(230,131,152,30)];
    [cue setAccessibilityLabel:BCTr(@"Inicio del subtítulo")];
    line=[NSTextField textFieldWithString:@""];line.frame=NSMakeRect(390,133,368,27);
    line.placeholderString=BCTr(@"Editar subtítulo");[line setAccessibilityLabel:line.placeholderString];
    [panel.contentView addSubview:line];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(editCaption:) name:NSControlTextDidChangeNotification object:line];
    subtitle=[NSTextField wrappingLabelWithString:@""];
    subtitle.alignment=NSTextAlignmentCenter;subtitle.font=[NSFont boldSystemFontOfSize:14];
    subtitle.textColor=NSColor.whiteColor;subtitle.backgroundColor=[NSColor colorWithWhite:0 alpha:.75];subtitle.drawsBackground=YES;subtitle.hidden=YES;
    [viewer.contentOverlayView addSubview:subtitle];
    for(NSView *view in panel.contentView.subviews)if(view.frame.origin.y>=125)view.frame=NSOffsetRect(view.frame,0,32);
    [panel setContentSize:NSMakeSize(780,696)];[panel center];
    normalize=[NSButton checkboxWithTitle:BCTr(@"Normalizar audio para redes · −16 LUFS") target:self action:@selector(normalizationChanged:)];
    normalize.frame=NSMakeRect(18,123,325,28);[panel.contentView addSubview:normalize];
    normalize.toolTip=BCTr(@"Se aplica al previsualizar o exportar. No modifica la grabación original.");
    audioInfo=[NSTextField labelWithString:@""];
    audioInfo.font=[NSFont systemFontOfSize:12];audioInfo.alignment=NSTextAlignmentRight;
    audioInfo.frame=NSMakeRect(345,126,413,21);[panel.contentView addSubview:audioInfo];
    [self recenter:nil];
    status.stringValue=BCTr(@"Abre un vídeo o el informe JSON de una grabación.");
    [self update];
}
- (NSSlider *)slider:(NSString *)title x:(CGFloat)x {
    [self label:title rect:NSMakeRect(x,217,145,20)];
    NSSlider *slider=[NSSlider sliderWithValue:.5 minValue:0 maxValue:1 target:self action:@selector(adjust:)];
    slider.frame=NSMakeRect(x,189,145,26);slider.continuous=YES;
    [slider setAccessibilityLabel:title];[panel.contentView addSubview:slider];return slider;
}
- (void)recenter:(id)sender {
    horizontal.doubleValue=vertical.doubleValue=.5;zoom.doubleValue=1;
    [self adjust:sender];
}
- (void)trackFace:(id)sender {
    if(busy || isLive() || !portrait.state)return;
    if(facePath.count){
        facePath=nil;[self update];[self adjust:nil];
        status.stringValue=BCTr(@"Encuadre manual restaurado.");return;
    }
    NSDictionary *cut=[self cut];if(!cut)return;
    [self revokeShort];
    faceJob=[NSProgress progressWithTotalUnitCount:1];
    [self start:@[cut] to:nil];
}
- (void)cropControls {
    BOOL active=portrait.state==NSControlStateValueOn;
    portrait.enabled=!busy && markers.count && keys.count;
    for(NSControl *c in @[horizontal,vertical,zoom,center])c.enabled=portrait.enabled && active;
    follow.enabled=portrait.enabled && active;
    follow.title=facePath.count?BCTr(@"Volver a manual"):BCTr(@"Seguir rostro");
    if(facePath.count)horizontal.enabled=vertical.enabled=NO;
    cropInfo.stringValue=facePath.count?[NSString stringWithFormat:BCTr(@"Seguimiento facial · 1080 × 1920 · Zoom %.2f×"),zoom.doubleValue]:active?[NSString stringWithFormat:BCTr(@"Salida 1080 × 1920 · Zoom %.2f× · X %.0f%% · Y %.0f%%"),zoom.doubleValue,100*horizontal.doubleValue,100*vertical.doubleValue]:BCTr(@"Encuadre original de la fuente");
}
- (void)adjust:(id)sender {
    [self projectChanged];
    if(sender==center || !portrait.state){facePath=nil;[self update];}
    [self revokeShort];
    [self cropControls];
    if(!viewer.player || busy)return;
    [adjustment invalidate];
    adjustment=[NSTimer scheduledTimerWithTimeInterval:.08 repeats:NO block:^(NSTimer *timer){
        AVPlayerItem *item=self->viewer.player.currentItem;
        if(!item || self->busy || self->isLive())return;
        NSDictionary *settings=[self cut];if(!settings)return;
        item.videoComposition=[settings[@"portrait"] boolValue]?BCClipRender(item.asset,settings):nil;
        if(!self->viewer.player.rate)[self->viewer.player seekToTime:item.currentTime toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    }];
}
- (void)resetCaptions {
    [self revokeShort];
    facePath=nil;cleanParts=nil;captions=nil;[cue removeAllItems];line.stringValue=@"";captionOn.state=NSControlStateValueOff;
    captionOn.enabled=cue.enabled=line.enabled=NO;
}
- (void)chooseCue:(id)sender {
    NSInteger n=cue.indexOfSelectedItem;if(n<0)return;
    line.stringValue=captions[n][@"text"];
    if(sender){
        [viewer.player pause];
        [viewer.player seekToTime:sec([captions[n][@"start"] doubleValue]+.001) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    }
}
- (void)displayCaption:(id)sender {
    if(sender==captionOn){[self revokeShort];[self projectChanged];}
    subtitle.hidden=YES;
    if(!viewer.player || !captionOn.state)return;
    BOOL tall=portrait.state || viewer.player.currentItem.presentationSize.height>viewer.player.currentItem.presentationSize.width;
    subtitle.frame=tall?NSMakeRect(168,55,142,58):NSMakeRect(39,55,400,40);
    subtitle.font=[NSFont boldSystemFontOfSize:tall?10:14];
    double t=CMTimeGetSeconds(viewer.player.currentTime);
    for(NSDictionary *row in captions)if(t>=[row[@"start"] doubleValue] && t<[row[@"end"] doubleValue]){
        subtitle.stringValue=row[@"text"];subtitle.hidden=!subtitle.stringValue.length;break;
    }
}
- (void)editCaption:(id)sender {
    [self revokeShort];
    NSInteger n=cue.indexOfSelectedItem;if(n<0)return;
    NSMutableDictionary *row=[captions[n] mutableCopy];
    row[@"text"]=line.stringValue;captions[n]=row.copy;[self projectChanged];
    [self displayCaption:nil];
}
#include "Transcript.inc"
#include "Creator.inc"
#include "Chapters.inc"
- (void)generate:(id)sender {
    if(busy || isLive())return;
    NSDictionary *cut=[self cut];if(!cut)return;
    if([cut[@"out"] doubleValue]-[cut[@"in"] doubleValue]>90.001){
        status.stringValue=BCTr(@"Para subtitular, elige un tramo de hasta 90 segundos.");return;
    }
    [self resetPlayer];busy=YES;NSUInteger token=++serial;
    BCClipSpeech *worker=[BCClipSpeech new];speech=worker;
    status.stringValue=BCTr(@"Generando subtítulos en este Mac…");[self update];
    watch=[NSTimer scheduledTimerWithTimeInterval:.2 repeats:YES block:^(NSTimer *timer){if(self->isLive())[self stop:nil];}];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{@autoreleasepool{
        NSString *error=nil;
        AVComposition *mix=assemble(cut,&error);
        NSArray *rows=mix?[worker recognize:mix error:&error]:nil;
        [worker cancel];
        dispatch_async(dispatch_get_main_queue(),^{
            if(token!=self->serial)return;
            [self stop:nil];
            if(self->isLive())return;
            if(!rows.count){self->status.stringValue=error?:BCInvalidClipMedia();return;}
            [self resetCaptions];self->captions=rows.mutableCopy;[self projectChanged];
            for(NSDictionary *row in rows)[self->cue addItemWithTitle:clockText([row[@"start"] doubleValue])];
            self->captionOn.state=NSControlStateValueOn;
            [self chooseCue:nil];[self update];[self play:nil];
        });
    }});
}
- (void)update {
    [self cropControls];
    BOOL valid=markers.count && keys.count && !busy;
    for(NSControl *c in @[marks,sources,lengths,begin,finish,preview,add]) c.enabled=valid;
    share.enabled=!facePath && !cleanParts && !busy && (grant || (valid && !batch.count));
    generate.enabled=valid && !captions.count && !cleanParts;
    cue.enabled=line.enabled=captionOn.enabled=valid && captions.count;
    creator.enabled=normalize.enabled=valid;transcriptButton.enabled=valid;[self textControls];
    open.enabled=!busy && (!batch.count || projectFile);clear.enabled=!busy && batch.count;
    save.enabled=!busy && (valid || batch.count);cancel.enabled=busy;
    save.title=batch.count?BCTr(@"Exportar lote…"):BCTr(@"Exportar MP4…");
    count.stringValue=batch.count?[NSString stringWithFormat:BCTr(@"Clips en el lote · %ld"),(long)batch.count]:BCTr(@"Exportación individual · MP4");
}
- (void)normalizationChanged:(id)sender {
    [self resetPlayer];[self revokeShort];
}
- (void)resetPlayer {
    audioInfo.stringValue=@"";
    [adjustment invalidate];adjustment=nil;
    if(observer){[viewer.player removeTimeObserver:observer];observer=nil;}
    subtitle.hidden=YES;
    [viewer.player pause];viewer.player=nil;
    [watch invalidate];watch=nil;
}
- (void)edited:(id)sender { if(!busy){[self resetPlayer];[self resetCaptions];[self update];[self projectChanged];} }
- (void)stop:(id)sender {
    reuseMainAudio=NO;mainEnvelope=nil;mainAudioNote=nil;
    if(creatorStage){[NSFileManager.defaultManager removeItemAtURL:creatorStage error:nil];creatorStage=nil;}
    [levelJob cancel];levelJob=nil;
    [faceJob cancel];faceJob=nil;
    if([shortState[@"status"] isEqual:@"rendering"])shortState[@"status"]=@"cancelled";
    if(transcribing){transcribing=NO;transcriptInfo.stringValue=BCTr(@"Operación cancelada.");}
    serial++;[speech cancel];speech=nil;[self resetPlayer];
    if(busy){[job cancelExport];job=nil;pending=nil;busy=NO;status.stringValue=BCTr(@"Operación cancelada.");[self update];}
}
- (void)windowWillClose:(NSNotification *)n {
    [self closeChapters:nil];[self finishProject:n];
    if(n.object==transcriptPanel){if(transcribing)[self stop:nil];return;}
    [transcriptPanel orderOut:nil];[self stop:nil];[self revokeShort];
}
- (void)browse:(id)sender {
    if(busy || isLive())return;
    NSOpenPanel *p=[NSOpenPanel openPanel];p.allowedContentTypes=@[UTTypeJSON,UTTypeMPEG4Movie,UTTypeQuickTimeMovie];
    if([p runModal]==NSModalResponseOK && !isLive())[self loadReport:p.URL.path];
}
- (void)loadReport:(NSString *)path {
    [transcriptPanel makeFirstResponder:nil];[panel makeFirstResponder:nil];
    if(![self saveProject:YES])return;
    NSDictionary *doc=nil;
    if([path.pathExtension.lowercaseString isEqual:@"json"]){
        NSData *data=[NSData dataWithContentsOfFile:path];
        doc=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    }else{
        AVURLAsset *asset=[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}];
        AVAssetTrack *v=[asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
        double duration=v?CMTimeGetSeconds(v.timeRange.duration):0;
        if(isfinite(duration) && duration>0)doc=@{@"markers":@[],@"files":@[@{@"file":path.lastPathComponent,@"start":@0,@"duration":@(duration),@"frames":@1,@"width":@(v.naturalSize.width),@"height":@(v.naturalSize.height)}]};
    }
    NSMutableDictionary *groups=[NSMutableDictionary dictionary];
    NSMutableArray *rows=[NSMutableArray array];
    if([doc isKindOfClass:NSDictionary.class] && [doc[@"files"] isKindOfClass:NSArray.class] && [doc[@"markers"] isKindOfClass:NSArray.class]){
        for(NSDictionary *f in doc[@"files"]){
            if(![f isKindOfClass:NSDictionary.class] || ![f[@"file"] isKindOfClass:NSString.class] ||
               ![f[@"frames"] isKindOfClass:NSNumber.class] || ![f[@"frames"] integerValue] ||
               ![f[@"start"] isKindOfClass:NSNumber.class] || ![f[@"duration"] isKindOfClass:NSNumber.class] ||
               ![f[@"width"] isKindOfClass:NSNumber.class] || ![f[@"height"] isKindOfClass:NSNumber.class])continue;
            NSString *key=laneName(f[@"file"]);
            if(!key.length || [f[@"file"] isAbsolutePath] || [[f[@"file"] pathComponents] containsObject:@".."])continue;
            if(!groups[key])groups[key]=[NSMutableArray array];
            [groups[key] addObject:f];
        }
        for(NSDictionary *m in doc[@"markers"])if([m isKindOfClass:NSDictionary.class] && [m[@"end"] isKindOfClass:NSNumber.class] && [m[@"back"] isKindOfClass:NSNumber.class]) [rows addObject:m];
    }
    if(!groups.count){status.stringValue=BCTr(@"No se encontró vídeo utilizable en el archivo.");[self update];return;}
    restoring=YES;writeRevision++;projectFile=nil;momentRevision++;
    [self stop:nil];[self resetCaptions];[batch removeAllObjects];
    [self closeChapters:nil];[transcriptPanel orderOut:nil];[paragraphs deselectAll:nil];
    chapterDrafts=[NSMutableDictionary dictionary];transcripts=[NSMutableDictionary dictionary];quietBySource=[NSMutableDictionary dictionary];lastTranscriptKey=nil;takeMatches=nil;protectedTakes=[NSMutableSet set];removeTakes.state=0;
    normalize.state=NSControlStateValueOff;portrait.state=NSControlStateValueOff;[self recenter:nil];
    folder=path.stringByDeletingLastPathComponent;loaded=path;
    if(!rows.count)[rows addObject:@{@"label":BCTr(@"Sin marcadores"),@"end":@0,@"back":@30,@"unmarked":@YES}];
    lanes=groups;markers=rows;
    keys=[groups.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a,NSString *b){
        if([a hasSuffix:@"_PGM"]!=[b hasSuffix:@"_PGM"])return [a hasSuffix:@"_PGM"]?NSOrderedAscending:NSOrderedDescending;
        return [a localizedStandardCompare:b];
    }];
    [marks removeAllItems];[sources removeAllItems];
    for(NSString *key in keys){
        [groups[key] sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"start" ascending:YES]]];
        NSDictionary *f=[groups[key] firstObject];
        NSString *name=[key hasSuffix:@"_PGM"]?BCTr(@"Programa"):key;
        [sources addItemWithTitle:[NSString stringWithFormat:@"%ld · %@ · %@ × %@",(long)sources.numberOfItems+1,name,f[@"width"],f[@"height"]]];
    }
    for(NSDictionary *m in markers){
        if([m[@"unmarked"] boolValue]){[marks addItemWithTitle:m[@"label"]];continue;}
        [marks addItemWithTitle:[NSString stringWithFormat:@"%ld · %@ · %@  %@",(long)marks.numberOfItems+1,clockText([m[@"end"] doubleValue]),m[@"label"]?:@"",m[@"note"]?:@""]];
    }
    status.stringValue=BCTr(@"Ajusta los tiempos de la sesión y pulsa Previsualizar.");
    [self markChanged:nil];[self update];[self recoverProject];restoring=NO;
}
- (void)markChanged:(id)sender {
    if(marks.indexOfSelectedItem<0)return;
    NSInteger back=[markers[marks.indexOfSelectedItem][@"back"] integerValue];
    if(![lengths selectItemWithTag:back])[lengths selectItemWithTag:30];
    [self rangeChanged:nil];
}
- (void)rangeChanged:(id)sender {
    [self resetCaptions];[self update];
    [self resetPlayer];
    if(marks.indexOfSelectedItem<0 || sources.indexOfSelectedItem<0)return;
    if(sender==sources){[transcriptPanel orderOut:nil];[self recenter:nil];}
    NSArray *files=lanes[keys[sources.indexOfSelectedItem]];
    double lo=[files.firstObject[@"start"] doubleValue],hi=[files.lastObject[@"start"] doubleValue]+[files.lastObject[@"duration"] doubleValue];
    double t=[markers[marks.indexOfSelectedItem][@"end"] doubleValue];
    if([markers[marks.indexOfSelectedItem][@"unmarked"] boolValue])t=MIN(hi,lo+lengths.selectedItem.tag);
    begin.stringValue=clockText(lengths.selectedItem.tag==-1?lo:MAX(lo,t-lengths.selectedItem.tag));
    finish.stringValue=clockText(lengths.selectedItem.tag==-1?hi:MIN(hi,t));
    [self projectChanged];
    bounds.stringValue=[NSString stringWithFormat:BCTr(@"Fuente disponible · %@ — %@"),clockText(lo),clockText(hi)];
}
- (NSDictionary *)cut {
    if(marks.indexOfSelectedItem<0 || sources.indexOfSelectedItem<0)return nil;
    double a=readTime(begin.stringValue),b=readTime(finish.stringValue);
    NSString *key=keys[sources.indexOfSelectedItem];
    NSArray *files=lanes[key];
    if(!isfinite(a)||!isfinite(b)||b-a<.04 || a<[files.firstObject[@"start"] doubleValue]-.001 ||
       b>[files.lastObject[@"start"] doubleValue]+[files.lastObject[@"duration"] doubleValue]+.001){
        status.stringValue=BCTr(@"Revisa la entrada y la salida dentro del intervalo de la fuente.");return nil;
    }
    NSMutableDictionary *plan=[@{@"captions":captionOn.state && captions.count?captions.copy:@[],@"portrait":@(portrait.state==NSControlStateValueOn),@"x":@(horizontal.doubleValue),@"y":@(vertical.doubleValue),@"zoom":@(zoom.doubleValue),@"folder":folder,@"files":files,@"in":@(a),@"out":@(b),@"number":@(marks.indexOfSelectedItem+1)} mutableCopy];
    if(normalize.state)plan[@"normalize"]=@YES;
    if(facePath.count && portrait.state)plan[@"faces"]=facePath;
    if(cleanParts)plan[@"cleanup"]=cleanParts;
    return plan.copy;
}
- (void)enqueue:(id)sender {
    [self revokeShort];
    NSDictionary *c=[self cut];if(!c)return;
    [batch addObject:c];[self projectChanged];status.stringValue=BCTr(@"Clip añadido. El lote solo incluye los clips que añadas.");[self update];
}
- (void)removeLast:(id)sender { [batch removeLastObject];[self projectChanged];[self update]; }
- (void)play:(id)sender {
    NSDictionary *c=[self cut];if(!c)return;
    [self start:@[c] to:nil];
}
- (void)export:(id)sender {
    NSArray *cuts=batch.count?batch.copy:nil;
    if(!cuts){NSDictionary *c=[self cut];if(!c)return;cuts=@[c];}
    NSOpenPanel *p=[NSOpenPanel openPanel];p.canChooseDirectories=YES;p.canChooseFiles=NO;p.canCreateDirectories=YES;
    if([p runModal]==NSModalResponseOK)[self start:cuts to:p.URL];
}
- (void)start:(NSArray *)cuts to:(NSURL *)url {
    if(busy || isLive()){status.stringValue=BCTr(@"Disponible al terminar de grabar y emitir.");return;}
    [self resetPlayer];busy=YES;serial++;index=0;pending=cuts;destination=url;[self update];
    watch=[NSTimer scheduledTimerWithTimeInterval:.25 repeats:YES block:^(NSTimer *timer){
        if(self->isLive())[self stop:nil];
    }];
    [self next];
}
- (void)fail:(NSString *)msg { if([shortState[@"status"] isEqual:@"rendering"])shortState[@"status"]=@"error";[self stop:nil];status.stringValue=msg?:BCInvalidClipMedia(); }
- (void)next {
    if(isLive()){[self stop:nil];return;}
    if(index>=pending.count){
        if(creatorStage){[self finishCreator];return;}
        NSUInteger total=pending.count;
        [self stop:nil];
        status.stringValue=[NSString stringWithFormat:BCTr(@"Clips exportados · %ld · %@"),(long)total,destination.path];return;
    }
    NSUInteger token=serial;
    NSDictionary *cut=pending[index];
    NSProgress *tracking=faceJob;
    NSProgress *meter=[cut[@"normalize"] boolValue]?[NSProgress progressWithTotalUnitCount:1]:nil;
    levelJob=meter;
    BOOL reusable=reuseMainAudio && [cut[@"mainAudio"] boolValue];
    NSData *previous=reusable?mainEnvelope:nil;
    NSString *priorNote=previous?mainAudioNote:nil;
    status.stringValue=meter?BCTr(@"Analizando el audio del montaje…"):tracking?BCTr(@"Buscando rostros en el clip…"):[NSString stringWithFormat:BCTr(@"Preparando clip %ld de %ld…"),(long)index+1,(long)pending.count];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{@autoreleasepool{
        NSString *reason=nil;
        AVComposition *mix=assemble(cut,&reason);
        NSArray *pieces=cut[@"cleanup"]?:cut[@"parts"];
        if(mix && pieces){
            AVMutableComposition *edit=[AVMutableComposition composition];
            for(NSDictionary *part in pieces){
                CMTime a=sec([part[@"inicio"] doubleValue]),b=CMTimeMinimum(mix.duration,sec([part[@"fin"] doubleValue]));
                NSError *err=nil;
                if(CMTimeCompare(a,b)>=0 || ![edit insertTimeRange:CMTimeRangeFromTimeToTime(a,b) ofAsset:mix atTime:edit.duration error:&err]){
                    reason=err.localizedDescription?:BCInvalidClipMedia();edit=nil;break;
                }
            }
            if(edit){
                AVAssetTrack *source=[mix tracksWithMediaType:AVMediaTypeVideo].firstObject;
                AVMutableCompositionTrack *target=[edit tracksWithMediaType:AVMediaTypeVideo].firstObject;
                target.preferredTransform=source.preferredTransform;
            }
            mix=edit;
        }
        NSArray *path=(tracking && mix)?BCFacePath(mix,cut,tracking,&reason):nil;
        NSString *levelNote=priorNote;
        NSData *envelope=previous;
        AVAudioMix *social=nil;
        if(mix && meter && !meter.cancelled){
            if(!envelope)envelope=BCMeasureEnvelope(mix,meter,&levelNote);
            if(envelope && !meter.cancelled)social=BCApplyEnvelope(mix,envelope);
            if(envelope && !social)levelNote=BCTr(@"No se pudo normalizar el audio. Revisa la pista o desactiva la normalización.");
        }
        NSData *saved=reusable?envelope:nil;
        dispatch_async(dispatch_get_main_queue(),^{
            if(token!=self->serial)return;
            if(self->isLive()){[self stop:nil];return;}
            self->levelJob=nil;
            if(!mix){[self fail:reason];return;}
            if(meter && !social){[self fail:levelNote];return;}
            if(saved){
                self->mainEnvelope=saved;self->mainAudioNote=levelNote;
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
                fprintf(stderr,"MAIN_AUDIO %s\n",previous?"reuse":"measure");
#endif
            }
            self->audioInfo.stringValue=levelNote?:@"";
            if(tracking){
                self->faceJob=nil;
                if(!path.count){[self fail:reason?:BCTr(@"No se detectaron rostros. Se mantiene el encuadre manual.")];return;}
                self->facePath=path;[self projectChanged];
            }
            if(!self->destination){
                self->busy=NO;self->pending=nil;[self update];
                AVPlayerItem *item=[AVPlayerItem playerItemWithAsset:mix];
                if(social)item.audioMix=social;
                if([cut[@"portrait"] boolValue])item.videoComposition=BCClipRender(mix,tracking?[self cut]:cut);
                self->viewer.player=[AVPlayer playerWithPlayerItem:item];
#if defined(BC_STRESS_TEST) || defined(BC_CLIP_TEST)
                self->viewer.player.muted=YES;
#endif
                if(self->captions.count){
                    __weak BCHighlights *weak=self;
                    self->observer=[self->viewer.player addPeriodicTimeObserverForInterval:sec(.05) queue:dispatch_get_main_queue() usingBlock:^(CMTime t){[weak displayCaption:nil];}];
                }
                [self->viewer.player play];
                self->status.stringValue=[NSString stringWithFormat:BCTr(@"Duración del clip · %@"),clockText(CMTimeGetSeconds(mix.duration))];return;
            }
            if([cut[@"packageKind"] isEqual:@"images"]){[self creatorImages:mix token:token];return;}
            [self render:mix cut:cut token:token normalized:social];
        });
    }});
}
- (void)render:(AVComposition *)mix cut:(NSDictionary *)cut token:(NSUInteger)token normalized:(AVAudioMix *)social {
    BOOL podcast=[cut[@"packageKind"] isEqual:@"audio"];
    if(podcast && ![mix tracksWithMediaType:AVMediaTypeAudio].count){[self fail:BCTr(@"La fuente elegida no tiene audio.")];return;}
    AVFileType type=podcast?AVFileTypeAppleM4A:AVFileTypeMPEG4;
    AVAssetExportSession *encoder=[[AVAssetExportSession alloc]initWithAsset:mix presetName:podcast?AVAssetExportPresetAppleM4A:AVAssetExportPresetHighestQuality];
    if(![encoder.supportedFileTypes containsObject:type]){[self fail:podcast?BCTr(@"No se pudo exportar el podcast."):BCTr(@"No se puede exportar esta fuente a MP4.")];return;}
    if(!podcast){
    // Rendering prevents MP4 edit lists from retaining the previous keyframe group.
    AVMutableVideoComposition *render=(AVMutableVideoComposition *)BCClipRender(mix,cut);
    BCClipOverlay(render,cut[@"captions"],cut[@"ink"]?:NSColor.whiteColor);
    encoder.videoComposition=render;
    }
    AVAssetTrack *sound=[mix tracksWithMediaType:AVMediaTypeAudio].firstObject;
    if(social)encoder.audioMix=social;
    else if(sound){
        // Decode the slices on the common timeline instead of copying AAC priming at each join.
        AVMutableAudioMix *blend=[AVMutableAudioMix audioMix];
        AVMutableAudioMixInputParameters *audio=[AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:sound];
        [audio setVolume:1 atTime:kCMTimeZero];
        blend.inputParameters=@[audio];encoder.audioMix=blend;
    }
    job=encoder;
    NSURL *temp=[destination URLByAppendingPathComponent:[NSString stringWithFormat:@".%@.%@",NSUUID.UUID.UUIDString,podcast?@"m4a":@"mp4"]];
    encoder.outputURL=temp;encoder.outputFileType=type;
    NSString *stem=[NSString stringWithFormat:@"Clip-%03ld-%03ld",(long)[cut[@"number"] integerValue],(long)index+1];
    if(cut[@"parts"])stem=[@"Short-" stringByAppendingString:stem];
    if([cut[@"portrait"] boolValue])stem=[stem stringByAppendingString:@"-9x16"];
    NSURL *dir=destination;
    status.stringValue=[NSString stringWithFormat:BCTr(@"Exportando clip %ld de %ld…"),(long)index+1,(long)pending.count];
    [encoder exportAsynchronouslyWithCompletionHandler:^{
        dispatch_async(dispatch_get_main_queue(),^{
            NSFileManager *fm=NSFileManager.defaultManager;
            if(token!=self->serial){[fm removeItemAtURL:temp error:nil];return;}
            NSError *err=encoder.error;
            if(encoder.status==AVAssetExportSessionStatusCompleted){
                if(cut[@"packageKind"]){
                    if([fm moveItemAtURL:temp toURL:[dir URLByAppendingPathComponent:cut[@"relative"]] error:&err]){
                        self->index++;self->job=nil;[self next];return;
                    }
                    [fm removeItemAtURL:temp error:nil];[self fail:err.localizedDescription];return;
                }
                for(int n=0;n<10000;n++){
                    NSString *name=n?[NSString stringWithFormat:@"%@-%d.mp4",stem,n]:[stem stringByAppendingPathExtension:@"mp4"];
                    NSURL *out=[dir URLByAppendingPathComponent:name];
                    if([fm fileExistsAtPath:out.path])continue;
                    if([fm moveItemAtURL:temp toURL:out error:&err]){
                        if(cut[@"parts"]){
                            self->shortState[@"status"]=@"ready";self->shortState[@"file"]=name;
                        }
                        if(self->batch.count){[self->batch removeObjectAtIndex:0];[self projectChanged];[self saveProject:NO];}
                        self->index++;self->job=nil;[self next];return;
                    }
                    break;
                }
            }
            [fm removeItemAtURL:temp error:nil];
            [self fail:err.localizedDescription?:BCTr(@"No se pudo guardar el clip.")];
        });
    }];
}
@end

#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
#include "../tools/HighlightsStudioQA.inc"
#endif
