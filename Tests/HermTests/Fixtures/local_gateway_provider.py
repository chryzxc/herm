"""Single-turn loopback model for the isolated stock-owner CI fixture."""
import json
import shlex
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from typing import Any


def fixture_answered(messages, approval):
    call_id = 'call_approval' if approval else 'call_fixture'
    tool_name = 'terminal' if approval else 'clarify'
    invoked = any(
        call.get('id') == call_id and call.get('function', {}).get('name') == tool_name
        for message in messages if message.get('role') == 'assistant'
        for call in message.get('tool_calls', []) or []
    )
    if not invoked:
        return False
    for message in messages:
        if message.get('role') != 'tool' or message.get('tool_call_id') != call_id:
            continue
        content = message.get('content')
        if approval:
            if 'denied' in str(content).lower():
                return True
            continue
        try:
            result = json.loads(content)
        except (TypeError, ValueError):
            continue
        responses = result.get('responses') if isinstance(result, dict) else None
        if isinstance(responses, list) and any(
            isinstance(row, dict) and row.get('question') == 'Pick a fixture color?'
            and row.get('status') == 'answered' and row.get('user_response') == 'blue'
            for row in responses
        ):
            return True
    return False


class Provider(BaseHTTPRequestHandler):
    counts = {'turns': 0, 'answers': 0, 'approvals': 0, 'denials': 0, 'dm_start': 0, 'dm_finish': 0, 'dm_child': 0}

    def log_message(self, format, *args):
        pass

    def do_POST(self):
        if self.path != '/v1/chat/completions':
            return self.send_error(404)
        size = int(self.headers.get('Content-Length', 0))
        if not 0 < size <= 4_000_000:
            return self.send_error(400)
        body = json.loads(self.rfile.read(size))
        messages = body['messages']
        dm_child = any(m.get('role') == 'user' and 'Fixture DM child.' in str(m.get('content')) for m in messages)
        dm = any(m.get('role') == 'user' and 'Fixture DM dispatch.' in str(m.get('content')) for m in messages)
        dm_returned = any(m.get('role') == 'tool' and m.get('tool_call_id') == 'call_dm' for m in messages)
        approval = any(m.get('role') == 'user' and 'Fixture approval check.' in str(m.get('content')) for m in messages)
        answered = fixture_answered(messages, approval)
        key = ('dm_child' if dm_child else 'dm_finish' if dm_returned else 'dm_start') if (dm or dm_child) else (
            ('denials' if answered else 'approvals') if approval else ('answers' if answered else 'turns'))
        self.counts[key] += 1
        Path(sys.argv[2]).write_text(json.dumps(self.counts))
        if self.counts[key] != 1:
            return self.send_error(409)
        delta: dict[str, Any] = {'role': 'assistant'}
        reason = 'stop' if answered or dm_child or (dm and dm_returned) else 'tool_calls'
        if dm_child:
            delta['content'] = 'Fixture DM reply.'
        elif dm and dm_returned:
            delta['content'] = 'Fixture DM dispatched.'
        elif dm:
            root = Path(sys.argv[1]).parent
            gate = shlex.quote(str(root / 'dm-release'))
            done = shlex.quote(str(root / 'dm-done'))
            command = (f'n=0; while [ ! -f {gate} ] && [ "$n" -lt 600 ]; do '
                       f'n=$((n+1)); sleep 0.1; done; [ -f {gate} ] && '
                       f"hermes -p default chat -q 'Fixture DM child.' && touch {done}")
            delta['tool_calls'] = [{'id': 'call_dm', 'type': 'function', 'function': {
                'name': 'terminal', 'arguments': json.dumps({'command': command, 'background': True})}}]
        elif answered:
            delta['content'] = 'Fixture denial confirmed.' if approval else 'Fixture accepted blue.'
        elif approval:
            delta['tool_calls'] = [{'id': 'call_approval', 'type': 'function', 'function': {
                'name': 'terminal', 'arguments': json.dumps({'command': 'chmod 777'})}}]
        else:
            delta['tool_calls'] = [{'id': 'call_fixture', 'type': 'function', 'function': {
                'name': 'clarify', 'arguments': json.dumps({
                    'questions': [{'question': 'Pick a fixture color?', 'choices': ['blue', 'green']}],
                })}}]
        packet = {'id': 'chatcmpl-fixture', 'created': 1, 'model': 'fixture'}
        if body.get('stream'):
            if 'tool_calls' in delta:
                delta['tool_calls'][0]['index'] = 0
            def chunk(data, finish):
                return 'data: ' + json.dumps(dict(packet, object='chat.completion.chunk', choices=[{'index': 0, 'delta': data, 'finish_reason': finish}])) + '\n\n'
            data = (chunk(delta, None) + chunk({}, reason) + 'data: [DONE]\n\n').encode()
            mime = 'text/event-stream'
        else:
            data = json.dumps(dict(packet, object='chat.completion', choices=[{'index': 0, 'message': delta, 'finish_reason': reason}])).encode()
            mime = 'application/json'
        self.send_response(200)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)



if __name__ == '__main__':
    with HTTPServer(('127.0.0.1', 0), Provider) as server:

        Path(sys.argv[1]).write_text(str(server.server_port))
        server.serve_forever()
