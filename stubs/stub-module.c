// Módulo vacío: sustituye a los módulos de OBS que dependen de la interfaz Qt de OBS Studio
// (frontend-tools, obs-websocket, paneles DeckLink/AJA). La mesa tiene su propia interfaz y API.
#include <obs-module.h>
OBS_DECLARE_MODULE()
bool obs_module_load(void)
{
	blog(LOG_INFO, "[mesa] módulo de interfaz OBS sustituido por vacío: " STUB_NAME);
	return true;
}
