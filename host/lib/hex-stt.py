import hmac
import http.client
import json
import re
import signal
import socket
import struct
import subprocess
import sys
from email.parser import BytesHeaderParser
from http.server import BaseHTTPRequestHandler
from pathlib import Path

MODEL = 'parakeet_unified_en'
MAX_UPLOAD = 16 * 1024 * 1024


def dictation(headers, body):
    boundary = headers.get_boundary()
    if headers.get_content_type() != 'multipart/form-data' or not boundary or len(boundary) > 70:
        raise ValueError
    marker = b'--' + boundary.encode('ascii')
    if not body.startswith(marker):
        raise ValueError
    pos = len(marker)
    fields = {}
    while body.startswith(b'\r\n', pos):
        split = body.find(b'\r\n\r\n', pos + 2, pos + 4096)
        if split < 0 or len(fields) == 4:
            raise ValueError
        meta = BytesHeaderParser().parsebytes(body[pos + 2:split])
        name = meta.get_param('name', header='content-disposition')
        end = body.find(b'\r\n' + marker, split + 4)
        if end < 0 or meta.get_content_disposition() != 'form-data' or name in fields:
            raise ValueError
        fields[name] = memoryview(body)[split + 4:end]
        pos = end + 2 + len(marker)
    if body[pos:] not in (b'--', b'--\r\n'):
        raise ValueError
    audio = fields.pop('file', b'')
    if fields.pop('language', b'en') not in (b'en', b'auto') or fields != {
        'model': MODEL.encode(), 'response_format': b'json'
    }:
        raise ValueError
    size = len(audio) - 44
    if size <= 0 or size % 2 or audio[:44] != struct.pack(
        '<4sI8sIHHIIHH4sI', b'RIFF', size + 36, b'WAVEfmt ', 16, 1, 1, 16000,
        32000, 2, 16, b'data', size
    ):
        raise ValueError
    return audio


def transcribe(audio):
    discovery = Path.home() / 'Library/Application Support/hex/local-api.json'
    endpoint = json.loads(discovery.read_bytes())
    port, pid = int(endpoint['port']), int(endpoint['pid'])
    conn = http.client.HTTPConnection('127.0.0.1', port, timeout=90)
    try:
        conn.connect()
        listener = subprocess.run(
            ['/usr/sbin/lsof', '-nP', '-a', '-p', str(pid), f'-iTCP@127.0.0.1:{port}', '-sTCP:LISTEN'],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3,
        )
        if listener.returncode:
            raise ValueError
        conn.request('POST', f'/transcriptions?model={MODEL}&language=en', audio, {
            'Authorization': 'Bearer ' + endpoint['token'], 'Content-Type': 'audio/wav',
        })
        response = conn.getresponse()
        if response.status == 409:
            return 503, {'error': {'message': 'Install Parakeet Unified English in Hex.'}}
        if response.status == 429:
            return 429, {'error': {'message': 'Hex is busy.'}}
        if response.status != 200:
            raise ValueError
        text = json.loads(response.read(1024 * 1024))['transcript']
        if not isinstance(text, str):
            raise ValueError
        return 200, {'text': text}
    finally:
        conn.close()


class Dictation(BaseHTTPRequestHandler):
    timeout = 10

    def log_message(self, *args):
        pass

    def send_error(self, code, message=None, explain=None):
        self.reply(code, {'error': {'message': message or 'Invalid dictation request.'}})

    def reply(self, status, result):
        payload = json.dumps(result).encode()
        self.send_response_only(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(payload)))
        self.send_header('Connection', 'close')
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):
        if self.path != '/v1/audio/transcriptions':
            return self.send_error(404)
        try:
            key = Path(sys.argv[1]).read_bytes().strip()
        except OSError:
            return self.send_error(503, 'Dictation key unavailable.')
        if not re.fullmatch(b'[0-9a-f]{64}', key) or not hmac.compare_digest(
            self.headers.get('Authorization', '').encode(), b'Bearer ' + key
        ):
            return self.send_error(401)
        lengths = self.headers.get_all('Content-Length', [])
        if 'Transfer-Encoding' in self.headers or len(lengths) != 1 or not re.fullmatch('[0-9]{1,10}', lengths[0]):
            return self.send_error(400)
        length = int(lengths[0])
        if length > MAX_UPLOAD:
            return self.send_error(413)
        try:
            body = self.rfile.read(length)
            if len(body) != length:
                raise ValueError
            audio = dictation(self.headers, body)
        except ValueError:
            return self.send_error(400, 'Expected OMP English dictation in 16 kHz mono PCM WAV format.')
        try:
            result = transcribe(audio)
        except (OSError, ValueError, TypeError, KeyError, http.client.HTTPException, subprocess.TimeoutExpired):
            return self.send_error(503, 'Hex transcription unavailable. Check that Hex is running.')
        self.reply(*result)


if __name__ == '__main__':
    signal.alarm(120)
    with socket.socket(fileno=0) as client:
        Dictation(client, client.getpeername(), None)
