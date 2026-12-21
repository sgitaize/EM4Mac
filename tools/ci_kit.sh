#!/bin/sh
# tools/ci_kit.sh [--version <X.Y.Z>] - Kit, Kit-Update-Paket und (unsigniertes) Installer-Paket aus einem frischen Klon bauen,
# ohne Spiel. Das ist der Bau-Job von .github/workflows/build.yml; lokal genauso aufrufbar (Apple Silicon, macOS 14+).
# Schritte: pcrecomp holen (fester Stand + patches/pcrecomp-em4.patch) → .venv (capstone, pefile, fest) →
# tools/build_deps.sh → tools/make_kit.sh → tools/make_kit_update.sh → EM4_VERSION=$ver tools/make_installer.sh --skip-kit.
# Ergebnis in build/release/: EM4Mac-Kit-<v>.zip (+ .json), EM4Mac-Installer.pkg.
# Umgebung: PYTHON (Standard python3.12), DEPS_TOOLS (cmake/ninja von woanders, s. build_deps.sh).
set -eu
cd "$(dirname "$0")/.."
ver=${EM4_VERSION:-1.3.1}
[ "${1:-}" = --version ] && ver=${2:?--version X.Y.Z}
PCRECOMP_URL=https://github.com/sp00nznet/pcrecomp
PCRECOMP_REV=ef3f0da
PY=${PYTHON:-python3.12}
t0=$(date +%s)
step() { echo "== [$(( $(date +%s) - t0 )) s] $*"; }

[ "$(uname -m)" = arm64 ] || { echo "ci_kit: nur Apple Silicon (arm64)" >&2; exit 1; }

step "pcrecomp $PCRECOMP_REV + Patch"
if [ ! -d vendor/pcrecomp/.git ]; then
    git clone -q "$PCRECOMP_URL" vendor/pcrecomp
    git -C vendor/pcrecomp checkout -q "$PCRECOMP_REV"
    git -C vendor/pcrecomp apply ../../patches/pcrecomp-em4.patch
else
    echo "vendor/pcrecomp vorhanden – unverändert benutzt"
fi

step "Python-Umgebung ($PY)"
if [ ! -x .venv/bin/python ]; then
    "$PY" -m venv .venv
    .venv/bin/pip install -q --disable-pip-version-check capstone==5.0.9 pefile==2024.8.26
fi
.venv/bin/python -c 'import capstone, pefile; print("capstone", capstone.__version__, "pefile", pefile.__version__)'

step "Bibliotheken (tools/build_deps.sh)"
tools/build_deps.sh

step "Kit (tools/make_kit.sh)"
EM4_VERSION=$ver tools/make_kit.sh build/kit

step "Kit-Update-Paket"
tools/make_kit_update.sh --no-kit --version "$ver" build/kit

step "Installer-Paket (unsigniert)"
EM4_VERSION=$ver tools/make_installer.sh --skip-kit

step "fertig"
ls -l build/release
