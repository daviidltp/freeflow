# Arquitectura

FreeFlow es un dictado para la barra de menús de macOS. Usa `swiftc` directamente y Make. Cambiar a Swift Package Manager o Xcode requiere permiso expreso.

| Ruta | Responsabilidad |
| --- | --- |
| `Sources/App.swift`, `Sources/AppDelegate.swift` | Ciclo de vida |
| `Sources/AppState.swift` | Estado y coordinación del flujo |
| `Sources/AudioRecorder.swift` | Captura y conversión del audio |
| `Sources/TranscriptionService.swift`, `Sources/RealtimeTranscriptionService.swift` | Proveedores de transcripción |
| `Sources/PostProcessingService.swift` | Limpieza y modo de edición |
| `Sources/DictationReview.swift`, `Sources/LiveDictationReview.swift` | Repaso con IA del dictado local: cuándo hace falta y cómo se adelanta mientras hablas |
| `Sources/AppContextService.swift` | Contexto y capturas de la app activa |
| `Sources/ShortcutCore/` | Modelo de atajos, coincidencias y sesión |
| `Sources/PipelineHistoryStore.swift` | Historial local |
| `Sources/UpdateManager.swift` | Actualizador |
| `Sources/DictationModels.swift` | Qué modelos de voz y de limpieza se pueden elegir |
| `Sources/Dropdown.swift`, `Sources/DropdownCore.swift` | Desplegable propio de la app |
| `Sources/RecommendedSettings.swift` | Ajustes que llevan la etiqueta «Recomendado» |
| `Sources/SettingsView.swift`, `Sources/GeneralSettingsView.swift`, `Sources/SetupView.swift` | Interfaz SwiftUI |
| `Tests/` | Pruebas ejecutables sin dependencias |
