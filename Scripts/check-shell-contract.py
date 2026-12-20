#!/usr/bin/env python3
"""Check shared shell colors and focus behavior, including detached hosting views."""
import pathlib, re, sys

ALLOWED = {"DesignSystem/DockWorkspaceShell.swift", "DesignSystem/DockTheme.swift",
           "DesignSystem/DockComponentStyles.swift", "Conversation/DockPopover+Layout.swift",
           "Conversation/DockPopover+Context.swift", "Conversation/ChatRailActivityModel.swift"}
root = pathlib.Path("Sources/Herm")
bad = []
for path in root.rglob("*.swift"):
    rel = path.relative_to(root).as_posix()
    source = path.read_text()
    if rel == "DesignSystem/DockComponentStyles.swift":
        root_body = source.partition("func dockThemedRoot(")[2].partition("\n    }")[0]
        if ".focusEffectDisabled()" not in root_body:
            bad.append(f"{path}: preserve focus suppression at the shared hosting root")
    lines = source.splitlines()
    for n, line in enumerate(lines, 1):
        if rel not in ALLOWED and re.search(r"\bdockSidebar\b|sidebarBackground", line):
            bad.append(f"{path}:{n}: use dockShellPane()/dockShellChrome() instead of the raw chrome tint")
        code = line.partition("//")[0]
        if ".focusable(" in code:
            chain = [code]
            for following in lines[n:]:
                modifier = following.strip()
                if modifier.startswith("//"):
                    continue
                if not modifier.startswith("."):
                    break
                chain.append(modifier.partition("//")[0])
            if ".focusEffectDisabled()" not in "".join(chain):
                bad.append(f"{path}:{n}: disable the system focus ring and provide a keyboard cue")
        if re.search(r"\.focusRingType\s*=\s*\.(exterior|default)\b|\.focusEffectDisabled\(false\)", code):
            bad.append(f"{path}:{n}: do not re-enable the system focus ring")
print("\n".join(bad))
sys.exit(1 if bad else 0)
