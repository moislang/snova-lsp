"""Measure stdio round trips with one outstanding request, including JSON I/O."""
import hashlib
import json
from pathlib import Path
import signal
import statistics
import subprocess
import sys
import time

root = Path(__file__).resolve().parents[1]
source = root / "src/Main.moi"
text = source.read_text()
uri = source.as_uri()
runs = 7
server = subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
seq = 0


def rpc(method, params, notification=False):
    global seq
    seq += 1
    msg = dict(jsonrpc="2.0", method=method, params=params)
    if not notification:
        msg["id"] = seq
    data = json.dumps(msg, ensure_ascii=False).encode()
    signal.alarm(60)
    server.stdin.write(b"Content-Length: %d\r\n\r\n" % len(data) + data)
    server.stdin.flush()
    if notification and method not in ("textDocument/didOpen", "textDocument/didChange"):
        return
    while True:
        header = server.stdout.readline()
        if not header:
            raise RuntimeError("server stopped")
        length = int(header.split(b":")[1])
        if server.stdout.readline() != b"\r\n":
            raise ValueError("Malformed LSP header")
        reply = json.loads(server.stdout.read(length))
        if notification and reply.get("method") == "textDocument/publishDiagnostics":
            if reply["params"]["uri"] == uri:
                assert reply["params"]["version"] == params["textDocument"]["version"]
                return reply["params"]["diagnostics"]
        elif "id" in reply:
            if reply["id"] != seq:
                raise ValueError(f"Expected response {seq}, received {reply['id']}")
            return reply["result"]


def measure(name, action, count=runs):
    timings = []
    digest = hashlib.sha256()
    for i in range(count):
        start = time.perf_counter()
        result = action(i)
        timings.append((time.perf_counter() - start) * 1000)
        digest.update(json.dumps(result, sort_keys=True).encode())
    print(f"{name:24} median {statistics.median(timings):8.2f} ms  "
          f"first {timings[0]:8.2f} ms  {digest.hexdigest()[:12]}", flush=True)


def timeout(*_):
    raise TimeoutError("LSP timed out")


signal.signal(signal.SIGALRM, timeout)
try:
    rpc("initialize", dict(rootUri=root.as_uri(), capabilities={"workspace": {"configuration": True}}))
    rpc("initialized", {}, True)
    measure("open + initialization", lambda _: rpc("textDocument/didOpen", dict(
        textDocument=dict(uri=uri, text=text, languageId="moislang", version=1)), True), 1)
    line = next(i for i, row in enumerate(text.splitlines()) if "server.serve()" in row)
    col = text.splitlines()[line].index("server.")
    for method, offset in [("hover", 2), ("definition", 2), ("completion", 7),
                           ("completion", 0), ("documentSymbol", None),
                           ("semanticTokens/full", None)]:
        params = dict(textDocument=dict(uri=uri))
        if offset is not None:
            params["position"] = dict(line=line, character=col + offset)
        measure(method + (" global" if offset == 0 else ""),
                lambda _: rpc("textDocument/" + method, params))
    measure("edit + diagnostics", lambda i: rpc("textDocument/didChange", dict(
        textDocument=dict(uri=uri, version=i + 2),
        contentChanges=[dict(text=text + "// edit %d\n" % i)]), True))
    deep = ("package demo\nclass Leaf { name: string }\n"
            "class Store { public method current(): Leaf { return Leaf() } }\n"
            "func lookup(store: Store): string { return na }\n")
    rpc("textDocument/didChange", dict(textDocument=dict(uri=uri, version=runs + 2),
        contentChanges=[dict(text=deep)]), True)
    cursor = dict(line=3, character=deep.splitlines()[3].index(" na") + 3)
    def deep_completion(_):
        page = rpc("textDocument/completion", dict(textDocument=dict(uri=uri), position=cursor))
        assert any(it["label"] == "store.current().name" for it in page["items"])
        return page
    measure("completion deep", deep_completion)
    rpc("shutdown", None)
    rpc("exit", {}, True)
    server.wait(timeout=5)
finally:
    if server.poll() is None:
        server.kill()
        server.wait()
