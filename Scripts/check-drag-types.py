#!/usr/bin/env python3
"""Every Herm type built with UTType(exportedAs:) must be declared in Info.plist.

An undeclared exported type still lets a drag start, but drop targets never match it:
the item lifts, no insertion line appears and the drop does nothing.
"""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
plist = (root / "Sources/Herm/Info.plist").read_text()
declared = set(re.findall(r"<string>(io\.github\.chryzxc\.Herm\.[\w.-]+)</string>", plist))
missing = []
for path in sorted((root / "Sources").rglob("*.swift")):
    text = path.read_text()
    if "exportedAs:" not in text:
        continue
    for identifier in sorted(set(re.findall(r'"(io\.github\.chryzxc\.Herm\.[\w.-]+)"', text))):
        if identifier not in declared:
            missing.append(f"{path.relative_to(root)}: {identifier}")
if missing:
    print("Declare these exported types under UTExportedTypeDeclarations in Sources/Herm/Info.plist:")
    print("\n".join(missing))
    sys.exit(1)
print(f"Drag type contract passed ({len(declared)} declared types).")
