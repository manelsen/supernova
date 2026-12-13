import unittest
from bridge import Bridge, Sim, authorized


class ProtocolTest(unittest.TestCase):
    def setUp(self):
        self.bridge = Bridge(lambda chat, text: text.upper())

    def call(self, method, **params):
        return self.bridge.call(dict(jsonrpc="2.0", id=1, method=method, params=params))

    def test_acp(self):
        self.assertIn("error", self.call("session/new")[-1])
        self.assertEqual(self.call("initialize", protocolVersion=1)[0]["result"]["protocolVersion"], 1)
        sid = self.call("session/new", cwd="/tmp", mcpServers=[])[0]["result"]["sessionId"]
        prompt = [dict(type="text", text="oi")]
        update, done = self.call("session/prompt", sessionId=sid, prompt=prompt)
        self.assertEqual(update["params"]["update"]["content"]["text"], "OI")
        self.assertEqual(done["result"]["stopReason"], "end_turn")
        self.assertIn("error", self.call("session/prompt", sessionId="other", prompt=prompt)[0])

    def test_a2a(self):
        self.assertFalse(authorized("", "Bearer "))
        self.assertFalse(authorized("a", "Bearer b"))
        self.assertTrue(authorized("a", "Bearer a"))
        msg = dict(kind="message", role="user", messageId="1", parts=[dict(kind="text", text="oi")])
        answer = self.call("message/send", message=msg)[0]["result"]
        self.assertEqual(answer["parts"][0]["text"], "OI")
        self.assertEqual(answer["role"], "agent")
        msg["contextId"] = "forged"
        self.assertIn("error", self.call("message/send", message=msg)[0])

    def test_sim_reads_only_new_events(self):
        responses = iter([{"events":[dict(seq=9)]},{"outcome":"ok"},
                          {"events":[dict(seq=10,type="send",content="oi"),dict(seq=11,type="turn_end")]}])
        calls = []
        def request(path, data=None):
            calls.append((path, data))
            return next(responses)
        sim = Sim("ana", request)
        self.assertEqual(sim("dm-ana", "olá"), "oi")
        self.assertEqual(calls[-1][0], "/sim/chats/dm-ana/events?after=9")
        self.assertEqual(calls[1][1]["user_id"], "ana")

    def test_acp_stdio_keeps_non_rpc_output_out(self):
        import io
        import json
        from unittest.mock import patch
        from bridge import acp
        commands = ["{", json.dumps(dict(jsonrpc="2.0", id=4, method="initialize",
                                         params={"protocolVersion": 1})),
                    json.dumps(dict(jsonrpc="2.0", id=7, method="message/send"))]
        with patch("sys.stdin", io.StringIO("\n".join(commands))), patch("sys.stdout", io.StringIO()) as out:
            acp(self.bridge)
        bad, initialized, refused = map(json.loads, out.getvalue().splitlines())
        self.assertEqual(bad["error"]["code"], -32700)
        self.assertEqual(initialized["id"], 4)
        self.assertEqual(refused["error"]["code"], -32601)

    def test_http_server_scoped_token_and_fixed_identity(self):
        import io
        import json
        from unittest.mock import patch
        from bridge import a2a
        key = "test-only" * 4
        with patch.dict("os.environ", {"SN_A2A_TOKEN":key, "SN_SIM_TOKEN":"mock"}), patch("bridge.HTTPServer") as server:
            a2a(self.bridge)
        address, handler = server.call_args.args
        self.assertEqual(address[0], "127.0.0.1")
        payload = json.dumps(dict(jsonrpc="2.0", id=3, method="message/send",
                             params=dict(message=dict(kind="message", role="user", messageId="abc",
                                           parts=[dict(kind="text", text="oi")])))).encode()

        class Socket:
            def __init__(self, token):
                self.input = (f"POST /a2a HTTP/1.0\r\nAuthorization: Bearer {token}\r\n"
                              f"Content-Length: {len(payload)}\r\n\r\n").encode() + payload
                self.output = bytearray()

            def makefile(self, *args):
                return io.BytesIO(self.input)

            def sendall(self, value):
                self.output.extend(value)

            def settimeout(self, seconds):
                pass

        with patch.object(handler, "log_message"):
            for token, status in [("mock", b"401"), (key, b"200")]:
                socket = Socket(token)
                handler(socket, ("127.0.0.1", 1), None)
                self.assertIn(status, socket.output.splitlines()[0])
            self.assertIn(b'"text": "OI"', socket.output)

    def test_final_reply_replaces_streamed_edits(self):
        data = iter([{"events":[]}, {"outcome":"ok"}, {"events":[
            dict(type="edit", content="parcial"), dict(type="send", content="fin"),
            dict(type="send", content="final"),
            dict(type="send", content="continuação")]}])
        self.assertEqual(Sim("ana", lambda *args: next(data))("dm-ana", "oi"), "final\ncontinuação")

    def test_api_does_not_follow_redirects_with_credentials(self):
        from unittest.mock import patch
        from bridge import local_api
        with patch("bridge.http.client.HTTPConnection") as connector:
            conn = connector.return_value
            conn.getresponse.return_value.status = 302
            with self.assertRaises(ValueError):
                local_api(8787, "fake")("/sim/messages", {"content":"oi"})
            self.assertEqual(connector.call_args.args, ("127.0.0.1", 8787))
            conn.request.assert_called_once()
            self.assertEqual(conn.request.call_args.args[3]["Authorization"], "Bearer fake")
            conn.close.assert_called_once()
