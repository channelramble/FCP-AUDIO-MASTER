# SF Outline Captions

A native Final Cut Pro subtitle title with bold white SF Pro Display text, a thick black outline, and a centered, bottom-aligned layout. A second line wraps upward. Each generated phrase is an editable title connected to its source clip.

## Caption a clip

1. Select a clip containing speech in the Final Cut timeline.
2. Press **⇧⌘S**, or choose **Edit → Generate Captions → Subtitles**.
3. To correct a word, select its subtitle and type the correction in the **Text inspector**. Drag either end of the title to change its timing.

Final Cut handles transcription and timing, including trimmed clips. You can type quotation marks, asterisks, or a line break in the subtitle text.

## Install

Download and extract the release ZIP on your Mac. Double-click **Install.command**. It installs the title for your user account and selects it as the subtitle default when the existing default is Apple's. If Final Cut was already open and still uses its prior default, right-click **Titles → Outline Captions → SF Outline** and choose **Make Default Subtitle**.

The installer uses the Subtitle template that ships with your copy of Final Cut and writes a separate title here:

```text
~/Movies/Motion Templates.localized/Titles.localized/Outline Captions/SF Outline/SF Outline.moti
```

To restore Apple’s default, right-click **Titles → Subtitles → Subtitle** and choose **Make Default Subtitle**. Projects that already use SF Outline still need the installed title to render.

Automatic generation requires Final Cut Pro 12.3 or later on Apple silicon and supports U.S. English. Final Cut may download its speech model on first use. For the matching typeface, activate **SF Pro Display Bold** in Font Book. [Apple’s subtitle guide](https://support.apple.com/guide/final-cut-pro/verd6d52c4e8/mac) · [SF Pro fonts](https://developer.apple.com/fonts/)

## Source and verification

`Style/SF Outline.xsl` contains the styling. The installer preserves the factory template’s text layer, aspect-ratio settings, and timing. It uses the XSLT and XML tools included with macOS. Apple’s fonts and factory template come from your Mac.

To run the regression tests on a Mac with Final Cut installed, pass the path to the factory `Subtitle.moti`:

```sh
python3 tests/test_style.py "/path/to/Subtitle.moti"
```
