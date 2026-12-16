#import <Foundation/Foundation.h>
// Exports a nondestructive playback copy. Callbacks run on the main queue.
void BCPrepareClip(NSString *file, int64_t start, int64_t end, NSString *folder,
                   void (^done)(NSString *path, NSString *error));
