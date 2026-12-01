# SF Outline Captions

Click a speaking clip in a Final Cut Pro timeline and press **Command–Shift–J (⇧⌘J)**. Editable titles appear above the clip with the spoken words inside straight double quotation marks, like `"What's going on?"`, in bold white SF Pro Display with a black outline. Long phrases wrap upward from the bottom of the frame.

The words are recognized on your Mac. A cut that lasts less than a second still gets its caption, because the helper listens to the sentence around the cut and keeps only the words heard inside it.

## Caption one clip

1. In the **timeline at the bottom**, click the body of the clip that contains the speech. Look for a yellow border around it.
2. Hold **Command** and **Shift**, tap **J**, then release. On a Windows keyboard where **Alt** acts as Mac Command, use **Alt + Shift + J**. A small message at the bottom of the screen says `Captioning “clip name”…` and then what was added. Captions usually appear within a few seconds.
3. To correct a word, click the **title clip** above the footage and open **Text** in the inspector at the upper right (**Command–4** shows the inspector). Edit the words between the quotation marks. To change timing, drag an edge of the title in the timeline.

Each sentence becomes one title. A sentence longer than about 40 characters is split near its middle. **Command–Z** removes the captions a keypress added. The clip stays selected, the playhead moves to its first frame, and your clipboard is put back as it was.

The same command is in the menu at **Final Cut Pro → Services → Generate Quoted Captions**.

A clip that already has SF Outline captions is left alone, so a second keypress cannot stack duplicates. Delete its captions first to caption it again.

## Install

1. Download the ZIP from [GitHub Releases](https://github.com/channelramble/sf-outline-captions/releases/latest), extract it, and double-click **Install.command**. It installs the SF Outline title, the helper app **SF Outline Quotes**, and the ⇧⌘J shortcut.
2. In **System Settings → Privacy & Security → Accessibility**, turn on **SF Outline Quotes**. The helper needs this to read the selected clip and paste the titles. An installation that already had the permission keeps it.
3. If Final Cut Pro was open during installation, reopen it once so it loads the shortcut.

The helper runs only while it captions a clip. macOS starts it when you press the shortcut and it quits a moment after the captions appear. Nothing stays running in the background.

If your Final Cut command set already uses **Command–Shift–J** for another command, remove that binding in **Final Cut Pro → Command Sets → Customize**, or use the Services menu.

The release helper is signed with an Apple Development certificate. It has not been notarized, so macOS may ask you to approve the downloaded app under **Privacy & Security**.

## Requirements and limits

- A Mac with Apple silicon and macOS 26 or later. Tested with Final Cut Pro 13.0 on macOS 27.2. Speech is recognized with the on-device model built into macOS. The first use of a language downloads that model once.
- English is the default language. To change it, run `defaults write com.channelramble.sf-outline-captions.quotes language fr-FR` with a locale macOS can transcribe.
- The clip must play at normal speed and be an ordinary video or audio clip. For a compound, multicam or synchronized clip, open it and caption the clip inside.
- The helper reads the English names of Final Cut's menu commands.
- The title uses **SF Pro Display Bold**, which you can install from [Apple's font page](https://developer.apple.com/fonts/).

## How it works

`Helper/Sources` holds the Swift helper. On each keypress it:

1. asks Final Cut to copy the selected clip and reads the clip's media file, in and out points, and the timeline's frame rate from the clipboard (`ClipArchive.swift`);
2. transcribes that stretch of the file, with eight seconds of surrounding audio for context, using the system speech recognizer (`Speech.swift`);
3. groups the words into quoted captions and places them on the clip's frames (`Captions.swift`);
4. builds the same clipboard data Final Cut writes when SF Outline titles are copied, with the words and timing filled in (`TitleArchive.swift`), moves the playhead to the start of the clip, and pastes.

After pasting, the helper checks that the new titles sit on the selected clip. If Final Cut put them anywhere else, it removes them and says so.

`Helper/Resources/ConnectedTitle.plist` is the title template. To rebuild it after changing the style, copy one SF Outline title in Final Cut, run `"/Applications/SF Outline Quotes.app/Contents/MacOS/SFOutlineQuotes" --save-clipboard copied.archive`, then `python3 Tools/make-title-template.py copied.archive Helper/Resources/ConnectedTitle.plist`.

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
```

To rehearse on a real timeline without changing it, select a clip and run the helper with `--rehearse <folder>`. It writes the recognized words and the titles it would paste into that folder.
