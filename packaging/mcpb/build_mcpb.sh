#!/usr/bin/env bash
# Builds a self-contained autocad-mcp .mcpb for Windows x64.
#
# The bundle ships an embeddable CPython for Windows plus every dependency
# (win_amd64 wheels resolved from uv.lock), so the target machine needs
# neither Python nor uv nor network access.
#
# Requirements on the build machine (Linux/macOS/WSL): uv, curl, unzip, npx.
# Usage: packaging/mcpb/build_mcpb.sh            -> dist/autocad-mcp-<version>-win_amd64.mcpb
set -euo pipefail

PY_VERSION="${PY_VERSION:-3.12.10}"
PY_TAG="$(echo "$PY_VERSION" | awk -F. '{print $1$2}')"          # 312
PY_MINOR="$(echo "$PY_VERSION" | awk -F. '{print $1"."$2}')"     # 3.12

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="$ROOT/build/mcpb"
STAGE="$BUILD/stage"
CACHE="$BUILD/cache"
VERSION="$(grep -m1 '^version' "$ROOT/pyproject.toml" | sed -E 's/.*"(.*)".*/\1/')"
OUT="$ROOT/dist/autocad-mcp-${VERSION}-win_amd64.mcpb"

echo ">> autocad-mcp $VERSION  |  Python $PY_VERSION embeddable (win_amd64)"
rm -rf "$STAGE"
mkdir -p "$STAGE/python" "$STAGE/server" "$CACHE" "$ROOT/dist"

# 1. Embeddable Python for Windows
EMBED_ZIP="$CACHE/python-${PY_VERSION}-embed-amd64.zip"
if [ ! -f "$EMBED_ZIP" ]; then
  curl -fL --retry 3 -o "$EMBED_ZIP" \
    "https://www.python.org/ftp/python/${PY_VERSION}/python-${PY_VERSION}-embed-amd64.zip"
fi
unzip -q "$EMBED_ZIP" -d "$STAGE/python"

# The ._pth file fixes sys.path (and ignores PYTHONPATH etc.).
# 'import site' makes Python process the .pth files in Lib\site-packages,
# which pywin32 needs (win32, win32\lib, Pythonwin + DLL bootstrap).
cat > "$STAGE/python/python${PY_TAG}._pth" <<EOF
python${PY_TAG}.zip
.
Lib\\site-packages
..\\server\\src
import site
EOF
# CRLF for Windows tooling friendliness
sed -i 's/$/\r/' "$STAGE/python/python${PY_TAG}._pth"

# 2. Dependencies: locked versions, Windows wheels only
REQ="$BUILD/requirements-win.txt"
(cd "$ROOT" && uv export --frozen --no-dev --no-emit-project --no-hashes \
    --format requirements-txt -o "$REQ" >/dev/null)
uv pip install \
  --target "$STAGE/python/Lib/site-packages" \
  --python-platform x86_64-pc-windows-msvc \
  --python-version "$PY_MINOR" \
  --only-binary :all: \
  --no-deps \
  -r "$REQ"

# Strip things that are never needed at runtime
SP="$STAGE/python/Lib/site-packages"
find "$SP" -type d -name "__pycache__" -prune -exec rm -rf {} +
find "$SP" -type d \( -name tests -o -name test \) -path "*/numpy/*" -prune -exec rm -rf {} +
rm -rf "$SP/bin" "$SP/Scripts" 2>/dev/null || true

# 3. Server sources. Kept as a source tree (not installed) because
#    config.py resolves lisp-code/ and config/ relative to src/.
mkdir -p "$STAGE/server/src"
cp -r "$ROOT/src/autocad_mcp" "$STAGE/server/src/"
cp -r "$ROOT/lisp-code" "$ROOT/lisps" "$ROOT/config" "$STAGE/server/"
find "$STAGE/server" -type d -name "__pycache__" -prune -exec rm -rf {} +
cp "$ROOT/LICENSE" "$ROOT/NOTICE" "$STAGE/"
cp "$HERE/LEEME.txt" "$STAGE/" 2>/dev/null || true

# 4. Manifest
sed "s/__VERSION__/${VERSION}/" "$HERE/manifest.json" > "$STAGE/manifest.json"

# 5. Pre-compile bytecode with a matching CPython if available (faster first start)
if PYC="$(uv python find "$PY_MINOR" 2>/dev/null)"; then
  "$PYC" -m compileall -q -j0 --invalidation-mode unchecked-hash \
    "$SP" "$STAGE/server/src" >/dev/null 2>&1 || echo "   (compileall: some files skipped)"
fi

# 6. Validate + pack
npx -y @anthropic-ai/mcpb validate "$STAGE/manifest.json"
rm -f "$OUT"
npx -y @anthropic-ai/mcpb pack "$STAGE" "$OUT"
echo ">> $OUT"
