# Notes for agents

This file is the handoff. **Keep it current and push it with your work**, so another agent can pick up where you stop. Update "Where things stand" and "Next" whenever they change, and record what you learned the hard way.

## What this is

A Final Cut Pro helper for one creator's workflow, run from Final Cut's Services menu:

- **Generate Quoted Captions** (⇧⌘J): transcribes the selected clip on device and pastes editable SF Outline titles with the words in straight quotes.
- **Balance Project Audio**: levels a finished project. Speech to one level, music under it, Gain on quiet speech, a report with a review of the edit.
- **Undo Audio Balance**: puts every clip back.

The repo was renamed from `sf-outline-captions` to `FCP-AUDIO-MASTER`. Version 2.1.0 is released and installed on the user's MacBook.

## Next (the user's open request)

1. **Rename everything to match "FCP Audio Master"**, and rewrite the README to say this is a Final Cut Pro extension that handles audio mixing, music mixing and automatic captions.
2. **Test and iterate further to improve the app and the balancing.**
3. Keep this file updated and synced as you go.

Plan worked out for the rename, not started:

- Keep the bundle identifier `com.channelramble.sf-outline-captions.quotes`. The Accessibility permission, the saved preferences and the ⇧⌘J shortcut are all tied to it. Changing it makes the user grant permission again.
- Rename the app to `FCP Audio Master.app`, the executable to `FCPAudioMaster`, and `NSPortName` in `Helper/Info.plist` to match the executable (all three Services entries). Update `Helper/build.zsh`, `Helper/install.zsh`, `Install.command`, user-facing strings in `Helper/Sources`, and the release ZIP folder name.
- `Helper/install.zsh` must remove the old `SF Outline Quotes.app` after installing the new one and unregister it (`lsregister -u`), or the Services menu shows duplicates.
- Do **not** rename the caption title "SF Outline" or its path under Motion Templates. Existing projects reference it.
- Move the undo record's folder in Application Support from `SF Outline Captions` to the new name, migrating an existing file.
- Rename the titles of the existing GitHub releases (`gh release edit --title`). Cut the renamed build as 2.2.0.
- After installing, confirm the helper still has Accessibility: run it with `--balance-plan <dir>` and check it does not ask for permission.

Ideas for improving the balancing, in rough order of value:

- Fix clips that have a quiet part and a loud part automatically. It works by hand: select the clip, Mark → Set Range Start, step with Mark → Next → Frame, Set Range End, then Modify → Adjust Volume. The report already lists these clips (`spread` ≥ 8 dB).
- Test on timelines not yet covered: drop-frame, 24 fps, a project that starts at 01:00:00:00, and languages other than English.
- Test stopping a run midway (choose the command again) and then Undo.
- Let music come up in stretches with no speech.

## How it works

`Helper/Sources`:

- `ClipArchive`, `Speech`, `Captions`, `TitleArchive`, `Workflow`: captions. Final Cut's clipboard format (`com.apple.flexo.proFFPasteboardUTI`) is a keyed archive. The helper reads the selected clip from it and writes titles back in the same format.
- `MixTimeline` reads the whole timeline from one Select All + Copy. `MixLevels` measures each clip's stretch of its media file. `MixPlan` decides a change per clip. `MixDriver` applies it through Final Cut's menus and inspector. `MixWorkflow` runs and undoes. `MixReport` writes the report.
- `BinaryPlist`, `KeyedArchive`: read and write keyed archives without the archived classes.

Levels the balancer aims for (`MixTargets`): speech louder moments at −15.5 dBFS, trimmed peak ≤ −3, no sample above −1, music at −39, adjusted −3 to +1.5 dB by how much of the track sits between 300 and 3400 Hz. These came from the user listening to an export and correcting it twice. Do not change them without a reason from the user.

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
- A project opens without the mouse: File → Open Library, select the event row in the sidebar outline, set the browser's selected children to the project, then Clip → Open Clip.

## Testing rules

- **Never run a command that changes a timeline without checking the open project in the same step.** The user shares Final Cut and switches projects without warning. Use `--only-project "<name>"` on the helper and the `guardmenu` mode of `Tools/Probe.swift`. A test once started a balance on the user's original project because the check happened in an earlier step.
- Never chain a modifying step and an Undo in one unattended script.
- Use a scratch library for anything that modifies. Rehearse on real projects with `--balance-plan <dir>` or `--rehearse <dir>`, which change nothing.
- Avoid simulated mouse clicks and key presses. Use accessibility actions and menu commands.
- Say before switching Final Cut's timeline, and put back what you borrow: selection, clipboard, zoom, scroll, open panels.
- Test and probe apps must carry the helper's bundle identifier and signature to share its Accessibility permission. `Tools/Probe.swift` is that probe: build it with the helper's sources in place of `Main.swift`.
- Ship the same binary that was tested. Compare checksums before releasing.

Machine names, paths, signing details and the user's project names are kept out of this public file. They are in the working agent's local memory notes for this workspace.

## Checks

```sh
swiftc -parse-as-library Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions}.swift tests/CaptionTests.swift -o /tmp/caption-tests && /tmp/caption-tests Helper/Resources/ConnectedTitle.plist
swiftc -parse-as-library Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,FinalCut,MixTimeline,MixLevels,MixPlan,MixDriver,Clipboard}.swift tests/MixTests.swift -o /tmp/mix-tests && /tmp/mix-tests
```

## Where things stand

- 2.1.0 released and installed. Both test suites pass. The working tree matches `main`.
- The balancer has run on one real 42-minute, 934-clip project (two passes, verified by re-reading the timeline) and a five-clip scratch project. Undo was tested on the scratch project only.
- The rename in "Next" has not been started. No code has been changed for it.
