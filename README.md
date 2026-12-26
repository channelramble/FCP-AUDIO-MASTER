# FCP Toolkit

Tools for Final Cut Pro, in one helper app. It cuts raw footage into a first edit, mixes a project's audio, sets the music under the voices, takes a room's echo off the voices, and writes captions automatically. It adds seven commands to **Final Cut Pro → Services**:

| Command | What it does |
| --- | --- |
| **Editing Assistant** | A first cut of raw footage. Asks what type of video you are editing, listens to the clips you select, and hands you the result as a new project. **Tech** is for a video made at the desk: one person, one device, every line said until it was right. It keeps the last good take of every line and takes out what does not carry the video. **Vlog** is for a day out with friends. It cuts by whole exchanges and needs Claude Code or Codex on your Mac. By default it keeps rejected clips in the timeline with playback disabled. |
| **Balance Project Audio** | Audio mixing. Every speaking clip is brought to one level with Final Cut's own Loudness, set for each clip, under a limit you choose. It never touches music. |
| **Balance Project Music** | Music mixing. Every music track is set under the speech. It never touches anything else. |
| **Reduce Project Echo** | Echo. Measures how echoey the room of your recordings is and sets Final Cut's own Voice Isolation on every speaking clip, at an amount you confirm. |
| **Undo Audio Balance** | Puts every clip back as it was before any of the three. |
| **Generate Quoted Captions** (⇧⌘J) | Automatic captions. Transcribes the selected clip on your Mac and adds editable titles with the spoken words in quotation marks. |
| **Customize Captions…** | Preview a font, style and size and optionally turn on AI review. |

