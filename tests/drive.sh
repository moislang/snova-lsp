#!/bin/sh
# Speaks a short LSP session to the Moilang server and checks the answers.
set -eu
SERVER=${1:-mois-lsp}
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
python3 - "$SERVER" "$ROOT" << 'PY'
import json, os, select, subprocess, sys, threading

server, root = sys.argv[1], sys.argv[2]
source = "\n".join([
    "package demo",
    "",
    "struct Point {",
    "    public var x: int",
    "    public var y: int",
    "",
    "    public method len(): int {",
    "        return x",
    "    }",
    "}",
    "",
    "func main(): int {",
    "    let p = Point(1, 2)",
    "    return p.len()",
    "}",
    "",
])

def position(text, needle):
    index = text.index(needle)
    line = text.count("\n", 0, index)
    previous = text.rfind("\n", 0, index)
    character = len(text[previous+1:index].encode("utf-16-le")) // 2
    return {"line": line, "character": character}

proc = subprocess.Popen(
    [os.path.abspath(server)],
    env={**os.environ, "PATH": ""},
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    bufsize=0,
)
stderr_text = []

def drain_stderr():
    stderr_text.append(proc.stderr.read().decode())

threading.Thread(target=drain_stderr, daemon=True).start()

def send(message):
    body = json.dumps(message, indent=2 if message.get("method") == "initialize" else None,
                      ensure_ascii=message.get("method") != "textDocument/didOpen").encode()
    frame = memoryview(("Content-Length: %d\r\n\r\n" % len(body)).encode() + body)
    while frame:
        frame = frame[proc.stdin.write(frame):]
    proc.stdin.flush()

def read_message():
    header = b""
    while b"\r\n\r\n" not in header:
        ready, _, _ = select.select([proc.stdout], [], [], 60)
        if not ready:
            raise SystemExit("timed out waiting for a frame, have " + repr(header[:200]))
        chunk = os.read(proc.stdout.fileno(), 1)
        if not chunk:
            raise SystemExit("server closed stdout, have " + repr(header[:200]) + " stderr " + repr("".join(stderr_text)[:800]))
        header += chunk
    length = 0
    for line in header.decode().split("\r\n"):
        if line.lower().startswith("content-length:"):
            length = int(line.split(":", 1)[1].strip())
    body = b""
    while len(body) < length:
        ready, _, _ = select.select([proc.stdout], [], [], 60)
        if not ready:
            raise SystemExit("timed out waiting for %d body bytes, have %d" % (length, len(body)))
        chunk = os.read(proc.stdout.fileno(), length - len(body))
        if not chunk:
            raise SystemExit("server closed during body")
        body += chunk
    return json.loads(body)

next_id = 1

def request(method, params):
    global next_id
    message_id = next_id
    next_id += 1
    send({"jsonrpc": "2.0", "id": message_id, "method": method, "params": params})
    while True:
        message = read_message()
        if message.get("id") == message_id:
            return message

def notify(method, params):
    send({"jsonrpc": "2.0", "method": method, "params": params})

failures = []

def check(name, cond):
    if cond:
        print("PASS", name, flush=True)
    else:
        print("FAIL", name, flush=True)
        failures.append(name)

uri = "file:///tmp/Point.moi"
opened = {
    "textDocument": {
        "uri": uri,
        "languageId": "moislang",
        "version": 1,
        "text": source,
    }
}
init = request("initialize", {
    # Force the initialization frame across multiple native reads.
    "initializationOptions": {"padding": "x" * 17000},
    "processId": None,
    "rootUri": "file://" + root,
    "capabilities": {},
})
caps = init.get("result", {}).get("capabilities", {})
check("initialize", caps.get("hoverProvider") is True and caps.get("definitionProvider") is True)
notify("initialized", {})
notify("textDocument/didOpen", opened)
len_pos = position(source, "p.len()")
len_pos["character"] += 2
completion = request("textDocument/completion", {
    "textDocument": {"uri": uri},
    "position": len_pos,
})
labels = [item.get("label") for item in completion.get("result", {}).get("items", [])]
check("completion", "len" in labels and "x" in labels and "y" in labels)
definition = request("textDocument/definition", {
    "textDocument": {"uri": uri},
    "position": len_pos,
})
start = definition.get("result", {}).get("range", {}).get("start", {})
check("definition", definition.get("result", {}).get("uri") == uri and start.get("line") == source[:source.index("method len")].count("\n"))
hover = request("textDocument/hover", {
    "textDocument": {"uri": uri},
    "position": len_pos,
})
value = hover.get("result", {}).get("contents", {}).get("value", "")
check("hover", "method len" in value)
symbols = request("textDocument/documentSymbol", {"textDocument": {"uri": uri}})
names = [item.get("name") for item in symbols.get("result", [])]
check("symbols", "Point" in names and "main" in names)
def change(version, text):
    notify("textDocument/didChange", {
        "textDocument": {"uri": uri, "version": version},
        "contentChanges": [{"text": text}],
    })
    message = read_message()
    params = message.get("params", {})
    check("diagnostics version %d" % version,
          message.get("method") == "textDocument/publishDiagnostics"
          and params.get("uri") == uri and params.get("version") == version)
    return params["diagnostics"]

broken = """package demo
func main(): int {
    let text = "ação 😀"; let a: bool = 7
    let b = 3
    b = 4
    return b
}
"""
diagnostics = change(2, broken)
check("compiler diagnostics", [(d.get("source"), d.get("code")) for d in diagnostics]
      == [("moil", 4001), ("moil", 4005)])
