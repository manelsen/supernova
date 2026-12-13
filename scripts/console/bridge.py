"""Local, single-user text adapters for an isolated Supernova sim instance."""
import hmac
import http.client
import json
import os
import re
import sys
import uuid
from http.server import BaseHTTPRequestHandler, HTTPServer


def local_api(port, token=None):
    def request(path, data=None):
        conn = http.client.HTTPConnection("127.0.0.1", int(port), timeout=320)
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        try:
            body = json.dumps(data, ensure_ascii=False).encode() if data is not None else None
            conn.request("POST" if body else "GET", path, body, headers)
            reply = conn.getresponse()
            if reply.status != 200:
                raise ValueError(f"HTTP {reply.status}")
            raw = reply.read(8_388_609)
            if len(raw) > 8_388_608:
                raise ValueError("Resposta grande demais")
            return json.loads(raw)
        finally:
            conn.close()
    return request


class Sim:
    def __init__(self, user, request):
        if not re.fullmatch(r"[a-zA-Z0-9_-]{1,64}", user):
            raise ValueError("Usuário inválido")
        self.user, self.request = user, request

    def events(self, chat, after=0):
        return self.request(f"/sim/chats/{chat}/events?after={after}")["events"]

    def __call__(self, chat, text):
        events = self.events(chat)
        cursor = events[-1]["seq"] if events else 0
        result = self.request("/sim/messages", dict(chat_id=chat, user_id=self.user, content=text))
        if result["outcome"] != "ok":
            raise ValueError("Turno recusado ou interrompido")
        events = self.events(chat, cursor)
        parts = []
        for event in events:
            if event["type"] == "send":
                content = event["content"]
                if parts and content.startswith(parts[-1]):
                    parts.pop()
                parts.append(content)
        if not parts:
            parts = [e["content"] for e in events if e["type"] == "edit"][-1:]
        if not parts:
            raise ValueError("Resposta vazia")
        return "\n".join(parts)


def configured():
    token = os.environ.get("SN_SIM_TOKEN", "").strip()
    if not token:
        raise SystemExit("Defina SN_SIM_TOKEN para a instância local de testes.")
    return Sim(os.environ.get("SN_USER", "console"), local_api(os.getenv("SN_SIM_PORT", "8787"), token))


def authorized(key, header):
    return bool(key) and hmac.compare_digest(("Bearer " + key).encode(), header.encode())


def text_parts(parts, field):
    if not isinstance(parts, list) or not parts or any(p[field] != "text" for p in parts):
        raise ValueError
    text = "\n".join(p["text"] for p in parts).strip()
    if not text or len(text) > 16000 or text.startswith("/"):
        raise ValueError
    return text


def error(rid, code, message):
    return [dict(jsonrpc="2.0", id=rid, error=dict(code=code, message=message))]


class Bridge:
    def __init__(self, ask):
        self.ask = ask
        self.initialized = False
        self.sessions = set()

    def new(self):
        if len(self.sessions) >= 512:
            raise ValueError
        sid = uuid.uuid4().hex
        self.sessions.add(sid)
        return sid

    def call(self, req):
        if not isinstance(req, dict) or req.get("jsonrpc") != "2.0":
            return error(None, -32600, "Invalid request")
        if "id" not in req:
            return []
        rid, method, params = req["id"], req.get("method"), req.get("params", {})
        updates = []
        try:
            if method == "initialize":
                if params["protocolVersion"] != 1:
                    raise ValueError
                self.initialized = True
                result = dict(protocolVersion=1, agentCapabilities={})
            elif method == "session/new" and self.initialized:
                if params.get("mcpServers"):
                    raise ValueError
                result = dict(sessionId=self.new())
            elif method == "session/prompt" and self.initialized:
                sid = params["sessionId"]
                if sid not in self.sessions:
                    raise ValueError
                answer = self.ask("dm-" + sid, text_parts(params["prompt"], "type"))
                update = dict(sessionUpdate="agent_message_chunk", content=dict(type="text", text=answer))
                updates.append(dict(jsonrpc="2.0", method="session/update",
                                    params=dict(sessionId=sid, update=update)))
                result = dict(stopReason="end_turn")
            elif method == "message/send":
                msg = params["message"]
                if msg["role"] != "user" or not msg["messageId"] or msg.get("taskId"):
                    raise ValueError
                text = text_parts(msg["parts"], "kind")
                sid = msg["contextId"] if "contextId" in msg else self.new()
                if sid not in self.sessions:
                    raise ValueError
                answer = self.ask("dm-" + sid, text)
                result = dict(kind="message", role="agent", contextId=sid,
                              messageId=uuid.uuid4().hex, parts=[dict(kind="text", text=answer)])
            else:
                return error(rid, -32601, "Method unavailable")
        except (ValueError, KeyError, TypeError, AttributeError):
            return error(rid, -32602, "Invalid parameters or refused turn")
        except (OSError, http.client.HTTPException):
            return error(rid, -32603, "Supernova unavailable")
        return updates + [dict(jsonrpc="2.0", id=rid, result=result)]


def acp(bridge):
    for line in sys.stdin:
        try:
            req = json.loads(line)
            if isinstance(req, dict) and req.get("method") == "message/send":
                replies = error(req.get("id"), -32601, "Method unavailable")
            else:
                replies = bridge.call(req)
        except ValueError:
            replies = error(None, -32700, "Parse error")
        for reply in replies:
            print(json.dumps(reply), flush=True)


def a2a(bridge):
    key = os.getenv("SN_A2A_TOKEN", "").strip()
    if len(key) < 24 or key == os.getenv("SN_SIM_TOKEN", "").strip():
        raise SystemExit("Use SN_A2A_TOKEN separado com pelo menos 24 caracteres.")
    port = int(os.getenv("SN_A2A_PORT", "8788"))

    class Handler(BaseHTTPRequestHandler):
        timeout = 15

        def send_json(self, body):
            raw = json.dumps(body).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self):
            if self.path != "/.well-known/agent-card.json":
                return self.send_error(404)
            self.send_json(dict(name="Supernova", version="1", protocolVersion="0.3.0",
                url=f"http://127.0.0.1:{port}/a2a", description="Local text chat",
                capabilities={"streaming": False}, defaultInputModes=["text/plain"],
                defaultOutputModes=["text/plain"], security=[{"bearer": []}],
                securitySchemes={"bearer": dict(type="http", scheme="bearer")},
                skills=[dict(id="chat", name="Chat", description="Chat", tags=["text"])]))

        def do_POST(self):
            if self.path != "/a2a":
                return self.send_error(404)
            if not authorized(key, self.headers.get("Authorization", "")):
                return self.send_error(401)
            try:
                size = int(self.headers.get("Content-Length", "0"))
                if not 0 < size <= 100000:
                    return self.send_error(413)
                req = json.loads(self.rfile.read(size))
                if not isinstance(req, dict) or req.get("method") != "message/send" or "id" not in req:
                    return self.send_json(error(None, -32600, "Invalid request")[0])
                self.send_json(bridge.call(req)[0])
            except (ValueError, RecursionError):
                self.send_json(error(None, -32700, "Parse error")[0])

    with HTTPServer(("127.0.0.1", port), Handler) as server:
        server.serve_forever()


if __name__ == "__main__":
    if sys.argv[1:] not in (["acp"], ["a2a"]):
        raise SystemExit("bridge.py acp | a2a")
    (acp if sys.argv[1] == "acp" else a2a)(Bridge(configured()))