Your audio and video stay on this Mac. When Editing Assistant asks Claude or ChatGPT to make a cut, it sends the transcript, clip names and your note. **Generate Quoted Captions** works locally by default. If you turn on [AI review](#optional-ai-review), it sends the selected clip’s caption text, relative times and any alternative reading to the provider you chose.

Until version 3.5.2 the app was called **FCP Audio Master**, and before 2.2 SF Outline Captions. An installed FCP Audio Master becomes FCP Toolkit with its next update, by itself. Links to the old page on GitHub still work. See [Coming from an older name](#coming-from-an-older-name).

## Install

1. Open [the latest release](https://github.com/channelramble/FCP-TOOLKIT/releases/latest) and download the file named **FCP-Toolkit-….zip** under Assets. (The file FCP-Audio-Master-….zip beside it is what older versions update themselves from: the same app under its former name. The two files called “Source code”, and the green Code button, hold no app.) Extract it and double-click **Install.command**. The release is signed but not notarized by Apple, so the first time macOS says it was not opened. Click **Done**, open **System Settings → Privacy & Security**, scroll down to **Security**, click **Open Anyway** beside Install.command, and double-click it again.
2. A Terminal window shows what the installer does. If macOS asks whether Terminal may access files in your Downloads folder, click **Allow**: the installer reads the app from there.
   - installs the SF Outline caption title;
   - installs the helper app **FCP Toolkit** in Applications;
   - makes SF Outline the default subtitle and sets the ⇧⌘J shortcut. macOS may ask whether Terminal may access data from other apps: that is about these two of Final Cut's settings, and either answer is fine;
   - as its last step, fetches the speech model for captions (1.1 GB, once), with a bar that shows how far it is. You can stop that with Control-C: everything else is already installed, captions work without the model, and running the installer again carries on where it stopped.
3. Before the download starts, the window lists **what is left to do on your Mac**. For a new installation that is:
   - approve the helper app, with **Open Anyway** in the same place as in step 1;
   - turn on **FCP Toolkit** in **System Settings → Privacy & Security → Accessibility**. The helper needs this to read the timeline, adjust clips and paste titles;
   - quit and reopen Final Cut Pro if it was open, so that it loads the commands and the shortcut;
   - if the window says that SF Pro is not on this Mac, install it from [Apple's font page](https://developer.apple.com/fonts/), or choose another font with **Customize Captions…**.

Nothing else has to be installed: the release carries everything it needs, including [Whisper](https://github.com/ggml-org/whisper.cpp) for captions. For vlog cuts or optional AI caption review, install and sign in to [Claude Code or Codex](#who-decides).

Running the installer again never does harm. It repairs what is missing, and an app that is newer than the one it carries, because it updated itself, is kept.

### Updates

From version 3.3 the helper keeps itself up to date. Once a day, after one of its commands, it asks GitHub whether there is a newer release. If there is, it fetches it in the background and puts it in place when it would be quitting anyway: fifteen minutes after your last command, or when you quit Final Cut. A message says “FCP Toolkit updated itself to …”, and the next command runs the new version. Nothing is interrupted: an edit that is running is finished first, also when you quit Final Cut. Your settings, the Accessibility permission and the speech model stay.

- An update is only ever used if it is signed by the same developer as the helper you have, checked against the running helper's own signature, and if it starts and reports the version the release names. Anything else is thrown away and the helper stays as it is. No script from a download is run.
- The request to GitHub carries nothing about you or your Mac.
- `"/Applications/FCP Toolkit.app/Contents/MacOS/FCPToolkit" --update` looks for an update and puts it in place at once. `--check` says whether one is waiting.
- `defaults write com.channelramble.sf-outline-captions.quotes autoUpdate -bool false` switches it off. Then update by downloading the new ZIP and running its **Install.command**. Versions before 3.4.1 need that too when they were installed from a download: macOS runs a downloaded app from a hidden copy of it, and they could not find the way back to the installed one.
- An update replaces the helper app. Should a release ever change the caption title or the shortcut as well, its notes will say to run **Install.command** once.
- A helper you built yourself without a signing certificate does not update itself.

macOS starts the helper when you choose one of its commands. It stays running for fifteen minutes after the last command, so that the next caption starts at once, and quits by itself after that, or as soon as you quit Final Cut.

### What is installed, and how to remove it

| What | Where |
| --- | --- |
| The helper app | `/Applications/FCP Toolkit.app` (or `~/Applications`) |
| The caption title | `~/Movies/Motion Templates.localized/Titles.localized/Outline Captions/SF Outline` |
| The speech model, the records Undo uses, your rules for edits, the tone for bleeps, and an update while it waits | `~/Library/Application Support/FCP Toolkit` |
| Reports of each balance | `~/Movies/Audio Balance Reports` |
| Reports and project files of each edit | `~/Movies/AI Edits` |
| What was heard in raw footage, for a month | `~/Library/Caches/FCP Toolkit` |
| The picks of each edit with your changes, for a month | `~/Library/Application Support/FCP Toolkit/reviews` |
| A log of how long each caption took, with the clip's name and the words of a single caption | `~/Library/Logs/FCP Toolkit.log` |

To uninstall, quit Final Cut, remove the helper app and take **FCP Toolkit** out of the Accessibility list. Keep the **SF Outline** title if projects use it. Keep your edit projects, reports and Application Support folders unless you are sure you no longer need them. Projects with bleeps can still depend on the original path to `Bleep.wav`. That includes the **FCP Audio Master** link or folder left by an upgrade.

## Cut raw footage

1. Put the footage in a project, in the order it was shot. Select the clips you want cut, or nothing for the whole timeline.
2. Choose **Final Cut Pro → Services → Editing Assistant** and say what type of video it is: click **Tech** or **Vlog**. Return is for the one you chose last, and the arrow keys move it to the other one. The next window says what was found and how long it will take, and asks who decides (Claude or ChatGPT, with the model and the effort you like, or this Mac only), whether the video opens with a teaser, how loud the voices should be, whether what goes stays in the timeline switched off, in a vlog whether voices that are hard to hear get captions, and for a note about this video ("keep the whole battery test").
3. Go on working. The helper listens to the footage, about ten times as fast as it plays, and decides.
4. A window opens with the picks: every line of the video in order, and beside it a picture that plays it. **Look them over, change what you like, or nothing at all, and press Make Project.** See [Look over the picks](#look-over-the-picks).
5. The cut arrives as a **new project** beside the first one, named “Your Project – Edit Tech” or “Your Project – Edit Vlog”. Your project is not changed. A report about it lies in **Movies → AI Edits**. It opens by itself when you did not see the picks first, or when something needs your attention.

Choosing the command again while it runs says how far it is, and choosing it once more within a few seconds stops it, unless the project is on its way into Final Cut already. What was heard is kept on your Mac for a month, so a second try on the same footage takes only a few minutes: the time to decide and to measure the voices. A file that was replaced meanwhile is heard again.

Until version 3.5 there was a command for each type, Edit Tech and Edit Vlog. Picks from then open in Editing Assistant too. A keyboard shortcut you had given to one of the two [has to be set again](#coming-from-an-older-name).

### Look over the picks

The window comes up by itself and leaves the keyboard with whatever you are doing. It has a place in the Dock while it is open. Nothing in it has to be touched, and nothing waits for it: captions and balances work meanwhile, and Final Cut is not needed for playing.

- **Keep disabled clips** controls what happens to rejected footage when you press **Make Project**. Turn it off for a continuous cut. Turn it on to keep the extra clips in place so you can select one in Final Cut and press **V** to restore it. Check any attached titles or tones as well. They can have their own disabled state. Disabled clips still take up time. The large clock shows just the picks you can play here. With the box checked, **Timeline** shows the estimated length in Final Cut, including disabled clips.
- The checkbox starts with the setting you chose when you began this edit. Changing it here applies to this project only. You can reopen the saved picks and make the other version without another transcription or another decision about what to keep. New caption text can still need AI proofreading.
- **The Video** is the script of the video as it is now, with its length at the top left. What went lies folded where it was: open it to have a line back. **Worth a Look** lists only the places where the decision was close: lines that went though they were said only once, close calls that stayed, two lines that say nearly the same, and private things said aloud. Its number is how many are still open. **Other Takes** lists only what was said more than once. **Everything** has every line and every shot in it. The search finds words in any take.
- **Takes** of the line you are at stand beside the list in the order they were said, false starts below them. Click one, or press ← or →, and it is in the video and plays with what comes before and after it.
- **The teaser** is the first row. Choose another one, none, or any line of the video.
- **Pauses** at the bottom sets the pace of the whole video: shorter ones make it tighter, longer ones let it breathe.
- **Everything plays as it will be cut**, across all clips and at one loudness. A few things come only with the project: bleeps, captions, the look and the fade of the teaser, the exact voice level, Voice Isolation and the channels you had chosen.
- **Every change is kept at once.** Close the window with **Later** whenever you like. Choose Editing Assistant and the same type of video on the same clips again, and the window after that offers **Open Last Picks**. Picks are kept for a month after you last touched them.
- **Changed your mind in Final Cut?** Stop at the line in the finished project, or select its clip, also one that is switched off, and choose Editing Assistant and its type of video there. **Open Last Picks** opens the picks as that project was made from them, at that line. Change it and press **Make Project** to make a new project beside the first one. The original picks are reused.

| Key | What it does |
| --- | --- |
| Space | Play or stop |
| J K L | Backwards, stop, play and faster |
| ↑ ↓ | The line before, the next line |
| V | Take the line out, or put it back. ⌫ only takes out |
| ← → | The take before, the next take. With ⇧ also the false starts |
| ⇥ | This place is fine, on to the next one worth a look. One you have just come to in the list is played first. ⇧⇥ goes back |
| ↩ | At a place worth a look the same as ⇥ |
| T | Use the line as the teaser |
| / | Hear this line, with a little of what comes before and after it |
| ⌘Z ⇧⌘Z | Undo and redo |
| ⌘F | Find words |
| ⌘1 to ⌘4 | The four lists |
| ⌘↩ | Make Project |

While it plays, the keys are for the line you hear, or have just heard. Everything is in the menus as well, also the parts of a long line and the pauses.

You would rather have the project straight away? Take the check mark off **Show me the picks before the project is made** in the window that comes after the question. The picks are kept then too.

### What you get

- **The cut.** False starts, repeated lines, dead air and what does not carry the video are gone. Pauses that belong to the talk stay. With **Keep disabled clips** on, a vlog also keeps silent stretches of four seconds or more as disabled clips for you to inspect.
- **A teaser**, when you want one: a moment from the video at the very start, in black and white, marked “COMING UP…”, dissolving into the beginning. Claude or ChatGPT chooses it, and the report names other lines that would do. With This Mac only there is none.
- **Voices at one level**, as Balance Project Audio sets them, so you can go straight to the music.
- **A marker** where a line went that was said only once, with the line and the reason: “Cut: “…” – same point again”, and where shots went in which nobody speaks: “Cut: a shot in which nobody speaks – IMG_3, 0:20 long”. The timeline index lists them all. Claude and ChatGPT do not name every such line. The ones they passed over have no marker, but they are in the report. With **Keep disabled clips** on, the cuts have their own disabled clips named “CUT · …” or “CUT · no words”. A marker at the start explains each cut.
- **Bleeps** on slurs, and on the F-word in the teaser. In the window with the picks these words are red. The places come from the transcript, so listen to each; the report lists them.
- **Captions** in a vlog for the voices that are hard to hear, in the font you chose with Customize Captions… Claude or ChatGPT reads them over with the whole conversation in view, which sets many misheard words right.
- **The report**, in **Movies → AI Edits**, together with the project file: lines that went though they were said only once, with the reason, and after a video at the desk those that went without one; shots in which nobody speaks, clips without sound, close calls that stayed, private things said aloud (a phone number, a full name), what else went, and what was not taken over from your timeline. If the project could not be handed over, the report says so at its top, and the project file beside it can be opened by hand.

### Who decides

| In the window | What it takes | What leaves your Mac |
| --- | --- | --- |
| **Claude**, or one of its models by name | [Claude Code](https://claude.com/claude-code), installed and signed in | The text of what was said, the names of the clips, and your note |
| **ChatGPT**, or one of its models by name | [Codex](https://developers.openai.com/codex/cli), installed and signed in | The same |
| **This Mac only** | Nothing | Nothing |

**Signing in needs no Terminal.** When Claude Code or Codex is on the Mac and not signed in, the window has **Sign in to Claude…** or **Sign in to ChatGPT…**: choose it, approve it in your browser, and the window comes back with everything as you left it. When Claude Code is too old, or too old for the model you choose, the window brings it up to date the same way. (One that came from Homebrew is updated there: the window says what to type in Terminal.) A sign-in to Claude Code does not last for ever: when it has run out, the window offers it again. The Claude app has a sign-in of its own: being signed in there does not count for Claude Code. A Codex that came with the ChatGPT app is signed in there.

**The model and the effort** are yours to choose, and are remembered for each type of video. “Default model” is the one the tool takes by itself. The effort is how long it may think, and **High, as it is set, is enough**: over 44 minutes of footage Claude Opus 5.6 took 37 seconds at High, 76 at Extra High and eight and a half minutes at Max, and picked nearly the same lines each time. Max also uses more of your plan. Caption proofreading is capped at High unless the model and effort match your [AI review](#optional-ai-review) choice. The report says who decided, with which model. That can be another one than you chose: when the safeguards of a model flag something that was said, Claude Code and Codex can go on with another one by themselves. The last message says so too.

The oldest that are asked are Claude Code 2.1.101 and Codex 0.145.0. The question counts against your own plan with that service, or costs money when you are signed in with an API key (with Claude up to two dollars for a long shoot at High, and several times that at Max): one question for each edit, with a transcript as long as the footage is, and a second one when there are captions to read over. Codex is asked without your `config.toml`, so a provider set up there is not used. Without either, a tech video can still be cut, with rules learned from finished videos instead of an understanding of what is said: they choose no teaser, read no note, and leave more to fix by hand. A vlog needs one of the two.

### How good is it

The two styles are the author's own, learned from the raw footage of thirteen desk videos and four vlogs laid beside what became of them. Four of the desk videos were kept back until the rules were written. Laid over the author's own cuts of those four, 87 to 92 % of Claude's cut is the same, and 84 to 90 % of ChatGPT's, which takes two or three times as long for it. Over eleven desk videos that ChatGPT cut from beginning to end it was 76 to 94 %, and 88 in the middle. The rules on this Mac reach 88 % when each video is left out of what they learn from, but they understand nothing of what is said. Vlogs are far more a matter of taste: 64 to 77 %, and there the window with the picks is worth the time.

So it is a first cut, not a finished video. What it mostly gets wrong are lines that could go either way: where it calls a decision close, the author had decided otherwise nearly every second time. Those are the places the window lists under **Worth a Look**.

### Make it yours

- Rules of your own go into `edit-tech.md` and `edit-vlog.md` in `~/Library/Application Support/FCP Toolkit`, in plain words ("Never cut the price", "I always say my name in the first line"). They count for more than the built-in ones, which are in [Helper/Resources](Helper/Resources). They are for Claude and ChatGPT; the rules on this Mac do not read them.
- A card of your own for the teaser: call the picture `coming up.png`, in the shape of the video's frame and with a transparent background, and import it into the library, or name another with `defaults write com.channelramble.sf-outline-captions.quotes teaserCard "my card.png"`. `teaserCardPosition "-42.8 40.9"` places it, in percent of the frame's height from the middle.
- A bleep of your own: `defaults write com.channelramble.sf-outline-captions.quotes bleepSound "my bleep.mp3"`, for a sound that is in the library. It is set to the level of the built-in tone, however loud it was made.
- A tool in an unusual place: `defaults write com.channelramble.sf-outline-captions.quotes claudeTool /path/to/claude`, and `codexTool` for Codex.

### What it leaves alone

It cuts video clips with sound that lie in the main storyline at normal speed. A clip without sound, or turned all the way down, has nothing to cut by and stays whole. Connected clips, titles, still images, compound, multicam and synchronized clips, clips with a speed change and clips that are switched off are not taken over; the window and the report say how many there were.

A clip's position and scale, how it is fitted into the frame (Spatial Conform), its roles, volume, Loudness, Voice Isolation and channels come along. Effects, crops, color, transitions and volume keyframes do not, and are counted too: cut first and dress up afterwards. Footage whose frame rate Final Cut had converted to the project's (60 to 59.94, 25 to 24) plays as it was recorded. The order is always the order of your timeline.

## Mix a project's audio

Voices and music have a command each, and neither changes what the other one sets. Balance the voices when the talking is in place. Balance the music when the music is in. Run either one again whenever you like: a clip that is already at its level is left alone.

Open the project and choose **Final Cut Pro → Services → Balance Project Audio** or **Balance Project Music**. Nothing needs to be selected. Leave Final Cut alone while it works: several times in a run it selects the whole timeline for a moment, and a key pressed then would go to every clip. A message at the bottom of the screen shows progress, and a long video takes several minutes. Choosing the command again stops it and puts the timeline's zoom, scroll position and panels back. If one of the clips it is about to set is edited while it is still measuring, it says so and changes nothing: choose it again.

If Final Cut has a window open that blocks its menus, such as Media Import after a phone or camera is plugged in, the command says which window it is and changes nothing. Close the window and choose the command again.

Both commands measure the actual sound of every clip, so footage from different microphones is handled clip by clip. A stereo clip is measured one channel at a time, so its peaks are the ones Final Cut's meters show. A recording with a single channel is measured the way Final Cut plays it: on both sides, each 6 dB lower than in the file. In a recording with more channels or tracks, as audio recorders and some cameras make them, all that hold sound count, and the silent ones do not.

### Balance Project Audio: the voices

The command first asks for two levels, as Final Cut's meters show them: where the **main speech** should sit (−5.5 dB unless you change it) and the **limiter**, the level nothing should go above (−4 dB). The speech can sit at most 8 dB under the limiter: further down Loudness does not bring a voice. Then, for every clip of dialogue:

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

- **Muted clips, silent clips and sound effects** stay as they are. A clip turned down to −50 dB or lower counts as muted.
- **On a clip with volume keyframes of your own**, Loudness is set and the volume is left alone.
- **A clip with a speed change** gets the Amount of the clips from the same recording that play at normal speed, or, when there are none, an Amount worked out from the part of the recording it plays. Music with a speed change is left as it is, and so is a clip whose part cannot be told. The report names them.
- **A sound file that might be someone talking, but could not be listened to** (the Mac's speech recognizer was not there, for example), is left alone by both commands. Taken for music by mistake, a voice-over would be turned far down. The report names such files and says why.
- **Compound, multicam and synchronized clips** hold a timeline of their own. The report names them: open each one and balance inside it.
- **Clips whose file could not be found or read.** The report names those too. When no clip at all can be read, the command says so and changes nothing.

### Snapshot, report and undo

Before changing anything, each command takes a **snapshot of the project** in the same event. When it finishes, it re-reads the timeline to confirm each change and opens a report from `~/Movies/Audio Balance Reports`. The last message says how many clips were set, how many could not be reached, how many were left alone and how many you put in while it was at work. The music command's report lists the music it set, and any it left alone with the reason. The audio command's report lists:

- every change;
- what could not be fixed: clips whose background is too loud to bring the voice all the way up, and recordings that distorted at the source;
- a review of the edit: flash clips, reused footage, titles on screen at the same time, unfinished auditions, clips with sound on one side only, and clips whose left and right channels cancel each other on a phone speaker.

Times in the report are the timecodes Final Cut shows, so you can type one into the timecode display to jump to the clip.

**Final Cut Pro → Services → Undo Audio Balance** puts back the volume, the Loudness setting with its Amount and Uniformity, and the Gain amount of every clip either command changed in the open project, voices and music alike. If you balanced the project more than once, it returns each clip to how it was before the first run. Each project keeps its own undo, so balancing a second project does not cost you the first one's. You can go on editing in between: when you have cut a balanced clip, every piece goes back to what the clip had, and so does a copy of it. That holds for clips balanced with version 3.4.2 or later. In a project balanced with an older version, choose the balance once more before you cut any further. Undo goes back to before the first run, so a volume or Loudness you have set by hand on a balanced clip since then is put back too. Clips that a stopped command never got to are not touched by it. Undo re-reads the timeline when it is done. If a clip could not be put back, it says which, and choosing the command again tries those clips once more.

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
2. Hold **Command** and **Shift**, tap **J**, then release. On a Windows keyboard where **Alt** acts as Mac Command, use **Alt + Shift + J**. A small message at the bottom of the screen says `Captioning “clip name”…` and then what was added. Captions usually appear within a few seconds. A long clip takes longer, about eight seconds for each minute of it. A voice-over, sound detached from its video, and the take an audition shows are captioned the same way.
3. To correct a word, click the **title clip** above the footage and open **Text** in the inspector at the upper right (**Command–4** shows the inspector). Edit the words between the quotation marks. To change timing, drag an edge of the title in the timeline.

The titles are bold white SF Pro Display with a black outline, and the words sit inside straight double quotation marks, like `"What's going on?"`. Words the speaker quotes get single ones inside them. Long phrases wrap upward from the bottom of the frame. In an upright or square video they are set smaller, so that they fit the frame.

### Customize captions

**Final Cut Pro → Services → Customize Captions…** opens a small window:

- **Font** and **Style**: any font on your Mac, as "Avenir Next" and "Heavy".
- **Size**: from 60 % to 200 % of the standard size. The outline grows and shrinks with it.
- A preview of a caption in that font, white with a black outline.

**Save** keeps it for every caption made from then on. **Use Default** goes back to SF Pro Display Bold at the standard size and switches AI review off. The choice is written into each new caption the way Final Cut writes a font you change by hand in the Text inspector, so you can still change any single caption there afterwards. Captions already in your projects, and the SF Outline title itself, are left as they are.

If the chosen font is later removed from the Mac, new captions get SF Pro Display Bold and the message says so. `--check` shows the font in use, and names one that is missing. The setting is `captionFont` (a PostScript name, such as `AvenirNext-Heavy`) and `captionSize` (a percentage) in `com.channelramble.sf-outline-captions.quotes`.

### Optional AI review

In **Customize Captions… → AI review**, choose **GPT-6.3 Astra · Ultra** with Codex or **Claude Opus 5.6 · Max** with Claude Code, then click **Save**. Your signed-in account needs access to the chosen model and effort. Codex must list Ultra for that model. Each review can take several minutes and counts toward your plan or API bill. Choose **Off — this Mac only** to stop sending text.

When you press **⇧⌘J**, the provider gets the words and relative times of the selected clip, including a second transcription when available. Even a misheard line can contain sensitive information. File and project names are left out. The reviewer can correct wording within the existing titles. It cannot listen to the sound, separate overlapping voices or add a missed line. Check names, numbers and jokes in the Text inspector.

If the tool is unavailable, times out, reports a model substitution or returns a malformed answer, the helper uses the local captions. The notice can explain what happened, including a usage limit, a timeout or a sign-in problem. A rehearsal of this command always stays local.

**Editing Assistant** keeps the provider you selected for the edit. It uses the higher effort for its existing transcript review only when its provider, model and effort all match the saved AI review choice. A local edit stays local.

A successful Editing Assistant caption review is saved on your Mac with the picks, including lines that needed no correction. Making another project with the same transcript, model, review settings and caption lines reuses it. If there are new lines to check, those lines go to the chosen provider with the **full transcript** and can use quota. A different transcript, a different review setting or a missing review file can require a fresh review. A failed review will be retried the next time you make a project. The review file expires with the saved picks.

### A second listener: Whisper

Every caption is heard twice: by the speech recognizer built into macOS and by [Whisper](https://github.com/ggml-org/whisper.cpp), which the helper carries inside its app. Both run on your Mac. Whisper's words are used, timed by the first hearing, and the message ends in “(Whisper)”. The one exception: when the Mac's recognizer is fairly sure of a clip but not very sure, its words are kept, because that is where it measured the more reliable of the two.

Measured on 96 clips of fast, casual talk whose captions had been corrected by hand: with the Mac's recognizer alone 36 % of the words needed a fix, with both 27 %. On clear talk to a camera Whisper is plainly the better listener: “this port actually works both ways” where the Mac's recognizer heard something else. A caption takes about two seconds. Captions in Japanese and Chinese are made from the Mac's recognizer alone: Whisper writes those languages without breaks between words, so its words cannot be given their times.

**The speech model is only in memory while you are captioning.** The helper loads it at the first caption, which takes a few seconds longer, and keeps it, about 1.5 GB, so that the next captions are quick. It lets go of it when the helper quits: fifteen minutes after your last command, and at once when you quit Final Cut. Whisper runs as a small server that only this Mac can reach, and it cannot outlive the helper.

The model file (`ggml-large-v3-q5_0.bin`, 1.1 GB) is fetched by the installer into `~/Library/Application Support/FCP Toolkit/models`. Without it captions are made by the Mac's recognizer alone, as before 3.2. To fetch it later, run `Helper/get-model.zsh` from the extracted download, or the installer again. Other whisper.cpp models work too when put in that folder: the smaller `ggml-large-v3-turbo-q5_0.bin` (0.6 GB) is a little faster and a little less accurate, and the full-size `ggml-large-v3.bin` (3.1 GB) measured no better than the 1.1 GB one.

Settings, all with `defaults write com.channelramble.sf-outline-captions.quotes …`:

- `whisper -bool false` switches the second listener off.
- `whisperModel` and `whisperTool` name another model file, or another `whisper-cli` (with its `whisper-server` beside it).
- `whisperBelow` and `whisperAbove` set the band of confidence in which the Mac's own words are kept: 0.6 to 0.8 unless you change them. `whisperBelow -float 2` uses Whisper's words for every clip.

Each sentence becomes one title. A sentence longer than about 40 characters is split near its middle. A cut that lasts less than a second still gets its caption, because the helper listens to the sentence around the cut and keeps only the words heard inside it.

**Command–Z** removes the captions a keypress added. The clip stays selected, the playhead moves to its first frame, and your clipboard is put back as it was.

The first and last words of a clip are checked twice. The helper hears the sentence around the clip, which is how it gets the words right, and then the clip by itself, which shows which words are really inside the cut. Ordinals are written out ("first", not "1st").

### Teach the helper a spelling

Choose **Final Cut Pro → Services → Customize Captions… → Spellings…**. Enter one word under **Heard as** and what you want to see under **Show in captions**. For example, enter `eyephone` and `iPhone`, or `fcp` and `Final Cut Pro`. Click **Done**, then **Save** in Customize Captions.

- Matching ignores case and treats straight and curly apostrophes alike. It works on whole words, so `pod` leaves `podcast` alone. The replacement can be a phrase.
- The helper uses your spellings for new quoted captions and Editing Assistant captions. Existing titles stay as you edited them. This changes the wording of captions only, without training a speech model.
- To remove an entry, use its minus button, then **Done** and **Save**. **Cancel** discards pending changes. **Use Default** leaves your saved spellings in place.
- Spellings previously set with the `captionSpellings` preference are available in the same list. A Terminal command using `-dict` replaces the whole list.

### Timing and line breaks

The helper gives short replies about 0.9 seconds when there is room, keeping each title inside its clip. A faster exchange can require shorter captions. When a line is wide enough to wrap, the helper measures the chosen font and size and tries to break near a pause or between phrases. The title name in the timeline stays on one line. Separate caption commands on different stacked clips can still put titles on top of one another.

No recognizer gets everything. On a hard project (a quiet voice off camera, in a noisy shop) about four captions in ten needed no edit at all. A clear voice near the microphone does much better.

If a caption ever fails to appear, press ⇧⌘J again. A caption that has not finished after 45 seconds is given up on by itself. A long clip gets 15 % of its length on top of that, and the time macOS takes to fetch its speech model for a new language does not count. `~/Library/Logs/FCP Toolkit.log` records how long each step of every caption took.

If Final Cut appears to paste captions in the wrong place, the helper checks the full batch, timing, project and current selection before removing anything. If it cannot verify the batch, it leaves the titles in place and asks you to check them.

A clip that already has its SF Outline captions is left alone, so a second keypress cannot stack duplicates. Delete its captions first to caption it again. The helper goes by the words and where they stand, so a voice-over connected to a captioned clip, or a clip under a captioned voice-over, still gets captions of its own.

The same command is in the menu at **Final Cut Pro → Services → Generate Quoted Captions**. If your Final Cut command set already uses **Command–Shift–J** for another command, remove that binding in **Final Cut Pro → Command Sets → Customize**, or use the Services menu.

## Requirements and limits

- A Mac with Apple silicon and macOS 26 or later, and about 1.6 GB of free disk space for the speech model. Last tried in Final Cut Pro 13.0.1 on macOS 27.2 with version 3.5.0. Speech is recognized with macOS's own model, on your Mac. The first caption in a language fetches that model once, which can take a few minutes, and the message on screen says so.
- English is the default language. To change it, run `defaults write com.channelramble.sf-outline-captions.quotes language fr-FR` with a locale macOS can transcribe. Editing Assistant listens in this language too, though it was only tried in English. The audio balance uses the same setting to tell a voice-over from music and to find quiet speech. Set it before balancing footage in another language: with the wrong one, a voice-over is taken for music and turned down, and quiet speech gets no Gain.
- The helper reads the English names of Final Cut's menu commands.
- Final Cut's window must be on the desktop you are looking at while a command runs.
- To caption a clip, it must play at normal speed and be an ordinary video or audio clip. For a compound, multicam or synchronized clip, open it and caption the clip inside.
- How Final Cut plays files with more than two channels has not been measured, so check the level of such clips by ear after a balance.
- The caption title uses **SF Pro Display Bold**, which you can install from [Apple's font page](https://developer.apple.com/fonts/).

## If something does not work

Start with this, which says what the helper finds on your Mac:

```sh
"/Applications/FCP Toolkit.app/Contents/MacOS/FCPToolkit" --check
```

It prints the version, whether the Accessibility permission is on, the caption font and AI review setting, whether Whisper and its model are ready, which of Claude Code and Codex can be asked, and whether updates are on.

- **The installer stops at “Could not write domain … com.apple.FinalCutApp; exiting”.** Versions before 3.4.1 did, on Macs that do not let Terminal into other apps' data. They stopped before the helper app was installed. Download the latest release and run its **Install.command**: it goes on without that setting. Nothing has to be removed first.
- **The installer says “This is the source code, which holds no app”.** The green Code button and the files called “Source code” give the project without the app in it. Download the file named FCP-Toolkit-….zip from [the latest release](https://github.com/channelramble/FCP-TOOLKIT/releases/latest).
- **The installer says macOS does not let Terminal read the folder.** That is what **Don't Allow** leads to when macOS asks about your Downloads folder, and macOS does not ask twice. Turn the folder on for Terminal in System Settings → Privacy & Security → Files & Folders, or move the extracted folder into your home folder, and run Install.command again.
- **macOS says Install.command or FCP Toolkit was not opened, or that it cannot check it.** The release is signed but not notarized. Click Done, open System Settings → Privacy & Security, scroll down to Security and click Open Anyway beside its name. The button is there for about an hour after macOS has refused to open something: if it is gone, open the app or the installer once more.
- **“macOS did not let Terminal replace” the app.** Move FCP Toolkit from Applications to the Trash (or FCP Audio Master, if that is what the message names) and run the installer again, or allow Terminal in System Settings → Privacy & Security → App Management. Your settings and permissions stay.
- **A command does nothing, or the message says to turn on Accessibility.** Turn **FCP Toolkit** on in System Settings → Privacy & Security → Accessibility. If it is on already, switch it off and on again.
- **The commands are not in Final Cut Pro → Services, or ⇧⌘J does nothing.** Quit and reopen Final Cut once. If they are still missing, run the installer again, and look under System Settings → Keyboard → Keyboard Shortcuts, in Services and in App Shortcuts.
- **“Click a speaking clip in the timeline.”** The clip must be selected in the timeline, with its yellow border, not in the browser.
- **“… is too narrow to work with at this zoom.”** Final Cut does not tell the helper where a clip of only a few pixels is. Zoom in on it with ⌘+ and press ⇧⌘J again.
- **“Fetching Apple's speech model.”** The first caption in a language waits for it, once. You can go on editing. If it fails, check the internet connection and the free space on the Mac.
- **“Could not find the file of …”, “Could not find the media for …” or “Could not read the sound of any clip.”** The drive with your media is not connected, or macOS does not let the helper open its folder: look under System Settings → Privacy & Security → Files & Folders for FCP Toolkit.
- **“Edit Vlog … needs Claude Code or Codex.”** The message says what is missing: neither is on the Mac, or the one that is there does not start, is too old, or came with an app in which nobody is signed in. Where a sign-in or an update from here helps, the window that comes after the question has a button for it. A tech video can be cut without.
- **“Claude Code is still not signed in.”** Nobody approved the page in the browser. It waits for ten minutes. Choose **Sign in to Claude…** once more, or somebody else to decide. Choosing the command twice while it waits stops it.
- **“Claude Code is still being updated.”** The connection is slow, and the update goes on by itself. Choose somebody else for this one, or the command again in a few minutes. Quitting Final Cut does not stop it.
- **“Claude Code switched from … to … for this one.”** Something that was said in the footage was flagged by the safeguards of the model you chose, and Claude Code had another one decide. The cut is as good as that model is. Look it over, or choose the command again.
- **“macOS stopped handing out sound.”** This happens now and then on macOS 27.2, in any command that listens to your clips. Nothing was changed. Choose the command again: the helper has started anew by then.
- **“The Mac's screen is locked.”** Final Cut cannot be reached while the screen is locked. Unlock it and choose the command again.
- **“Close the FCP Toolkit window first.”** A window of the helper, such as Customize Captions or the levels for a balance, is still waiting for an answer. Choosing any of the commands brings it to the front.
- **“Final Cut has its … window open.”** A window such as Media Import is in the way. Close it and choose the command again.
- **Captions never say “(Whisper)”.** `--check` says why: the model is not there yet (run `Helper/get-model.zsh` or the installer again), or the second listener is switched off. On clips where the Mac's recognizer is fairly sure of itself its own words are kept on purpose.
- **A caption is slow.** The first one after a break loads the model. `~/Library/Logs/FCP Toolkit.log` has a line for each step of every caption with the time it took.
- **It does not update itself.** `--check` says why when updates are off. `--update` tries now and says what happened: no newer release, GitHub not reachable, or a download that was not signed as your helper is. `~/Library/Logs/FCP Toolkit.log` keeps a line for each try.
- **A balance changed something you did not want.** Final Cut Pro → Services → Undo Audio Balance puts every clip back, and each run leaves a snapshot of the project in the same event.

## Coming from an older name

**FCP Audio Master** (version 3.3 to 3.5.2) becomes FCP Toolkit with its next update, and there is nothing for you to do. The app in Applications gets the new name when the helper quits after its first command, and the folder with its things moves along. If updates are switched off, or the version is older than that, run the new **Install.command**. It installs **FCP Toolkit** and removes the app under its former names, **FCP Audio Master** and **SF Outline Quotes**, so the Services menu lists each command once.

If you run an installer again, it keeps the newest installed version or the download, whichever is newer. For equal versions the build number breaks the tie. When the two support folders have conflicting tones, separate copies of the same model, or links that could break in a merge, the helper can continue using the earlier folder. Leave both in place.

These settings and project resources carry over.

- The Accessibility permission carries over. You do not need to grant it again.
- The ⇧⌘J shortcut, the `defaults write` settings above, the speech model, your rules for edits, and the saved records that Undo Audio Balance uses.
- The caption title is still called **SF Outline**, in **Titles → Outline Captions**. Projects that already use it open as before.

In 3.6, **Editing Assistant** replaces Edit Tech and Edit Vlog. It asks which type of video you’re editing. If you had given one of the two a keyboard shortcut of your own, give it to Editing Assistant in **System Settings → Keyboard → Keyboard Shortcuts → Services**. If the Services menu still shows the old commands, quit Final Cut and open it again.

The settings domain keeps its old name, `com.channelramble.sf-outline-captions.quotes`, because macOS ties the permission and the shortcut to it.

## How it works

`Helper/Sources` holds the Swift helper.

**Edits.** Editing Assistant asks what type of video it is (`EditStyleDialog.swift`), copies the selected clips and reads which files they are, and which part of each is used (`EditSource.swift`). Then it works without Final Cut:

1. `EditListen.swift` hears every recording twice, as captions do: Whisper for the wording, asked to write down false starts as well, and Apple's recognizer for the place of each word. `EditSound.swift` finds the runs of sound between pauses of 0.3 seconds or more, and the lines said too quietly to count as sound. These phrases, numbered, are the transcript.
2. `EditJudge.swift` hands the transcript and the rules of the style (`Helper/Resources/edit-tech.md`, `edit-vlog.md`) to Claude Code or Codex in an empty folder, without any tools, and gets back the numbers of the phrases that stay, with a reason for lines that were said only once and go. `EditModel.swift` decides on this Mac alone.
3. `EditReview.swift` puts the phrases together into lines with their takes, and `ReviewWindow.swift` shows them. The window is a second copy of the helper, so that nothing that happens in it can stop a command. It plays the footage itself (`ReviewPlayer.swift`), and every change is written to a folder of its own (`EditReviews.swift`).
4. `EditPlan.swift` turns the numbers into pieces: 0.06 seconds before a sound and 0.08 after it, pauses up to 0.85 seconds left alone (in a vlog 0.1, 0.2 and 1.8). `EditCaptions.swift` picks the voices that need a caption, `MixLoudness.swift` sets the levels, and `EditProject.swift` writes everything as a Final Cut project file (FCPXML).
5. `EditLibrary.swift` checks that file against Final Cut's own description of the format, hands it over in the background, and waits until the new project is in its event.

**Audio balance.** The balancer reads the whole timeline by copying it (`MixTimeline.swift`), measures each clip's stretch of its media file (`MixLevels.swift`), decides a change per clip (`MixPlan.swift`), and applies it through Final Cut's own commands: **Modify → Adjust Volume**, the Gain effect, and the Audio inspector (`MixDriver.swift`). Final Cut only lets another app select clips it is currently drawing, so the balancer zooms and scrolls the timeline as it goes and puts the view back afterwards. `MixWorkflow.swift` runs and undoes a balance, `MixUndo.swift` keeps each project's undo record, and `MixReport.swift` writes the report. `MixRides.swift` finds the stretches of speech inside a clip and `MixCurve.swift` reads and writes a clip's volume line. Final Cut has no command that sets a volume line, but it will paste one: the balancer copies the clip, rewrites the copy's volume, and uses **Edit → Paste Attributes** with only Volume ticked to put it back on the same clip.

Since 3.0 the voices are balanced with Final Cut's Loudness enhancement. `MixLoudness.swift` holds what Loudness does to a sound at each Amount, measured from an export, and chooses the Amount per clip. `MixDriver.swift` sets it through the Audio inspector and the timeline is read again to confirm every clip.

Loudness, as measured here, is the level of a clip's louder moments: the 90th percentile of 50 ms measurements of the sound between 120 Hz and about 8 kHz. The two channels of a stereo file are added as power, and peaks are taken from the louder channel. Final Cut plays a one-channel file on both sides at half strength, so such a file's peaks count 6 dB lower than they are in the file and its loudness 3 dB lower (measured on an export). Mixing the channels together before measuring, as versions before 2.3 did, reads two matching channels 3 dB too high and reads out-of-phase channels as silence.

Audio is read at the file's own sample rate and measured as it is read, so peaks are the real ones, two readings of a clip agree, and a long clip takes no more memory than a short one.

**Captions.** On each caption keypress the helper:

1. asks Final Cut to copy the selected clip and reads the clip's media file, in and out points, and the timeline's frame rate from the clipboard (`ClipArchive.swift`);
2. transcribes that stretch of the file, with eight seconds of surrounding audio for context, using the system speech recognizer (`Speech.swift`);
3. groups the words into quoted captions and places them on the clip's frames (`Captions.swift`);
4. builds the same clipboard data Final Cut writes when SF Outline titles are copied, with the words and timing filled in (`TitleArchive.swift`), moves the playhead to the start of the clip, and pastes.

Between steps 2 and 3 the clip is also heard by Whisper (`SecondOpinion.swift`): the helper starts whisper.cpp's server from inside its own app, on a port only this Mac can reach, sends it the clip, and takes its words unless the first recognizer's confidence says its own are the better ones. Whisper's words are given the times of the words both heard, so the captions land where the words are said.

After pasting, the helper checks that the new titles sit on the selected clip. If Final Cut put them anywhere else, it removes them and says so.

`Helper/Resources/ConnectedTitle.plist` is the title template. To rebuild it after changing the style, copy one SF Outline title in Final Cut, run `"/Applications/FCP Toolkit.app/Contents/MacOS/FCPToolkit" --save-clipboard copied.archive`, then `python3 Tools/make-title-template.py copied.archive Helper/Resources/ConnectedTitle.plist`.

The installer builds the SF Outline title from the Subtitle template inside your copy of Final Cut. `Style/SF Outline.xsl` defines the look. The title is installed here:

```text
~/Movies/Motion Templates.localized/Titles.localized/Outline Captions/SF Outline/
```

The installer also makes SF Outline the default subtitle style, so Final Cut's own **Edit → Generate Captions → Subtitles** uses it too. That built-in command adds no quotation marks. To restore Apple's default, right-click **Titles → Subtitles → Subtitle** and choose **Make Default Subtitle**.

## Building it yourself

```sh
Tools/build-whisper.zsh Helper/whisper     # whisper.cpp's server and command-line tool, pinned to the tested version
FCP_TOOLKIT_SIGN_ID="<your signing identity>" Helper/build.zsh "/tmp/FCP Toolkit.app"
Tools/make-release.zsh /tmp/release "/tmp/FCP Toolkit.app"
```

`build-whisper.zsh` needs git, cmake and ninja. It builds two programs that link against nothing but macOS itself, and `Helper/build.zsh` puts them inside the app and signs them with it. Development builds can use Homebrew `whisper-cpp` when the bundled programs are absent. Release packaging requires both bundled programs and the licence. Without a signing identity the build is signed ad hoc, and macOS will ask for the Accessibility permission again after every build.

Use an empty folder on a local volume that supports hard links for packaging. Both the current and the legacy update archive are extracted, checked and compared with the signed app before either is delivered. The packager refuses to overwrite existing output files.

## Credits and licences

- Captions use [whisper.cpp](https://github.com/ggml-org/whisper.cpp) by the ggml authors, MIT licence. Its licence text is inside the app, in `Contents/Resources/whisper.cpp-LICENSE.txt`.
- The speech model is OpenAI's Whisper large-v3, MIT licence, in the quantized form published for whisper.cpp. The installer fetches it from [Hugging Face](https://huggingface.co/ggerganov/whisper.cpp) and checks it against a known checksum.
- The caption title uses Apple's SF Pro Display, which is Apple's and is not included.

## Checks

Run these from the repository root on a Mac. None of them needs Final Cut Pro open or changes anything on the Mac.

```sh
tests/run.zsh                # offline checks, including the model installer and a synthetic XML title
tests/run.zsh caption plan   # only some of them: the head of the script lists all
```

Whole balances, echo runs and Undo are checked against a stand-in for Final Cut Pro (`tests/StandIn.swift`): a timeline that is read, changed, cut and stopped halfway like a real one.

Test both release archives and failure recovery with `tests/test-package.zsh "/tmp/FCP Toolkit.app"`. With the same `FCP_TOOLKIT_SIGN_ID` as the build, run `tests/test-signed-update.zsh "/tmp/FCP Toolkit.app"` to check the real signature, replacement and rollback code on temporary copies, including a manual installation during rollback. Neither test installs the helper.

Two more checks need the `Subtitle.moti` from inside your copy of Final Cut Pro. The first checks the caption title. The second runs `Install.command` through a new Mac, one that keeps Terminal out of Final Cut's settings, one that holds the downloaded app back, one with the app under its former names and others, each in a temporary home folder:

```sh
python3 tests/test_style.py "/path/to/Subtitle.moti"
tests/test-installer.zsh "/path/to/Subtitle.moti" "/tmp/FCP Toolkit.app"
```

The helper has flags for trying things without changing a project. Run it as `"/Applications/FCP Toolkit.app/Contents/MacOS/FCPToolkit" <flag>`:

- `--check` prints the installed version, whether the Accessibility permission is on, whether Whisper and its model are ready, the caption font and AI review setting, which of Claude Code and Codex can be asked, and whether an update is waiting.
- `--update` looks for a newer release now and puts it in place.
- `--customize-captions [picture.png]` opens the Customize Captions window, or saves a picture of it.
- `--hear <file.wav>` says what Whisper hears in a 16 kHz sound file, through the same server the captions use.
- `--balance-plan <folder>` rehearses an audio balance on the open project. It measures and writes the report it would produce into that folder, and changes nothing. It also writes `clips.tsv`, every clip's measurements and planned change, and `timeline.archive`, the copy of the timeline it read.
- `--balance-music-plan <folder>` does the same for **Balance Project Music**.
- `--echo-plan <folder>` does the same for **Reduce Project Echo** and writes `echo-plan.txt`. Add `--echo-amount <number>` to rehearse a given amount.
- `--edit-tech-plan <folder>` and `--edit-vlog-plan <folder>` rehearse an edit of the selected clips: the report, the project file and `timeline.archive` go into that folder, and Final Cut gets nothing. Without `-plan` and a folder they do the real thing. `--no-window` takes the choices of the last edit instead of asking, and makes the project without showing the picks. With `--picks-window` as well, the picks are shown.
- `--edit-picks <folder>` makes the project of the picks in a folder (those of the last month are in `~/Library/Application Support/FCP Toolkit/reviews`), as **Make Project** does.
- `--ask-edit [picture.png]` asks what type of video it is and says what was chosen, or saves a picture of that window. `--ask-edit-tech <picture.png>` and `--ask-edit-vlog <picture.png>` save one of the window that comes after it.
- `--rehearse <folder>` rehearses captions for the selected clip. It writes the recognized words and the titles it would paste into that folder.

`Tools/Plan.swift` plans a balance from a saved `timeline.archive` without contacting Final Cut at all, which is the quickest way to try a change to the meter or the planner against a real project. Build and usage are at the top of the file.
