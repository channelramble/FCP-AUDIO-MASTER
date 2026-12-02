# Notes for agents

This file is the handoff. **Keep it current and push it with your work**, so another agent can pick up where you stop. Update "Where things stand" and "Next" whenever they change, and record what you learned the hard way.

## What this is

**FCP Audio Master**: a Final Cut Pro helper for one creator's workflow, run from Final Cut's Services menu:

- **Balance Project Audio**: levels a finished project. Speech to one level, music under it, Gain on quiet speech, a report with a review of the edit.
- **Undo Audio Balance**: puts every clip back.
- **Generate Quoted Captions** (⇧⌘J): transcribes the selected clip on device and pastes editable SF Outline titles with the words in straight quotes.

The project was called SF Outline Captions until 2.2.0, and the helper app SF Outline Quotes. Three old names are kept on purpose, do not rename them:

- The bundle identifier `com.channelramble.sf-outline-captions.quotes`. The Accessibility permission, the saved preferences and the ⇧⌘J shortcut are tied to it.
- The caption title "SF Outline" and its path under Motion Templates (`Outline Captions/SF Outline`). Existing projects reference it.
- `.sf-outline-installed-sha256`, the checksum file beside the installed title.

## Next (the user's open request)

1. ~~Rename everything to "FCP Audio Master" and rewrite the README.~~ Done in 2.2.0.
2. **Test and iterate further to improve the app and the balancing.** Ongoing. 2.3.0 was the first round.
3. Keep this file updated and synced as you go.

Ideas for improving the balancing, in rough order of value:

