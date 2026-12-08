import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1] / 'Sources/Herm'


def source(path):
    return (ROOT / path).read_text()


class BotsNavigationTests(unittest.TestCase):
    def test_bots_shortcut_opens_bot_chats(self):
        rail = source('Conversation/SessionNavRail.swift')
        layout = source('Conversation/DockPopover+Layout.swift')
        context = source('Conversation/DockPopover+Context.swift')
        navigation = source('ControlCenter/WorkspaceActivitySidebar+Navigation.swift')
        self.assertIn('case .builtIn(.bots): onOpenBots()', rail)
        self.assertIn('onOpenBots: openBotsFromRail', layout)
        self.assertIn('openBotsPage(with: BotChatsOrdering.initialBot', context)
        self.assertNotIn('BotRosterPage', navigation)
        self.assertIn('AutomationWorkspaceView(', navigation)

    def test_sidebars_have_no_bots_sessions_switch(self):
        chats = source('Bots/BotChatsPage.swift')
        sessions = source('Conversation/SessionNavQueue.swift')
        self.assertNotIn('DockChatsScopeSwitch', chats)
        self.assertNotIn('DockChatsScopeSwitch', sessions)

    def test_bots_and_chats_cannot_both_be_selected(self):
        layout = source('Conversation/DockPopover+Layout.swift')
        rail = source('Conversation/SessionNavRail.swift')
        self.assertIn('let isBotsActive = fullscreenSurface == .bots', layout)
        self.assertIn('isChatsActive: !isBotsActive &&', layout)
        self.assertIn('case .builtIn(.bots): isBotsActive', rail)

    def test_bot_row_ellipsis_and_right_click_share_actions(self):
        chats = source('Bots/BotChatsPage.swift')
        peers = source('Bots/GatewayBotSection.swift')
        for sidebar in (chats, peers):
            self.assertIn('BotChatRowMenu(', sidebar)
            self.assertIn('.dockContextMenu { menu.actions }', sidebar)
        self.assertIn('DockMenu {\n            actions', chats)
        self.assertIn('icon: .dotsThreeVertical', chats)
        self.assertIn('Button("Open in Split View"', chats)
        self.assertIn('Button("Pop Out Conversation"', chats)
        self.assertIn('BotFolderMoveMenu(', chats)
        self.assertIn('Button("Edit Profile…"', chats)
        self.assertIn('Button("Delete Bot…", icon: .trash, role: .destructive)', chats)
        self.assertIn('.confirmationDialog(', chats)


if __name__ == '__main__':
    unittest.main()
