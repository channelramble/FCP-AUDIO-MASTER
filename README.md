# FCP Audio Master

A Final Cut Pro extension that mixes a project's audio, sets the music under the voices, takes a room's echo off the voices, and writes captions automatically. It adds five commands to **Final Cut Pro → Services**:

| Command | What it does |
| --- | --- |
| **Balance Project Audio** | Audio mixing. Every speaking clip is brought to one level with Final Cut's own Loudness, set for each clip, under a limit you choose. It never touches music. |
| **Balance Project Music** | Music mixing. Every music track is set under the speech. It never touches anything else. |
| **Reduce Project Echo** | Echo. Measures how echoey the room of your recordings is and sets Final Cut's own Voice Isolation on every speaking clip, at an amount you confirm. |
| **Undo Audio Balance** | Puts every clip back as it was before any of the three. |
| **Generate Quoted Captions** (⇧⌘J) | Automatic captions. Transcribes the selected clip on your Mac and adds editable titles with the spoken words in quotation marks. |

Everything runs on your Mac. Nothing is uploaded.

This project was called SF Outline Captions before version 2.2. See [Updating from SF Outline Captions](#updating-from-sf-outline-captions).

## Install

1. Download the ZIP from [GitHub Releases](https://github.com/channelramble/FCP-AUDIO-MASTER/releases/latest), extract it, and double-click **Install.command**. It installs the helper app **FCP Audio Master**, the SF Outline caption title, and the ⇧⌘J shortcut.
2. In **System Settings → Privacy & Security → Accessibility**, turn on **FCP Audio Master**. The helper needs this to read the timeline, adjust clip volume and paste titles.
3. If Final Cut Pro was open during installation, reopen it once so it loads the shortcut.

macOS starts the helper when you choose one of its commands. It then stays running for fifteen minutes after the last command, so that the next caption starts at once, and quits by itself after that.

The release helper is signed with an Apple Development certificate. It has not been notarized, so macOS may ask you to approve the downloaded app under **Privacy & Security**.

## Mix a project's audio

Voices and music have a command each, and neither changes what the other one sets. Balance the voices when the talking is in place. Balance the music when the music is in. Run either one again whenever you like: a clip that is already at its level is left alone.

Open the project and choose **Final Cut Pro → Services → Balance Project Audio** or **Balance Project Music**. Nothing needs to be selected. Leave Final Cut alone while it works. A message at the bottom of the screen shows progress, and a long video takes several minutes. Choosing the command again stops it and puts the timeline's zoom, scroll position and panels back.

If Final Cut has a window open that blocks its menus, such as Media Import after a phone or camera is plugged in, the command says which window it is and changes nothing. Close the window and choose the command again.

Both commands measure the actual sound of every clip, so footage from different microphones is handled clip by clip. A stereo clip is measured one channel at a time, so its peaks are the ones Final Cut's meters show. A recording with a single channel is measured the way Final Cut plays it: on both sides, each 6 dB lower than in the file.

### Balance Project Audio: the voices

The command first asks for two levels, as Final Cut's meters show them: where the **main speech** should sit (−5.5 dB unless you change it) and the **limiter**, the level nothing should go above (−4 dB). Then, for every clip of dialogue:

- **Loudness is switched on, with Uniformity at 100.** Loudness is Final Cut's own enhancement in the Audio inspector. Uniformity is what makes the quiet and the loud parts of a clip come out alike.
- **Amount is set for that clip.** Amount decides the level above which Loudness evens things out. At 0 nothing happens, whatever the Uniformity. A recording made close to the microphone needs a low Amount, a quiet one a high Amount, and the command works out which from the clip's own sound. With the right Amount every voice ends at the same level, however it was recorded.
- **The clip's volume is set to a fixed value** that puts the top of Loudness at your limiter level: −4 dB for a recording with two channels and +1 dB for one with a single channel, with the limiter at −4. Final Cut plays a one-channel recording 6 dB lower, which is why it needs more.
- **Background noise is kept in check.** Loudness lifts the room along with the voice. Where the right Amount for the voice would bring the background up too far, the Amount is held back, and that clip ends a little under the rest. The report lists such clips. Voice Isolation on them helps.
- **A voice-over** recorded as a sound file is a voice, not music, and is treated like any other dialogue. Give a clip the Music role to make sure it is always treated as music.
- **Clips without speech** (silence, room sound, sound effects) and muted clips are left as they are. Sound without speech that is too loud is still turned down.

Measured on a fifteen-minute project with about 300 cuts: the clips were 24 dB apart in loudness before and under 5 dB apart after, speech peaked around −5.7 dB, and nothing went above −4.0.

Two voices playing at the same moment, such as a clip with a voice-over under it, add up and can go over the limiter level together. The limit holds for each clip on its own.

A project balanced with an earlier version is carried over: volume keyframes that version made are taken off and its Gain effects set to 0, since Loudness now does that work.

### Balance Project Music: the music

- **Music** (sound files of eight seconds or longer, and shorter pieces cut from the same files) is set about 24 dB under the speech: audible, in the background. The speech is taken as it plays now, with whatever Loudness, Uniformity and volume each clip has, so balance the voices first.
- **A track cut into pieces** gets one volume for all its pieces, taken from the longest one. A quiet ending is not raised while the rest is lowered, so there is no jump at a cut.
- Each track is also measured in the range where voices sit, 300 to 3400 Hz. A track that is busy there is set up to 3 dB lower, so it does not compete with the words. A track with little there is set slightly higher.

### Reduce Project Echo: the room

For voices recorded in a room that rings. Choose **Final Cut Pro → Services → Reduce Project Echo** with the project open. Nothing needs to be selected.

- **It measures the room first.** It listens to every recording your dialogue is cut from, finds the moments where you stop talking, and reads how far the sound has fallen 0.15 seconds later. In a room that does not sound echoey it is 43 to 50 dB down by then. In an echoey one the room is still sounding, and it is only about 34 dB down.
- **Then it asks.** A screen shows what it measured and offers three strengths of **Voice Isolation**: Light (25), Medium (45) and Strong (70), with a Custom field for any other amount. It opens on the one it suggests: Medium for an echoey room, Light for a room that is only a little echoey. Custom 0 takes the command's Voice Isolation off again.
- **Then it sets Voice Isolation** to that amount on every clip of dialogue. Voice Isolation is Final Cut's own enhancement in the Audio inspector, so you can see it on each clip afterwards and change it by hand.
- **What Voice Isolation can do.** Measured through Final Cut: at 25 the room's tail is 3.5 dB lower, at 45 about 7 dB, at 70 about 9.5 dB. It does not change the level of the speech itself, so a balance you made before stands, and the two commands can be run in either order. The very first reflections of a room, within a tenth of a second, it hardly touches at any amount. Higher amounts than 70 start to cut into the voice.
- **Background sound is not echo.** In a shop or on the street the level after a phrase is held up by the place itself. The command tells the two apart and suggests nothing there, because Voice Isolation would take the sound of the place away as well. You can still type an amount.
- **What it leaves alone:** clips without speech, such as product shots with their own sound; clips you have turned down to −12 dB or lower to sit under the talk; recordings that are not echoey, when a project mixes rooms; and any clip where you set Voice Isolation yourself.

It takes a snapshot first and writes a report like the balance commands, and **Undo Audio Balance** puts Voice Isolation back as it was along with everything else.

### What it leaves alone

Muted clips, silent clips and sound effects stay as they are. On a clip with volume keyframes of your own, Loudness is set and the volume is left alone. A clip with a speed change gets the Amount of the clips around it that come from the same recording.

### Snapshot, report and undo

Before changing anything, each command takes a **snapshot of the project** in the same event. When it finishes, it re-reads the timeline to confirm each change and opens a report from `~/Movies/Audio Balance Reports`. The music command's report lists the music it set. The audio command's report lists:

- every change;
- what could not be fixed: clips whose background is too loud to bring the voice all the way up, and recordings that distorted at the source;
- a review of the edit: flash clips, reused footage, titles on screen at the same time, unfinished auditions, clips with sound on one side only, and clips whose left and right channels cancel each other on a phone speaker.

Times in the report are the timecodes Final Cut shows, so you can type one into the timecode display to jump to the clip.

**Final Cut Pro → Services → Undo Audio Balance** puts back the volume, the Loudness setting with its Amount and Uniformity, and the Gain amount of every clip either command changed in the open project, voices and music alike. If you balanced the project more than once, it returns each clip to how it was before the first run. Each project keeps its own undo, so balancing a second project does not cost you the first one's. Undo re-reads the timeline when it is done. If a clip could not be put back, it says which, and choosing the command again tries those clips once more.

### Settings

The speech level and the limiter level are asked for each time. These others are set once:

```sh
defaults write com.channelramble.sf-outline-captions.quotes musicLevel -float -37   # music at a fixed level, in place of 24 dB under the speech
defaults write com.channelramble.sf-outline-captions.quotes balanceSnapshot -bool false  # skip the project snapshot
defaults write com.channelramble.sf-outline-captions.quotes openReport -bool false       # do not open the report when a run ends
defaults write com.channelramble.sf-outline-captions.quotes classicBalance -bool true    # balance voices the way versions before 3.0 did
```

With `classicBalance` on, voices are balanced without Loudness: one volume per clip, volume keyframes inside uneven clips, and a Gain effect on quiet speech, with speech aimed lower (louder moments at −15.5 dB). It needs the **Gain** effect to be listed in the Effects browser, so leave the browser on **All Video & Audio**.

Setting a clip takes two to three seconds, so a first balance of a long project takes several minutes. A later run only touches clips that are not yet as they should be.

## Caption a clip

1. In the **timeline at the bottom**, click the body of the clip that contains the speech. Look for a yellow border around it.
2. Hold **Command** and **Shift**, tap **J**, then release. On a Windows keyboard where **Alt** acts as Mac Command, use **Alt + Shift + J**. A small message at the bottom of the screen says `Captioning “clip name”…` and then what was added. Captions usually appear within a few seconds.
3. To correct a word, click the **title clip** above the footage and open **Text** in the inspector at the upper right (**Command–4** shows the inspector). Edit the words between the quotation marks. To change timing, drag an edge of the title in the timeline.

The titles are bold white SF Pro Display with a black outline, and the words sit inside straight double quotation marks, like `"What's going on?"`. Long phrases wrap upward from the bottom of the frame.

### A second listener: Whisper

When [Whisper](https://github.com/ggml-org/whisper.cpp) is on your Mac, every caption is heard twice: by the Mac's own recognizer and by Whisper, both on your Mac like everything else. Whisper's words are used, timed by the first hearing, and the message ends in “(Whisper)”. The one exception: when the Mac's recognizer is fairly sure of a clip but not very sure, its words are kept, because that is where it measured the more reliable of the two.

Measured on 96 clips of fast, casual talk whose captions had been corrected by hand: without Whisper 36 % of the words needed a fix, with it 28 %. On clear talk to a camera Whisper is plainly the better listener: “this port actually works both ways” where the Mac's recognizer heard something else. A caption takes about two seconds instead of one.

Whisper is not part of this download. To add it:

```sh
brew install whisper-cpp
mkdir -p ~/Library/Application\ Support/FCP\ Audio\ Master/models
curl -L -o ~/Library/Application\ Support/FCP\ Audio\ Master/models/ggml-large-v3-q5_0.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-q5_0.bin
```

The model is 1.1 GB. The smaller `ggml-large-v3-turbo-q5_0.bin` (0.6 GB) also works and is a little faster and a little less accurate; the full-size `ggml-large-v3.bin` (3.1 GB) measured no better than the 1.1 GB one. Without Whisper, captions are made by the Mac's recognizer alone, as before.

**The model is only in memory while you are captioning.** The helper loads it at the first caption (that one takes a few seconds longer) and keeps it, about 1.5 GB, so the next captions are quick. It lets go of it when the helper quits: fifteen minutes after your last command, and at once when you quit Final Cut. Whisper runs as a small server that only this Mac can reach, and it cannot outlive the helper.

Settings: `whisper -bool false` switches the second listener off. `whisperTool` and `whisperModel` name another tool or model file. `whisperBelow` and `whisperAbove` set the band of confidence in which the Mac's own words are kept, 0.6 to 0.8 unless you change them; `whisperBelow -float 2` uses Whisper's words for every clip. `FCPAudioMaster --hear <file.wav>` says what Whisper hears in a 16 kHz sound file, to check the set-up.

Each sentence becomes one title. A sentence longer than about 40 characters is split near its middle. A cut that lasts less than a second still gets its caption, because the helper listens to the sentence around the cut and keeps only the words heard inside it.

**Command–Z** removes the captions a keypress added. The clip stays selected, the playhead moves to its first frame, and your clipboard is put back as it was.

The first and last words of a clip are checked twice. The helper hears the sentence around the clip, which is how it gets the words right, and then the clip by itself, which shows which words are really inside the cut. Ordinals are written out ("first", not "1st").

If you always respell a word, tell the helper once, and it writes it your way from then on:

```sh
defaults write com.channelramble.sf-outline-captions.quotes captionSpellings -dict dog dawg little "lil'"
```

No recognizer gets everything. On a hard project (a quiet voice off camera, in a noisy shop) about four captions in ten needed no edit at all. A clear voice near the microphone does much better.

If a caption ever fails to appear, press ⇧⌘J again. A caption that has not finished after 45 seconds is given up on by itself, and `~/Library/Logs/FCP Audio Master.log` records how long each step of every caption took.

A clip that already has its SF Outline captions is left alone, so a second keypress cannot stack duplicates. Delete its captions first to caption it again. The helper goes by the words and where they stand, so a voice-over connected to a captioned clip, or a clip under a captioned voice-over, still gets captions of its own.

The same command is in the menu at **Final Cut Pro → Services → Generate Quoted Captions**. If your Final Cut command set already uses **Command–Shift–J** for another command, remove that binding in **Final Cut Pro → Command Sets → Customize**, or use the Services menu.

## Requirements and limits

- A Mac with Apple silicon and macOS 26 or later. Tested with Final Cut Pro 13.0 on macOS 27.2. Speech is recognized with the on-device model built into macOS. The first use of a language downloads that model once.
- English is the default language. To change it, run `defaults write com.channelramble.sf-outline-captions.quotes language fr-FR` with a locale macOS can transcribe. The audio balance uses the same setting to tell a voice-over from music and to find quiet speech. Set it before balancing footage in another language: with the wrong one, a voice-over is taken for music and turned down, and quiet speech gets no Gain.
- The helper reads the English names of Final Cut's menu commands.
- Final Cut's window must be on the desktop you are looking at while a command runs.
- To caption a clip, it must play at normal speed and be an ordinary video or audio clip. For a compound, multicam or synchronized clip, open it and caption the clip inside.
- The caption title uses **SF Pro Display Bold**, which you can install from [Apple's font page](https://developer.apple.com/fonts/).

## Updating from SF Outline Captions

Run the new **Install.command**. It installs **FCP Audio Master** and removes the old helper app, **SF Outline Quotes**, so the Services menu lists each command once.

What stays the same, so nothing you have set up breaks:

- The Accessibility permission carries over. You do not need to grant it again.
- The ⇧⌘J shortcut, the `defaults write` settings above, and the saved record that Undo Audio Balance uses.
- The caption title is still called **SF Outline**, in **Titles → Outline Captions**. Projects that already use it open as before.

The settings domain keeps its old name, `com.channelramble.sf-outline-captions.quotes`, because macOS ties the permission and the shortcut to it.

## How it works

`Helper/Sources` holds the Swift helper.

**Audio balance.** The balancer reads the whole timeline by copying it (`MixTimeline.swift`), measures each clip's stretch of its media file (`MixLevels.swift`), decides a change per clip (`MixPlan.swift`), and applies it through Final Cut's own commands: **Modify → Adjust Volume**, the Gain effect, and the Audio inspector (`MixDriver.swift`). Final Cut only lets another app select clips it is currently drawing, so the balancer zooms and scrolls the timeline as it goes and puts the view back afterwards. `MixWorkflow.swift` runs and undoes a balance, `MixUndo.swift` keeps each project's undo record, and `MixReport.swift` writes the report. `MixRides.swift` finds the stretches of speech inside a clip and `MixCurve.swift` reads and writes a clip's volume line. Final Cut has no command that sets a volume line, but it will paste one: the balancer copies the clip, rewrites the copy's volume, and uses **Edit → Paste Attributes** with only Volume ticked to put it back on the same clip.

Since 3.0 the voices are balanced with Final Cut's Loudness enhancement. `MixLoudness.swift` holds what Loudness does to a sound at each Amount, measured from an export, and chooses the Amount per clip. `MixDriver.swift` sets it through the Audio inspector and the timeline is read again to confirm every clip.

Loudness, as measured here, is the level of a clip's louder moments: the 90th percentile of 50 ms measurements of the sound between 120 Hz and about 8 kHz. The two channels of a stereo file are added as power, and peaks are taken from the louder channel. Final Cut plays a one-channel file on both sides at half strength, so such a file's peaks count 6 dB lower than they are in the file and its loudness 3 dB lower (measured on an export). Mixing the channels together before measuring, as versions before 2.3 did, reads two matching channels 3 dB too high and reads out-of-phase channels as silence.

Audio is read at the file's own sample rate and measured as it is read, so peaks are the real ones, two readings of a clip agree, and a long clip takes no more memory than a short one.

**Captions.** On each caption keypress the helper:

1. asks Final Cut to copy the selected clip and reads the clip's media file, in and out points, and the timeline's frame rate from the clipboard (`ClipArchive.swift`);
2. transcribes that stretch of the file, with eight seconds of surrounding audio for context, using the system speech recognizer (`Speech.swift`);
3. groups the words into quoted captions and places them on the clip's frames (`Captions.swift`);
4. builds the same clipboard data Final Cut writes when SF Outline titles are copied, with the words and timing filled in (`TitleArchive.swift`), moves the playhead to the start of the clip, and pastes.

After pasting, the helper checks that the new titles sit on the selected clip. If Final Cut put them anywhere else, it removes them and says so.

`Helper/Resources/ConnectedTitle.plist` is the title template. To rebuild it after changing the style, copy one SF Outline title in Final Cut, run `"/Applications/FCP Audio Master.app/Contents/MacOS/FCPAudioMaster" --save-clipboard copied.archive`, then `python3 Tools/make-title-template.py copied.archive Helper/Resources/ConnectedTitle.plist`.

The installer builds the SF Outline title from the Subtitle template inside your copy of Final Cut. `Style/SF Outline.xsl` defines the look. The title is installed here:

```text
~/Movies/Motion Templates.localized/Titles.localized/Outline Captions/SF Outline/
```

The installer also makes SF Outline the default subtitle style, so Final Cut's own **Edit → Generate Captions → Subtitles** uses it too. That built-in command adds no quotation marks. To restore Apple's default, right-click **Titles → Subtitles → Subtitle** and choose **Make Default Subtitle**.

## Checks

Run these from the repository root on a Mac. The style check needs the path to the factory `Subtitle.moti`.

```sh
python3 tests/test_style.py "/path/to/Subtitle.moti"
swiftc -parse-as-library Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions}.swift tests/CaptionTests.swift -o /tmp/caption-tests
/tmp/caption-tests Helper/Resources/ConnectedTitle.plist
swiftc -parse-as-library Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,FinalCut,MixTimeline,MixLevels,MixPlan,MixDriver,MixReport,MixUndo,MixCurve,MixRides,MixLoudness,Speech,Clipboard,LevelsDialog}.swift tests/MixTests.swift -o /tmp/mix-tests
/tmp/mix-tests
```

The helper has flags for trying things without changing a project. Run it as `"/Applications/FCP Audio Master.app/Contents/MacOS/FCPAudioMaster" <flag>`:

- `--check` prints the installed version and whether the Accessibility permission is on.
- `--balance-music-plan <folder>` does the same for **Balance Project Music**.
- `--echo-plan <folder>` does the same for **Reduce Project Echo** and writes `echo-plan.txt`. Add `--echo-amount <number>` to rehearse a given amount.
- `--balance-plan <folder>` rehearses an audio balance on the open project. It measures and writes the report it would produce into that folder, and changes nothing. It also writes `clips.tsv`, every clip's measurements and planned change, and `timeline.archive`, the copy of the timeline it read.
- `--rehearse <folder>` rehearses captions for the selected clip. It writes the recognized words and the titles it would paste into that folder.

`Tools/Plan.swift` plans a balance from a saved `timeline.archive` without contacting Final Cut at all, which is the quickest way to try a change to the meter or the planner against a real project. Build and usage are at the top of the file.
