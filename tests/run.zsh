#!/bin/zsh -f
# Builds the checks that need neither Final Cut Pro nor the internet, runs them side by side and prints how each went.
#
#   tests/run.zsh                 everything below except notice, in about a minute
#   tests/run.zsh plan reading    only these
#
#   caption     the captions' text, their timing and Final Cut's clipboard data
#   listening   Whisper beside Apple's recognizer, long clips, time limits, the clipboard (stand-ins, no speech model needed)
#   captioning  whole captions against a stand-in for Final Cut Pro: where they land, and an editor who goes on working
#   service     starting a caption, waiting for it and giving up on it
#   balance     levels, plans, reports, volume lines
#   plan        what a balance decides for each kind of clip
#   reading     sound files and timelines of every shape, read for real
#   run         whole balances, echo runs and Undo against a stand-in for Final Cut Pro
#   driver      what really drives Final Cut Pro, against a stand-in for its window: the keyboard and the zoom
#   updater     version numbers, the release feed, what an archive may hold, and what was kept under the helper's former name
#   window      commands that arrive while a window of the helper is open (nothing is shown)
#   phrases     Edit Tech and Edit Vlog: the sound as numbered phrases, what was heard, the windows for Whisper
#   cut         the same: what is read from the timeline, pieces, captions, the project file for Final Cut
#   judge       the same: the question, the answer and the rules on this Mac, the window and the report
#   lines       the same: captions on quiet lines, and the rules that decide on this Mac
#   review      the same: takes of one line, and what the editor changes before the project is made
#   look        the same: the window for that, its keys, and the film it plays (nothing is shown)
#   edit        the same: whole edits, their way into Final Cut Pro, and other commands meanwhile, against stand-ins for Final
#               Cut Pro, Claude and Codex
#   notice      the message on the screen. It shows one for a few seconds, so it only runs when asked for
#   model       model install and recovery with a tiny local download stand-in
#   style       title transformation and reinstall with synthetic XML, without Apple files
#   app         the whole helper compiles
#
# Also test the signed app with tests/test-package.zsh and tests/test-installer.zsh, and the actual
# factory title with tests/test_style.py before release.
cd "${0:A:h}/.." || exit 1
S=Helper/Sources
O=$(mktemp -d /tmp/fcp-toolkit-tests.XXXXXX) || exit 1
trap 'rm -rf "$O"' EXIT

