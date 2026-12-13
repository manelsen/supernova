"""Supernova terminal console. No dependencies outside Python's standard library."""
import curses
import queue
import textwrap
import threading
from collections import deque
from http.client import HTTPException

import media
from bridge import configured

HELP = """F2  quadro    F3  modelos    F4  respostas recentes    F10  sair
/kanban criar título · /kanban executar 1 2 · /kanban ajuda
/imagem pedido · /video pedido · /midia identificador
↑ ↓ histórico · PgUp PgDn rolar · Ctrl+U limpar · /sair fechar"""


def submit(line, ask, chat, generate=media.command):
    verb, _, arg = line.partition(" ")
    if verb == "/atalhos":
        return HELP
    if verb == "/recentes":
        parts = [e["content"] for e in ask.events(chat) if e["type"] == "send"]
        return "\n".join(parts[-10:]) or "Nenhuma resposta recente."
    if verb in ("/imagem", "/video", "/midia"):
        return generate(verb, arg.strip())
    return ask(chat, {"/quadro": "/kanban", "/modelos": "/model"}.get(line, line))


def rows(messages, width):
    result = []
    for msg in messages:
        for line in msg.splitlines():
            plain = "".join(c for c in line if c.isprintable())
            result.extend(textwrap.wrap(plain, max(1, width)) or [""])
    return result


def display(screen, ask):
    screen.timeout(150)
    screen.keypad(True)
    chat = "dm-" + ask.user
    messages = deque([HELP], maxlen=120)
    history = []
    answers = queue.Queue()
    pending = False
    line = ""
    pos = index = scroll = 0
    shortcuts = {curses.KEY_F2: "/quadro", curses.KEY_F3: "/modelos", curses.KEY_F4: "/recentes"}

    def work(command):
        try:
            answers.put(submit(command, ask, chat))
        except (OSError, ValueError, HTTPException, KeyError, TypeError, AttributeError) as err:
            answers.put(f"Falha ({type(err).__name__}). Confira o serviço e a configuração.")

    while True:
        if not answers.empty():
            messages.append("✦  " + answers.get()[:32000])
            pending = False
            scroll = 0
        height, width = screen.getmaxyx()
        size = max(1, height - 4)
        limit = max(1, width - 4)
        content = rows(messages, limit)
        scroll = min(max(scroll, 0), max(len(content) - size, 0))
        end = len(content) - scroll
        screen.erase()

        def paint(y, text, style=0):
            try:
                screen.addnstr(y, 0, text, max(0, width - 1), style)
            except curses.error:
                pass

        paint(0, f" ✦ SUPERNOVA   sim:{ask.user}   " + ("aguardando…" if pending else "local"), curses.A_REVERSE)
        for i, row in enumerate(content[max(end-size, 0):end]):
            paint(i+1, "  " + row, curses.A_BOLD if row.startswith("›") else 0)
        paint(height-2, " F2 Quadro   F3 Modelos   F4 Recentes   F10 Sair   /atalhos", curses.A_REVERSE)
        start = max(0, pos - limit + 1)
        paint(height-1, "› " + line[start:start+limit])
        if width >= 5:
            screen.move(height-1, pos-start+2)
        screen.refresh()
        try:
            key = screen.get_wch()
        except curses.error:
            continue
        if key in (curses.KEY_F10, "\x04"):
            break
        if key in (curses.KEY_PPAGE, curses.KEY_NPAGE):
            scroll += size if key == curses.KEY_PPAGE else -size
        elif key in ("\n", "\r", curses.KEY_ENTER) or key in shortcuts:
            command = shortcuts.get(key, line.strip())
            if command == "/sair":
                break
            if pending or not command:
                continue
            if key not in shortcuts:
                line, pos = "", 0
            if not command.startswith(("/senha", "/conectar")):
                history = (history + [command])[-100:]
            index = len(history)
            messages.append("›  " + (command if not command.startswith(("/senha", "/conectar")) else "•••"))
            scroll, pending = 0, True
            threading.Thread(target=work, args=(command,), daemon=True).start()
        elif key in (curses.KEY_UP, curses.KEY_DOWN):
            index = min(len(history), max(0, index + (-1 if key == curses.KEY_UP else 1)))
            line = history[index] if index < len(history) else ""
            pos = len(line)
        elif key == curses.KEY_LEFT:
            pos = max(0, pos-1)
        elif key == curses.KEY_RIGHT:
            pos = min(len(line), pos+1)
        elif key in ("\x7f", "\b", curses.KEY_BACKSPACE) and pos:
            line, pos = line[:pos-1] + line[pos:], pos-1
        elif key == "\x15":
            line, pos = "", 0
        elif isinstance(key, str) and key.isprintable() and len(line) < 16000:
            line, pos = line[:pos] + key + line[pos:], pos+1


if __name__ == "__main__":
    try:
        curses.wrapper(display, configured())
    except KeyboardInterrupt:
        pass
