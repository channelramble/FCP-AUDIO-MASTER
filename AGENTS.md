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

### The user's new definition of "balanced" (2026-12-04). This comes first.

The user ran 2.6.0 on the uncut project, still saw peaks, and said what they actually want. In their words:

- "use the Final Cut Pro uniformity tool at 100%, and use the loudness to make everything just about equal, dialogue wise."
- "Should edit the loudness on a per clip basis … Some parts of the clips will be quieter; that's fine because the uniformity will do what it can to make equal. However, if a clip is mainly under [the level], adjust the loudness so the main speech is around that."
- "Uniformity tool is key."
- "Nothing over -4 rather. Limiter. Bring up a screen asking for what you want for the limiter and main speech so we can custom set our values at the start of every job. Default for limiter will be -4, default for speech will be -5.5."
- Music: "music just needs a simple decibel level", and "Make sure the music audio balance is perfect, because that's the most important thing to me. Make sure it considers loudness and uniformity when adjusting the music."

So Balance Project Audio is to be rebuilt around Final Cut's own **Loudness** enhancement: switched **on** for each dialogue clip, Uniformity at 100, Amount chosen per clip so the main speech sits at the speech level on Final Cut's meters, and nothing above the limiter level. That is the opposite of what 2.3 to 2.6 do (Loudness switched off, volume per clip, volume keyframes inside clips, Gain effects, click crests allowed to clip). The levels above replace the old targets, and the user has now given the reason to change them.

Where this stands:

