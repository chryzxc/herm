# Herm draws its own controls

A person using Herm never sees a system-drawn select, menu, alert, stepper or date
picker. System controls ignore the active skin, bring their own blue accent and use
different spacing from everything around them.

`make native-control-contract` (part of `make guard`) fails on the ones below and
names the replacement.

| Do not use | Use |
| --- | --- |
| `Picker`, `NSPopUpButton`, `NSComboBox` | `DockMenuPicker`, or `DockOptionPicker` for a plain list of titles |
| `.pickerStyle(.segmented)`, `NSSegmentedControl`, `TabView` | `DockSegmentedPicker`, `DockTabBar` |
| `Menu`, `NSMenu`, `.contextMenu` | `DockMenu`, `.dockContextMenu` |
| `.alert`, `.confirmationDialog`, `NSAlert` | `.dockAlert`, `.dockConfirmation`, `.dockRename`; `DockDialogWindow` outside SwiftUI |
| `.sheet`, `.popover` | `.dockSheet`, `.dockPopover` |
| `Stepper`, `Slider`, `DatePicker`, `ColorPicker` | `DockStepper`, `DockSlider`, `DockDateField` / `DockDateEditor`, `DockColorField` |
| `ProgressView`, `Gauge` | `DockLoadingIndicator`, `DockProgressBar` |
| `Form`, `LabeledContent`, `GroupBox` | `DockLabeledRow` in a stack, `.dockCard` |
| `List` | `DockSelectionList`, or a `LazyVStack` of `.dockListRow` |
| `.searchable`, `ContentUnavailableView` | `DockSearchField`, `DockEmptyState` |
| `.bordered`, `.borderless`, `.switch`, `.checkbox`, `.roundedBorder` styles | `.dockPrimary`, `.dockSecondary`, `.dockLink`, `.dockSwitch`, `.dockCheckbox`, `.dockGlass` |

`Button`, `Toggle`, `TextField`, `SecureField`, `TextEditor`, `DisclosureGroup` and
`Link` are fine: `dockThemedRoot()` gives buttons, toggles, text fields and disclosures
a Herm style, and a call site can choose another Dock style.

## What stays native

- Open and save panels (`NSOpenPanel`, `NSSavePanel`, `.fileImporter`). macOS grants
  file access through them.
- The app menu in the menu bar.
- The edit menu inside text, code, diff, terminal and browser views, which carries
  Copy, Look Up and Services. The contract counts these in `ALLOWED`.
- `NSButton` subclasses that draw themselves inside an AppKit text view.

If no Dock component fits, extend one in `Sources/Herm/DesignSystem/`. Do not add an
`ALLOWED` entry to get past the check.

## Keep edges aligned

Text, icons and dividers in a pane share the left and right edges of the cards beside
them. The usual mistake is a borderless control that pads its label to make room for a
hover fill, which pushes the label 8pt inward.

```swift
Button(action: open) { row.dockHoverInset() }
    .buttonStyle(.dockHover)
    .dockEdgeAligned()   // the fill reaches into the gutter; the label stays on the line
```

`DockMenuPicker` and `DockDisclosureGroupStyle` already do this. For a disclosure that
holds full-width rows, pass `DockDisclosureGroupStyle(indentsContent: false)`. The
contract cannot see alignment, so compare the edges in a rendered view.
