"""Experimento 2 (chave paga): cache implícito x explícito no Gemini.

Conteúdo sintético, mesma forma dos prompts do Supernova. Lê
usageMetadata de cada chamada, soma o custo e para sozinho no teto.

Cenários (cada um com um "sal" próprio no system, caches separados):
  A_atual      hora + humor no system, antes do histórico (como hoje)
  B_estavel    system fixo; hora + humor colados na mensagem atual
  C_deslizante B com a janela cheia perdendo uma troca por turno
  E_intraturno rodadas de ferramenta dentro de um turno (system de hoje)
  F_explicito  system + tools num cachedContents; histórico como em B

A chave vem do .env da homologação (nunca impressa).
Uso: python3 -I cache_exp2.py [--dry]
"""

import json
import os
import random
import sys
import time
import urllib.error
import urllib.request

MODEL = os.environ.get("GEMINI_MODEL", "gemini-3.8-flash")
API = "https://generativelanguage.googleapis.com/v1beta"
TURNS = int(os.environ.get("TURNS", "20"))
GAP_S = float(os.environ.get("GAP_S", "4"))
CAP_USD = float(os.environ.get("CAP_USD", "2.0"))
ENV_FILE = os.path.expanduser(os.environ.get("ENV_FILE", "~/git/supernova-hml/.env"))
ENV_VAR = os.environ.get("ENV_VAR", "SUPERNOVA_PROVIDER_GEMINI_API_KEY")
DRY = "--dry" in sys.argv

# US$ por 1M tokens (Gemini 3.8 Flash, Standard, até 31/12/2026)
PRICE_IN, PRICE_CACHED, PRICE_OUT, PRICE_STORAGE_H = 0.75, 0.075, 3.75, 0.50

HERE = os.path.dirname(os.path.abspath(__file__))
rng = random.Random(42)
WORDS = ("pessoa agente memória conversa trabalho agenda computador navegador "
         "aprovação cofre resposta curta voz texto leitura documento tarefa "
         "cuidado calma pergunta claro sempre nunca antes depois quando").split()


def prose(n, seed):
    r = random.Random(seed)
    return " ".join(r.choice(WORDS) for _ in range(n))


STATIC_SYSTEM = "Você é Belle.\n\n" + prose(1500, 1)
TOOLS = [{"functionDeclarations": [{
    "name": f"ferramenta_{i}",
    "description": prose(40, 100 + i),
    "parametersJsonSchema": {"type": "object", "properties": {
        "acao": {"type": "string", "description": prose(15, 200 + i)},
        "alvo": {"type": "string", "description": prose(10, 300 + i)}},
        "required": ["acao"]}} for i in range(20)]}]
GEN = {"maxOutputTokens": 256, "temperature": 0, "thinkingConfig": {"thinkingLevel": "low"}}


def volatile(t):
    return (f"Agora: sábado, 2026-11-28, 22:{10 + t % 50:02d}\n"
            f"Humor: {rng.choice(['calma', 'atenta', 'animada', 'cansada'])} (valência: {rng.random():.2f})")


def user_text(t):
    return f"Mensagem {t}: " + prose(60, 1000 + t)


def model_text(t):
    return f"Resposta {t}: " + prose(70, 2000 + t)


def u(text):
    return {"role": "user", "parts": [{"text": text}]}


def m(text):
    return {"role": "model", "parts": [{"text": text}]}


PRIOR = []
for k in range(15):
    PRIOR += [u(user_text(-100 + k)), m(model_text(-100 + k))]


def salted(tag):
    return f"[pessoa {tag} {random.Random(tag).random()}]\n" + STATIC_SYSTEM


def load_key():
    with open(ENV_FILE) as f:
        for line in f:
            if line.startswith(ENV_VAR + "="):
                return line.split("=", 1)[1].strip().strip('"').strip("'")
    raise SystemExit(f"{ENV_VAR} não encontrada em {ENV_FILE}")