- **Done:** the screen (`Helper/Sources/LevelsDialog.swift`, `BalanceLevels`). `FCPAudioMaster --ask` shows it, `--ask <file.png>` saves a picture of it. It is not wired into the Services command yet, and the planner does not use its values yet.
- **Done:** a kit to measure what Loudness does, because it is Final Cut's own effect and cannot be worked out any other way. `Tools/qa/make-loudness-media.sh` makes one voice at six levels, two with a full-level click, and a tone in 3 dB steps. `Tools/qa/make-loudness-fcpxml.py` writes a project ("Loudness check", 12 minutes, 113 clips) that plays them at every tenth of Amount with Uniformity 100, and a few at Uniformity 0 and 50, plus a list of what is where. The project file validates against Final Cut's own DTD: Loudness goes in `<audio-channel-source srcCh="1"><adjust-loudness amount="50" uniformity="100"/></audio-channel-source>` inside the `asset-clip`. `Tools/Measure.swift <export> --list <list.tsv>` then gives the level and peaks of every stretch.
- **Not done, needs Final Cut:** import that project into a scratch library, export it once, measure. Also save the timeline (`--balance-plan`) to see how Amount and Uniformity are stored on a clip, so the music command can read settings the user made by hand. Also find out whether Loudness alone keeps peaks under a ceiling, or whether a Limiter effect is needed after it (effects come after the enhancements and before the clip's volume, so with the boost coming from Loudness a limiter would now sit in the right place; its output level is in its effect editor, not in the inspector, which has to be solved).
- **Then:** the new planner (Amount per clip from the measured curve, the constant volume a one-channel clip needs to make up for being played 6 dB down), the driver step that sets the Loudness sliders in the Audio inspector (`loudness check box`, then the `amount` and `uniformity` sliders that follow it; other sections have an `amount slider` too), Undo for it, and what to do with clips that carry the old keyframes and Gain effects. Music is then set against the speech as it plays with Loudness on.
- The user was working in Final Cut and said not to touch it, so none of the Final Cut steps have been run. Ask before starting them.
- `Tools/Words.swift` writes down what is said in every clip of a saved timeline, with the level at each clip's first and last instant. The user asked for a check of a finished edit for "double takes or errors" on 2026-12-05, and this is how it was done: read the whole script for lines said twice, then check the source times for audio used twice or out of order, and the edge levels for cuts that land in a word. Two lessons: the recognizer pads the time it gives each word, so by its timings nearly every tight cut "goes through a word" and words just outside a clip show up at its head (their times are negative); and a clip that continues the one before exactly is a cut that removes nothing, so words at that cut are counted twice. The edit review in the balance report already covers gaps, clips of a few frames, reused footage and overlapping titles.
- `Tools/Peaks.swift` says what a saved timeline plays above a ceiling. On the uncut project after a 2.6.0 balance: 193 moments above -1 dB in 82 minutes, 154 of them under a millisecond, the highest at +5 dB.

What is left of the earlier list, in rough order of value:

- **The user's second project has not had 2.6.0.** A rehearsal with 2.6.0 plans 57 of its 60 clips: every clip there is a one-channel recording, which now reads 3 dB lower (see "One channel" below), and 32 clips would be evened out inside. It is the user's to start.
- A rehearsal (`--balance-plan`) does not listen for words, so it cannot say which quiet stretches would get a Gain lift. It lists them under "NOT FIXED BY THIS". Running the listening step in a rehearsal would make its report match a real run.
- Let music come up in stretches with no speech. The user has twice said music was too loud, so ask before doing this.
- The speech language is a setting (`language`, default `en-US`), not detected. With the wrong language a voice-over is taken for music. Measured with synthetic voices: German heard with the English model gives 2.7 words a second at confidence 0.51, under the 0.6 that counts, and Spanish gives no words at all. With the right language: 0.99 and 0.90. Using the Mac's own language as the default would help others, but would change the model this user's captions use, so it was left.
- Open points from the reviews: a read of a clip's audio cannot be cancelled, so a stopped run waits for the reads in flight; and a file with one track of more than two channels is mixed down by the system with unknown weights.

Looked into for 2.6.0 and **not** adopted. Do not redo these without a new reason:

- **Counting only the stretches that hold sound**, so that uncut and tightly cut footage read alike. Tried offline on both of the user's timelines, with the loudness taken from the 50 ms stretches within 20 dB of the plain figure. On the finished 934-clip project it moved 203 of 827 speech clips by more than 0.5 dB, 99 by more than 1 dB and 41 by more than 2 dB. On the uncut project the median reading rose 3.3 dB, so every clip there would end up about 3 dB quieter. The targets were set by ear with the plain figure, and the user's complaint about the uncut project was that it was too quiet. Since 2.5.0 a clip with pauses is split and each stretch is measured on its own anyway.
- **A limiter instead of clipping the crests of clicks.** Final Cut's Limiter effect (the Effects browser lists two with that name; the first shows one control in the inspector, "amount", and keeps the rest in its effect editor) was put on a clip recorded hot, and the clip's volume was raised 6 dB. The export still sat at 0.0 dBFS, trimmed and sustained peaks included: effects come before the clip's volume, so the limiter never saw the boost. On a clip peaking at -6 it changed the level by half a decibel at its default setting. To protect anything, the whole boost would have to move into a Gain effect placed before the limiter, on every such clip, with Undo switching both off. The crests it would save last under a millisecond and cannot be heard.

## How it works

The helper makes no sound. It used to play a system sound when a command finished or failed. The user asked for it to go on 2026-12-04: the message on screen is enough. Do not bring it back.

Choosing a balance command while a different one is running does not stop the running one: it shows a line saying so (`CaptionService.running`). Only the same command chosen again stops a run.

Voices and music are two commands because the user asked for that on 2026-12-03: "separate the buttons, balance audio and balance music, so the logic doesn't step on the other". Both read and measure the whole timeline. `MixPlanner.limit` then takes every change off the clips the command does not cover (`BalanceScope`). Do not merge them again.

`Helper/Sources`:

- "Already has captions" goes by the words and where they stand (`CaptionWorkflow.run`): the clip has its captions when a quarter or more of the captions it would get are already over it, with the same words, within half a second of their place. Final Cut does not say which clip a caption was made for: captions for a connected clip are attached to the main storyline clip under it, like everyone else's, and a copy of one selected clip does not bring its captions along. Before 2.6.0 any caption over the same stretch of time counted, so a voice-over above a captioned clip could not be captioned.
- After pasting captions the helper waits for the timeline to settle before judging where they landed (`CaptionWorkflow.paste`). Final Cut lays the timeline out again after a paste, and for a moment the clip and the new titles have no timecode. Judged in that moment, good captions were taken for misplaced and removed: on a connected voice-over this happened every time in 2.6.0's tests, with Final Cut in front as well.
- A sound clip connected to another clip is copied bare, without the container that stands for the timeline, and carries the timeline's format itself (`SourceClip.init`). Before 2.6.0 the helper refused such a copy, so a connected voice-over could not be captioned at all.
- `ClipArchive`, `Speech`, `Captions`, `TitleArchive`, `Workflow`: captions. Final Cut's clipboard format (`com.apple.flexo.proFFPasteboardUTI`) is a keyed archive. The helper reads the selected clip from it and writes titles back in the same format.
- `MixTimeline` reads the whole timeline from one Select All + Copy. `MixLevels` measures each clip's stretch of its media file. `MixPlan` decides a change per clip. `MixDriver` applies it through Final Cut's menus and inspector. `MixWorkflow` runs and undoes. `MixReport` writes the report.
- `MixUndo` keeps one undo record per project. Before 2.3.0 there was a single record, and balancing a second project destroyed the first project's undo.
- The driver knows every clip of the timeline (`MixDriver.known`), not just the ones to change. Two things depend on it. Lining the view up with the timeline (`offset`) lets every drawn clip vote and refuses a tie: voting against one or two targets could tie between look-alike clips and pick a neighbour, which then got the change. And `pairing` matches every clip that shares a name with a target: a clip drawn exactly on its start is that clip and no other may take it, and a drawn clip that two clips could be goes to neither.
- A clip found off its goal in a later round goes into the undo record before it is touched, even if the plan never meant to change it.
- The project is checked again before the snapshot, in every zoom step and in clean-up, because measuring and listening can take minutes.
- Clean-up after a run (`restoreView`) runs in a task of its own. A stopped run is a cancelled task, and in a cancelled task every menu command fails at once, so the timeline stayed zoomed in. It also checks the project is still the open one, closes the inspector if the run opened it, and selects what was selected before.
- A clip whose Loudness could not be switched off is left alone. Its level was measured without Loudness, so raising it would overshoot. The report names such clips. `defaults write … testLoudnessFails -bool true` makes every Loudness switch fail, to test that path.
- Loudness counts as on only when its effect is there **and** its box is ticked (`MixTimeline.switchedOff`). Modify › Enhance Audio leaves Loudness, Noise Removal and Hum Removal on a clip whether ticked or not. Until 2.6.0 the effect's presence alone counted, so such a clip was reported as "Loudness off" on every run, and every run counted it as a change.
- A menu command that Final Cut refuses is explained when a window is in the way (`FinalCut.blockingWindow`): "Final Cut has its “Media Import” window open, so it would not run “Select All”. Close it, then try again." Before 2.6.0 the message told the user to click a clip, which was no help.
- Before the snapshot is made, an open inspector is closed (`MixDriver.closeInspector`) and opened again at the end. When the Audio tab is still missing after selecting a clip, the helper selects a neighbouring clip and then the wanted one again (`openAudioInspector`). The reason is under "Hard-won facts": the inspector follows the new snapshot in the browser.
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
- **One channel.** Final Cut plays a one-channel file on both sides, each at half strength: 6.02 dB lower per side than the samples in the file. Measured for 2.6.0 by exporting a scratch project with every volume at 0 and fitting the export against the source files: one-channel clips, with picture or sound only, came out at -6.0 dB on each side, two matching channels at 0.0. So a one-channel file's peaks count 6 dB lower than in the file, and its loudness, which adds the two sides, 3 dB lower (`ClipLevels.playedFromOneChannel`). Until 2.6.0 such a file was measured at its own level: its speech ended up 3 dB quieter than the same voice on two channels, and the peak ceiling held it down 6 dB too early. Every clip of the user's second project is a one-channel recording, and so are 44 clips of the first. After the fix, an export of the balanced scratch project reads -15.4 for the one-channel voice and -14.9 for the two-channel one.
- A file with more than two channels is still mixed to one channel and measured at its own level. How Final Cut plays those is not known.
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
- A stretch that needs more than +12 dB, Final Cut's limit for clip volume, gets the rest from a Gain effect, since 2.6.0 (`MixPlanner.ride(…extra:)`, `QuietStretch`). An effect covers the whole clip, so the clip gets one Gain effect as large as the largest lift, and its volume line comes down by that much everywhere, less what each stretch wants for itself. Each quiet stretch is checked with speech recognition first, the same test as for a whole quiet clip (`MixPlanner.gain(for:in:)`). A lift under 2 dB is not made. The order in a run: listen, plan the lifted line, check that the Gain effect can be found, write the line, add the effect. A clip whose line did not arrive gets no effect, and a clip whose effect did not take gets the line without the lift written back.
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
- File → Close Library names the library of whatever has the keyboard. With the timeline focused that is the open project's library, whichever row is selected in the sidebar. Select the scratch library's row and give the sidebar the keyboard (probe: `sidebar "<library>" 0 focus`), check the menu now reads `Close Library “<library>”`, and choose it by that full title (probe: `menu File "Close Library “<library>”"`), which cannot match the user's library. Afterwards reselect the user's event and hand the keyboard back with the probe's `focus` mode. With Final Cut in the background the sidebar often does not become the active pane, and the menu goes on naming the user's library: never choose it then. The probe's `frontclose <library>` brings Final Cut forward for a moment and presses the command only when its title names that library.
- Plugging a phone or camera into the Mac makes Final Cut open its Media Import window. While that window is open the Edit menu is disabled, so the balance stops at once, and since 2.6.0 its message names the window. File → Import → Media… opens the same window for testing, and brings Final Cut to the front. The probe's `dialog` mode shows the window and `dialog close` closes it. On the user's own projects it is the user's to close.
- A clip's volume line is an XML document in its `audioLevelChannelData`: `<parameter name="Volume">` holding a `<curve … value="1">`, with `<keypoint>` elements when it has keyframes. A keypoint's `<time>` is "value timescale flags epoch", in seconds on the clip's own clock, the one `clippedRange` uses, so a clip that starts ten seconds into its media has its first keyframe near ten. `<value>` is plain gain: 1 is 0 dB, 4 is +12 dB and the most allowed. A clip whose volume was never touched has no such document at all.
- Final Cut has no command that sets a volume line, but Edit → Paste Attributes pastes one. Copy the clip, rewrite the volume in the copied data, put that on the clipboard, select the same clip, choose Paste Attributes, tick Volume and nothing else, pick Keyframe Timing: Maintain, press Paste. The dialog is a window titled "Paste Attributes" and its checkboxes, radio buttons and buttons answer to accessibility. Other boxes may be ticked from last time, and the copied clip's effects appear as boxes too, so untick everything else every time.
- Pasting a flat volume (a curve with no keypoints) removes the clip's keyframes. That is how Undo and the off switch work.
- Pasted from another clip with Maintain, keyframe times are carried over relative to the start of each clip. Pasted from a copy of the same clip they stay as written. The balancer always copies the clip itself, so no foreign media is referenced. A clip with no level document gets one from a single Up (+1 dB) first.
- Trim → Blade, Trim Start and Mark → Go to do nothing useful while Final Cut is in the background, even when the menu shows them enabled. The probe's `cut` mode brings Final Cut to the front for about three seconds, switches skimming off, blades one clip a number of frames in, and puts the other app back. Run it through `guarded.sh 60`.
- After a cut, both pieces carry every keyframe of the clip, including those outside their own range. One of them may keep the clip's identifier.
- Copying a clip brings its connected clips along. When looking for the clip's own volume line in the copy, go by its `persistentID`: taking the first line found took the connected music's (`MixDriver.levelDocument`).
- Clip → Open Clip with a clip selected in the timeline opens that clip on its own, and the timeline's name becomes "Project | Clip". Select the project in the browser first, or use `nav back`.
- The timeline has no horizontal scroll bar while all of it fits in the view, as after Zoom to Fit (Shift-Z). Before 2.4.0 the balancer refused to start in that state ("Could not find the timeline's scroll bar"). Look the bar up when it is needed and treat its absence as "everything is in view".
- File → Share is disabled while Final Cut is in the background, so a project cannot be exported without bringing Final Cut to the front. The probe's `frontmenu <project> File Share "Export File (default)"` brings it forward for a moment, chooses the command and puts the other app back. The export window and the save panel that follows then answer to `dialog "Next…"` and `dialog Save` in the background. The file goes to the folder used last (the panel's "Where" pop-up names it, so check it before saving), and when it is done Final Cut opens it in QuickTime Player, which comes to the front: quit it and put the user's app back.
- **An export is the only ground truth for levels.** Fit the exported sound against a clip's source file (least squares on the aligned samples, with any clip playing under it as a second term) to get the gain Final Cut applied. That is how the one-channel question was settled. A project's first frame can sit a few thousandths of a second off the hour, so line the samples up by correlation, not by timecode.
- Effects come before the clip's volume. A Limiter on a clip does not catch what the volume adds after it.
- After Edit → Snapshot Project the browser selects the new snapshot, and the inspector shows that snapshot's properties (its tabs are Info and Share, there is no Audio tab). With Final Cut in the background it keeps showing them when the clip then selected in the timeline is the one that was selected before the snapshot: selecting it again is no change, and neither is clearing the selection first. Selecting any other clip and then the wanted one brings the inspector back. Closing the inspector before the snapshot does not prevent it. With Final Cut in front the run went through.
- Clip → Open Clip opens the browser's project only when the browser is the active pane, and a pane only becomes active while Final Cut is in front. In the background it acts on the timeline or does nothing. The probe's `frontopen <open project> <project to open>` does it with Final Cut in front for two seconds. `nav back` works in the background.
- The probe's `select` wants the item's full label, such as `AV-Clip: Name` or `Audio-Clip: Name`. A wrong label selects nothing and prints `selected: false`, and whatever was selected before stays selected. Check that line before running a command that acts on the selection: a caption test once captioned the wrong clip four times because of it.
- Pressing a check box in the inspector through accessibility works in the background (`boxes <label> "<check box>"`).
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
- Probe modes added for 2.6.0: `frontmenu`, `frontopen` and `frontclose` (above), `dialog close`, `deltitles <project>` (removes every caption drawn, for clearing a scratch project), `boxes <label> [all | scroll <0–1> | "<check box>"]` (the Audio inspector's check boxes for a clip, optionally pressing one), `inspector` (what the inspector is showing), `browseritem <name> none`.
- To try a Mac with few processor cores, start the helper with `open --env LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 -Wngj <app> --args …`. Swift then runs every task on one thread, the harshest case for the hang fixed in 2.4.0. A rehearsal of the scratch project finished in the same 8 seconds with the same plan.
- Start a run with the clip that needs the inspector first already selected at least once: that is the case that failed in 2.6.0's tests (see the snapshot fact above).
- Say before switching Final Cut's timeline, and put back what you borrow: selection, clipboard, zoom, scroll, open panels.
- Test and probe apps must carry the helper's bundle identifier and signature to share its Accessibility permission. `Tools/Probe.swift` is that probe. `Tools/build-probe.zsh` builds it, without the Services entries so the menu does not list commands twice. Remove the probe app when done.
- Ship the same binary that was tested. Compare checksums before releasing.
- Even a rehearsal touches the editor for a second: it focuses the timeline, runs Select All and Copy, then clears the selection. If the user is typing at that moment, their keys land on a fully selected timeline. Before any step that touches Final Cut, check that the Mac has been idle for a couple of minutes (`ioreg -c IOHIDSystem`, `HIDIdleTime`), in the same step.

Machine names, paths, signing details and the user's project names are kept out of this public file. They are in the working agent's local memory notes for this workspace.

## Checks

```sh
swiftc -parse-as-library Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions}.swift tests/CaptionTests.swift -o /tmp/caption-tests && /tmp/caption-tests Helper/Resources/ConnectedTitle.plist
swiftc -parse-as-library Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,FinalCut,MixTimeline,MixLevels,MixPlan,MixDriver,MixReport,MixUndo,MixCurve,MixRides,Speech,Clipboard,LevelsDialog}.swift tests/MixTests.swift -o /tmp/mix-tests && /tmp/mix-tests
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

- **2.6.0 is released and installed on the user's MacBook.** Both test suites pass.
- What 2.6.0 changed: one-channel recordings are measured as Final Cut plays them; quiet stretches inside an evened-out clip get a Gain lift; a blocking window is named in the message; Loudness left unticked by Enhance Audio no longer counts as on; the inspector is found again after the snapshot; captions work on a connected voice-over and are compared by words and place.
- Tested live with 2.6.0 on the scratch project (29.97 drop-frame), both commands each time: music then voices and the other way round, second passes that want nothing, each stopped partway and finished, Undo stopped partway and finished, with Final Cut in the background and once in front. Also: Loudness that cannot be switched off (two clips left alone and named, then balanced once it could), Loudness ticked and unticked after Enhance Audio, captions on a clip, on the voice-over connected to it and on the clips under that voice-over, each refused the second time.
- Checked against an export: after a balance the one-channel voice reads -15.4 and the two-channel voice -14.9 on the helper's own meter, the evened-out stretches -15.5 to -17.3, peaks near -7.
- Rehearsed, changing nothing, on the user's two projects. The finished 934-clip project: 66 clips would change, 44 of them one-channel clips that now read 3 dB lower, the rest from what 2.4.1 and 2.5 added since it was last balanced. The music command wants nothing there. The uncut project: 57 of 60.
- **Not run on the user's projects.** The second one is theirs to start.
- Nothing of the testing is left on the MacBook: the scratch library was closed in Final Cut and moved to the Trash with the probe, the scripts, the exports and the test reports. To test again, build the probe, copy it and `Tools/remote/` to `~/fcpam-probe`, and make a scratch library with `Tools/qa/`.
