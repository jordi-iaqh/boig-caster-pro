#import <Foundation/Foundation.h>
void BCRegisterGuestInput(void);
BOOL BCIsDirectGuest(NSDictionary *settings);
// Boig Call (VDO.Ninja): enlaces de una llamada a partir de los ajustes de la entrada.
// Claves: invite (para el invitado), director (control de la sala), receiver (recepción en la mesa), screen (su pantalla compartida), room.
NSDictionary<NSString *, NSString *> *BCCallLinks(NSDictionary *settings);
// Construye la invitación y la dirección de sala; `options` admite quality, proaudio, record,
// screenshare (NSNumber) y extra (parámetros VDO.Ninja adicionales, "&a=1&b").
NSDictionary<NSString *, NSString *> *BCCallMakeLinks(NSString *room, NSString *password, NSString *guestID, NSString *label, NSDictionary *options);
// Ajustes de una entrada de invitado nueva (Boig Call) con sala propia y calidad normal: url, mesaInvite, mesaDirector…
NSDictionary *BCCallNewGuestSettings(NSString *label);
