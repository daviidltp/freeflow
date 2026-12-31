<p align="center">
  <img src="Resources/AppIcon-Source.png" width="128" height="128" alt="FreeFlow icon">
</p>

<h1 align="center">FreeFlow</h1>

<p align="center">
  Free and open source alternative to <a href="https://wisprflow.ai">Wispr Flow</a>, <a href="https://superwhisper.com">Superwhisper</a>, and <a href="https://monologue.to">Monologue</a>.
</p>

<p align="center">
  <sub>Fork de <a href="https://github.com/zachlatta/freeflow">zachlatta/freeflow</a> con mejoras propias · Apple Silicon e Intel</sub>
</p>

---

<p align="center">
  <img src="Resources/demo.gif" alt="FreeFlow demo" width="600">
</p>

<p align="center">
  <i>Thank you to <a href="https://github.com/marcbodea">@marcbodea</a> for maintaining FreeFlow!</i>
</p>

## Overview

FreeFlow is a free Mac dictation app inspired by [Wispr Flow](https://wisprflow.ai/), [Superwhisper](https://superwhisper.com/), and [Monologue](https://www.monologue.to/). It gives you fast AI transcription, context-aware cleanup, and voice-driven text editing without a monthly subscription.

## Instalación

Elige tu sistema. Son dos apps distintas con las mismas funciones: la de Mac se descarga como `.dmg` (o se compila) y la de Windows como instalador.

- [Instalar en macOS](#instalar-en-macos)
- [Instalar en Windows](#instalar-en-windows)

## Instalar en macOS

Descarga `FreeFlow.dmg` de la última versión `v…` en [Releases](https://github.com/daviidltp/freeflow/releases), ábrelo y arrastra FreeFlow a Aplicaciones. Está firmada y notarizada por Apple. Si prefieres compilarla tú, sigue los pasos de abajo.

**Qué diferencia a este fork del original:** el vocabulario personalizado se envía también a Whisper y se aplican reemplazos fijos tras la limpieza, se restaura la capitalización de los términos cuando Whisper los grita en mayúsculas, hay icono en blanco y negro y las actualizaciones apuntan a este repo.

### Recuperar un dictado y usar el ratón en Mac

En manos libres, pasa el ratón por la isla para ver el atajo de terminar. Pulsa ✓ para terminar y pegar o × para cancelar. Si cancelas un dictado con la cruz, tienes cinco segundos para pulsar **Deshacer**. FreeFlow lo transcribe y solo lo pega si puede comprobar que el campo original sigue enfocado y sin cambios. Si no puede verificarlo, copia el texto al portapapeles y te avisa.

Al cancelar con Escape o con la cruz, FreeFlow guarda el audio disponible en el historial local, limitado a 20 entradas. Pulsa **Recuperar** en el aviso de Escape o en Inicio para transcribirlo con los servicios configurados y copiar el texto sin pegarlo. Para borrar el audio, elimina la entrada en Inicio.

En **Ajustes → Atajos → Dictar con el ratón**, elige el botón central o uno lateral. Un clic inicia el dictado y otro lo termina. El botón elegido pierde su función habitual mientras FreeFlow atiende el atajo. Elige **Desactivado** para restaurarla.

### Requisitos para compilarla

- Un Mac con macOS 14 o superior (la app descargada funciona desde macOS 13).
- Las herramientas de línea de comandos de Apple. Si no las tienes: `xcode-select --install`.
- Una API key gratuita de [Groq](https://console.groq.com/keys) (o cualquier proveedor compatible con OpenAI).

### Pasos

```bash
git clone https://github.com/daviidltp/freeflow.git
cd freeflow
./install.sh
```

El script compila la app (un par de minutos la primera vez), la copia a `/Applications` y la abre.

### Primer arranque

1. Concede los permisos que pide: **Micrófono**, **Accesibilidad** (para pegar el texto) y **Reconocimiento de voz**.
2. Pega tu API key de Groq en los ajustes.
3. Mantén pulsada `Fn` para hablar, o pulsa `Command-Fn` para empezar y parar. El texto se pega en el campo activo.

### Si algo falla

- **"No se puede abrir porque no se puede verificar al desarrollador"**: solo pasa si has copiado la app desde otro Mac. Ejecuta `xattr -dr com.apple.quarantine /Applications/FreeFlow.app` o haz clic derecho → Abrir.
- **Los permisos desaparecen tras recompilar**: al firmar sin identidad (ad-hoc) macOS trata cada compilación como una app nueva. Vuelve a conceder Micrófono y Accesibilidad en Ajustes del Sistema → Privacidad y seguridad (quita la entrada vieja y añade la nueva).
- **Actualizar**: `git pull && ./install.sh`.

### Modificarla

Es código abierto (MIT). Haz tu propio fork, cámbialo (con Claude Code, Codex o a mano) y vuelve a ejecutar `./install.sh`. Más detalles en [CONTRIBUTING.md](CONTRIBUTING.md).

## Instalar en Windows

Windows 10 u 11 (64 bits). Aquí sí hay instalador que descargar.

1. Ve a [Releases](https://github.com/daviidltp/freeflow/releases) y descarga `FreeFlow-Setup-<versión>.exe` de la última release cuyo nombre empiece por `windows-v`.
2. Ejecútalo. Windows avisará de que no está firmado: pulsa **Más información → Ejecutar de todas formas**.
3. Abre FreeFlow, pega tu API key de [Groq](https://console.groq.com/keys) y pulsa **Guardar y comprobar**.
4. Mantén `Ctrl + Win` para hablar, o pulsa `Ctrl + Win + Shift` para empezar y parar. No hay tecla `Fn` en Windows, y los atajos se cambian en **Atajos**.

Diferencias con el Mac, cómo compilarla tú mismo y más detalles: [windows/README.md](windows/README.md).

## Features

- **Custom shortcuts:** Customize both hold-to-talk and toggle dictation shortcuts. If your toggle shortcut extends your hold shortcut, you can start in hold mode and press the extra modifier keys to latch into tap mode without stopping the recording.
- **Context-aware cleanup:** FreeFlow can read nearby app context so names, terms, and phrases are spelled correctly when you dictate into email, terminals, docs, and other apps.
- **Original-field insertion (opt in):** Enable **Pegar donde empezaste** in Ajustes → Dictado to keep dictation tied to its starting field when switching windows. This is off by default and applies to new dictations; otherwise dictation pastes into the currently focused field. Changed or unavailable fields and unconfirmed writes leave the transcript available through Paste Again rather than risking a misplaced or duplicate paste. Paste fallback may briefly activate the original app before restoring your previous focus.
- **Custom vocabulary:** Add names, jargon, and project-specific words that FreeFlow should preserve during cleanup.
- **OpenAI-compatible providers:** Use Groq by default, or set another provider in Ajustes → Avanzado.

## Edit Mode

Edit Mode lets you highlight existing text and transform it with a spoken instruction, like "make this shorter" or "turn this into bullets." Enable it in settings, then use your normal dictation shortcut on selected text, or choose an extra modifier key in Ajustes → Atajos.

## Privacy

There is no FreeFlow server, so FreeFlow does not store or retain your data. The only information that leaves your computer are API calls to your configured transcription and LLM provider.

## Using a Local Model

FreeFlow can use OpenAI-compatible local or self-hosted providers instead of Groq. In Ajustes → Avanzado, choose **Otro** and enter the URL and model of your local LLM provider, such as Ollama, LM Studio, or another OpenAI-compatible server. If your transcription backend uses a different endpoint from your LLM backend, set it separately under **Voz en la nube**.

Local models are often slower than hosted providers, especially on cold start, long recordings, or busy hardware.

<details>
  <summary>Configure longer timeouts for local models</summary>

  FreeFlow keeps the default network timeout at 20 seconds, but you can extend it with macOS defaults:

```bash
defaults write com.zachlatta.freeflow transcription_timeout_seconds -float 120
defaults write com.zachlatta.freeflow post_processing_timeout_seconds -float 120
defaults write com.zachlatta.freeflow context_request_timeout_seconds -float 120
```

The timeout keys are:

- `transcription_timeout_seconds`: audio transcription requests
- `post_processing_timeout_seconds`: transcript cleanup and edit mode requests
- `context_request_timeout_seconds`: nearby app context requests

Only positive values are used. Remove a custom timeout to return to the 20-second default:

```bash
defaults delete com.zachlatta.freeflow transcription_timeout_seconds
defaults delete com.zachlatta.freeflow post_processing_timeout_seconds
defaults delete com.zachlatta.freeflow context_request_timeout_seconds
```

</details>

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to set up the project, build, test, and submit changes.

## License

Licensed under the MIT license.
