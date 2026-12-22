#import <Foundation/Foundation.h>

// Same non-purgeable space for REC, diagnostics and the status bar.
// ImportantUsage may report zero on exFAT. Preserve an actual zero
// and distinguish an unavailable destination (nil) from a full disk.
static inline NSNumber *BCFreeBytes(NSString *directory) {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL isDirectory = NO;
    if (!directory.length || ![fm fileExistsAtPath:directory isDirectory:&isDirectory] || !isDirectory) return nil;
    return [fm attributesOfFileSystemForPath:directory error:NULL][NSFileSystemFreeSize];
}
