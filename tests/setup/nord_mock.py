"""Stand-in for the NordVPN API endpoints Detour setup uses (localhost only, for tests)."""

import base64
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PORT = int(sys.argv[1])
TOKEN = "test-token-123"
KEY = "aGVsbG8gZGV0b3VyIHRlc3Qga2V5IGhlcmUgMTIzNDU="  # 32 bytes, valid WireGuard key format
SERVER_KEYS = ["0/x2PdBGfcIGr0ayFPFFjxcEEyhrlBRjR4kMcfwXJTU=", "Yd0sfmVbM9iLjNyaRxE3wEo6OgRS4Ul0P5yDc3iuQnk="]


class Handler(BaseHTTPRequestHandler):
    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        url = urlparse(self.path)
        if url.path == "/v1/users/services/credentials":
            auth = self.headers.get("Authorization", "")
            ok = auth == "Basic " + base64.b64encode(f"token:{TOKEN}".encode()).decode()
            print(f"credentials auth={'ok' if ok else 'bad'}", flush=True)
            if not ok:
                return self.reply(401, {"errors": {"message": "Unauthorized"}})
            return self.reply(200, {"username": "svc", "password": "svc-pass", "nordlynx_private_key": KEY.replace("/", "\\/")})
        if url.path == "/v1/servers/countries":
            return self.reply(200, [{"id": 228, "name": "United States", "code": "US"}, {"id": 153, "name": "Netherlands", "code": "NL"}])
        if url.path == "/v1/servers/recommendations":
            q = parse_qs(url.query)
            print("recommendations", json.dumps(q, sort_keys=True), flush=True)
            limit = int(q.get("limit", ["1"])[0])
            servers = [
                {
                    "hostname": f"nl{900 + i}.nordvpn.com",
                    "station": f"198.51.100.{10 + i}",
                    "technologies": [
                        {"identifier": "openvpn_udp", "metadata": []},
                        {"identifier": "wireguard_udp", "metadata": [{"name": "public_key", "value": SERVER_KEYS[i % 2]}]},
                    ],
                }
                for i in range(limit)
            ]
            return self.reply(200, servers)
        self.reply(404, {})

    def log_message(self, *args):
        pass


ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
