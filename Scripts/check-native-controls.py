"""Reject system-drawn controls: every control a person sees comes from Sources/Herm/DesignSystem."""
import importlib.util
from pathlib import Path
import re
import sys

sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location('buttons', Path(__file__).with_name('check-button-contract.py'))
_buttons = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_buttons)

REPLACEMENTS = {
    'Picker': 'DockMenuPicker, DockOptionPicker or DockSegmentedPicker',
    'Menu': 'DockMenu', 'MenuButton': 'DockMenu', 'ControlGroup': 'DockToolGroup',
    'DatePicker': 'DockDateField or DockDateEditor', 'Stepper': 'DockStepper', 'Slider': 'DockSlider',
    'ColorPicker': 'DockColorField', 'ProgressView': 'DockLoadingIndicator or DockProgressBar',
    'Gauge': 'DockProgressBar', 'LabeledContent': 'DockLabeledRow', 'GroupBox': '.dockCard',
    'Form': 'DockLabeledRow rows in a VStack', 'List': 'DockSelectionList or a LazyVStack of .dockListRow',
    'TabView': 'DockTabBar', 'ContentUnavailableView': 'DockEmptyState',
    'PasteButton': 'a Dock button', 'EditButton': 'a Dock button',
    'NavigationSplitView': 'a Dock pane layout', 'HSplitView': 'a Dock pane layout', 'VSplitView': 'a Dock pane layout',
    'NSAlert': '.dockAlert or DockDialogWindow', 'NSPopUpButton': 'DockMenuPicker', 'NSComboBox': 'DockMenuPicker',
    'NSSegmentedControl': 'DockSegmentedPicker', 'NSSwitch': '.dockSwitch', 'NSSlider': 'DockSlider',
    'NSStepper': 'DockStepper', 'NSDatePicker': 'DockDateField', 'NSColorWell': 'DockColorField',
    'NSSearchField': 'DockSearchField', 'NSProgressIndicator': 'DockLoadingIndicator',
    'NSLevelIndicator': 'DockProgressBar', 'NSButton': 'a Dock button style', 'NSMenu': 'DockMenu or .dockContextMenu',
}
MODIFIERS = {
    'alert': '.dockAlert', 'confirmationDialog': '.dockConfirmation', 'contextMenu': '.dockContextMenu',
    'popover': '.dockPopover', 'sheet': '.dockSheet', 'searchable': 'DockSearchField',
    'pickerStyle': 'a Dock picker', 'menuStyle': 'DockMenu', 'datePickerStyle': 'DockDateField',
    'progressViewStyle': 'DockProgressBar', 'listStyle': 'DockSelectionList', 'formStyle': 'DockLabeledRow rows',
}
CONTROL = re.compile(r'(?<![\w.])(?:SwiftUI\.|AppKit\.)?(' + '|'.join(REPLACEMENTS) + r')\s*[({]')
MODIFIER = re.compile(r'\.(' + '|'.join(MODIFIERS) + r')\s*[({]')
STYLE = re.compile(
    r'\.(buttonStyle|toggleStyle|textFieldStyle|disclosureGroupStyle)\s*\(\s*'
    r'\.(bordered|borderedProminent|borderless|roundedBorder|squareBorder|switch|checkbox|automatic|button|link|glass)\b')
DECLARATION = re.compile(r'\b(?:(?:struct|class|enum|protocol|extension|func|typealias)|class\s+\w+\s*:)\s+$')

# Reviewed cases no Dock component can serve. Do not add a path or raise a count to pass the check.
ALLOWED = {
    # Menus that extend the system text and web editing menus (Copy, Look Up, Services).
    ('Sources/Herm/Markdown/MarkdownRenderDocument.swift', 'NSMenu'): 1,
    ('Sources/Herm/Repository/CodeEditor.swift', 'NSMenu'): 1,
    ('Sources/Herm/Review/NativeDiffCanvas.swift', 'NSMenu'): 1,
    ('Sources/Herm/SessionWorkspace/AgentBrowser.swift', 'NSMenu'): 1,
    ('Sources/Herm/SessionWorkspace/SessionTerminalCanvas.swift', 'NSMenu'): 2,
    # What VoiceOver reads for the themed switch; never drawn.
    ('Sources/Herm/Settings/SettingsComponents.swift', 'toggleStyle'): 1,
}


def violations(source):
    """(offset, name, replacement) for each native control in `source`."""
    code = _buttons.masked(source)
    found = [(m.start(1), m[1], REPLACEMENTS[m[1]]) for m in CONTROL.finditer(code)
             if not DECLARATION.search(code[:m.start()][-80:])]
    found += [(m.start(), m[1], MODIFIERS[m[1]]) for m in MODIFIER.finditer(code)]
    found += [(m.start(), m[1], f'a Dock style instead of .{m[2]}') for m in STYLE.finditer(code)]
    return sorted(found)


def check(root):
    errors = []
    for file in sorted((root / 'Sources/Herm').rglob('*.swift')):
        path, source = file.relative_to(root).as_posix(), file.read_text()
        seen = {}
        for offset, name, replacement in violations(source):
            seen[name] = seen.get(name, 0) + 1
            if seen[name] > ALLOWED.get((path, name), 0):
                line = source.count('\n', 0, offset) + 1
                errors.append(f'{path}:{line}: native {name}; use {replacement}')
    return errors


if __name__ == '__main__':
    errors = check(Path(__file__).resolve().parent.parent)
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        print('Herm draws its own controls. See docs/native-controls.md.', file=sys.stderr)
        sys.exit(1)
    print('Native control contract passed.')
