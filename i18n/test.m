#import "Shortcuts.h"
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
  assert([BCActionTitle(@"Entrada 12 a Programa") isEqual:(english?@"Input 12 to Program":@"Entrada 12 a Programa")]);
  assert([BCTr(@"Capa") isEqual:(english?@"Layer":@"Capa")]);
  assert([BCTr(@"Entrada (segundos)") isEqual:(english?@"In point (seconds)":@"Entrada (segundos)")]);
  assert([BCTr(@"Medios") isEqual:(english?@"Media":@"Medios")]);
  for (NSString *key in BCDefaultKeys().allValues) if (key.length) assert([BCShortcut(BCShortcutLabel(key)) isEqual:BCShortcut(key)]);
  puts("OK");
 }
}
