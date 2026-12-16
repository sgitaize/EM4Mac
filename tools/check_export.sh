#!/bin/sh
# tools/check_export.sh [<ordner>] - Prüfungen für das öffentliche EM4Mac-Repo (Standard: aktueller Ordner).
# Läuft lokal am Ende von tools/export_public.sh und in GitHub Actions (.github/workflows/build.yml, Linux und macOS):
#   1. keine Spiel-/Mod-Dateien (EXE/DLL/e4m/e4p/e4mod), kein gelifteter Code
#   2. Bundle-IDs nur de.sgitaize.em4mac* (die alte ID nur in den Dateien, die alte Apps erkennen)
#   3. Pflichtdateien LICENSE, README.md, .gitignore
#   4. Geheimnisse: gitleaks (GITLEAKS=<programm> oder im PATH), sonst Muster-Suche
# Exit 0 = alles grün.
set -eu
dst=${1:-.}
[ -d "$dst" ] || { echo "check_export: $dst fehlt" >&2; exit 1; }
fail=0

if find "$dst" -path "$dst/.git" -prune -o \( -iname '*.exe' -o -iname '*.dll' -o -iname '*.e4m' -o -iname '*.e4p' \
        -o -iname '*.e4mod' -o -name 'recomp_[0-9]*.c' -o -name 'recomp_funcs.h' \) -print | grep .; then
  echo "check_export: Spieldateien oder gelifteter Code gefunden (s. o.)" >&2; fail=1
fi

# Bundle-IDs (die erlaubte Alt-ID steht hier nur als Muster mit \. , damit diese Datei sich nicht selbst meldet)
old='de\.simon\.em4-recomp'
if grep -rnoE '(de|com|org|net|local)\.[a-z0-9-]+\.em4[a-z0-9.-]*' --exclude-dir=.git "$dst" \
     | grep -vE ':de\.sgitaize\.em4mac' \
     | grep -vE "^[^:]*/(launcher/OldApp\.swift|installer/setup/Support\.swift|tools/make_app\.sh|tools/test_setup_trash\.sh):[0-9]+:$old"; then
  echo "check_export: unerwartete Bundle-ID (s. o.)" >&2; fail=1
fi

for f in LICENSE README.md .gitignore; do [ -s "$dst/$f" ] || { echo "check_export: $f fehlt" >&2; fail=1; }; done

GL=${GITLEAKS:-$(command -v gitleaks 2>/dev/null || true)}
if [ -n "$GL" ]; then
  "$GL" dir --no-banner --redact "$dst" >&2 || { echo "check_export: gitleaks hat etwas gefunden" >&2; fail=1; }
else
  echo "check_export: Hinweis: gitleaks nicht installiert, Geheimnis-Suche nur per Muster" >&2
  if grep -rInE 'BEGIN [A-Z ]*PRIVATE KEY|gh[pousr]_[A-Za-z0-9]{30,}|AKIA[0-9A-Z]{16}|xox[bp]-[0-9A-Za-z-]{20,}' \
       --exclude-dir=.git "$dst"; then
    echo "check_export: mögliches Geheimnis gefunden (s. o.)" >&2; fail=1
  fi
fi

[ $fail = 0 ] && echo "check_export: grün ($dst)"
exit $fail