class Run:
    def __init__(self, key):
        self.key = key
        self.spent = 0.0
        self.results = []

    def http(self, method, path, payload=None):
        if DRY:
            n = len(json.dumps(payload or {})) // 4
            return {"usageMetadata": {"promptTokenCount": n}, "name": "cachedContents/dry"}
        req = urllib.request.Request(
            f"{API}/{path}", method=method,
            data=json.dumps(payload).encode() if payload is not None else None,
            headers={"content-type": "application/json", "x-goog-api-key": self.key})
        for attempt in range(6):
            try:
                with urllib.request.urlopen(req, timeout=60) as resp:
                    body = resp.read()
                    return json.loads(body) if body else {}
            except urllib.error.HTTPError as e:
                msg = e.read().decode()[:400]
                if e.code in (429, 500, 503):
                    print(f"  (HTTP {e.code}, tentativa {attempt + 1}; esperando)", flush=True)
                    time.sleep(10 * (attempt + 1))
                    continue
                raise SystemExit(f"HTTP {e.code}: {msg}")
            except (TimeoutError, urllib.error.URLError) as e:
                print(f"  ({type(e).__name__}, tentativa {attempt + 1})", flush=True)
                time.sleep(5)
        raise SystemExit("falhas persistentes")

    def generate(self, scenario, step, payload):
        if self.spent >= CAP_USD:
            raise SystemExit(f"teto de US$ {CAP_USD} atingido (gasto {self.spent:.4f})")
        usage = self.http("POST", f"models/{MODEL}:generateContent", payload).get("usageMetadata", {})
        p = usage.get("promptTokenCount", 0)
        c = usage.get("cachedContentTokenCount") or 0
        out = (usage.get("candidatesTokenCount") or 0) + (usage.get("thoughtsTokenCount") or 0)
        cost = ((p - c) * PRICE_IN + c * PRICE_CACHED + out * PRICE_OUT) / 1e6
        self.spent += cost
        row = {"cenario": scenario, "passo": step, "prompt": p, "cache": c, "saida": out,
               "custo": round(cost, 6), "pct": round(100 * c / p, 1) if p else 0}
        self.results.append(row)
        print(f"{scenario:13s} {step:2d}: prompt={p:6d} cache={c:6d} ({row['pct']:5.1f}%) "
              f"saída={out:4d} US$ {cost:.5f}  acumulado US$ {self.spent:.4f}", flush=True)
        self.save()

    def save(self):
        with open(os.path.join(HERE, "resultado2.json"), "w") as f:
            json.dump({"model": MODEL, "gasto_usd": self.spent, "results": self.results},
                      f, ensure_ascii=False, indent=1)


def body(system, contents):
    return {"systemInstruction": {"parts": [{"text": system}]}, "contents": contents,
            "tools": TOOLS, "generationConfig": GEN}


def turns_stable(run, tag, slide=False):
    hist = list(PRIOR)
    for t in range(TURNS):
        msg = user_text(t) + "\n\n[contexto]\n" + volatile(t)
        window = hist[-30:] if slide else hist
        run.generate(tag, t, body(salted(tag), window + [u(msg)]))
        hist = hist + [u(user_text(t)), m(model_text(t))]
        time.sleep(GAP_S)


def main():
    run = Run(None if DRY else load_key())

    # A: como é hoje
    hist = list(PRIOR)
    for t in range(TURNS):
        contents = hist + [u(user_text(t))]
        run.generate("A_atual", t, body(salted("A") + "\n\n" + volatile(t), contents))
        hist = contents + [m(model_text(t))]
        time.sleep(GAP_S)

    turns_stable(run, "B_estavel")
    turns_stable(run, "C_deslizante", slide=True)

    # E: dentro de um turno
    sysE = salted("E") + "\n\n" + volatile(0)
    contents = list(PRIOR) + [u(user_text(0))]
    for r in range(8):
        run.generate("E_intraturno", r, body(sysE, contents))
        contents = contents + [
            {"role": "model", "parts": [{"functionCall": {"id": f"c{r}", "name": "ferramenta_1",
                                                          "args": {"acao": "ler"}},
                                         "thoughtSignature": "skip_thought_signature_validator"}]},
            {"role": "user", "parts": [{"functionResponse": {"id": f"c{r}", "name": "ferramenta_1",
                                                             "response": {"result": prose(300, 5000 + r)}}}]}]
        time.sleep(GAP_S)

    # F: cache explícito com system + tools (+ histórico prévio, para passar do mínimo)
    cache = run.http("POST", "cachedContents", {
        "model": f"models/{MODEL}",
        "systemInstruction": {"parts": [{"text": salted("F")}]},
        "tools": TOOLS,
        "contents": PRIOR,
        "ttl": "900s"})
    name = cache.get("name")
    cached_n = cache.get("usageMetadata", {}).get("totalTokenCount", 0)
    print(f"cache explícito criado: {cached_n} tokens", flush=True)
    run.spent += cached_n * PRICE_IN / 1e6 + cached_n * PRICE_STORAGE_H * 0.25 / 1e6
    try:
        new = []
        for t in range(TURNS):
            msg = user_text(t) + "\n\n[contexto]\n" + volatile(t)
            run.generate("F_explicito", t, {"cachedContent": name, "contents": new + [u(msg)],
                                            "generationConfig": GEN})
            new = new + [u(user_text(t)), m(model_text(t))]
            time.sleep(GAP_S)
    finally:
        if name and not DRY:
            run.http("DELETE", name)
            print("cache explícito apagado", flush=True)

    print("\nresumo (a partir do passo 1):")
    for s in ["A_atual", "B_estavel", "C_deslizante", "E_intraturno", "F_explicito"]:
        rs = [r for r in run.results if r["cenario"] == s and r["passo"] >= 1]
        tp, tc = sum(r["prompt"] for r in rs), sum(r["cache"] for r in rs)
        hits = sum(r["cache"] > 0 for r in rs)
        cost = sum(r["custo"] for r in rs)
        print(f"  {s:13s} acertos {hits:2d}/{len(rs):2d}  {100 * tc / tp if tp else 0:5.1f}% em cache  US$ {cost:.4f}")
    print(f"gasto total estimado: US$ {run.spent:.4f}")
    run.save()


if __name__ == "__main__":
    main()
