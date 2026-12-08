#!/usr/bin/env python3
"""Pureza por função, com propagação pelas chamadas (dentro do módulo e entre módulos). Aproximação por regex.
Impura na origem: função @external, ou que chama diretamente processo, ator, arquivo, ambiente, rede, log."""
import json, re, sys
from pathlib import Path
src = Path.home() / "git/supernova/src"
STD = re.compile(r"\b(process\.(send|call|receive\w*|start|spawn\w*|sleep|new_subject|self|kill|send_after|is_alive|subject_owner|monitor\w*|link|unlink|register|named)|actor\.(call|start|send|new\w*)|simplifile\.\w+|envoy\.\w+|io\.(print\w*|debug)|httpc\.\w+|hackney\.\w+|logging\.\w+|crypto\.strong_random\w*|supervisor\.\w+|static_supervisor\.\w+|stratus\.\w+|mist\.\w+|yay\.parse_file)\(")
PURE_FFI = set("crypto:hash erlang:binary_to_atom erlang:bxor erlang:element erlang:float_to_binary erlang:integer_to_binary erlang:list_to_tuple erlang:phash2 lists:seq supernova_agent_identity_ffi:encode_principal supernova_agent_identity_ffi:decode_principal supernova_audit_ffi:escape_field supernova_codigo_ffi:sha256_hex supernova_discord_ffi:encode_json supernova_gemini_ffi:to_json supernova_harness_ffi:json_encode supernova_harness_ffi:json_first_key supernova_ledger_ffi:format_float supernova_mcp_ffi:dynamic_to_json supernova_mcp_computer_ffi:person_hash supernova_search_index_ffi:checksum supernova_search_index_ffi:complete_lines supernova_search_index_ffi:parse_entries supernova_self_ffi:has_ascii_letter supernova_self_ffi:sha256_hex supernova_text_ffi:fold supernova_tool_description_ffi:ordered_fields supernova_webhook_ffi:hub_signature_valid".split())
BOUND = re.compile(r"(?:let\s+(?:assert\s+)?|fn\s*\(|use\s+)([^=\n{]*)")
TOP = re.compile(r"^(pub )?fn ([a-z_][a-z0-9_]*)\(")
mods = {}
for path in sorted(src.rglob("*.gleam")):
    name = str(path.relative_to(src))[:-6]
    lines = [l for l in path.read_text().splitlines() if not l.lstrip().startswith("//")]
    alias, unq = {}, {}
    for m in re.finditer(r"^import ([a-z0-9_/]+)(?:\.\{([^}]*)\})?(?: as ([a-z0-9_]+))?", "\n".join(lines), re.M):
        target = m.group(1); alias[m.group(3) or target.split("/")[-1]] = target
        for item in (m.group(2) or "").split(","):
            item = item.strip()
            if item and not item.startswith("type ") and item[0].islower():
                unq[item.split(" as ")[-1].strip()] = (target, item.split(" as ")[0].strip())
    fns, cur, ext_next = {}, None, None
    for l in lines:
        if l.startswith("@external"):
            ext_next = l; cur = None; continue
        m = TOP.match(l)
        if m:
            cur = m.group(2); fns[cur] = {"body": [], "ext": ext_next}; ext_next = None
        elif l and not l[0].isspace() and l[0] != "}" and l[0] != ")":
            cur = None
        if cur: fns[cur]["body"].append(l)
    mods[name] = {"alias": alias, "unq": unq, "fns": fns}
impure, why = {}, {}
for n, m in mods.items():
    for f, d in m["fns"].items():
        body = "\n".join(d["body"])
        if d["ext"]:
            tgt = re.sub(r'@external\(erlang, "([^"]*)", "([^"]*)"\)', r"\1:\2", d["ext"].strip())
            impure[(n, f)] = tgt not in PURE_FFI; why[(n, f)] = "@external " + tgt
        else:
            s = STD.search(body)
            impure[(n, f)] = bool(s)
            if s: why[(n, f)] = s.group(0)[:-1]
        deps = set()
        for a, g in re.findall(r"\b([a-z_][a-z0-9_]*)\.([a-z_][a-z0-9_]*)\b", body):
            if a in m["alias"] and m["alias"][a] in mods: deps.add((m["alias"][a], g))
        sig = body.split("{", 1)[0]
        bound = set(re.findall(r"\b([a-z_][a-z0-9_]*)\s*:", sig)) | {w for grp in BOUND.findall(body) for w in re.findall(r"\b[a-z_][a-z0-9_]*\b", grp)}
        bound |= {w for pat in re.findall(r"^\s*(.*?)->", body, re.M) for w in re.findall(r"\b[a-z_][a-z0-9_]*\b", pat) if "(" not in pat or True} - set(m["fns"]) if False else bound
        for tok in set(re.findall(r"\b[a-z_][a-z0-9_]*\b", "\n".join(d["body"][1:]) if len(d["body"]) > 1 else body.split(")", 1)[-1])):
            if tok in bound: continue
            if tok in m["fns"] and tok != f: deps.add((n, tok))
            if tok in m["unq"] and m["unq"][tok][0] in mods: deps.add(m["unq"][tok])
        d["deps"] = deps
changed = True
while changed:
    changed = False
    for n, m in mods.items():
        for f, d in m["fns"].items():
            if impure[(n, f)]: continue
            for dep in d["deps"]:
                if impure.get(dep):
                    impure[(n, f)] = True; why[(n, f)] = "chama " + dep[0].replace("supernova/", "") + "." + dep[1]; changed = True; break
out = {}
for n, m in mods.items():
    bad = [f for f in m["fns"] if impure[(n, f)]]
    out[n] = {"fns": len(m["fns"]), "impure": len(bad), "examples": [(f, why[(n, f)]) for f in bad[:4]]}
json.dump(out, open("funcoes.json", "w"), ensure_ascii=False, indent=1)
json.dump({n + "." + f: [impure[(n, f)], why.get((n, f), ""), bool(d["ext"])] for n, m in mods.items() for f, d in m["fns"].items()}, open("fn_oraculo.json", "w"), ensure_ascii=False)
