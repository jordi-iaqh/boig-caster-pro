#import "BCLanguage.h"
#include <assert.h>
int main(int argc, const char **argv){
 @autoreleasepool {
  assert([BCLanguageCode(@"auto",@"es-MX") isEqual:@"es"]);
  assert([BCLanguageCode(nil,@"en_GB") isEqual:@"en"]);
  assert([BCLanguageCode(@"es",@"en-US") isEqual:@"es"]);
  assert([BCLanguageCode(@"en",@"es-EC") isEqual:@"en"]);
  BOOL english = [@(argv[1]) isEqual:@"en"];
  assert(BCUsesEnglish()==english);
  assert([BCTr(@"Correo") isEqual:(english?@"Email":@"Correo")]);
  assert([BCTr(@"Abrir preset…") isEqual:(english?@"Open Preset…":@"Abrir preset…")]);
  assert([BCTr(@"User preset 12345") isEqual:@"User preset 12345"]);
  assert(([[NSString stringWithFormat:BCTr(@"quedan %ld días"),(long)5] isEqual:(english?@"5 days left":@"quedan 5 días")]));
  puts("OK");
 }
}
