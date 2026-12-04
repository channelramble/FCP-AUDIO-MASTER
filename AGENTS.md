# Notes for agents

This file is the handoff. **Keep it current and push it with your work**, so another agent can pick up where you stop. Update "Where things stand" and "Next" whenever they change, and record what you learned the hard way.

## What this is

**FCP Audio Master**: a Final Cut Pro helper for one creator's workflow, run from Final Cut's Services menu:

- **Balance Project Audio**: the voices. Speech to one level, a clip with quiet parts and loud parts evened out inside, Gain on quiet speech, a report with a review of the edit. It never changes music.
- **Balance Project Music**: the music, set under the speech. It never changes anything else.
- **Undo Audio Balance**: puts every clip back, voices and music alike.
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

- Say what is in the way when the Edit menu is disabled. With the Media Import window open, or any sheet, the balance fails with "Final Cut would not run Select All. Click the clip in the timeline and try again", which points the user the wrong way. Look for a dialog or sheet first and name it. `copyTimeline` also gives up on the first menu command that fails, where a second try a moment later would often do.
- Fix clips that have a quiet part and a loud part automatically. It works by hand: select the clip, Mark → Set Range Start, step with Mark → Next → Frame, Set Range End, then Modify → Adjust Volume (the probe's `rangevol` mode does this). The report already lists these clips (`spread` ≥ 8 dB). Undo would have to remove the keyframes this creates, and the balancer skips keyframed clips on later runs. Blading the clip at the pause and balancing the two halves as ordinary clips may be simpler, but it changes the user's edit, so ask first. The scratch projects have a clip made for this ("QA uneven").
- Stretches that need more than +12 dB stay quiet in a clip that was evened out, because such a clip gets no Gain effect. One Gain effect for the clip, with the volume line lowered by the same amount everywhere else, would lift them. Needs the speech-recognition check per stretch.
- Protect the loudest instants with a limiter instead of letting them clip. Final Cut's Limiter effect could be applied the way the Gain effect is, but effects come before the clip's volume, so the boost would have to move into the effect. Its controls have not been explored.
- The loudness figure is the 90th percentile of all 50 ms stretches, silence included. A long uncut clip with pauses therefore reads a few dB lower than the same speech tightly cut. Measuring only the stretches that hold sound would make raw and cut footage agree. It would also shift every reading a little, so check it against the user's finished project first.
- Find out how Final Cut plays a one-channel file in a stereo project: at full level on both sides, or 3 dB down. The meter assumes 3 dB down (a mono file reads at its own level, two matching channels read 3 dB above one). Exporting the scratch project and measuring "QA mono" against "QA dual" would settle it. If Final Cut plays mono at full level, mono files should read 3 dB higher.
- Let music come up in stretches with no speech. The user has twice said music was too loud, so ask before doing this.
- Languages other than English have not been tested (the Gain step uses speech recognition).
- Open points from the two reviews: captions are refused on a connected clip that sits above an already captioned one (the check goes by time span alone); a read of a clip's audio cannot be cancelled, so a stopped run waits for the reads in flight; and a file with one track of more than two channels is mixed down by the system with unknown weights.

## How it works

Choosing a balance command while a different one is running does not stop the running one: it shows a line saying so (`CaptionService.running`). Only the same command chosen again stops a run.

Voices and music are two commands because the user asked for that on 2026-12-03: "separate the buttons, balance audio and balance music, so the logic doesn't step on the other". Both read and measure the whole timeline. `MixPlanner.limit` then takes every change off the clips the command does not cover (`BalanceScope`). Do not merge them again.

`Helper/Sources`:

- `ClipArchive`, `Speech`, `Captions`, `TitleArchive`, `Workflow`: captions. Final Cut's clipboard format (`com.apple.flexo.proFFPasteboardUTI`) is a keyed archive. The helper reads the selected clip from it and writes titles back in the same format.
- `MixTimeline` reads the whole timeline from one Select All + Copy. `MixLevels` measures each clip's stretch of its media file. `MixPlan` decides a change per clip. `MixDriver` applies it through Final Cut's menus and inspector. `MixWorkflow` runs and undoes. `MixReport` writes the report.
- `MixUndo` keeps one undo record per project. Before 2.3.0 there was a single record, and balancing a second project destroyed the first project's undo.
- The driver knows every clip of the timeline (`MixDriver.known`), not just the ones to change. Two things depend on it. Lining the view up with the timeline (`offset`) lets every drawn clip vote and refuses a tie: voting against one or two targets could tie between look-alike clips and pick a neighbour, which then got the change. And `pairing` matches every clip that shares a name with a target: a clip drawn exactly on its start is that clip and no other may take it, and a drawn clip that two clips could be goes to neither.
- A clip found off its goal in a later round goes into the undo record before it is touched, even if the plan never meant to change it.
- The project is checked again before the snapshot, in every zoom step and in clean-up, because measuring and listening can take minutes.
- Clean-up after a run (`restoreView`) runs in a task of its own. A stopped run is a cancelled task, and in a cancelled task every menu command fails at once, so the timeline stayed zoomed in. It also checks the project is still the open one, closes the inspector if the run opened it, and selects what was selected before.
- A clip whose Loudness could not be switched off is left alone. Its level was measured without Loudness, so raising it would overshoot.
- Undo works in the same three stages as a run: a sweep, then clip by clip at 2 points per frame, then at 4, re-reading the timeline after each.
- Undo re-reads the timeline when it has finished. Clips that are not back stay in the record, and the message names them, so a second Undo retries them. Before 2.4.0 it deleted the record and reported success without checking.
- The message at the end of a run counts the clips that run changed. Before 2.4.0 it counted the whole undo record, so a second run that changed 16 clips said "Balanced 649 clips".
- `BinaryPlist`, `KeyedArchive`: read and write keyed archives without the archived classes.

Levels the balancer aims for (`MixTargets`): speech louder moments at −15.5 dBFS, trimmed peak ≤ −3, nothing that lasts above −1 (see the sustained peak below), music at −39, adjusted −3 to +1.5 dB by how much of the track sits between 300 and 3400 Hz. These came from the user listening to an export and correcting it twice. Do not change them without a reason from the user.

How levels are measured (`MixLevels`), since 2.3.0:

- A stereo file is read as two channels. Loudness adds the two channels' power. Peaks come from the louder channel, which is what Final Cut's meters show.
- Before 2.3.0 the two channels were mixed into one first. The user's footage is all two matching channels, so every peak read 3 dB high and hot clips were clamped at full level. On the user's 934-clip project that held 71 speech clips 2 to 3 dB under the rest and reported 295 clips as distorted when 18 were. Loudness readings for that footage did not change, so the −15.5 target means what it did.
- `musicPresence` went from −4.8 to −4.5 with the new meter: the same "typical track" of the user's music, measured the new way. It was recalibrated so the approved music level stays put, not retuned.
- The meter reports clips with sound on one side only and clips whose channels are out of phase. The report lists them.
- A file with one channel, or more than two, is still mixed to one channel and measured at its own level.
- The −1 dB ceiling is applied to the **sustained peak**: the peak with the loudest hundredth of a second of samples set aside (`ClipLevels.sustainedPeak`). Until 2.4.1 it was applied to the single loudest sample. On the user's second project (59 long uncut clips from a mono mic) nearly every file had clicks at or near full scale, each under a millisecond and 2 to 17 ms in total per file, and one such click held a clip that needed +8 dB at −1. The user saw speech at −16 on the meters and was not amused. Measured on those files: 10 of 59 within 3 dB of the target before, 46 after. The clicks now pass full level and are clipped, which the report says in one line.
- Loudness is measured below about 8 kHz (two low-pass sections at 7.6 kHz), because the targets were set with a meter that worked at 16 kHz. Peaks use the whole signal. Without the low-pass, hiss above 8 kHz raised the noise floor by up to 8 dB and changed which clips counted as speech.
- Since 2.4.0 audio is read at the file's own sample rate. Asking `AVAssetReader` to convert to 16 kHz gave different samples on every read (64 of 934 clips changed between two runs, peaks by up to 0.6 dB) and hid real peaks by up to 5 dB. Native-rate reads are exact and repeatable. Loudness reads about 0.1 dB higher than before because sound above 8 kHz now counts.
- Clips are measured while they are read (`LevelAccumulator`), never held in memory. Holding them took 3 GB on the user's project at the full sample rate. Measuring it now takes 7 seconds and 150 MB.
- Reading blocks on the system's decoder, so it runs on a dispatch queue, not on Swift's task threads. With as many blocked task threads as the Mac has cores, the decoder never answers and the run hangs for good. Eight parallel reads were fine on the 12-core MacBook and would have frozen every 8-core Mac at "measured N of M clips".

Evening out inside a clip (`MixRides`, `MixCurve`, `MixPlanner.ride`), since 2.5.0. The user asked for it after balancing 59 long uncut clips: parts of one clip were up to 32 dB apart, and one volume per clip cannot fix that.

- The clip is split at its pauses (`RidePlanner.stretches`, from the 50 ms levels the meter already has: a gap of 0.35 s or more is a pause).
- Each stretch is read again and measured as if it were a clip cut out on its own, then decided by `MixPlanner.decide`, the same rules as any clip. So the result is what cutting the clip at every pause and balancing the pieces would give.
- Stretches that want nearly the same volume share one (`RidePlanner.rides`). A word or two never gets a higher volume of its own. Room tone and stray quiet words follow the speech around them, unless that would make them too loud. Without those two rules the level jumped about and the room swelled and sank between sentences.
- A clip is only evened out when its runs differ by 4 dB or more. Otherwise it keeps one volume, set the old way.
- The volume moves between runs in the middle of the pause (`RidePlanner.curve`), over 0.3 s at most.
- On the user's project: 38 of 59 clips, 291 runs. Of 416 real stretches of speech, 382 end within 3 dB of the level. 13 stretches (45 s) need more than Final Cut's +12 dB and stay quiet.
- `defaults write … evenOutClips -bool false` switches it off, and the next audio balance puts clips evened out earlier back on one volume.
- Keyframes the balancer made are its own to replace or remove. Anyone else's are left alone, and that includes keyframes the editor has changed since. The test (`MixUndoRecord.ride`, `MixUndoEntry.wrote`): the undo entry holds the exact line that was written (`line`), and a clip is the balancer's only while every one of its keyframes is still a point of that line. A piece cut from an evened-out clip is a new clip with no entry. It is the balancer's when it is from the same file, lies inside the stretch the clip covered (`sourceStart`, `sourceSeconds`) and carries the line. 2.5.0 went by the media file alone, which would have taken the editor's keyframes on another clip of the same recording for its own.
- Each stretch is decided from a volume of zero, not from the volume it has (`MixPlanner.ride`). Decided from the current volume, a third of evened clips were written again on every later run, and a few flipped between two lines. The line is written again only when a stretch's planned volume is 2 dB or more from what it has.
- A stretch under 1.5 s is too short to measure like a clip: over so few samples one hard consonant passes for the peak, and a fragment of steady speech passes for noise. It goes along with the speech beside it, and in a clip already evened out it is never pushed below the volume it has. Found with a real cut: the half second of a sentence left at the start of a piece was turned down 5 dB, a step in the middle of a sentence.
- `curveOrigin` must be set for every clip (`MixTimeline.emit`), also one with no volume line yet. 2.5.0 set it only when a line existed, so the first line written for an untouched clip that starts partway into its media landed that far too early. The run now checks each run of volume just inside both ends as well as in the middle, and puts a clip back on one volume if its line arrived wrong.

What counts as music (`MixPlanner`):

- A sound file with no picture is music when it is 8 seconds or longer, has the Music role, or is cut from a file that plays as music elsewhere in the timeline. Otherwise it is a sound effect and is left alone.
- Pieces of one music file all get the volume worked out for the longest piece (`decideAll`). Measured one by one, a quiet ending was raised and the body lowered, with a jump at the cut. In the user's project the four pieces of one track sat at −26, −28, −31 and −32.
- When any piece of a sound file is narration, every piece of that file is. A piece with no talking in it (a breath, room tone) is still never raised.
- Pieces of one track are matched on volume plus Gain effect, not on volume alone.
- A file with several audio tracks is mixed with each track turned down by the number of tracks. Two tracks with the same voice read 6 dB high otherwise.
- The role cannot tell a voice-over from music: Final Cut gave the Dialogue role to 19 of the 31 music clips in the user's project.
- So a sound file whose level rises and falls like talking (louder moments 18 dB or more above the quiet ones) is checked with speech recognition. At 1.2 words a second or more, with mean confidence 0.6 or more, it is narration and is balanced as speech. Measured: a synthetic voice-over gives 2.7 words a second at 0.96. All 29 music files in the user's library give 0 words, and none of their clips reaches 18 dB (the most is 15).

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
- An undo record is found by project name alone. Two projects with the same name in different libraries share one. Nothing in the copied timeline was found to tell them apart.
- A sub-half-second clip of steady noise is treated as speech and may be raised (`count < 10` in `soundsLikeSpeech`). Left that way on purpose: the user's edit is full of very short speech clips that should match their neighbours.
- `LevelMeter.levels` must not run more than a few dozen at once: the system hands out 64 dispatch threads, and with all of them waiting on the decoder nothing moves again. The balancer runs eight.
- A project opens without the mouse: File → Open Library, select the event row in the sidebar outline, set the browser's selected children to the project, then Clip → Open Clip. In the probe: `sidebar <event>`, `browseritem <project> select`, `menu Clip "Open Clip"`. `nav back` returns to the timeline that was open before.
- The copied timeline does not say what timecode the project starts at. That only comes from the timecodes of drawn clips (`MixDriver.calibrate`, or `peekOrigin` without scrolling).
- An FCPXML with `<import-options><option key="library location" value="file:///…/Name.fcpbundle"/>` imports into that library, creating it, with no dialog: `open -g -a "Final Cut Pro" file.fcpxml`. A project's `tcStart` and the `offset` of its spine clips are both in timeline time, so a project starting at one hour has its first clip at one hour.
- File → Close Library names the library of whatever has the keyboard. With the timeline focused that is the open project's library, whichever row is selected in the sidebar. Select the scratch library's row and give the sidebar the keyboard (probe: `sidebar "<library>" 0 focus`), check the menu now reads `Close Library “<library>”`, and choose it by that full title (probe: `menu File "Close Library “<library>”"`), which cannot match the user's library. Afterwards reselect the user's event and hand the keyboard back with the probe's `focus` mode.
- Plugging a phone or camera into the Mac makes Final Cut open its Media Import window. While that window is open the Edit menu is disabled, so the balance fails at once with "Final Cut would not run Select All". The probe's `dialog` mode shows the window. It is the user's to close.
- A clip's volume line is an XML document in its `audioLevelChannelData`: `<parameter name="Volume">` holding a `<curve … value="1">`, with `<keypoint>` elements when it has keyframes. A keypoint's `<time>` is "value timescale flags epoch", in seconds on the clip's own clock, the one `clippedRange` uses, so a clip that starts ten seconds into its media has its first keyframe near ten. `<value>` is plain gain: 1 is 0 dB, 4 is +12 dB and the most allowed. A clip whose volume was never touched has no such document at all.
- Final Cut has no command that sets a volume line, but Edit → Paste Attributes pastes one. Copy the clip, rewrite the volume in the copied data, put that on the clipboard, select the same clip, choose Paste Attributes, tick Volume and nothing else, pick Keyframe Timing: Maintain, press Paste. The dialog is a window titled "Paste Attributes" and its checkboxes, radio buttons and buttons answer to accessibility. Other boxes may be ticked from last time, and the copied clip's effects appear as boxes too, so untick everything else every time.
- Pasting a flat volume (a curve with no keypoints) removes the clip's keyframes. That is how Undo and the off switch work.
- Pasted from another clip with Maintain, keyframe times are carried over relative to the start of each clip. Pasted from a copy of the same clip they stay as written. The balancer always copies the clip itself, so no foreign media is referenced. A clip with no level document gets one from a single Up (+1 dB) first.
- Trim → Blade, Trim Start and Mark → Go to do nothing useful while Final Cut is in the background, even when the menu shows them enabled. The probe's `cut` mode brings Final Cut to the front for about three seconds, switches skimming off, blades one clip a number of frames in, and puts the other app back. Run it through `guarded.sh 60`.
- After a cut, both pieces carry every keyframe of the clip, including those outside their own range. One of them may keep the clip's identifier.
- Copying a clip brings its connected clips along. When looking for the clip's own volume line in the copy, go by its `persistentID`: taking the first line found took the connected music's (`MixDriver.levelDocument`).
- Clip → Open Clip with a clip selected in the timeline opens that clip on its own, and the timeline's name becomes "Project | Clip". Select the project in the browser first, or use `nav back`.
- The timeline has no horizontal scroll bar while all of it fits in the view, as after Zoom to Fit (Shift-Z). Before 2.4.0 the balancer refused to start in that state ("Could not find the timeline's scroll bar"). Look the bar up when it is needed and treat its absence as "everything is in view".
- File → Share is disabled while Final Cut is in the background, so a project cannot be exported without bringing Final Cut to the front.
- Titles attached to a clip that is partly in view give their timecodes even when they lie past the edge of the view. Tried with a six-second clip 8,500 points wide in a 5,040-point view: all four new captions could be read.
- The timecode display under the viewer is not redrawn while Final Cut is in the background. It can show another project's time and format. Do not judge the playhead by it then.
- If the XML is invalid, Final Cut shows a modal "Import XML" alert that blocks the app until dismissed. The probe's `dialog` mode lists alerts and `dialog OK` presses a button. `adjust-loudness` is not allowed directly inside `asset-clip`.

## Testing rules

- **Never run a command that changes a timeline without checking the open project in the same step.** The user shares Final Cut and switches projects without warning. Use `--only-project "<name>"` on the helper and the `guardmenu` mode of `Tools/Probe.swift`. A test once started a balance on the user's original project because the check happened in an earlier step.
- Never chain a modifying step and an Undo in one unattended script.
- `Tools/remote/` holds the small scripts used on the Mac that runs Final Cut, kept there in `~/fcpam-probe` beside the probe app: `probe-run.sh <mode> …` runs the probe and prints what it wrote, `helper-run.sh` and `installed-run.sh` do the same for a test copy and for the installed helper, `wait-status.sh` waits for the helper's final message, `guarded.sh <seconds> <command>` runs a command only after that much idle time, and `notfront.sh <command>` refuses while Final Cut is the front app.
- When the user is at the Mac but has said to go ahead, run every step through `notfront.sh`, so nothing typed can land in Final Cut's timeline.
- `--stop-at "<text>"` stops a run when a progress message contains that text, exactly as choosing the command again does. Use it to check what a stop leaves behind: `--undo-balance --stop-at "adding gain"` stops after the timeline has been zoomed in.
- Never start a second copy of the helper while one is running. `open -n` does that, and two copies then drive Final Cut at once. Wait for the first one's final message (`lastStatus` in its defaults).
- `--only-project` guards captions too (`--caption`, `--rehearse`), and refuses to run when no name follows it.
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
swiftc -parse-as-library Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,FinalCut,MixTimeline,MixLevels,MixPlan,MixDriver,MixReport,MixUndo,MixCurve,MixRides,Speech,Clipboard}.swift tests/MixTests.swift -o /tmp/mix-tests && /tmp/mix-tests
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

- **2.5.1 is released and installed on the user's MacBook.** It fixes what a third review and a round of live tests found in 2.5.0, all in the new evening-out step. Both test suites pass.
- Tested live with 2.5.1 on scratch projects (29.97 drop-frame and 23.976), both commands each time: the music command then the audio command and the other way round, a second pass of each that wants nothing, each stopped partway and finished, Undo of everything. Also: a clip that starts ten seconds into its media, an uneven clip with music connected under it, a real cut of an evened-out clip followed by both commands (nothing moves) and Undo (both pieces lose their keyframes), and keyframes changed by hand on an evened-out clip (left alone by the run and by Undo).
- **Not run on the user's projects.** MOTOFOLD was balanced by the user with 2.4.1 and has not had the evening-out step: a rehearsal with 2.5.0 planned 38 of its 59 clips. The user stopped my run there to ask for the two commands. It is theirs to start.
- Nothing of the testing is left on the MacBook: the scratch library was closed in Final Cut and moved to the Trash with the probe, the scripts and the test reports. To test again, build the probe, copy it and `Tools/remote/` to `~/fcpam-probe`, and make a scratch library with `Tools/qa/`.
