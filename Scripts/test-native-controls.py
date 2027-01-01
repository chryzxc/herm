import importlib.util
from pathlib import Path
import sys
import unittest

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('native', Path(__file__).with_name('check-native-controls.py'))
native = importlib.util.module_from_spec(spec)
spec.loader.exec_module(native)


class NativeControlTests(unittest.TestCase):
    def test_rejects_native_controls(self):
        for source in [
            'Picker("Project", selection: $id) {}', 'Menu { Button("A") {} } label: { Text("B") }', 'List {}',
            'SwiftUI.Picker("Project", selection: $id) {}', 'let alert = NSAlert()', 'ProgressView()',
            'Text("A").contextMenu { Button("B") {} }', 'view.sheet(isPresented: $open) {}',
            'view.popover(isPresented: $open) {}', 'Button("A") {}.buttonStyle(.bordered)',
            'Toggle("A", isOn: $on).toggleStyle(.switch)', 'DatePicker("When", selection: $date)',
        ]:
            with self.subTest(source=source):
                self.assertTrue(native.violations(source))

    def test_allows_dock_controls_and_lookalikes(self):
        for source in [
            'DockMenuPicker("Project", title: name, selection: $id) {}', 'DockMenu { } label: { }',
            'view.dockContextMenu { }.dockSheet(isPresented: $open) {}', 'struct Menu { }', 'final class List {}', 'final class CopyButton: NSButton {',
            '// Picker("Project")', 'Text("Use Picker(x) or .alert(y)")', 'route = .alert',
            'Toggle("A", isOn: $on).toggleStyle(.dockSwitch)', 'TextField("A", text: $text).textFieldStyle(.plain)',
        ]:
            with self.subTest(source=source):
                self.assertFalse(native.violations(source))


if __name__ == '__main__':
    unittest.main()
