#!/bin/zsh
# Build the two whisper.cpp programs the helper carries inside its app: the server that keeps the speech model loaded
# between captions, and the command-line tool it falls back on. Self-contained: they link only against the system.
# Usage: build-whisper.zsh output-folder        Needs git, cmake and ninja (brew install cmake ninja).
set -euo pipefail
if (( $# != 1 )); then print -u2 'Usage: build-whisper.zsh output-folder'; exit 2; fi
output=${1:A}
# The version the caption measurements were made with. Change it only together with a new run of Tools/WavLab.swift.
tag='v1.9.6'
commit='96ec4d9'
work=$(/usr/bin/mktemp -d -t FCPAudioMasterWhisper)
trap '/bin/rm -rf -- "$work"' EXIT
/usr/bin/git clone -q --depth 1 --branch "$tag" https://github.com/ggml-org/whisper.cpp.git "$work/whisper.cpp"
got=$(/usr/bin/git -C "$work/whisper.cpp" rev-parse --short=7 HEAD)
[[ "$got" == "$commit" ]] || { print -u2 "whisper.cpp $tag is at $got, not $commit. Look at what changed before building it in."; exit 1; }
cmake -S "$work/whisper.cpp" -B "$work/out" -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
  -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_BUILD_SERVER=ON -DWHISPER_SDL2=OFF -DWHISPER_CURL=OFF \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_NATIVE=OFF -DGGML_BACKEND_DL=OFF -DGGML_CCACHE=OFF \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 > "$work/configure.log" 2>&1 || { /usr/bin/tail -20 "$work/configure.log" >&2; exit 1; }
cmake --build "$work/out" --target whisper-server whisper-cli > "$work/build.log" 2>&1 || { /usr/bin/tail -30 "$work/build.log" >&2; exit 1; }
/bin/mkdir -p "$output"
for tool in whisper-server whisper-cli; do
  /bin/cp "$work/out/bin/$tool" "$output/$tool"
  # Nothing but the system's own libraries: the app must run on a Mac with no Homebrew.
  if /usr/bin/otool -L "$output/$tool" | /usr/bin/tail -n +2 | /usr/bin/grep -vqE '^\s*(/System/Library/|/usr/lib/)'; then
    print -u2 "$tool links against something outside the system:"; /usr/bin/otool -L "$output/$tool" >&2; exit 1
  fi
  print "$tool  $(/usr/bin/shasum -a 256 "$output/$tool" | /usr/bin/cut -d' ' -f1)"
done
/bin/cp "$work/whisper.cpp/LICENSE" "$output/whisper.cpp-LICENSE.txt"
