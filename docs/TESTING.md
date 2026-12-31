# Pruebas

Ejecuta `make check` y `git diff --check` antes de entregar cambios de código. Make comprueba tipos, ejecuta pruebas deterministas y valida plist, scripts y YAML. Solo requiere las herramientas de compilación del Mac.

Cuando importe verificar el ensamblado de la app, ejecuta `make ARCH="$(uname -m)" CODESIGN_IDENTITY=-`.

- Añade pruebas de regresión deterministas para los fallos reproducibles o documenta por qué no se puede. Usa datos sintéticos y dependencias locales o simuladas. Mantén audio, transcripciones, capturas, portapapeles, contexto de apps, credenciales y URLs privadas fuera de las pruebas y de los informes. Evita llamar a proveedores de IA reales.
- Micrófono, atajos globales, Accesibilidad, Grabación de pantalla, portapapeles, pegado, actualizador y app firmada requieren prueba manual documentada antes de fusionar. Si falta esa prueba, deja la PR en borrador con los pasos exactos y el resultado esperado.
- Pide autorización antes de abrir un diálogo de permisos o cambiar permisos del sistema. Indica qué comprobación se ejecutó y qué queda pendiente.

### Cancelación en la isla de macOS

Con texto ficticio, comprueba los cuatro anclajes en Ajustes. En cada uno, empieza en manos libres y cancela con la cruz. La isla debe encogerse brevemente, expandirse en negro y revelar el aviso sin cambiar de pantalla. El aviso de 230 × 48 puntos conserva el margen de 10 puntos del lado elegido. Comprueba que la barra avanza hacia la derecha, se pausa sobre Deshacer y que puedes alcanzar la cruz exterior con el ratón, también en el anclaje derecho.

Repite con Escape. El aviso de 370 × 148 debe crecer hacia el interior desde el mismo borde. Comprueba que Recuperar muestra el progreso en la isla y copia el texto, y que Abrir historial lleva a Inicio. Inicia otro dictado antes de que caduque el aviso anterior y verifica que el temporizador antiguo no lo cierra.