check("UTF-16 diagnostic", diagnostics and diagnostics[0]["range"]["start"] == position(broken, "a: bool"))

nested = """package demo
/// Read the outer variable.
func main(): int {
    let value = 1
    {
        let value = 2
        let text = "ação 😀"; let copy = value
    }
    return value
}
"""
check("clear diagnostics", change(4, nested) == [])
def at(method, pos, **extra):
    return request("textDocument/" + method, {
        "textDocument": {"uri": uri}, "position": pos, **extra,
    })["result"]

inner = position(nested, "value = 2")
use = position(nested, "value\n")
check("UTF-16 definition", at("definition", use)["range"]["start"] == inner)
check("doc hover", "Read the outer variable" in at("hover", position(nested, "main"))["contents"]["value"])
inside = [item["label"] for item in at("completion", use)["items"]]
outside = [item["label"] for item in at("completion", position(nested, "return value"))["items"]]
check("completion shadowing", inside.count("value") == 1 and "copy" in inside)
check("completion scope exit", outside.count("value") == 1 and "copy" not in outside and "text" not in outside)
refs = at("references", inner, context={"includeDeclaration": False})
check("shadowed references", [r["range"]["start"] for r in refs] == [use])
foreign = "file:///tmp/Foreign.moi"
notify("textDocument/didOpen", {"textDocument": {
    "uri": foreign, "version": 1, "text": "package demo\nfunc value(): int { return 7 }\n",
}})
check("open publishes once from buffer", read_message()["params"]["uri"] == foreign)
notify("workspace/didChangeWatchedFiles", {"changes": [{"uri": uri, "type": 3}]})
notify("textDocument/didChange", {"textDocument": {"uri": uri, "version": 2},
                                 "contentChanges": [{"text": ""}]})
edits = at("rename", inner, newName="innerValue")["changes"]
check("local rename isolated", list(edits) == [uri] and
      [edit["range"]["start"] for edit in edits[uri]] == [inner, use])
tokens = request("textDocument/semanticTokens/full", {"textDocument": {"uri": uri}})["result"]["data"]
line = col = 0
spans = []
for i in range(0, len(tokens), 5):
    delta, char, length = tokens[i:i + 3]
    line += delta
    col = char if delta else col + char
    spans.append((line, col, length))
check("UTF-16 token", (6, 19, 9) in spans)

# Compare actual LSP navigation to the self-hosted compiler's checked-in snapshot.
if os.environ.get("MOIL_FIXTURES"):
    fixtures = os.environ["MOIL_FIXTURES"]
    with open(os.path.join(fixtures, "AnalysisNamesSource.moi"), encoding="utf-8") as f:
        fixture = f.read()
    with open(os.path.join(fixtures, "expected/AnalysisNamesSource.schema4.json")) as f:
        expected = json.load(f)
    check("compiler fixture accepted", change(5, fixture) == [])
    def from_byte(offset):
        prefix = fixture.encode()[:offset].decode()
        return {"line": prefix.count("\n"),
                "character": len(prefix.split("\n")[-1].encode("utf-16-le")) // 2}
    declarations = expected["symbols"] + expected["locals"]
    for row in expected["uses"]:
        if row["target"] < 0:
            continue
        target = declarations[row["target"]]
        definition = at("definition", from_byte(row["start"]))
        check("schema 4 definition at byte %d" % row["start"], definition and
              definition["uri"] == uri and definition["range"]["start"] == from_byte(target["start"]))

    # A line-only lowering error must not paint the entire statement.
    def span(text, needle):
        start = position(text, needle)
        return {"start": start, "end": {**start, "character": start["character"] +
                                         len(needle.encode("utf-16-le")) // 2}}

    cases = """package demo
struct Point {
    public var x: int
}
func main(): int {
    let s = "😀"; let reader = JsonParser()
    let p = Point(1)
    let b = p.x + p.missing()
    let v = p.x + missingValue
    return reader.parse("ok")
}
""".replace("\n", "\r\n")
    errors = change(6, cases)
    targets = ["JsonParser", "missing", "missingValue", "parse"]
    check("focused lowering errors", [d["code"] for d in errors] == [3001] * len(targets))
    for error, target in zip(errors, targets):
        expected_range = span(cases, target)
        check("diagnostic on " + target, error["range"] == expected_range and
              target in error["message"])

    for version, (fragment, marker) in enumerate([('let x = "oops', '"'), ('let x = /*', '/*')], 7):
        text = "package demo\nfunc main(): int {\n    " + fragment + "\n    return 1\n}\n"
        errors = change(version, text)
        check("unclosed " + marker, errors and errors[0]["code"] == 1001 and
              errors[0]["range"] == span(text, marker) and "Unclosed" in errors[0]["message"])

    incomplete = "package demo\nfunc main(): int {\n    let x = p.\n    return 1\n}\n"
    errors = change(9, incomplete)
    caret = span(incomplete, "p.")["end"]
    check("missing identifier preserves caret", errors and errors[0]["code"] == 2001 and
          errors[0]["range"] == {"start": caret, "end": caret})

shutdown = request("shutdown", None)
check("shutdown", "result" in shutdown and shutdown.get("result") is None)
notify("exit", {})
proc.stdin.close()
code = proc.wait(timeout=20)
err = proc.stderr.read().decode()
check("exit", code == 0)
if err.strip():
    print(err)
if failures:
    raise SystemExit(1)
PY
