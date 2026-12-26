#!/bin/zsh -f
# Exercise the actual model installer on a tiny fixture. No live settings, network, or developer certificate.
set -euo pipefail
root=$(/usr/bin/mktemp -d -t FCPToolkitModelTests)
trap '/bin/chmod -R u+w "$root" 2>/dev/null; /bin/rm -rf -- "$root"' EXIT
script=${0:A:h:h}/Helper/get-model.zsh
name=ggml-large-v3-q5_0.bin
key=$(print -n 'right' | /usr/bin/shasum -a 256 | /usr/bin/cut -d' ' -f1)
/usr/bin/sed -E "s/^size=.*/size=5/; s/^sha=.*/sha='$key'/; s@/usr/bin/curl @\"$root/fetch\" @g; s@/bin/df @\"$root/space\" @g" "$script" > "$root/model.zsh"
if /usr/bin/grep -q '/usr/bin/curl' "$root/model.zsh"; then print -u2 'The download stand-in is missing.'; exit 2; fi
cat > "$root/fetch" <<'STUB'
#!/bin/zsh -f
print "$*" >> "$HOME/requests"
i=${@[(I)--output]}
out=${@[i+1]}
case "${reply:-}" in
  refused) exit 22 ;;
  broken) print -n wrong > "$out"; exit 0 ;;
  partial) print -n ri > "$out"; exit 18 ;;
  nosupport) if [[ "$*" == *--continue-at* ]]; then exit 33; fi ;;
  carry) [[ "$*" == *--continue-at* && "$(< "$out")" == ri ]] || exit 22 ;;
esac
print -n right > "$out"
STUB
print '#!/bin/zsh -f\nprint "device size used free\\nnone 0 0 ${available:-3000000}"' > "$root/space"
/bin/chmod +x "$root"/{fetch,space}
unset FCP_TOOLKIT_NO_MODEL FCP_AUDIO_MASTER_NO_MODEL
failures=0
fail() { print "FAILED: $1"; (( failures += 1 )); }
run() {
  HOME="$root/$1" reply="${2:-ok}" available="${3:-3000000}" /bin/zsh -f "$root/model.zsh" > "$root/$1/log" 2>&1
}
for case in new carry nosupport wrong complete damaged offline blocked other duplicate repair full linked denied skip; do
  d="$root/$case"; support="$d/Library/Application Support"; folder="$support/FCP Toolkit/models"
  model="$folder/$name"; before="$support/FCP Audio Master"
  /bin/mkdir -p "$folder"
  case "$case" in
    new)
      run $case
      [[ -f "$model" && "$(< "$model")" == right ]] || fail 'a fresh install'
      /bin/rm -f "$d/requests"
      run $case
      [[ ! -e "$d/requests" ]] || fail 'a good installed model is used again' ;;
    carry|nosupport)
      run $case partial
      [[ ! -e "$model" && "$(< "$model.part")" == ri ]] || fail 'an interrupted download is kept'
      run $case "$case"
      [[ -f "$model" && "$(< "$model")" == right ]] || fail 'resume, or retry when partial transfers are refused' ;;
    wrong)
      print -n keep > "$model.part.bad"
      run $case broken
      [[ ! -e "$model" && ! -e "$model.part" && -f "$model.part.bad" && "$(< "$model.part.bad")" == keep ]] || fail 'a bad download only discards the failed part'
      print -n wrong > "$model"
      run $case
      [[ "$(< "$model")" == right ]] || fail 'a damaged installed model the right size is repaired' ;;
    complete)
      print -n right > "$model.part"
      run $case refused 1
      [[ ! -e "$d/requests" && -f "$model" && "$(< "$model")" == right ]] || fail 'a completed download can finish installing offline' ;;
    damaged)
      print -n unfinished > "$model.part"
      run $case
      [[ ! -e "$model.part" && -f "$model" && "$(< "$model")" == right ]] || fail 'an oversized part starts again' ;;
    linked)
      /bin/ln -s 'FCP Toolkit' "$before"
      run $case
      [[ -f "$before/models/$name" && "$before/models/$name" -ef "$model" ]] || fail 'the former name after migration leads to the new model' ;;
    denied)
      /bin/chmod 555 "$folder"
      run $case
      /bin/chmod 755 "$folder"
      [[ ! -e "$d/requests" && ! -e "$model" ]] || fail 'a read-only location does not start a large download' ;;
    skip)
      FCP_AUDIO_MASTER_NO_MODEL=1 run $case
      [[ ! -e "$d/requests" ]] || fail 'the original skip setting is honoured' ;;
    offline)
      /bin/ln -s "$d/absent/drive" "$before"
      run $case
      [[ ! -e "$d/requests" && ! -e "$model" ]] || fail 'a disconnected model folder does not trigger a second download' ;;
    blocked)
      /bin/mkdir "$model"
      run $case
      [[ ! -e "$d/requests" && ! -e "$model/$name.part" ]] || fail 'a directory in the way never receives a partial model'
      ! /usr/bin/grep -q 'model is in place' "$d/log" || fail 'a failed move must not claim success' ;;
    other)
      /bin/mkdir -p "$before/models"
      run $case
      [[ -e "$before/models/$name" && ! -e "$model" ]] || fail 'an old folder before the first launch is still used' ;;
    duplicate)
      /bin/mkdir -p "$before/models"
      print -n right > "$model"
      run $case
      [[ ! -e "$d/requests" && "$before/models/$name" -ef "$model" ]] || fail 'two existing support folders need just one copy of the model' ;;
    repair)
      /bin/mkdir -p "$before/models"
      print -n wrong > "$before/models/$name"
      print -n right > "$model"
      run $case refused 1
      [[ ! -e "$d/requests" && "$before/models/$name" -ef "$model" && "$(< "$model")" == right ]] ||
        fail 'a verified second model repairs a damaged one offline even with no room to download' ;;
    full)
      run $case ok 1
      [[ ! -e "$d/requests" ]] || fail 'the free space check runs before the download' ;;
  esac
done
if (( failures )); then print "$failures model installer checks failed."; exit 1; fi
print 'All model installer checks passed.'