- Fix clips that have a quiet part and a loud part automatically. It works by hand: select the clip, Mark → Set Range Start, step with Mark → Next → Frame, Set Range End, then Modify → Adjust Volume (the probe's `rangevol` mode does this). The report already lists these clips (`spread` ≥ 8 dB). Undo would have to remove the keyframes this creates, and the balancer skips keyframed clips on later runs. Blading the clip at the pause and balancing the two halves as ordinary clips may be simpler, but it changes the user's edit, so ask first. The scratch projects have a clip made for this ("QA uneven").
- Find out how Final Cut plays a one-channel file in a stereo project: at full level on both sides, or 3 dB down. The meter assumes 3 dB down (a mono file reads at its own level, two matching channels read 3 dB above one). Exporting the scratch project and measuring "QA mono" against "QA dual" would settle it. If Final Cut plays mono at full level, mono files should read 3 dB higher.
- Let music come up in stretches with no speech. The user has twice said music was too loud, so ask before doing this.
- Languages other than English have not been tested (the Gain step uses speech recognition).

## How it works

`Helper/Sources`:

- `ClipArchive`, `Speech`, `Captions`, `TitleArchive`, `Workflow`: captions. Final Cut's clipboard format (`com.apple.flexo.proFFPasteboardUTI`) is a keyed archive. The helper reads the selected clip from it and writes titles back in the same format.
- `MixTimeline` reads the whole timeline from one Select All + Copy. `MixLevels` measures each clip's stretch of its media file. `MixPlan` decides a change per clip. `MixDriver` applies it through Final Cut's menus and inspector. `MixWorkflow` runs and undoes. `MixReport` writes the report.
- `MixUndo` keeps one undo record per project. Before 2.3.0 there was a single record, and balancing a second project destroyed the first project's undo.
- `BinaryPlist`, `KeyedArchive`: read and write keyed archives without the archived classes.

Levels the balancer aims for (`MixTargets`): speech louder moments at −15.5 dBFS, trimmed peak ≤ −3, no sample above −1, music at −39, adjusted −3 to +1.5 dB by how much of the track sits between 300 and 3400 Hz. These came from the user listening to an export and correcting it twice. Do not change them without a reason from the user.

How levels are measured (`MixLevels`), since 2.3.0:

- A stereo file is read as two channels. Loudness adds the two channels' power. Peaks come from the louder channel, which is what Final Cut's meters show.
- Before 2.3.0 the two channels were mixed into one first. The user's footage is all two matching channels, so every peak read 3 dB high and hot clips were clamped at full level. On the user's 934-clip project that held 71 speech clips 2 to 3 dB under the rest and reported 295 clips as distorted when 18 were. Loudness readings for that footage did not change, so the −15.5 target means what it did.
- `musicPresence` went from −4.8 to −4.5 with the new meter: the same "typical track" of the user's music, measured the new way. It was recalibrated so the approved music level stays put, not retuned.
- The meter reports clips with sound on one side only and clips whose channels are out of phase. The report lists them.
- A file with one channel, or more than two, is still mixed to one channel and measured at its own level.

## Hard-won facts about Final Cut

- It only lets another app select a clip, or read its timecode, while the clip is drawn in the timeline. Scroll (`AXHorizontalScrollBar`, 0 to 1) and zoom to reach clips. Clips a few pixels wide expose no timecode.
- Sound files are not cut on frame boundaries. A connected music clip can be drawn one frame from its computed start, so match with ±1 frame and fall back to the clip's end.
- A clip after a transition is drawn starting half the transition earlier.
- Searching the whole window by description takes about 28 seconds when the browser lists a large event. Skip `AXScrollArea` and `AXGrid`, or search inside a known container.
- The Audio inspector only exists while a clip is selected, and it is rebuilt on every selection change.
- The volume slider is not linear in decibels. To set an exact value, home in on what the `volume scrubber` field reports.
- The Gain effect's slider runs −96 to +24 dB: value = (dB + 96) / 120. Its thumbnail in the Effects browser has an accessibility action "Apply to Selected Clip".
- Loudness is stored as a `Compressor` in a clip's `intrinsicEffects`. It already adds gain. Measure raw audio only after switching it off, or the clip ends up far too loud.
- Final Cut's window must be on the active desktop. Behind other windows is fine. On another Space, accessibility reports no windows.
- A project opens without the mouse: File → Open Library, select the event row in the sidebar outline, set the browser's selected children to the project, then Clip → Open Clip. In the probe: `sidebar <event>`, `browseritem <project> select`, `menu Clip "Open Clip"`. `nav back` returns to the timeline that was open before.
- The copied timeline does not say what timecode the project starts at. That only comes from the timecodes of drawn clips (`MixDriver.calibrate`, or `peekOrigin` without scrolling).
- An FCPXML with `<import-options><option key="library location" value="file:///…/Name.fcpbundle"/>` imports into that library, creating it, with no dialog: `open -g -a "Final Cut Pro" file.fcpxml`. A project's `tcStart` and the `offset` of its spine clips are both in timeline time, so a project starting at one hour has its first clip at one hour.
- File → Close Library names the library of the open timeline, not the row selected in the sidebar, at least while Final Cut is in the background. Only ever choose it by its full title, such as `Close Library “Scratch”`, so it cannot close the user's library. The probe's `menu` mode matches the exact title. When it does not match, leave the scratch library open and tell the user.
- The timecode display under the viewer is not redrawn while Final Cut is in the background. It can show another project's time and format. Do not judge the playhead by it then.
- If the XML is invalid, Final Cut shows a modal "Import XML" alert that blocks the app until dismissed. The probe's `dialog` mode lists alerts and `dialog OK` presses a button. `adjust-loudness` is not allowed directly inside `asset-clip`.

## Testing rules

- **Never run a command that changes a timeline without checking the open project in the same step.** The user shares Final Cut and switches projects without warning. Use `--only-project "<name>"` on the helper and the `guardmenu` mode of `Tools/Probe.swift`. A test once started a balance on the user's original project because the check happened in an earlier step.
- Never chain a modifying step and an Undo in one unattended script.
- Use a scratch library for anything that modifies. Rehearse on real projects with `--balance-plan <dir>` or `--rehearse <dir>`, which change nothing.
- `Tools/qa/make-media.sh` and `Tools/qa/make-fcpxml.py` build the scratch library: two projects (29.97 drop-frame and 23.976, both starting at 01:00:00:00) with a voice in every channel layout, a quiet, loud and uneven clip, noise and music. A full run on one takes about 30 seconds.
- To work on the meter or the planner, do not touch Final Cut at all. Save a timeline once (`--balance-plan <dir>` writes `timeline.archive`, or the probe's `copyall`), then run `Tools/Plan.swift` on it as often as needed. It writes the report and a table of every clip's measurements.
- Set `defaults write com.channelramble.sf-outline-captions.quotes openReport -bool false` while testing, or every run opens its report in a window on the user's Mac. Delete the setting afterwards.
- To test a build beside the installed helper, copy the built app, remove `NSServices` from the copy's Info.plist and sign it again. Otherwise the Services menu lists every command twice and may run the wrong copy.
- Avoid simulated mouse clicks and key presses. Use accessibility actions and menu commands.
- Say before switching Final Cut's timeline, and put back what you borrow: selection, clipboard, zoom, scroll, open panels.
- Test and probe apps must carry the helper's bundle identifier and signature to share its Accessibility permission. `Tools/Probe.swift` is that probe. `Tools/build-probe.zsh` builds it, without the Services entries so the menu does not list commands twice. Remove the probe app when done.
- Ship the same binary that was tested. Compare checksums before releasing.
- Even a rehearsal touches the editor for a second: it focuses the timeline, runs Select All and Copy, then clears the selection. If the user is typing at that moment, their keys land on a fully selected timeline. Before any step that touches Final Cut, check that the Mac has been idle for a couple of minutes (`ioreg -c IOHIDSystem`, `HIDIdleTime`), in the same step.

Machine names, paths, signing details and the user's project names are kept out of this public file. They are in the working agent's local memory notes for this workspace.

## Checks

```sh
swiftc -parse-as-library Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions}.swift tests/CaptionTests.swift -o /tmp/caption-tests && /tmp/caption-tests Helper/Resources/ConnectedTitle.plist
swiftc -parse-as-library Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,FinalCut,MixTimeline,MixLevels,MixPlan,MixDriver,MixReport,MixUndo,Clipboard}.swift tests/MixTests.swift -o /tmp/mix-tests && /tmp/mix-tests
```

## Building, installing, releasing

- `Helper/build.zsh out.app` builds and signs the helper. Set `FCP_AUDIO_MASTER_SIGN_ID` to the signing certificate, or the build is ad-hoc signed and loses the Accessibility permission.
- `Tools/make-release.zsh <folder> [tested.app]` assembles `FCP-Audio-Master-<version>.zip` from the tracked files and the app you pass. It prints the helper's checksum. Compare it with the installed one.
- To update an installation, extract the ZIP and run `Install.command`. It removes `SF Outline Quotes.app` if it finds it.
- `FCPAudioMaster --check` reports the version and whether Accessibility is on, without prompting. Over ssh, launch through `open -Wngj "<app>" --args --status <file> --check`, because the permission only applies to the app launched as an app.
- `NSPortName` in `Helper/Info.plist` must equal the executable name, or the Services commands do nothing.
- macOS matches the Accessibility permission by bundle identifier and signing certificate, not by the app's name or path. That is why the rename kept the permission.
- The undo record lives in `~/Library/Application Support/FCP Audio Master/`. The helper moves the old `SF Outline Captions` folder there the first time a balance or undo runs.

## Where things stand

- 2.3.0 is released and installed on the user's MacBook: per-channel measuring, the report's stereo warnings and Final Cut timecodes, one undo record per project, a clip one step under +12 dB now takes that step so it can get gain, `openReport`, and rehearsals that put the editor's selection and keyboard focus back.
- Tested live with 2.3.0 on the two scratch projects: a full run (six volume changes and one Gain effect, confirmed by re-reading the timeline, second pass wants nothing), Undo, and Undo after the helper was killed partway through a run. This covers drop-frame, 23.976 and a 01:00:00:00 start, which had not been tested before.
- After the tests, Final Cut was returned to the user's project, the sidebar selection was put back, and the test copies of the helper and the probe were removed from the MacBook. The scratch library is still open in the sidebar because Close Library could not be chosen safely.
- The user's real project has not been re-balanced with 2.3.0. Planned offline from a saved copy of its timeline, a new run would raise 71 speech clips by 2 to 3 dB (the ones false peaks were holding back), lower one, and lower one music track by 2 dB. That is the user's call: tell them, do not run it for them.
- Both test suites pass.
