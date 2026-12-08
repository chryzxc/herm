"""Regression checks for the isolated owner's model fixture."""
import json
import unittest

import local_gateway_provider as provider


class ProviderAnswerTests(unittest.TestCase):
    def messages(self, status, answer, tool_call_id='call_fixture'):
        return [
            {'role': 'assistant', 'tool_calls': [{'id': 'call_fixture', 'type': 'function',
                'function': {'name': 'clarify', 'arguments': '{}'}}]},
            {'role': 'tool', 'tool_call_id': tool_call_id, 'content': json.dumps({
                'responses': [{'question': 'Pick a fixture color?', 'choices_offered': ['blue', 'green'],
                               'status': status, 'user_response': answer}], 'outcome': 'submitted'})},
        ]

    def test_skipped_and_valid_answers(self):
        self.assertFalse(provider.fixture_answered(self.messages('skipped', None), False))
        self.assertTrue(provider.fixture_answered(self.messages('answered', 'blue'), False))
        self.assertFalse(provider.fixture_answered(self.messages('answered', 'blue', 'other'), False))
        self.assertFalse(provider.fixture_answered(self.messages('answered', 'green'), False))


if __name__ == '__main__':
    unittest.main()
