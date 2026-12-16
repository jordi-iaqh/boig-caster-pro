# Boig Caster Pro · código fuente

Código fuente de **Boig Caster Pro**, la mesa de realización en directo para Mac, y de **DJ Caster Boig**, que se compila a partir del mismo programa.

Cada versión publicada lleva su etiqueta (`v0.5.90`, `v0.5.91`…), con el código exacto de la app que se distribuye con ese número.

## Licencia

Este programa es software libre: puedes redistribuirlo y modificarlo bajo los términos de la **Licencia Pública General de GNU, versión 2 o (a tu elección) cualquier versión posterior**, publicada por la Free Software Foundation. El texto completo está en [`COPYING`](COPYING).

Se distribuye con la esperanza de que sea útil, pero **SIN NINGUNA GARANTÍA**, ni siquiera la garantía implícita de COMERCIABILIDAD o IDONEIDAD PARA UN PROPÓSITO PARTICULAR. Consulta la licencia para más detalles.

Copyright © 2026 JORDI BOIG MARKETING SOLUTION LLC.

Los componentes de terceros y sus licencias están en [`TERCEROS.md`](TERCEROS.md).

## Marca

La licencia GPL cubre el código, no las marcas. «Boig Caster», «Boig Caster Pro», «DJ Caster Boig», «IAhoraQuéHago», sus logotipos e iconos son marcas de JORDI BOIG MARKETING SOLUTION LLC. Si distribuyes una versión modificada, tienes que cambiarle el nombre y quitar esos logotipos e iconos, para que nadie la confunda con la app oficial.

## La app oficial

La app oficial, compilada, firmada con Developer ID y notarizada por Apple, con actualizaciones automáticas y soporte, se obtiene en https://boigcaster.iahoraquehago.com.

## Cómo compilarla

Requisitos: un Mac con Apple Silicon, macOS 13 o posterior y las herramientas de línea de comandos de Xcode.

1. Descarga el código fuente oficial de **OBS Studio 33.0.3** (https://github.com/obsproject/obs-studio/releases/tag/33.0.3) y déjalo en `../vendor/src/obs-studio-33.0.3-sources`.
2. Copia `Frameworks`, `PlugIns` y `Resources` de la app oficial **OBS Studio 33.0.3** para Apple Silicon en `../vendor/obs33/`. Boig Caster usa esas librerías sin modificar, salvo lo indicado en los archivos `*.patch`.
3. Opcional, para subtítulos y asistente de IA: compila `whisper-server` (https://github.com/ggml-org/whisper.cpp) y `llama-server` (https://github.com/ggml-org/llama.cpp) y déjalos en `resources/bin/`.
4. Ejecuta:

   ```bash
   zsh build.sh
   ```

   La app queda en `build/Boig Caster Pro.app`.
5. Para crear DJ Caster Boig: `zsh make-dj-app.sh "build/Boig Caster Pro.app" <carpeta>`. Necesita su propio icono.

Las versiones que compiles tú no llevan la firma del desarrollador: macOS te pedirá permiso para abrirlas.

## Cambios sobre OBS Studio

Los cambios que Boig Caster aplica al código de OBS Studio 33.0.3 están en:

- `metal-readback.patch` y `metal-display-color.patch`: backend Metal de libobs.
- `sequence-mux.patch`: escritor de archivos MP4.

Los módulos de OBS que dependen de su interfaz Qt se sustituyen por módulos vacíos (`stubs/stub-module.c`).

## Contacto

soporte@iahoraquehago.com
