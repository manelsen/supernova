"""A fake Telegram Bot API for the installation test (PRD-W, W-07).

It runs in the Supernova container's network namespace (network_mode
service:supernova), so SUPERNOVA_TELEGRAM_BASE_URL can be
http://127.0.0.1:8081, the only plain-http address the channel accepts.
Every call succeeds; no update ever comes.
"""

import json
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def answer(self):
        method = self.path.split("?", 1)[0].rsplit("/", 1)[-1]
        length = int(self.headers.get("content-length") or 0)
        if length:
            self.rfile.read(length)
        if method == "getMe":
            result = {"id": 1, "is_bot": True, "first_name": "Teste", "username": "teste_bot"}
        elif method == "getUpdates":
            time.sleep(1)
            result = []
        else:
            result = True
        body = json.dumps({"ok": True, "result": result}).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    do_GET = answer
    do_POST = answer

    def log_message(self, *args):
        pass


ThreadingHTTPServer(("127.0.0.1", 8081), Handler).serve_forever()
