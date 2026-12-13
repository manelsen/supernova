"""Submit an operator-selected ComfyUI API workflow on the loopback interface."""
import json
import os
import re
from pathlib import Path
from bridge import local_api


def generate(kind, prompt, path, request):
    if kind not in ("image", "video") or not prompt.strip() or len(prompt) > 4000:
        raise ValueError("Pedido de mídia inválido")
    graph = json.loads(Path(path).read_text(encoding="utf-8"))
    slots = [node["inputs"] for node in graph.values()
             if node.get("inputs", {}).get("text") == "{{prompt}}"]
    if len(slots) != 1:
        raise ValueError("Use {{prompt}} no campo text de um único nó positivo.")
    slots[0]["text"] = prompt
    return request("/prompt", {"prompt": graph})["prompt_id"]


def outputs(job, request):
    if not re.fullmatch(r"[a-zA-Z0-9_-]{1,128}", job):
        raise ValueError("Identificador de mídia inválido")
    item = request("/history/" + job).get(job)
    if not item:
        return "Na fila, em processamento ou fora do histórico."
    if item.get("status", {}).get("status_str") == "error":
        return "Falha na geração. Consulte o ComfyUI."
    files = [str(Path(entry.get("subfolder", "")) / entry["filename"])
             for node in item.get("outputs", {}).values()
             for field in ("images", "videos", "gifs")
             for entry in node.get(field, []) if entry.get("type") == "output"]
    return "\n".join(files) or "Nenhum arquivo salvo pelo fluxo."


def command(verb, arg):
    request = local_api(os.getenv("SN_COMFY_PORT", "8188"))
    if verb == "/midia":
        return outputs(arg, request)
    kind = {"/imagem": "image", "/video": "video"}[verb]
    path = os.getenv("SN_" + kind.upper() + "_WORKFLOW")
    if not path:
        raise ValueError(f"Defina SN_{kind.upper()}_WORKFLOW")
    return "Consulte com /midia " + generate(kind, arg, path, request)
