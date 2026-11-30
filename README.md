# SF Outline Captions

Select a speaking clip in Final Cut Pro and press **Command–Shift–J (⇧⌘J)**. Final Cut transcribes the clip and SF Outline Quotes puts straight double quotation marks around each phrase, including its punctuation. The result looks like `"I just left here last night."` in bold white SF Pro Display with a black outline. Long phrases wrap upward from the bottom of the frame.

## Caption one clip

1. Open the project you want to edit. In the **timeline at the bottom**, click the body of the video or audio clip containing the speech. Look for a yellow border around that clip.
2. Hold **Command** and **Shift**, tap **J**, then release. On a Windows keyboard where **Alt** acts as Mac Command, use **Alt + Shift + J**. Keep Final Cut in front to watch the titles appear. If you switch projects or restart Final Cut before the quotes appear, return to the project and select the original speaking clip. The helper resumes its pending titles. You can also press the shortcut again to finish that clip. The helper uses the language already selected in Final Cut’s Spoken Language dialog. On first use, Final Cut may need to download its speech model.
3. Click the timeline ruler above one of the new title clips to see the quoted phrase in the viewer.
4. To correct a word, click that **title clip** above the footage. Open **Text** in the inspector at the upper right. If the inspector is hidden, press **Command–4** to show it. Click between the quotation marks and edit the words. To adjust timing, drag an edge of the title in the timeline.

For captions you already generated, select one or more **SF Outline** titles and press **Command–Shift–J** to quote just those titles. To quote all generated SF Outline titles in the open project, click the **quotation-bubble icon in the Mac menu bar** and choose **Quote Existing Titles in This Timeline**. Both commands recognize existing quotation marks. The quotation-bubble icon shows an ellipsis while the helper works. Open its menu for progress or the result of the last run.

## Install

1. Download the **SF-Outline-Captions** ZIP from [GitHub Releases](https://github.com/channelramble/sf-outline-captions/releases/latest), extract it, and double-click **Install.command**. It installs the title, starts **SF Outline Quotes**, and selects SF Outline as the default when the current default is Apple’s subtitle title.
2. In **System Settings → Privacy & Security → Accessibility**, turn on **SF Outline Quotes**. If it’s missing, use **+** to add the installed app from **Applications** or your user’s **Applications** folder. The helper uses this permission to edit the generated title text in Final Cut.
3. If Final Cut uses a different title, open **Titles → Outline Captions**, right-click **SF Outline**, and choose **Make Default Subtitle**.
4. The helper listens for the shortcut while Final Cut is in front. To start it automatically on future logins, click its quotation-bubble menu and choose **Open at Login**. You can also open **SF Outline Quotes** from Applications at any time.

The release helper is signed with an Apple Development certificate. It has not been notarized. macOS may ask you to approve a downloaded app under **Privacy & Security**.

Native speech generation requires a supported Final Cut Pro release on Apple silicon. The quote helper uses the English Final Cut interface. The title uses **SF Pro Display Bold**, which you can activate in Font Book. [Apple’s subtitle guide](https://support.apple.com/guide/final-cut-pro/verd6d52c4e8/mac) · [SF Pro fonts](https://developer.apple.com/fonts/)

## Source and verification

The installer uses the factory Subtitle template from your installed copy of Final Cut. It preserves the text layer, aspect-ratio settings, and timing, and installs the styled title in this folder.

```text
~/Movies/Motion Templates.localized/Titles.localized/Outline Captions/SF Outline/
```

`Style/SF Outline.xsl` defines the styling. `Helper/Sources` contains the Swift menu-bar app. The release ZIP includes the compiled helper. Installing from a source checkout builds the helper with the Xcode Command Line Tools. To restore Apple’s default title, right-click **Titles → Subtitles → Subtitle** and choose **Make Default Subtitle**. Existing projects use the installed SF Outline title to render.

Run the checks from the repository root on a Mac. Supply the path to the factory Subtitle.moti for the style checks.

```sh
python3 tests/test_style.py "/path/to/Subtitle.moti"
swiftc -parse-as-library Helper/Sources/CaptionText.swift tests/CaptionTextTests.swift -o /tmp/sf-outline-text-tests
/tmp/sf-outline-text-tests
swiftc -parse-as-library Helper/Sources/CaptionRecovery.swift tests/CaptionRecoveryTests.swift -o /tmp/sf-outline-recovery-tests
/tmp/sf-outline-recovery-tests
```