caption=($S/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,CaptionReview,Captions}.swift)
common=($S/{Toolkit,CaptionLog,Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,CaptionReview,Captions,MixTimeline,SoundReader,MixLevels,MixPlan,MixReport,MixUndo,MixCurve,MixRides,MixLoudness,MixEcho,MixWorkflow,EchoWorkflow,Speech,SecondOpinion,LevelsDialog,CaptionStyleDialog}.swift)
# The run checks bring a stand-in for these three.
mix=($common $S/{FinalCut,MixDriver,Clipboard}.swift)
# Everything but the part that starts the helper, for the checks of the edits.
whole=(${${(@)$(print -l $S/*.swift)}:#*/Main.swift})
# That part, for the checks that give commands. They start by themselves.
sed 's/^@main struct/struct/' $S/Main.swift > "$O/App.swift"

# A caption works through the clipboard, and its checks have one of their own. They bring a stand-in for Final Cut and for what listens, and
# take from those files only what is not one.
caption_run() {
  sed 's/NSPasteboard\.general/Board.general/g' $S/Workflow.swift > "$O/CaptionWorkflow.swift"
  sed 's/NSPasteboard = \.general/NSPasteboard = Board.general/; s/ClipboardLoan(\.general)/ClipboardLoan(Board.general)/' $S/Clipboard.swift > "$O/CaptionClipboard.swift"
  {
    print "import Foundation"
    sed -n '/^struct TimelineItem/,/^}/p' $S/FinalCut.swift
    sed -n '/^struct CaptionLimit/,/^}/p' $S/SecondOpinion.swift
    print "enum MixDriver {"
    sed -n '/ static func frame(of timecode: String, rate: Int)/,/^    }/p' $S/MixDriver.swift
    print "}"
  } > "$O/CaptionParts.swift"
  # Never the Mac's own clipboard.
  grep -qE '[^d]\.general' "$O"/Caption{Workflow,Clipboard}.swift && { print "captioning: DOES NOT COMPILE"; print "  a file still names the Mac's clipboard"; : > "$O/captioning.failed"; return }
  # The title comes from the helper's own folder, which here is the program's.
  cp Helper/Resources/ConnectedTitle.plist "$O/"
  check captioning "" $caption "$O"/Caption{Workflow,Clipboard,Parts}.swift tests/{ClipFixture,CaptionRunTests}.swift
}

# The other runs bring a driver of their own. Here it is the real one, with a stand-in for the window it works on.
driver_run() {
  sed 's/NSPasteboard\.general/Board.general/g' $S/MixDriver.swift > "$O/Driver.swift"
  # Never the Mac's own clipboard.
  grep -qE '[^d]\.general' "$O/Driver.swift" && { print "driver: DOES NOT COMPILE"; print "  a file still names the Mac's clipboard"; : > "$O/driver.failed"; return }
  check driver "" $caption $S/{MixCurve,FinalCut}.swift "$O/Driver.swift" tests/DriverTests.swift
}

# check <name> <argument for the program or ""> <compiler arguments>
check() {
  local name=$1 argument=$2; shift 2
  if ! swiftc -parse-as-library "$@" -o "$O/$name" > "$O/$name.build" 2>&1; then
    print "$name: DOES NOT COMPILE"; grep "error:" "$O/$name.build" | head -5; : > "$O/$name.failed"; return
  fi
  mkdir -p "$O/$name.home"
  if HOME="$O/$name.home" CFFIXED_USER_HOME="$O/$name.home" "$O/$name" ${argument:+"$argument"} > "$O/$name.log" 2>&1; then
    # A program can come to its end in the middle of its checks with nothing wrong by its status. Each of them says so when it is done.
    local last=$(tail -1 "$O/$name.log")
    if [[ $last == *passed* ]]; then print "$name: $last"
    else print "$name: FAILED"; print "  It ended before all of its checks were done. The last it said: $last"; : > "$O/$name.failed"; fi
  else
    local code=$?
    print "$name: FAILED"; grep -E "FAILED|failed|rror" "$O/$name.log" | head -20; : > "$O/$name.failed"
    # The system's sound decoder now and then ends the program (AGENTS.md). That says nothing about the change at hand.
    (( code > 128 )) && print "  It crashed. If the report in ~/Library/Logs/DiagnosticReports says “queue already owned by current thread”, run it again."
  fi
}

offline() {
  local group=$1
  shift
  if "$@" > "$O/$group.log" 2>&1; then
    print "$group: passed"
  else
    print "$group: FAILED"
    tail -20 "$O/$group.log"
    : > "$O/$group.failed"
  fi
}

known=(style model caption captioning listening service balance plan reading run driver updater window phrases cut judge lines review look edit notice app)
wanted=("$@"); (( $# )) || wanted=(${known:#notice})
for name in $wanted; do
  (( ${known[(Ie)$name]} )) || { print -u2 "There is no check called $name. There are: $known"; exit 2; }
done
for name in $wanted; do
  case $name in
    style)     offline style python3 tests/test_style.py tests/fixtures/subtitle.xml & ;;
    model)     offline model zsh -f tests/test-model.zsh & ;;
    caption)   check caption Helper/Resources/ConnectedTitle.plist $caption tests/{ClipFixture,CaptionTests}.swift & ;;
    captioning) caption_run & ;;
    listening) check listening "" $caption $S/{Toolkit,CaptionLog,SoundReader,Speech,SecondOpinion,Clipboard}.swift tests/ListeningTests.swift & ;;
    service)   check service "" -swift-version 5 ${whole:#*/(Notice|Workflow).swift} "$O/App.swift" tests/CaptionServiceTests.swift & ;;
    balance)   check balance "" $mix tests/{ClipFixture,MixTests}.swift & ;;
    plan)      check plan "" $mix tests/PlanTests.swift & ;;
    reading)   check reading "" $mix tests/{ClipFixture,ReadingTests}.swift & ;;
    run)       check run "" -O $common tests/{ClipFixture,StandIn,RunTests}.swift & ;;
    driver)    driver_run & ;;
    updater)   check updater "" $S/{Updater,CaptionLog,Toolkit}.swift tests/UpdaterTests.swift & ;;
    window)    check window "" $S/LevelsDialog.swift tests/WindowTests.swift & ;;
    phrases)   check phrases "" -swift-version 5 $whole tests/EditListenTests.swift & ;;
    cut)       check cut "" -swift-version 5 $whole tests/{ClipFixture,EditProjectTests}.swift & ;;
    judge)     check judge "" -swift-version 5 $whole tests/EditJudgeTests.swift & ;;
    lines)     check lines Helper/Resources/edit-model.json -swift-version 5 $whole tests/EditCaptionTests.swift & ;;
    review)    check review "" -swift-version 5 $whole tests/EditReviewTests.swift & ;;
    look)      check look "" -swift-version 5 $whole tests/ReviewWindowTests.swift & ;;
    edit)      check edit "" -swift-version 5 ${whole:#*/(Notice|Workflow|FinalCut|MixDriver|Clipboard).swift} "$O/App.swift" tests/{ClipFixture,StandIn,EditFlowTests}.swift & ;;
    notice)    check notice "" $S/Notice.swift tests/NoticeTests.swift & ;;
    app)       if swiftc -typecheck -parse-as-library -swift-version 5 $S/*.swift > "$O/app.build" 2>&1; then print "app: compiles"
               else print "app: DOES NOT COMPILE"; grep "error:" "$O/app.build" | head -5; : > "$O/app.failed"; fi & ;;
  esac
done
wait
failed=("$O"/*.failed(N))
(( $#failed == 0 )) && print "All checks passed." || { print "$#failed of $#wanted failed."; exit 1; }
