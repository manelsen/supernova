import unittest
from tui import submit, rows


class TerminalTest(unittest.TestCase):
    def test_routes(self):
        def ask(chat, text):
            return chat + " " + text
        self.assertEqual(submit("/quadro", ask, "dm-ana"), "dm-ana /kanban")
        self.assertEqual(submit("olá", ask, "dm-ana"), "dm-ana olá")
        self.assertEqual(submit("/video teste", ask, "dm-ana", lambda v, p: p), "teste")

    def test_plain_rows(self):
        self.assertEqual(rows(["a\x1b\nabc def"], 4), ["a","abc","def"])
