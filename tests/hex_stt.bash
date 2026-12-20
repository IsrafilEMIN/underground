# shellcheck shell=bash

t_24_1() {
  mo_fixture
  /usr/bin/ruby -ryaml -e '
    path = ARGV[0]
    doc = YAML.safe_load(File.read(path))
    voice = {"id" => "parakeet_unified_en", "kind" => "stt", "api" => "openai-transcriptions"}
    doc["providers"]["hex-stt"] = {"apiKey" => "UG_HEX_STT_KEY", "models" => [voice]}
    doc["providers"]["mixed"] = {"models" => [{"id" => "chat"}, voice.dup]}
    File.write(path, YAML.dump(doc))
  ' "$MO_ROOT/models.yml" || fail 'cannot create dictation provider fixture'
  mo_render opencode
  assert_eq 0 "$mo_rc" "render OpenCode with dictation ($mo_err)"
  jq -e '(.providers | has("hex-stt") | not) and (.providers.mixed.models | keys == ["chat"])' \
    "$MO_ROOT/opencode.jsonc" >/dev/null || fail 'OpenCode offered a dictation model as a chat model'
  mo_render omp
  assert_eq 0 "$mo_rc" "render OMP with dictation ($mo_err)"
  assert_eq openai-transcriptions "$(mo_yaml_json "$MO_ROOT/models.yml" | jq -r '.providers["hex-stt"].models[0].api')" \
    'OMP can resolve the dictation transport'
}

t_24_2() {
  ug_mktemp_dir
  HOME="$UG_TMPDIR" /usr/bin/python3 -I -B - "$UG_REPO_ROOT/host/lib/hex-stt.py" <<'PY' || fail 'Hex dictation socket contract'
import http.client
import io
import json
import os
import socket
import subprocess
import sys
import threading
import wave
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

key = Path.home() / 'hex-stt-key'
key.write_text('a' * 64 + '\n')
discovery = Path.home() / 'Library/Application Support/hex/local-api.json'
discovery.parent.mkdir(parents=True)
requests = []

class Hex(BaseHTTPRequestHandler):
    def do_POST(self):
        requests.append((self.path, self.headers['Authorization'], self.headers['Content-Type'],
                         self.rfile.read(int(self.headers['Content-Length']))))
        self.send_response(self.server.status)
        self.end_headers()
        self.wfile.write(b'{"transcript":"dictated words", "private":"not for the client"}')


def request(body, auth='a' * 64, path='/v1/audio/transcriptions', length=None):
    with socket.socket() as listener:
        listener.bind(('127.0.0.1', 0))
        listener.listen()
        client = http.client.HTTPConnection(*listener.getsockname(), timeout=5)
        client.connect()
        conn, _ = listener.accept()
    with conn, subprocess.Popen([sys.executable, '-I', '-B', sys.argv[1], str(key)],
                                stdin=conn, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
        client.request('POST', path, body, {'Authorization': 'Bearer ' + auth,
                       'Content-Length': str(length or len(body)),
                       'Content-Type': 'multipart/form-data; boundary="omp-test"'})
        response = client.getresponse()
        data = json.loads(response.read())
        client.close()
        assert child.communicate(timeout=5) == (b'', b'') and child.returncode == 0
        return response.status, data

buf = io.BytesIO()
with wave.open(buf, 'wb') as wav:
    wav.setparams((1, 2, 16000, 0, 'NONE', ''))
    wav.writeframes(bytes(range(256)) * 2)
audio = buf.getvalue()
body = (b'--omp-test\r\nContent-Disposition: form-data; name="file"; filename="dictation.wav"\r\n'
        b'Content-Type: audio/wav\r\n\r\n' + audio +
        b'\r\n--omp-test\r\nContent-Disposition: form-data; name="model"\r\n\r\nparakeet_unified_en'
        b'\r\n--omp-test\r\nContent-Disposition: form-data; name="response_format"\r\n\r\njson'
        b'\r\n--omp-test\r\nContent-Disposition: form-data; name="language"\r\n\r\nen'
        b'\r\n--omp-test--\r\n')
assert request(body)[0] == 503
with HTTPServer(('127.0.0.1', 0), Hex) as server:
    server.status = 200
    threading.Thread(target=server.serve_forever, daemon=True).start()
    endpoint = {'port': server.server_port, 'pid': os.getppid(), 'token': 'owner-only'}
    discovery.write_text(json.dumps(endpoint))
    assert request(body)[0] == 503
    endpoint['pid'] = os.getpid()
    discovery.write_text(json.dumps(endpoint))
    assert request(body, auth='wrong')[0] == 401
    assert request(body, path='/control')[0] == 404
    assert request(b'', length=20000000)[0] == 413
    assert request(body.replace(b'RIFF', b'junk'))[0] == 400
    assert request(body.replace(b'parakeet_unified_en', b'other'))[0] == 400
    assert request(body) == (200, {'text': 'dictated words'})
    assert requests == [('/transcriptions?model=parakeet_unified_en&language=en',
                         'Bearer owner-only', 'audio/wav', audio)]
    server.status = 409
    status, result = request(body)
    assert status == 503 and 'not for the client' not in str(result)
    server.shutdown()
assert set(p for p in Path.home().rglob('*') if p.is_file()) == {key, discovery}
PY
}
