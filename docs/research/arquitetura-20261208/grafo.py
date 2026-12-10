#!/usr/bin/env python3
"""Grafo de imports e sinais mecânicos de efeito de cada módulo de src/. Uso: grafo.py <repo> > grafo.json"""
import json, re, sys
from pathlib import Path
repo = Path(sys.argv[1]); src = repo / "src"
EFFECT_IMPORTS = {"gleam/http": "http", "gleam/httpc": "http", "gleam/hackney": "http", "stratus": "websocket", "mist": "http_server",
                  "simplifile": "filesystem", "envoy": "env", "gleam/erlang/process": "process", "gleam/otp": "actor",
                  "gleam/io": "io", "birl": "time", "gleam/erlang": "erlang", "shellout": "shell", "gleam/crypto": "crypto"}
mods = {}
for path in sorted(src.rglob("*.gleam")):
    name = str(path.relative_to(src))[:-6]
    text = path.read_text(encoding="utf-8")
    imports = re.findall(r"^import ([a-z0-9_/]+)", text, re.M)
    signals = sorted({tag for i in imports for k, tag in EFFECT_IMPORTS.items() if i == k or i.startswith(k + "/")})
    mods[name] = {"lines": text.count("\n") + 1, "imports": sorted(set(imports)), "externals": len(re.findall(r"^@external", text, re.M)),
                  "pub_fns": len(re.findall(r"^pub fn ", text, re.M)), "signals": signals,
                  "area": name.split("/")[1] if name.count("/") >= 1 else "(raiz)"}
for name, m in mods.items():
    m["internal"] = [i for i in m["imports"] if i in mods]
json.dump(mods, sys.stdout, ensure_ascii=False, indent=1)
