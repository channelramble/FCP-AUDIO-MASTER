#!/bin/zsh -f
# Builds the checks that need neither Final Cut Pro nor the internet, runs them side by side and prints how each went.
#
#   tests/run.zsh                 everything below except notice, in about a minute
#   tests/run.zsh plan reading    only these
#
#   caption     the captions' text, their timing and Final Cut's clipboard data
#   listening   Whisper beside Apple's recognizer, long clips, time limits, the clipboard (stand-ins, no speech model needed)
#   service     starting a caption, waiting for it and giving up on it
#   balance     levels, plans, reports, volume lines
#   plan        what a balance decides for each kind of clip
#   reading     sound files and timelines of every shape, read for real
#   run         whole balances, echo runs and Undo against a stand-in for Final Cut Pro
#   updater     version numbers, the release feed, what an archive may hold
#   window      commands that arrive while a window of the helper is open (nothing is shown)
#   notice      the message on the screen. It shows one for a few seconds, so it only runs when asked for
#   app         the whole helper compiles
#
# The installer has a test of its own, tests/test-installer.zsh, and the caption title has tests/test_style.py.
cd "${0:A:h}/.." || exit 1
S=Helper/Sources
O=$(mktemp -d /tmp/fcp-audio-master-tests.XXXXXX) || exit 1
trap 'rm -rf "$O"' EXIT

caption=($S/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions}.swift)
common=($S/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,MixTimeline,MixLevels,MixPlan,MixReport,MixUndo,MixCurve,MixRides,MixLoudness,MixEcho,MixWorkflow,EchoWorkflow,Speech,SecondOpinion,LevelsDialog,CaptionStyleDialog}.swift)
# The run checks bring a stand-in for these three.
mix=($common $S/{FinalCut,MixDriver,Clipboard}.swift)

# check <name> <argument for the program or ""> <compiler arguments>
check() {
  local name=$1 argument=$2; shift 2
  if ! swiftc -parse-as-library "$@" -o "$O/$name" > "$O/$name.build" 2>&1; then
    print "$name: DOES NOT COMPILE"; grep "error:" "$O/$name.build" | head -5; : > "$O/$name.failed"; return
  fi
  mkdir -p "$O/$name.home"
  if HOME="$O/$name.home" CFFIXED_USER_HOME="$O/$name.home" "$O/$name" ${argument:+"$argument"} > "$O/$name.log" 2>&1; then
    print "$name: $(tail -1 "$O/$name.log")"
  else
    print "$name: FAILED"; grep -E "FAILED|failed|rror" "$O/$name.log" | head -20; : > "$O/$name.failed"
  fi
}

known=(caption listening service balance plan reading run updater window notice app)
wanted=("$@"); (( $# )) || wanted=(${known:#notice})
for name in $wanted; do
  (( ${known[(Ie)$name]} )) || { print -u2 "There is no check called $name. There are: $known"; exit 2; }
done
for name in $wanted; do
  case $name in
    caption)   check caption Helper/Resources/ConnectedTitle.plist $caption tests/{ClipFixture,CaptionTests}.swift & ;;
    listening) check listening "" $caption $S/{Speech,SecondOpinion,Clipboard}.swift tests/ListeningTests.swift & ;;
    service)   sed 's/^@main struct/struct/' $S/Main.swift > "$O/App.swift"
               check service "" -swift-version 5 ${${(@)$(print -l $S/*.swift)}:#*/(Main|Notice|Workflow).swift} "$O/App.swift" tests/CaptionServiceTests.swift & ;;
    balance)   check balance "" $mix tests/{ClipFixture,MixTests}.swift & ;;
    plan)      check plan "" $mix tests/PlanTests.swift & ;;
    reading)   check reading "" $mix tests/{ClipFixture,ReadingTests}.swift & ;;
    run)       check run "" -O $common tests/{ClipFixture,StandIn,RunTests}.swift & ;;
    updater)   check updater "" $S/{Updater,CaptionLog}.swift tests/UpdaterTests.swift & ;;
    window)    check window "" $S/LevelsDialog.swift tests/WindowTests.swift & ;;
    notice)    check notice "" $S/Notice.swift tests/NoticeTests.swift & ;;
    app)       if swiftc -typecheck -parse-as-library -swift-version 5 $S/*.swift > "$O/app.build" 2>&1; then print "app: compiles"
               else print "app: DOES NOT COMPILE"; grep "error:" "$O/app.build" | head -5; : > "$O/app.failed"; fi & ;;
  esac
done
wait
failed=("$O"/*.failed(N))
(( $#failed == 0 )) && print "All checks passed." || { print "$#failed of $#wanted failed."; exit 1; }
