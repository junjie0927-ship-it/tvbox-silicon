#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
# Upstream otherwise overwrites CMAKE_OSX_ARCHITECTURES with x86_64 + arm64,
# including device SDKs where x86_64 is not a supported architecture.
export ARCHFLAGS="-arch arm64"
WORK="$ROOT/build/apple-runtime"
SOURCE="$WORK/unicorn-tci"
REVISION=e3f075a62742913bb734a55a474aec65c9e5745e
mkdir -p "$WORK"
if [ ! -d "$SOURCE/.git" ]; then
  git clone https://github.com/1rhino2/unicorn-tci.git "$SOURCE"
fi
if [ "$(git -C "$SOURCE" rev-parse HEAD)" != "$REVISION" ]; then
  git -C "$SOURCE" fetch origin "$REVISION"
  git -C "$SOURCE" checkout --detach "$REVISION"
fi
PATCH="$ROOT/Runtime/AppleRuntime/patches/unicorn-apple.patch"
if git -C "$SOURCE" apply --check "$PATCH" 2>/dev/null; then
  git -C "$SOURCE" apply "$PATCH"
else
  git -C "$SOURCE" apply --reverse --check "$PATCH"
fi
SOURCE="$SOURCE/unicorn-engine-sys-tci"
TARGET="${1:-macos}"
FLAGS=(-DUNICORN_INTERPRETER=ON -DUNICORN_ARCH=aarch64 -DUNICORN_BUILD_TESTS=OFF -DCMAKE_BUILD_TYPE=Release)
case "$TARGET" in
  macos) ;;
  ios) FLAGS+=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos '-DCMAKE_C_FLAGS=-target arm64-apple-ios17.0') ;;
  ios-simulator) FLAGS+=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphonesimulator '-DCMAKE_C_FLAGS=-target arm64-apple-ios17.0-simulator') ;;
  tvos) FLAGS+=(-DCMAKE_SYSTEM_NAME=tvOS -DCMAKE_OSX_SYSROOT=appletvos '-DCMAKE_C_FLAGS=-target arm64-apple-tvos17.0') ;;
  tvos-simulator) FLAGS+=(-DCMAKE_SYSTEM_NAME=tvOS -DCMAKE_OSX_SYSROOT=appletvsimulator '-DCMAKE_C_FLAGS=-target arm64-apple-tvos17.0-simulator') ;;
  *) echo "Usage: $0 [macos|ios|ios-simulator|tvos|tvos-simulator]" >&2; exit 2 ;;
esac
if [ "$TARGET" != macos ]; then FLAGS+=(-DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0); fi
OUTPUT="$WORK/unicorn-tci-$TARGET"
# On an Intel (x86_64) Mac the vendored QEMU configure probes the host compiler,
# decides the host is x86_64 and injects "-arch x86_64" into QEMU_CFLAGS/QEMU_LDFLAGS.
# That conflicts with the iOS cross flags above ("-target arm64-apple-ios17.0"), so
# its compiler probe cannot link. Wrap the system compiler and drop the host-only
# x86_64 arch pair; all other flags pass through unchanged.
CCWRAP="$WORK/toolchain-unicorn/cc"
mkdir -p "$(dirname "$CCWRAP")"
cat > "$CCWRAP" <<'EOS'
#!/bin/bash
args=(); skip_arch=0
for a in "$@"; do
  if [ "$skip_arch" = 1 ]; then
    skip_arch=0
    if [ "$a" != "x86_64" ]; then args+=("-arch" "$a"); fi
    continue
  fi
  if [ "$a" = "-arch" ]; then skip_arch=1; else args+=("$a"); fi
done
exec /usr/bin/cc "${args[@]}"
EOS
chmod +x "$CCWRAP"
FLAGS+=("-DCMAKE_C_COMPILER=$CCWRAP")
if ! cmake -S "$SOURCE" -B "$OUTPUT" "${FLAGS[@]}"; then
  echo "===== unicorn configure diagnostics ====="
  tail -n 100 "$OUTPUT/config.log" 2>/dev/null || true
  exit 1
fi
cmake --build "$OUTPUT" -j "${JOBS:-4}"
# Fail closed if a cached configuration accidentally chose the JIT backend.
grep -q '^UNICORN_INTERPRETER:BOOL=ON$' "$OUTPUT/CMakeCache.txt"
if [ "$TARGET" = macos ]; then
  clang -I "$SOURCE/include" Tests/Native/Arm64InterpreterProbe.c "$OUTPUT/libunicorn.a" -lpthread -lm -o "$OUTPUT/arm64-probe"
  "$OUTPUT/arm64-probe"
fi
echo "Interpreter-only ARM64 archive: $OUTPUT/libunicorn.a"
