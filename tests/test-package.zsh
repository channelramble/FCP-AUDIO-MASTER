#!/bin/zsh
# Usage: tests/test-package.zsh "/path/to/FCP Toolkit.app"
# Exercise both updater entry points on the supplied signed build, without installing it.
# Failures and collisions are simulated only in private copies under the temporary folder.
set -euo pipefail
if (( $# != 1 )); then print -u2 'Usage: test-package.zsh "FCP Toolkit.app"'; exit 2; fi
repo=${0:A:h:h}
built=${1:A}
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$repo/Helper/Info.plist")
tmp=$(/usr/bin/mktemp -d -t FCPToolkitPackageTests)
trap '/bin/rm -rf -- "$tmp"' EXIT
/bin/mkdir -p "$tmp/home"
export HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home"
out="$tmp/package folder"
first="$out/FCP-Toolkit-$version.zip"
second="$out/FCP-Audio-Master-$version.zip"
log="$tmp/output"
die() { print -ru2 -- "FAIL: $*"; [[ ! -f "$log" ]] || /bin/cat "$log" >&2; exit 1; }
absent() { [[ ! -e "$1" && ! -L "$1" ]] || die "Unexpected $1"; }
clean() {
  local -a stages
  stages=("$out"/.FCPToolkitRelease.*(N))
  (( ${#stages} == 0 )) || die "Temporary directory left in $out"
}

"$repo/Tools/make-release.zsh" "$out" "$built" > "$log" 2>&1 || die "Valid package failed"
clean
for archive in "$first" "$second"; do
  [[ -f "$archive" && ! -L "$archive" ]] || die "Missing $archive"
  /usr/bin/ditto -x -k "$archive" "$tmp/open"
  name="FCP Toolkit"
  if [[ $archive == "$second" ]]; then name="FCP Audio Master"; fi
  folder="$tmp/open/$name"
  [[ -x "$folder/Install.command" ]] || die "Missing installer"
  for item in AGENTS.md CLAUDE.md Tools/handoff.zsh; do absent "$folder/$item"; done
  app="$folder/Helper/$name.app"
  /usr/bin/codesign --verify --deep --strict "$app"
  for item in MacOS/{FCPToolkit,FCPAudioMaster} Helpers/{whisper-server,whisper-cli} Resources/whisper.cpp-LICENSE.txt; do
    /usr/bin/cmp "$app/Contents/$item" "$built/Contents/$item" || die "Changed $item"
  done
done
/bin/rm "$first" "$second"

# A small independent source tree lets us introduce broken inputs without editing the repo.
fixture="$tmp/fixture"
packer="$fixture/Tools/make-release.zsh"
/bin/mkdir -p "$fixture"/{Helper,Tools,Style}
/bin/cp "$repo/Tools/make-release.zsh" "$packer"
/bin/cp "$repo"/Helper/{Info.plist,install.zsh,get-model.zsh} "$fixture/Helper/"
/bin/cp "$repo/Install.command" "$fixture/"
/bin/cp "$repo/Style/build-title.zsh" "$fixture/Style/"
/usr/bin/git -C "$fixture" init -q
/usr/bin/git -C "$fixture" add Helper Tools Style Install.command
reject() { # <app> <expected diagnostic>
  if "$packer" "$out" "$1" > "$log" 2>&1; then die "Accepted bad input ($2)"; fi
  if [[ -n $2 ]]; then /usr/bin/grep -Fq -- "$2" "$log" || die "Expected $2"; fi
  clean
}
bad="$tmp/changed.app"
contents="$bad/Contents"
/usr/bin/ditto "$built" "$bad"
invalid() { reject "$bad" "$1"; absent "$first"; absent "$second"; }
for key in CFBundleShortVersionString CFBundleVersion CFBundleIdentifier CFBundleExecutable; do
  /usr/bin/plutil -replace "$key" -string invalid "$contents/Info.plist"
  invalid "Unexpected $key"
  /bin/cp "$built/Contents/Info.plist" "$contents/"
done
for tool in Helpers/whisper-cli Helpers/whisper-server MacOS/FCPAudioMaster; do
  /bin/chmod a-x "$contents/$tool"
  invalid "non-executable $tool"
  /bin/rm "$contents/$tool"
  invalid "non-executable $tool"
  /bin/cp -p "$built/Contents/$tool" "$contents/$tool"
done
license="$contents/Resources/whisper.cpp-LICENSE.txt"
/bin/rm "$license"
invalid "Missing or empty whisper.cpp-LICENSE.txt"
: > "$license"
invalid "Missing or empty whisper.cpp-LICENSE.txt"
print ' ' > "$license"
invalid "Missing or empty whisper.cpp-LICENSE.txt"
print 'Different contents' > "$license"
invalid "Invalid code signature" # A non-empty replacement still breaks the signature.

for file in "$first" "$second"; do
  print occupied > "$file"
  reject "$built" "Already there"
  [[ $(< "$file") == occupied ]] || die "Existing file changed"
  /bin/rm "$file"
  /bin/ln -s "$tmp/never-create" "$file"
  reject "$built" "Already there"
  [[ -L "$file" ]] || die "Link replaced"
  absent "$tmp/never-create"
  /bin/rm "$file"
  absent "$first"; absent "$second"
done

/bin/rmdir "$out"
/bin/ln -s "$tmp/never-create" "$out"
reject "$built" "Choose a folder"
absent "$tmp/never-create"
/bin/rm "$out"
/bin/chmod a-x "$fixture/Install.command"
reject "$built" "non-executable Install.command"
absent "$first"; absent "$second"
/bin/chmod +x "$fixture/Install.command"

# Arrange deterministic failures at the two late boundaries in our private copy.
# Damage only the old-name archive after compression. Nothing should have been published yet.
/usr/bin/awk '{ print } /ditto -c -k/ { print "  if [[ $2 == \"$former\" ]]; then print invalid > \"$zip\"; fi" }' \
  "$repo/Tools/make-release.zsh" > "$packer"
reject "$built" "Cannot list FCP-Audio-Master-"
absent "$first"; absent "$second"
# Another writer acquires the second name between the two no-clobber operations.
/usr/bin/awk '/^\/bin\/link .*second/ { print "print occupied > \"$second\"" } { print }' \
  "$repo/Tools/make-release.zsh" > "$packer"
reject "$built" ''
absent "$first"
[[ -f "$second" && $(< "$second") == occupied ]] || die "Late collision overwrote the other writer's file"
/bin/rm "$second"
/bin/cp "$repo/Tools/make-release.zsh" "$packer"

# Keep zipinfo writing well past an early match, to catch grep -q masking a link under pipefail.
/bin/ln -s Helper/Info.plist "$fixture/000-link"
/bin/mkdir "$fixture/other"
for i in {1..1400}; do : > "$fixture/other/extra-zip-listing-entry-$i"; done
/usr/bin/git -C "$fixture" add 000-link other
reject "$built" "contains a symbolic link"
absent "$first"; absent "$second"
print "PASS: both signed archives, required files, build identity, damaged archives, links, collisions and rollback"
