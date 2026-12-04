# FCP Audio Master

A Final Cut Pro extension that mixes a project's audio, sets the music under the voices, and writes captions automatically. It adds four commands to **Final Cut Pro → Services**:

| Command | What it does |
| --- | --- |
| **Balance Project Audio** | Audio mixing. Every speaking clip is brought to one level, and a clip with quiet parts and loud parts is evened out inside. It never touches music. |
| **Balance Project Music** | Music mixing. Every music track is set under the speech. It never touches anything else. |
| **Undo Audio Balance** | Puts every clip back as it was before either balance. |
| **Generate Quoted Captions** (⇧⌘J) | Automatic captions. Transcribes the selected clip on your Mac and adds editable titles with the spoken words in quotation marks. |

Everything runs on your Mac. Nothing is uploaded.

This project was called SF Outline Captions before version 2.2. See [Updating from SF Outline Captions](#updating-from-sf-outline-captions).

## Install

1. Download the ZIP from [GitHub Releases](https://github.com/channelramble/FCP-AUDIO-MASTER/releases/latest), extract it, and double-click **Install.command**. It installs the helper app **FCP Audio Master**, the SF Outline caption title, and the ⇧⌘J shortcut.
2. In **System Settings → Privacy & Security → Accessibility**, turn on **FCP Audio Master**. The helper needs this to read the timeline, adjust clip volume and paste titles.
3. If Final Cut Pro was open during installation, reopen it once so it loads the shortcut.

The helper runs only while one of its commands is working. macOS starts it when you choose a command and it quits a moment after it finishes. Nothing stays running in the background.

The release helper is signed with an Apple Development certificate. It has not been notarized, so macOS may ask you to approve the downloaded app under **Privacy & Security**.

## Mix a project's audio

Voices and music have a command each, and neither changes what the other one sets. Balance the voices when the talking is in place. Balance the music when the music is in. Run either one again whenever you like: a clip that is already at its level is left alone.

Open the project and choose **Final Cut Pro → Services → Balance Project Audio** or **Balance Project Music**. Nothing needs to be selected. Leave Final Cut alone while it works. A message at the bottom of the screen shows progress, and a long video takes several minutes. Choosing the command again stops it and puts the timeline's zoom, scroll position and panels back.

If Final Cut has a window open that blocks its menus, such as Media Import after a phone or camera is plugged in, the command says which window it is and changes nothing. Close the window and choose the command again.

Both commands measure the actual sound of every clip, so footage from different microphones is handled clip by clip. A stereo clip is measured one channel at a time, so its peaks are the ones Final Cut's meters show. A recording with a single channel is measured the way Final Cut plays it: on both sides, each 6 dB lower than in the file.

### Balance Project Audio: the voices

- **Speech** is brought to one level, with peaks around −6 to −3 dB on Final Cut's meters and nothing that lasts above −1 dB. The crests of taps, bumps and hard consonants, a hundredth of a second in a whole clip, are let through and clipped: that cannot be heard, and holding a whole clip down for them would leave its speech far too quiet.
- **A clip with quiet parts and loud parts is evened out inside.** One volume cannot serve such a clip: set for the loud part, the quiet part stays quiet. So the clip is split at its pauses, each stretch of speech is measured and set as if it were a clip of its own, and the clip's volume moves from one stretch to the next inside the pause between them. You see this as keyframes on the clip's volume line. They stay with the pieces when you cut the clip later.
- **Quiet speech already at Final Cut's +12 dB limit** gets a Gain effect, but only where speech recognition hears real words and the background noise would stay low. Inside a clip that is evened out, one Gain effect lifts the whole clip and the volume line comes down by the same amount everywhere else, so only the quiet stretches end up louder.
- **A voice-over** recorded as a sound file is a voice, not music. A sound file with the pauses of talking is checked with speech recognition, and when it hears steady, clear words the clip is balanced as speech. Give a clip the Music role to make sure it is always treated as music.
- **Clips without speech** are never raised. Loud ones are lowered. Room tone between two sentences follows the speech around it, so it does not swell and sink.
- **Loudness** is switched off on clips that have it, so their measured level is the real one. Voice Isolation is left on. A clip whose Loudness cannot be switched off is left as it is, and the report names it.

### Balance Project Music: the music

- **Music** (sound files of eight seconds or longer, and shorter pieces cut from the same files) is set about 24 dB under the speech: audible, in the background.
- **A track cut into pieces** gets one volume for all its pieces, taken from the longest one. A quiet ending is not raised while the rest is lowered, so there is no jump at a cut.
- Each track is also measured in the range where voices sit, 300 to 3400 Hz. A track that is busy there is set up to 3 dB lower, so it does not compete with the words. A track with little there is set slightly higher.

### What it leaves alone

Muted clips, clips with a speed change, and sound effects stay as they are. So does a clip with volume keyframes of your own: only keyframes the balancer made itself are ever replaced, and once you change those by hand they count as yours. Stray words stay too: a clip under 1.5 seconds that is very quiet is not raised.

### Snapshot, report and undo

Before changing anything, each command takes a **snapshot of the project** in the same event. When it finishes, it re-reads the timeline to confirm each change and opens a report from `~/Movies/Audio Balance Reports`. The music command's report lists the music it set. The audio command's report lists:

- every change;
- what could not be fixed: clips still quiet, recordings that distorted at the source, clips with a quiet part and a loud part;
- a review of the edit: flash clips, reused footage, titles on screen at the same time, unfinished auditions, clips with sound on one side only, and clips whose left and right channels cancel each other on a phone speaker.

Times in the report are the timecodes Final Cut shows, so you can type one into the timecode display to jump to the clip.

**Final Cut Pro → Services → Undo Audio Balance** puts back the volume, Gain amount and Loudness setting of every clip either command changed in the open project, voices and music alike, and takes off the volume keyframes the balancer made. If you balanced the project more than once, it returns each clip to how it was before the first run. Each project keeps its own undo, so balancing a second project does not cost you the first one's. Undo re-reads the timeline when it is done. If a clip could not be put back, it says which, and choosing the command again tries those clips once more.

### Change the levels

Set any of these and run the balance again:

```sh
defaults write com.channelramble.sf-outline-captions.quotes musicLevel -float -37   # louder music (default -39)
defaults write com.channelramble.sf-outline-captions.quotes speechLevel -float -16  # default -15.5
defaults write com.channelramble.sf-outline-captions.quotes balanceSnapshot -bool false  # skip the project snapshot
defaults write com.channelramble.sf-outline-captions.quotes keepLoudness -bool true      # leave clips with Loudness on untouched
defaults write com.channelramble.sf-outline-captions.quotes openReport -bool false       # do not open the report when a run ends
defaults write com.channelramble.sf-outline-captions.quotes evenOutClips -bool false     # one volume per clip: no evening out inside clips
```

With `evenOutClips` switched off, the next **Balance Project Audio** also puts clips it evened out earlier back on one volume and takes their keyframes off.

The Gain step needs the **Gain** effect to be listed in the Effects browser, so leave the browser on **All Video & Audio**. The balancer opens and closes the browser itself.

## Caption a clip

1. In the **timeline at the bottom**, click the body of the clip that contains the speech. Look for a yellow border around it.
2. Hold **Command** and **Shift**, tap **J**, then release. On a Windows keyboard where **Alt** acts as Mac Command, use **Alt + Shift + J**. A small message at the bottom of the screen says `Captioning “clip name”…` and then what was added. Captions usually appear within a few seconds.
3. To correct a word, click the **title clip** above the footage and open **Text** in the inspector at the upper right (**Command–4** shows the inspector). Edit the words between the quotation marks. To change timing, drag an edge of the title in the timeline.

The titles are bold white SF Pro Display with a black outline, and the words sit inside straight double quotation marks, like `"What's going on?"`. Long phrases wrap upward from the bottom of the frame.

Each sentence becomes one title. A sentence longer than about 40 characters is split near its middle. A cut that lasts less than a second still gets its caption, because the helper listens to the sentence around the cut and keeps only the words heard inside it.

**Command–Z** removes the captions a keypress added. The clip stays selected, the playhead moves to its first frame, and your clipboard is put back as it was.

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

Loudness is the level of a clip's louder moments: the 90th percentile of 50 ms measurements of the sound between 120 Hz and about 8 kHz. The two channels of a stereo file are added as power, and peaks are taken from the louder channel. Final Cut plays a one-channel file on both sides at half strength, so such a file's peaks count 6 dB lower than they are in the file and its loudness 3 dB lower (measured on an export). Mixing the channels together before measuring, as versions before 2.3 did, reads two matching channels 3 dB too high and reads out-of-phase channels as silence.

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
swiftc -parse-as-library Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,FinalCut,MixTimeline,MixLevels,MixPlan,MixDriver,MixReport,MixUndo,MixCurve,MixRides,Speech,Clipboard}.swift tests/MixTests.swift -o /tmp/mix-tests
/tmp/mix-tests
```

The helper has flags for trying things without changing a project. Run it as `"/Applications/FCP Audio Master.app/Contents/MacOS/FCPAudioMaster" <flag>`:

- `--check` prints the installed version and whether the Accessibility permission is on.
- `--balance-music-plan <folder>` does the same for **Balance Project Music**.
- `--balance-plan <folder>` rehearses an audio balance on the open project. It measures and writes the report it would produce into that folder, and changes nothing. It also writes `clips.tsv`, every clip's measurements and planned change, and `timeline.archive`, the copy of the timeline it read.
- `--rehearse <folder>` rehearses captions for the selected clip. It writes the recognized words and the titles it would paste into that folder.

`Tools/Plan.swift` plans a balance from a saved `timeline.archive` without contacting Final Cut at all, which is the quickest way to try a change to the meter or the planner against a real project. Build and usage are at the top of the file.
