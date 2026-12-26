# Publicación

- `.github/workflows/check.yml` comprueba las PR.
- La versión de Mac se compila, firma y notariza en el Mac de David con `.github/scripts/build-release.sh <versión>` y se publica con `gh release create`. Las notas salen de [CHANGELOG.md](../CHANGELOG.md). Consulta la [skill de publicación](../.claude/skills/freeflow-release/SKILL.md) para preparar la versión.
- `.github/workflows/release.yml` es el del proyecto original y aquí no se ejecuta: faltan sus secretos de firma.
- El mantenimiento ordinario deja intactas las versiones, notas, firma, notarización y workflows de publicación. La autorización para fusionar y publicar está en [CODE_GUIDELINES.md](CODE_GUIDELINES.md).
