#!/usr/bin/env python3
"""Turn a copied SF Outline title into the template the helper pastes from.

Copy one SF Outline title in Final Cut Pro, save the clipboard with
`SFOutlineQuotes --save-clipboard copied.archive`, then run:

    python3 Tools/make-title-template.py copied.archive Helper/Resources/ConnectedTitle.plist

The script keeps Final Cut's own object layout and removes everything that
belongs to one library or one Mac: identifiers, dates, roles, paths and words.
"""
import plistlib
import re
import sys
from xml.sax.saxutils import escape

ZERO = "00000000-0000-0000-0000-000000000000"


def main(source, target):
    with open(source, "rb") as handle:
        outer = plistlib.load(handle)
    archive = plistlib.loads(outer["ffpasteboardobject"])
    objects = archive["$objects"]

    def name(index):
        return objects[objects[index]["$class"].data]["$classname"]

    titles = [i for i, item in enumerate(objects)
              if isinstance(item, dict) and "$class" in item and name(i) == "FFAnchoredGeneratorComponent"]
    if outer["ffpasteboardcopiedtypes"] != {"pb_anchoredObject": {"count": 1}} or len(titles) != 1:
        sys.exit("Copy exactly one connected SF Outline title first.")
    title = objects[titles[0]]

    scenes = [i for i, item in enumerate(objects) if isinstance(item, bytes) and item.startswith(b"<?xml")]
    if len(scenes) != 1:
        sys.exit("Expected one Motion scene in the copied title.")
    scene = objects[scenes[0]].decode("utf-8")
    text = re.search(r"<text>(.*?)</text>", scene, re.S)
    run = re.findall(r'<styleRun style="\d+" offset="0" length="(\d+)"/>', scene)
    if not text or len(run) != 1:
        sys.exit("The copied title must contain one plain run of text.")
    words = text.group(1)
    quoted = escape(words.replace("&quot;", '"').replace("&amp;", "&"), {'"': "&quot;"})
    if scene.count(f'name="{quoted}"') != 1:
        sys.exit("Could not find the title's name in its Motion scene.")
    scene = scene.replace(f'name="{quoted}"', 'name="@@CAPTION@@"')
    scene = scene.replace(text.group(0), "<text>@@CAPTION@@</text>")
    scene = re.sub(r'(<styleRun style="\d+" offset="0" length=")\d+("/>)', r"\1@@LENGTH@@\2", scene)
    objects[scenes[0]] = scene.encode("utf-8")

    objects[title["displayName"].data] = "@@CAPTION@@ - SF Outline"
    for index, item in enumerate(objects):
        if not isinstance(item, dict):
            continue
        if "persistentID" in item:
            objects[item["persistentID"].data] = ZERO
        if "fileUUID" in item:
            objects[item["fileUUID"].data] = ZERO
        if "angleID" in item:
            objects[item["angleID"].data] = ""
        if "NS.relative" in item:
            objects[item["NS.relative"].data] = "file:///"
        if "NS.time" in item:
            item["NS.time"] = 0.0
    roles = objects[archive["$top"]["sourceRoleSetData"].data]
    roles["NS.data"] = b""

    with open(target, "wb") as handle:
        plistlib.dump(archive, handle, fmt=plistlib.FMT_BINARY)
    print(f"Wrote {target}: {len(objects)} objects, caption was {words!r}.")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
