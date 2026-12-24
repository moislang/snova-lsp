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
    "capabilities": {"textDocument": {"completion": {"completionItem": {"snippetSupport": True, "labelDetailsSupport": True}}}},
})
with open(os.path.join(root, "VERSION")) as version_file:
    check("server version", init["result"]["serverInfo"]["version"] == version_file.read().strip())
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
check("completion shadowing", inside.count("value") == 1 and "text" in inside and "copy" not in inside)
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
    # A nested empty object or array must consume only its own delimiter.
    # Include the request ID last, as some clients do, even on cache hits.
    for empty in ({}, []):
        send({"jsonrpc": "2.0", "method": "textDocument/semanticTokens/full",
              "params": {"textDocument": {"uri": uri}, "extra": {"empty": empty}},
              "id": 'cached-"id"'})
        cached = read_message()
        check("cached tokens and trailing ID " + str(empty),
              cached.get("id") == 'cached-"id"' and cached["result"]["data"] == tokens)
    fixtures = os.environ["MOIL_FIXTURES"]
    with open(os.path.join(fixtures, "AnalysisNamesSource.moi"), encoding="utf-8") as f:
        fixture = f.read()
    with open(os.path.join(fixtures, "expected/AnalysisNamesSource.schema4.json")) as f:
        expected = json.load(f)
    check("compiler fixture accepted", change(5, fixture) == [])
    refreshed = request("textDocument/semanticTokens/full", {"textDocument": {"uri": uri}})
    check("semantic cache invalidated after edit", refreshed["result"]["data"] != tokens)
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

    def complete_after(text, needle):
        loc = span(text, needle)["end"]
        return {it["label"]: it for it in at("completion", loc)["items"]}

    def fixes(text, name):
        return at("codeAction", position(text, name), range=span(text, name),
                  context={"diagnostics": []})

    scoped_compiler = os.path.isfile(os.path.join(fixtures, "projects/optionContracts/optionContracts.test.moi"))
    void = "void" if scoped_compiler else "unit"
    map_name, prefix, fuzzy_name, family, other = (
        ("LinearMap", "LinearM", "LnMp", "Lin", "LinkedMap") if scoped_compiler
        else ("IntMap", "IntM", "InMp", "Int", "IntSet"))
    map_type = map_name + ("<int, int>" if scoped_compiler else "")
    path = "moilang.library.collections.map." + map_name
    insert = "put(3, 1)" if scoped_compiler else "initialize(3)"
    demo = """package demo
func main(): int {
    let table = IntMap()
    table.initialize(3)
    return table.count()
}
"""
    demo = demo.replace("IntMap", map_type).replace("initialize(3)", insert)
    change(10, demo)
    options = complete_after(demo, prefix)
    item = options.get(map_name, {})
    edits = item.get("additionalTextEdits", [])
    check("library class auto-import", item.get("kind") == 7 and len(edits) == 1 and
          edits[0]["newText"].strip() == "import " + path)
    actions = fixes(demo, map_name)
    check("library quick fix", len(actions) == 1 and actions[0]["edit"]["changes"][uri] == edits)
    imported = demo.replace("package demo", "package demo\nimport " + path)
    errors = change(11, imported)
    check("imported library diagnostics", not errors)
    check("library member", insert.split("(")[0] in complete_after(imported, "table." + insert[:2]))
    check("hide private methods", ("find" if scoped_compiler else "bucketIndex") not in complete_after(imported, "table."))
    check("no duplicate import", not fixes(imported, map_type + "()") and
          "additionalTextEdits" not in complete_after(imported, "let table = " + prefix)[map_name])
    partial = "package demo\nimport moilang.library.collections.\n"
    change(12, partial)
    result = complete_after(partial, "collections.")
    check("import path", result.get(path, {}).get("textEdit") == {
        "range": span(partial, "moilang.library.collections."), "newText": path})
    builtin = "package demo\nimport moilang.library.runtime.Runtime\nfunc main(): int { return Runtime.argumentCount() }\n"
    change(13, builtin)
    runtime = complete_after(builtin, "Runtime.")
    check("runtime intrinsic", "argumentCount" in runtime and "additionalTextEdits" not in runtime["argumentCount"])
    change(14, "package demo\n// IntM")
    check("skip comments", not complete_after("package demo\n// IntM", "IntM"))
    missing = imported.replace("table." + insert, "table.unknown(3)")
    errors = change(15, missing)
    check("unknown library member remains an error", len(errors) == 1 and
          errors[0]["range"] == span(missing, "unknown"))
    package_import = imported.replace(path, "moilang.library.collections.map")
    change(16, package_import)
    check("package import covers type", not fixes(package_import, map_type + "()") and
          "additionalTextEdits" not in complete_after(package_import, "let table = " + prefix)[map_name])
    windows = "package demo\r\nimport moilang.library.runtime.Runtime // cli\r\nfunc main(): int { return Reg }\r\n"
    change(17, windows)
    regex_options = complete_after(windows, "return Reg")
    for label in ("Regex", "RegexProgram"):
        edits = regex_options[label].get("additionalTextEdits", [])
        check("source file import for " + label, len(edits) == 1 and
              edits[0]["newText"] == "import moilang.library.text.Regex\r\n" and
              edits[0]["range"]["start"] == position(windows, "func main"))
    pointer = "package demo\nfunc main(): int { return SoloP }\n"
    change(18, pointer)
    check("builtin type", complete_after(pointer, "SoloP")["SoloPointer"]["detail"] ==
          "moilang.library.memory.pointer.SoloPointer")
    local_type = "package demo\nclass IntMap {}\nfunc main(): int { let t = IntMap() return 0 }\n"
    local_type = local_type.replace("IntMap", map_name)
    change(19, local_type)
    check("local type wins", not fixes(local_type, map_name + "()") and
          "additionalTextEdits" not in complete_after(local_type, "let t = " + prefix)[map_name])
    # Opening a compiler source must not make it an import candidate.
    internal = "file:///tmp/InternalTool.moi"
    notify("textDocument/didOpen", {"textDocument": {
        "uri": internal, "version": 1,
        "text": "package mois.compiler.analysis\nclass AnalysisApi { public method analyze(): int { return 0 } }\n",
    }})
    read_message()
    for version, label in enumerate(("AnalysisApi", "compileSource", "readSource", "CallingConvention", "CompilerState"), 20):
        sample = "package demo\nfunc main(): int { return " + label + "() }\n"
        change(version, sample)
        check("hide internal " + label, label not in complete_after(sample, "return " + label[:5])
              and not fixes(sample, label))
    trait = "package demo\nfunc main(): int { return Readable() }\n"
    change(25, trait)
    suggestion = complete_after(trait, "Reada")["Readable"]
    check("builtin trait", suggestion["kind"] == 8 and
          fixes(trait, "Readable")[0]["edit"]["changes"][uri] == suggestion["additionalTextEdits"])
    for version, hidden in enumerate(("mois.compiler", "mois.compiler.analysis",
                                      "mois.compiler.analysis.AnalysisApi"), 26):
        api = "package demo\nimport " + hidden + "\nfunc main(): int { return 0 }\n"
        errors = change(version, api)
        check("reserved import " + hidden, len(errors) == 1 and errors[0]["code"] == 4028 and
              errors[0]["range"] == span(api, hidden) and "moilang.library" in errors[0]["message"])
    partial = "package demo\nimport mois.compiler.ana\n"
    change(29, partial)
    check("hide compiler package paths", not complete_after(partial, "compiler.ana"))
    use = api.replace("return 0", "let api = AnalysisApi()\n return api.analyze()")
    change(30, use)
    check("hide internal methods", "analyze" not in complete_after(use, "api."))
    fuzzy = "package demo\nfunc main(): int { return InMp }\n"
    fuzzy = fuzzy.replace("InMp", fuzzy_name)
    change(31, fuzzy)
    check("abbreviated public import", map_name in complete_after(fuzzy, fuzzy_name))
    call = "package demo\nfunc combine(): int { return 0 }\nfunc main(): int {\n    let count = 1\n    return co\n}\n"
    change(32, call)
    options = complete_after(call, "return co")
    check("local before function", options["count"]["sortText"] < options["combine"]["sortText"])
    check("function snippet", options["combine"].get("insertText") == "combine($0)" and
          options["combine"].get("insertTextFormat") == 2)
    parens = call.replace("return co", "return co()")
    change(33, parens)
    check("preserve existing parentheses", "insertText" not in complete_after(parens, "return co")["combine"])
    scoped = call.replace("package demo", "package demo\nimport " + path).replace("return co", "return " + family)
    change(34, scoped)
    options = complete_after(scoped, "return " + family)
    check("imported before new import", options[map_name]["sortText"] < options[other]["sortText"])
    example = 'package com.aggitech\n\nfunc main() {\n    Console.printline("Olá!")\n}\n'
    errors = change(35, example)
    check("missing console import", len(errors) == 1 and errors[0]["code"] == 4025 and
          errors[0]["range"] == span(example, "Console"))
    quick = fixes(example, "Console")
    edits = complete_after(example, "Cons")["Console"]["additionalTextEdits"]
    check("console quick fix and auto-import agree", len(quick) == 1 and
          quick[0]["edit"]["changes"][uri] == edits and len(edits) == 1 and
          edits[0]["newText"] == "import moilang.library.io.Console\n")
    check("console method auto-import", complete_after(example, "Console.")["printline"]["additionalTextEdits"] == edits)
    fixed = example.replace("\n\n", "\n" + edits[0]["newText"] + "\n")
    check("console import clears diagnostic", change(36, fixed) == [] and not fixes(fixed, "Console"))
    missing_runtime = "package demo\nfunc main(): int { return Runtime.argumentCount() }\n"
    errors = change(37, missing_runtime)
    check("Runtime needs its own import", len(errors) == 1 and errors[0]["code"] == 4026 and
          errors[0]["range"] == span(missing_runtime, "Runtime"))
    type_name = "LocalDate" if scoped_compiler else map_name
    type_path = "moilang.library.time.LocalDate" if scoped_compiler else path
    annotation = "package demo\nfunc read(input: " + type_name + "): int { return 1 }\n"
    errors = change(38, annotation)
    check("missing type import", len(errors) == 1 and errors[0]["code"] == 4027 and
          errors[0]["range"] == span(annotation, type_name) and len(fixes(annotation, type_name)) == 1)
    check("imported type annotation", not change(39, annotation.replace("package demo",
          "package demo\nimport " + type_path)))

    model = "package com.aggitech.model\n\nclass User {\n    int id\n}"
    errors = change(40, model)
    check("field syntax diagnostic", len(errors) == 1 and errors[0]["code"] == 2001 and
          errors[0]["range"] == span(model, "int id") and "id: int" in errors[0]["message"])
    actions = fixes(model, "id")
    check("field syntax edit", len(actions) == 1 and actions[0]["edit"]["changes"][uri] ==
          [{"range": span(model,"int id"), "newText": "id: int"}])
    check("respect action kind", not at("codeAction", position(model, "id"), range=span(model, "id"),
          context={"diagnostics": [], "only": ["refactor"]}))
    correct = model.replace("int id", "id: int")
    check("model without routines", not change(41, correct))
    options = complete_after(correct, "id: i")
    check("type completion", "int" in options and "if" not in options and "import" not in options)
    check("unclosed model", any(e["code"] == 2001 for e in change(42, correct[:-1])))
    documented = """package demo
/**
 * Soma dois números.
 * @param left Primeiro valor
 * @param right Segundo valor
 * @return A soma
 * @example add(1, 2)
 */
public func add(left: int, right: int): int { return left + right }
func main(): int { return add(1) }
"""
    errors = change(43, documented)
    check("argument count", len(errors) == 1 and errors[0]["code"] == 4006 and
          "expects 2 arguments, received 1" in errors[0]["message"] and
          errors[0]["range"] == {**span(documented, "add(1)"), "end":position(documented, "(1) }")})
    def moidoc(text):
        return "Soma dois números" in text and "Primeiro valor" in text and "**Returns** A soma" in text and "/**" not in text
    check("Moidoc hover", moidoc(at("hover", position(documented,"add(1)"))["contents"]["value"]))
    check("Moidoc completion", moidoc(complete_after(documented, "return ad")["add"]["documentation"]["value"]))
    sig = at("signatureHelp", span(documented, "return add(")["end"])["signatures"][0]
    check("Moidoc signature", moidoc(sig["documentation"]["value"]) and
          sig["parameters"][1]["documentation"]["value"] == "Segundo valor")
    for v, args, count in [(44,"",0),(45,"add(1,2)",1),(46,"1,2,3",3)]:
        errors = change(v, documented.replace("return add(1)", "return add("+args+")"))
        check("arity "+args, len(errors) == 1 and "received "+str(count) in errors[0]["message"])

    method = """package demo
class Calculator {
    /// Combina dois valores.
    /// @param x Primeiro
    /// @param y Segundo
    public method sum(x: int, y: int): int { return x + y }
}
func main(): int {
    let c = Calculator()
    return c.sum(1)
}
"""
    errors = change(47, method)
    check("method arity excludes receiver", len(errors) == 1 and "expects 2 arguments, received 1" in errors[0]["message"])
    sig = at("signatureHelp", span(method, "c.sum(")["end"])["signatures"][0]
    check("line Moidoc", "Combina dois valores" in sig.get("documentation", {}).get("value","") and
          sig["parameters"][0]["documentation"]["value"] == "Primeiro")
    check("lens capability", caps["codeLensProvider"]["resolveProvider"])
    lenses = request("textDocument/codeLens", {"textDocument":{"uri":uri}})["result"]
    lens = next(x for x in lenses if x["data"]["name"] == "sum")
    check("deferred reference lens", "command" not in lens and lens["range"] == span(method, "sum"))
    command = request("codeLens/resolve", lens)["result"]["command"]
    check("bound reference lens", command["title"] == "1 reference in file")
    check("lens command", request("workspace/executeCommand", command).get("result", False) is None)
    check("corrected method", change(48, method.replace("c.sum(1)", "c.sum(1, 2)")) == [])
    check("reject stale lens", request("codeLens/resolve", lens)["error"]["code"] == -32801)

    partial = documented.replace("return add(1) }", "return add(1, ")
    change(49, partial)
    sig = at("signatureHelp", span(partial, "return add(1, ")["end"])
    check("Moidoc while typing", sig["activeParameter"] == 1 and
          sig["signatures"][0]["parameters"][1]["documentation"]["value"] == "Segundo valor")
    missing = model.replace("int id", "private var id int")
    change(50, missing)
    check("missing field colon", fixes(missing, "id")[0]["edit"]["changes"][uri][0]["newText"] == "id: int")
    receiver = """package com.aggitech.model
class User {
    id: int64
    public method new(id: int) {
        this.id = id;
    }
}
"""
    check("this in instance method", not change(51, receiver.replace("new(id: int)", "new(id: int64)")))
    setter = receiver.replace("new(id: int)", "setId(value: int64): " + void).replace("this.id = id;", "id = value")
    check("implicit field assignment", not change(52, setter))
    positional = "package demo\nclass User { id: int64 }\nfunc main(): int { let user = User(42) return 0 }\n"
    check("positional class constructor", not change(53, positional))
    explicit = setter.replace("setId", "new") + "func main(): int { let this = User(42)\n this.new(7)\n return 0 }\n"
    check("explicit this binding", not change(54, explicit))
    check("new is an ordinary method", "new" in complete_after(explicit, "this."))
    ctor = receiver.replace("method new(id: int)", "constructor(id: int64)") + "func main(): int { let user = User(42)\n return 0 }\n"
    check("explicit constructor", not change(55, ctor))
    members = complete_after(ctor, "this.")
    check("implicit receiver members", "id" in members and "constructor" not in members)
    field = span(ctor, "this.")["end"]
    check("field shadowed by parameter", at("definition", field)["range"]["start"] == position(ctor,"id: int64"))
    sig = at("signatureHelp", span(ctor, "User(")["end"])["signatures"][0]
    check("constructor signature", sig["label"] == "User(id: int64)")
    errors = change(56, ctor.replace("User(42)", "User()"))
    check("constructor arity", any(d["code"] == 4006 and "expects 1 argument" in d["message"] for d in errors))
    args = 'package demo\nimport moilang.library.runtime.Runtime\nfunc main(): int { let t = Runtime.argument("type") return 0 }\n'
    check("named argument", not change(57, args))
    errors = change(58, args.replace('"type"', 'true'))
    check("invalid runtime key", any(d["code"] == 4029 and "string key" in d["message"] for d in errors))
    empty = "package com.aggitech.model\n\nclass User {\n   id: int64\n\n   public constructor() {\n\n   }\n}\n"
    partial = empty.replace("constructor() {", "constructor")
    errors = change(59, partial)
    check("incomplete constructor is not a field", any("parameter list" in d["message"] for d in errors)
          and not any("field 'constructor'" in d["message"] for d in errors))
    check("constructor snippet", complete_after(partial, "public constructor").get("constructor", {}).get("insertText", "").startswith("constructor($1)"))
    errors = change(60, empty.replace("constructor()", "constructor("))
    check("constructor closing parenthesis", any("Expected ')'" in d["message"] for d in errors))
    check("standalone empty constructor clears errors", not change(61, empty))
    check("zero argument construction", not change(62, empty + "func main(): int { let user = User() return 0 }\n"))
    check("constructor as field", not change(63, "package demo\nclass User { constructor: int }\n"))
    generic = """package demo
struct Pair<K, V> {
    var key: K
    var value: V
}
class Box<T> {
    value: T
    public constructor(value: T) { this.value = value }
    public method get(): T { return this.value }
    public method choose<U>(a: T, b: U): U { return b }
}
func select(pair: Pair<string, int>, other: int): int { return other }
func main(): int {
    let box = Box(Pair("id", 42))
    let copy = identity<Box<Pair<string, int>>>(box)
    let text = Box<string>("id")
    let answer = text.choose<int>("id", 42)
    let pair = copy.get()
    return select(Pair<string, int>("id", 42), answer)
}
func identity<T>(value: T): T { return value }
"""
    check("nested inferred and explicit calls", not change(64, generic))
    for needle in ["box =", "copy ="]:
        hover = at("hover", position(generic, needle))
        check("instantiated hover " + needle, "Box<Pair<string, int32>>" in hover["contents"]["value"])
    check("members of inferred result", "get" in complete_after(generic, "copy."))
    sig = at("signatureHelp", span(generic, 'Box<string>(')["end"])
    check("generic constructor signature", sig["signatures"][0]["label"].startswith("Box<string>("))
    sig = at("signatureHelp", span(generic, 'identity<Box<Pair<string, int>>>(')["end"])
    check("nested generic signature", "identity<T>" in sig["signatures"][0]["label"])
    sig = at("signatureHelp", span(generic, 'choose<int>("id", ')["end"])
    check("generic method active argument", sig["activeParameter"] == 1)
    sig = at("signatureHelp", span(generic, 'select(Pair<string, int>("id", 42), ')["end"])
    check("generic commas are not parameters", sig["activeParameter"] == 1 and len(sig["signatures"][0]["parameters"]) == 2)
    errors = change(65, generic.replace("choose<int>", "choose<int, string>"))
    check("generic type arity", any(d["code"] == 4030 and "type arguments" in d["message"] for d in errors))
    errors = change(66, "package demo\nclass Empty<T> {}\nfunc main(): int { let x = Empty() return 0 }\n")
    check("generic missing inference", any(d["code"] == 4031 and "infer" in d["message"] for d in errors))
    errors = change(67, """package demo
trait HasId { method id(): int }
class Plain {}
class Checked<T: HasId> { value: T }
func consume(x: Checked<Plain>): int { return 1 }
""")
    check("bound on unused signature", any(d["code"] == 4016 for d in errors))
    pending = """package demo
class User {
    id: int64
    public constructor(id: int64) { this.id = }
}
"""
    check("incomplete assignment", any(d["code"] == 2001 for d in change(68, pending)))
    point = span(pending, "this.id =")["end"]
    param = position(pending, "int64)")
    notify("textDocument/didChange", {
        "textDocument": {"uri": uri, "version": 69},
        "contentChanges": [
            {"range": {"start": point, "end": point}, "text": " id"},
            {"range": {"start": param, "end": {**param, "character": param["character"] + 5}}, "text": "int63"},
        ],
    })
    edited = pending.replace("this.id =", "this.id = id").replace("int64)", "int63)")
    errors = read_message()["params"]["diagnostics"]
    check("incremental assignment clears stale error", [(e["code"], e["range"]) for e in errors] ==
          [(4027, span(edited, "int63"))])
    check("correct integer width", any(edit["newText"] == "int64" for action in fixes(edited, "int63")
          for edit in action["edit"]["changes"][uri]))
    check("repair clears diagnostics", not change(70, edited.replace("int63", "int64")))
    deep = """package demo
class Leaf {
    name: string
    private named: int
    next: Leaf
}
class Root<T> {
    child: T
    public method current(): T { return this.child }
    public method needs(x: int): T { return this.child }
}
func make(): Leaf { return Leaf() }
func demo(root: Root<Leaf>, first: Leaf, second: Leaf, number: int, notice: string): string {
    return EXPR
}
"""

    def expression(version, expr, prefix=None):
        text = deep.replace("EXPR", expr)
        change(version, text)
        return complete_after(text, "return " + (expr if prefix is None else prefix))

    choices = expression(71, "na")
    check("deep top three distinct roots", [k for k in choices if "." in k] ==
          ["first.name", "second.name", "make().name"])
    check("deep filter and insertion", choices["make().name"]["filterText"] == "name" and
          choices["make().name"]["textEdit"]["newText"] == "make().name")
    reflection_members = {"typeOf", "fieldsOf", "methodsOf", "annotationsOf", "implements", "sizeOf", "hasField", "get"}
    choices = expression(72, "root.")
    check("instantiate field and result", choices["child"]["detail"] == "child: Leaf" and
          choices["current"]["detail"].endswith("): Leaf"))
    choices = expression(73, "root.na")
    check("deep field before nullary method", list(choices) ==
          ["child.name", "current().name", "child.next.name"])
    check("deep exclude required arguments and private fields", not any("needs" in k or "named" in k for k in choices))
    check("selector on field", [k for k in expression(74, "root.child.") if k not in reflection_members] == ["name", "next.name", "next"])
    check("selector on call", [k for k in expression(75, "root.current().") if k not in reflection_members] == ["name", "next.name", "next"])
    choices = expression(76, "n")
    check("expected return type before alphabetical", list(choices)[0] == "notice" and
          choices["first.name"]["sortText"] < choices["number"]["sortText"])
    choices = expression(77, "first.ne")
    check("recursive path bounded by member identity", "next.name" in choices and
          all("next.next" not in k for k in choices))
    choices = expression(78, "root.chXYZ", "root.ch")
    check("replace entire identifier", choices["child"]["textEdit"]["range"] ==
          span(deep.replace("EXPR", "root.chXYZ"), "chXYZ"))
    check("no comment chains", not expression(79, "// na"))
    check("no string chains", not expression(80, '"na"', '"na'))
    shadow = deep.replace("return EXPR", "let first = 1\n    return na")
    change(81, shadow)
    check("shadowed roots", "first.name" not in complete_after(shadow, "return na"))
    type_only = deep.replace("return EXPR", "let target: Le")
    change(82, type_only)
    types = complete_after(type_only, "target: Le")
    check("no deep chains in type positions", "Leaf" in types and not any("." in k for k in types))
    library = """package demo
import moilang.library.collections.map.Map
func main(): int {
    let entries = Map<string, int>()
    return cou
}
"""
    change(83, library)
    choices = complete_after(library, "return cou")
    check("imported deep method", "entries.count" in choices and
          choices["entries.count"]["textEdit"]["newText"] == "entries.count($0)")
    lookup = library.replace("return cou", "return entries.ge")
    change(84, lookup)
    get = complete_after(lookup, "entries.ge")["get"]
    check("imported generic arguments", "key: string" in get["detail"] and "missing: int" in get["detail"])
    check("negotiated label details", get.get("labelDetails", {}).get("detail", "").startswith("(key: string"))
    check("unterminated string", not expression(85, '"na'))
    check("no chain in a definition", not expression(86, "let na"))
    assigned = deep.replace("return EXPR", "let label: string = n")
    change(87, assigned)
    check("expected binding", next(iter(complete_after(assigned, "label: string = n"))) == "notice")
    argument = deep.replace("EXPR", "show(n)") + "func show(text: string): string { return text }\n"
    change(88, argument)
    check("expected parameter", next(iter(complete_after(argument, "show(n"))) == "notice")
    nested_type = deep.replace("return EXPR", "let target: Root<Le")
    change(89, nested_type)
    types = complete_after(nested_type, "target: Root<Le")
    check("nested type filter", "Leaf" in types and "let" not in types)
    check("identifier definition", not complete_after(nested_type, "func demo(ro"))
    wide = "package demo\nclass Leaf { name: string }\nfunc wide(" + ", ".join(
        "item%03d: Leaf" % i for i in range(132)) + ", nameLocal: string): string { return na }\n"
    change(90, wide)
    page = at("completion", span(wide, "return na")["end"])
    labels = [item["label"] for item in page["items"]]
    check("budget keeps direct results", page["isIncomplete"] and labels[0] == "nameLocal")
    check("deep lexical tie break", [k for k in labels if k.endswith(".name")] ==
          ["item004.name", "item005.name", "item006.name"])
    runtime_source = """package com.aggitech
import moilang.library.runtime.Runtime
import moilang.library.io.Console

func main() {
    let argType = Runtime.argument("type")
    argType.

    Console.printline(argType)
}
"""
    for version, target in [(91, "argType."), (92, 'Runtime.argument("type").')]:
        text = runtime_source if version == 91 else runtime_source.replace(')\n    argType.', ').')
        errors = change(version, text)
        check("no lowering error for " + target, not any(d["code"] == 3001 for d in errors))
        hover = at("hover", position(text, "argType ="))
        check("inferred runtime string " + target, "argType: string" in hover["contents"]["value"])
        choices = complete_after(text, target)
        check("only valid string rewrites " + target, set(choices) == {"textBytes", "byteLength"} | reflection_members)
        check("preserve expression " + target, choices["byteLength"]["textEdit"] == {
            "range": span(text, target), "newText": "textBytes(" + target[:-1] + ").len()"})
    chains = """package demo
class Leaf {
    name: string
    public constructor(name: string) { this.name = name }
}
class Box<T> {
    value: T
    public constructor(value: T) { this.value = value }
    public method get(): T { return this.value }
    public method choose<U>(x: U): U { return x }
}
func identity<T>(x: T): T { return x }
func main(): int {
    let box = Box(Leaf("hi"))
    let result = EXPR
    return 0
}
"""
    for version, (expr, ty, name) in enumerate([
            ("identity(box).", "Box<Leaf>", "get"),
            ("identity(box).get().", "Leaf", "name"),
            ("identity<Box<Leaf>>(box).get().", "Leaf", "name"),
            ('box.choose(Leaf("a.b")).', "Leaf", "name"),
            ('Box(Box(Leaf("hello"))).get().get().', "Leaf", "name"),
            ('box.choose<string>("abc").', "string", "textBytes"),
            ("box.get().name.", "string", "byteLength"),
            ("box.get()\n    result.", "Leaf", "name"),
            ('textBytes("hi").', "int32[]", "get")], 93):
        text = chains.replace("EXPR", expr)
        change(version, text)
        options = complete_after(text, expr.split("\n")[-1])
        check("inferred selector " + expr, name in options and "func" not in options)
        hover = at("hover", position(text, "result ="))
        check("inferred initializer " + expr, "result: " + ty in hover["contents"]["value"])
        if ty == "Box<Leaf>":
            check("generic result substitutes member", options["get"]["detail"].endswith("): Leaf"))
        if ty == "int32[]":
            check("array get element", options["get"]["detail"].endswith("): int32"))
    partial = chains.replace("EXPR", "identity(box).get().na")
    change(102, partial)
    check("generic chain with partial member", list(complete_after(partial, "get().na")) == ["name"])
    imported_chain = chains.replace("package demo", """package demo
import moilang.library.collections.array.Array
import moilang.library.collections.map.Map""").replace("    let result", """    let entries = Map<string, Leaf>()
    let values = Array<Box<Leaf>>()
    let result""")
    for version, expr, member in [
            (103, "values.at(0, box).get().", "name"),
            (104, 'identity(entries).get("key", Leaf("backup")).name.', "textBytes"),
            (105, "identity(entries).", "get")]:
        text = imported_chain.replace("EXPR", expr)
        change(version, text)
        options = complete_after(text, expr)
        check("imported nested result " + expr, member in options)
        if member == "get":
            check("map result after identity", options[member]["detail"].endswith("missing: Leaf): Leaf"))
    eof = chains.split("EXPR")[0] + "identity(box).get()."
    change(106, eof)
    check("chain in unfinished block", "name" in complete_after(eof, "identity(box).get()."))
    console = """package com.aggitech
import moilang.library.runtime.Runtime
import moilang.library.io.Console

func main() {
    let argType = Console.

    Console.printline(argType)
}
"""
    errors = change(107, console)
    console_pos = span(console, "Console.")["end"]
    check("incomplete class selector points at missing member", errors and
          errors[0]["code"] == 2001 and errors[0]["range"] == {"start": console_pos, "end": console_pos})
    options = at("completion", console_pos)["items"]
    check("all Console methods in incomplete initializer",
          [it["label"] for it in options] == ["print", "printline", "println", "readln"] and
          all(it["kind"] == 2 and not it.get("additionalTextEdits") for it in options))
    check("stable Console response", options == at("completion", console_pos)["items"])

    widget = """package demo
trait HasId { method number(): int }
class Widget<T> {
    public id: int
    public var name: string
    public let value: T
    private var secret: int
    public constructor(value: T) { this.value = value }
    public method get(): T { return this.value }
    private method hidden(): int { return 0 }
    public static method create(): int { return 0 }
    private static method internal(): int { return 0 }
    public method test(): int { INSIDE return 0 }
}
impl HasId for Widget<T> { method number(): int { return 1 } }
func inspect(item: Widget<string>): int {
    EXPR
    return 0
}
"""
    for version, expr in enumerate(["item.", "Widget.", "this."], 108):
        text = widget.replace("INSIDE", expr if expr == "this." else "").replace(
            "EXPR", "" if expr == "this." else expr)
        change(version, text)
        pos = span(text, "int { this." if expr == "this." else expr)["end"]
        options = at("completion", pos)["items"]
        members = {it["label"]: it for it in options}
        expected = {"id", "name", "value", "get", "number", "test"} | reflection_members
        if expr == "Widget.":
            expected = {"create"}
        if expr == "this.":
            expected.update(["secret", "hidden"])
        check("visible members " + expr, set(members) == expected and len(options) == len(expected))
        if expr == "item.":
            check("specialized property and method",
                  members["value"]["kind"] == 5 and members["get"]["kind"] == 2 and
                  all(members[n]["detail"].endswith(": string") for n in ["value", "get"]))

    def record_doc(package):
        return {"uri": "file:///tmp/" + package + "/Record.moi", "version": 1,
                "languageId": "moislang", "text": f"""package {package}
public class Record {{
    public var {package}Field: int
    private var secret: int
    public method {package}Method(): int {{ return 0 }}
    private method hidden(): int {{ return 0 }}
}}
"""}

    previous = None
    for version, order in [(111, ["alpha", "beta"]), (113, ["beta", "alpha"])]:
        for pkg in order:
            notify("textDocument/didOpen", {"textDocument": record_doc(pkg)})
            read_message()
        text = """package demo
import alpha.Record
import beta
func inspect(entry: Record): int {
    entry.
    return 0
}
"""
        change(version, text)
        pos = span(text, "entry.")["end"]
        options = at("completion", pos)["items"]
        check("explicit class import " + order[0], {it["label"] for it in options} ==
              {"alphaField", "alphaMethod"} | reflection_members and (previous is None or previous == options))
        previous = options
        ambiguous = text.replace("alpha.Record", "alpha")
        change(version + 1, ambiguous)
        check("ambiguous receiver " + order[0], not complete_after(ambiguous, "entry."))
        for pkg in order:
            notify("textDocument/didClose", {"textDocument": {"uri": record_doc(pkg)["uri"]}})
            read_message()

    input_source = """package demo
import moilang.library.io.Console
func main(): int {
    let name = Console.readln()
    Console.println(name)
    return 0
}
"""
    check("readln accepts no arguments", not change(115, input_source))
    read_hover = at("hover", position(input_source, "readln()"))["contents"]["value"]
    read_sig = at("signatureHelp", span(input_source, "Console.readln(")["end"])["signatures"][0]
    read_item = complete_after(input_source, "Console.")["readln"]
    check("Console documentation across LSP requests", "method readln(): string" in read_hover and
          read_sig["label"] == "method readln(): string" and read_sig["parameters"] == [] and
          "standard input" in read_hover and "standard input" in read_sig["documentation"]["value"] and
          read_item["documentation"] == read_sig["documentation"])
    check("readln has string result", complete_after(input_source, "Console.")["readln"]["detail"]
          == "method readln(): string")
    partial = input_source.replace("Console.println(name)", "name.")
    change(116, partial)
    check("readln inferred string", "textBytes" in complete_after(partial, "name."))
    binary = input_source.replace("Console.readln()", 'readBytes("input.txt")').replace("Console.println(name)", "name.")
    change(117, binary)
    if scoped_compiler:
        check("private file primitive hidden", "readBytes" not in complete_after(binary, "readB"))
    else:
        check("camelCase builtin completion", "readBytes" in complete_after(binary, "readB"))
        check("byte array completion", "len" in complete_after(binary, "name."))
        byte_sig = at("signatureHelp", span(binary, "readBytes(")["end"])["signatures"][0]
        check("readBytes documentation", "file" in byte_sig["documentation"]["value"] and
              "path" in byte_sig["parameters"][0]["documentation"]["value"])
    if os.path.isfile(os.path.join(fixtures, "projects/meta/Main.moi")):
        meta = """package example
import moilang.library.meta.MetaRecord
import moilang.library.meta.MoiSource
func main(): int {
    let fields = MetaRecord()
    fields.addField("id", "int")
    let source = MoiSource.emitStruct("Entry", fields)
    return 0
}
"""
        change(118, meta)
        sig = at("signatureHelp", span(meta, 'fields.addField("id", ')["end"])["signatures"][0]
        check("indexed parameter documentation", 'Simple type identifier, such as "string"' in
              sig["parameters"][1]["documentation"]["value"])
        check("indexed instance hover", "Adds one field" in at("hover", position(meta, "addField("))["contents"]["value"])
        check("indexed class hover", "ordered description" in at("hover", position(meta, "MetaRecord()"))["contents"]["value"])
        check("indexed block documentation", "in insertion order" in
              complete_after(meta, "MoiSource.")["emitStruct"]["documentation"]["value"])
    for v, (old, new) in enumerate([
            ("builtin.io.console", "moilang.library.io.Console"),
            ("builtin.runtime", "moilang.library.runtime.Runtime"),
            ("builtin.memory.pointer.SoloPointer", "moilang.library.memory.pointer.SoloPointer")], 119):
        legacy = "package demo\nimport " + old + "\nfunc main(): int { return 0 }\n"
        errors = change(v, legacy)
        check("reject old namespace " + old, len(errors) == 1 and errors[0]["code"] == 4033 and
              errors[0]["range"] == span(legacy, old))
        check("replace old import " + old, fixes(legacy, old)[0]["edit"]["changes"][uri] ==
              [{"range": span(legacy, old), "newText": new}])
        check("no retired completion " + old, not complete_after(legacy, "import builtin."))
    paths = "package demo\nimport moilang.library.\n"
    change(122, paths)
    suggestions = complete_after(paths, "import moilang.library.")
    check("standard class paths", {"moilang.library.io.Console", "moilang.library.runtime.Runtime",
          "moilang.library.memory.pointer.SoloPointer"} <= suggestions.keys())
    if os.path.isfile(os.path.join(fixtures, "projects/flow/Main.moi")):
        reflection = """package demo
import moilang.library.reflection.Reflection
class Entry { public var name: string }
func main(): int {
    let names = Reflection.fieldsOf<Entry>()
    return names.len()
}
"""
        check("reflection analysis", not change(123, reflection))
        methods = complete_after(reflection, "Reflection.")
        check("reflection queries", {"typeOf", "fieldsOf", "methodsOf", "annotationsOf",
              "implements", "sizeOf", "hasField", "get"} <= methods.keys())
        check("reflection documentation", "comptime for" in methods["fieldsOf"]["documentation"]["value"])
        check("reflection hover", "public field names" in at("hover", position(reflection, "fieldsOf"))["contents"]["value"])
        flow = """package demo
import moilang.library.flow.Flow
func main(): int {
    let data = Flow.from([1,2]).limit(1)
    return data.sum()
}
"""
        if scoped_compiler: flow = flow.replace("data.sum()", "data.count()")
        check("flow analysis", not change(124, flow))
        options = complete_after(flow, "data.")
        check("flow operations", {"filter", "map", "count" if scoped_compiler else "sum", "parallelForEach"} <= options.keys() and "branch" not in options)
        check("parallel documentation", "isolated chunks" in options["parallelForEach"]["documentation"]["value"])
        runtime_query = reflection.replace("let names = Reflection.fieldsOf<Entry>()",
                                           'let key = "name"\n    let names = Reflection.hasField<Entry>(key)').replace("return names.len()", "return 0")
        check("reflection opt-in diagnostic", any(d["code"] == 4035 for d in change(125, runtime_query)))
        check("annotated reflection", not change(126, runtime_query.replace("class Entry", "@Reflect\nclass Entry")))
        collected = """package demo
import moilang.library.flow.Flow
import moilang.library.collections.array.Array
func main(): int {
    let source = Array<int>()
    let list = Flow.fromList(source).distinct().sorted().toList()
    return list.count()
}
"""
        if scoped_compiler: collected = collected.replace(".sorted()", ".sorted((a, b) -> a < b)")
        check("Flow collection analysis", not change(127, collected))
        check("Flow sources", {"fromList", "fromQueue", "fromSet", "fromValues"} <=
              complete_after(collected, "Flow.").keys())
        check("Flow collectors", {"toList", "toSet", "toMap"} <=
              complete_after(collected, "Flow.fromList(source).").keys())
        check("Flow list receiver", "append" in complete_after(collected, "list."))
        partial_header = """package demo
public static method keys<V>(data: Tree<V>): Flow {}
public method forEach(sink: IntConsumer): int {}
"""
        check("recover incomplete generic declarations", bool(change(128, partial_header)))
        check("collection analysis after recovery", not change(129, collected))
        mapped = collected.replace("Flow.fromList(source)", "source.flow().map((x) -> { return x * 2 })")
        check("Flow lambda analysis", not change(130, mapped))
        check("collection flow extension", "flow" in complete_after(mapped, "source."))
        check("chained flow extension", "map" in complete_after(mapped, "source.flow()."))
        strings = mapped.replace("Array<int>", "Array<string>").replace("x * 2", 'x + "!"').replace(".sorted()", "").replace(".sorted((a, b) -> a < b)", "")
        check("string pipeline analysis", not change(131, strings))
        check("generic string flow", "Flow<string>" in complete_after(strings, "source.")["flow"]["detail"])
        ops = complete_after(strings, "source.flow().")
        check("string pipeline operations", "map" in ops and "sum" not in ops)
        check("generic callback detail", "func(string)" in ops["map"]["detail"])
        check("generic reducer detail", "func(A,string)" in ops["reduce"]["detail"].replace(" ", ""))
        instance = """package demo
class Entry { public var name: string = "Ana" }
func main(): int {
    let entry = Entry()
    let names = entry.fieldsOf()
    return names.len()
}
"""
        check("instance reflection without import", not change(132, instance))
        methods = complete_after(instance, "entry.")
        check("instance reflection methods", reflection_members <= methods.keys())
        check("instance reflection documentation", "comptime for" in methods["fieldsOf"]["documentation"]["value"])
        check("instance reflection hover", "public field names" in at("hover", position(instance, "fieldsOf"))["contents"]["value"])
        check("dynamic instance reflection requires opt-in", any(d["code"] == 4035 for d in change(133,
              instance.replace("let names", 'let key = "name"\n    entry.hasField(key)\n    let names'))))
        refs = """package demo
import moilang.library.reflection.Class
import moilang.library.reflection.Property0
import moilang.library.reflection.Property1
class Entry {
    public var title: string = "Ana"
    private var secret: int = 0
    public method label(suffix: string): string { return title + suffix }
    public method clear(): """ + void + """ {}
}
func main(): int {
    let entry = Entry()
    let key = Entry::title
    let current = entry::title
    let descriptor = Entry::class
    if key.get(entry) != current.get() { return 1 }
    return 0
}
"""
        check("reference analysis", not change(134, refs))
        fields = complete_after(refs, "Entry::")
        check("public reference fields", set(fields) == {"class", "title", "label"} and fields["title"]["detail"] == "Property1<Entry, string>" and fields["class"]["detail"] == "Class<Entry>")
        check("computed property detail", fields["label"]["detail"] == "Property2<Entry, string, string>" and "moilang.library.reflection.Property2" in fields["label"]["additionalTextEdits"][0]["newText"])
        check("bound property detail", complete_after(refs, "entry::")["title"]["detail"] == "Property0<string>")
        check("reference methods", "get" in complete_after(refs, "key."))
        check("private reference diagnostic", any(d["code"] == 4038 for d in change(135, refs.replace("Entry::title", "Entry::secret"))))
        check("string tasks", "parallelForEach" in ops and ("forEachAsync" in ops) == (not scoped_compiler))
    # Source imports include the declared package and the .moi file stem.
    user_uri = "file:///tmp/models/User.moi"
    notify("textDocument/didOpen", {"textDocument": {
        "uri": user_uri, "version": 1,
        "text": "package com.aggitech.model\npublic class User { public var id: string }\n",
    }})
    read_message()
    user_consumer = "package com.aggitech.service\nfunc main(): int { let user = User(); return 0 }\n"
    change(136, user_consumer)
    user_completion = complete_after(user_consumer, "User")['User']
    user_edits = user_completion.get("additionalTextEdits", [])
    check("source auto-import uses declared package and file name",
          len(user_edits) == 1 and user_edits[0]["newText"] == "import com.aggitech.model.User\n" and
          user_completion.get("detail") == "com.aggitech.model.User")
    user_actions = fixes(user_consumer, "User")
    check("source quick fix uses declared package and file name",
          len(user_actions) == 1 and user_actions[0]["edit"]["changes"][uri] == user_edits)
    user_imported = user_consumer.replace("package com.aggitech.service", "package com.aggitech.service\nimport com.aggitech.model.User")
    check("source import resolves in diagnostics", not change(137, user_imported))

    other_uri = uri
    from pathlib import Path
    uri = (Path(root) / "src/Main.moi").as_uri()
    sample = """package mois.lsp
func main(): int {
    let server = Server()
    server.serve()
    return server.exitCode
}
"""
    notify("textDocument/didOpen", {"textDocument": {"uri": uri, "version": 1, "text": sample}})
    errors = read_message()["params"]["diagnostics"]
    check("unopened sibling diagnostics", not errors)
    check("unopened sibling completion", "serve" in complete_after(sample, "server."))
    check("unopened sibling definition", (at("definition", position(sample, "Server")) or {}).get("uri", "").endswith("/Server.moi"))
    check("hide private sibling methods", "loadProject" not in complete_after(sample, "server."))
    typo = sample.replace("server.serve", "server.sreve")
    errors = change(2, typo)
    check("incorrect sibling method", len(errors) == 1 and errors[0]["range"] == span(typo, "sreve"))
    uri = (Path(root) / "src/ModelConsumer.moi").as_uri()
    real = "package mois.lsp\nfunc consume(facts: FileFacts, symbol: Symbol): int { return 0 }\n"
    notify("textDocument/didOpen", {"textDocument": {"uri": uri, "version": 1, "text": real}})
    check("same-package annotations across differently named files",
          read_message()["params"]["diagnostics"] == [])
    uri = (Path(root) / "src/Automobile.moi").as_uri()
    contract = "package cars\npublic interface Automobile { method beep(); }\n"
    notify("textDocument/didOpen", {"textDocument": {"uri": uri, "version": 1, "text": contract}})
    check("interface declaration", not read_message()["params"]["diagnostics"])
    uri = (Path(root) / "src/Car.moi").as_uri()
    car = "package cars\npublic class Car : Automobile {}\n"
    notify("textDocument/didOpen", {"textDocument": {"uri": uri, "version": 1, "text": car}})
    errors = read_message()["params"]["diagnostics"]
    check("missing sibling interface method", any(d["code"] == 4012 and "beep" in d["message"] and d["range"] == span(car, "Automobile") for d in errors))
    actions = fixes(car, "Automobile")
    check("implement sibling method", len(actions) == 1 and actions[0]["kind"] == "quickfix"
          and actions[0]["isPreferred"] and "beep" in actions[0]["title"])
    if actions:
        edit, = actions[0]["edit"]["changes"][uri]
        point = position(car, "}")
        check("insert inside class", edit["range"] == {"start": point, "end": point}
              and "public override method beep(): " + void + " {" in edit["newText"])
        implemented = car.replace("}", edit["newText"] + "}")
        check("applied implementation clears diagnostic", not change(2, implemented))
        check("no repeat implementation", not fixes(implemented, "Automobile"))
    wrong = car.replace("{}", "{ public override method beep(value: int): " + void + " {} }")
    change(3, wrong)
    check("avoid duplicate incompatible method", not fixes(wrong, "Automobile"))
    for version, keyword in enumerate(("implements", "extends"), 4):
        check("reject " + keyword, any(d["code"] == 4036 for d in change(version, car.replace(":", keyword))))
    local = ("package cars\r\ninterface Alarm { method ring(times: int, loud: bool): " + void + "; }\r\n"
             "class Clock : Alarm {\r\n    public method stop(): " + void + " {}\r\n}\r\n")
    errors = change(6, local)
    caret = position(local, "Alarm {\r")
    caret["character"] += 2
    actions = at("codeAction", caret, range={"start": caret, "end": caret},
                 context={"diagnostics": errors, "only": ["quickfix"]})
    check("local contract at caret", len(actions) == 1)
    if actions:
        edit, = actions[0]["edit"]["changes"][uri]
        check("copy parameters and CRLF", "public override method ring(times: int, loud: bool): " + void + " {" in edit["newText"]
              and "\n" not in edit["newText"].replace("\r\n", ""))
        check("preserve existing class members", edit["range"]["start"] == {"line": 4, "character": 0}
              and not change(7, local[:-3] + edit["newText"] + local[-3:]))
    generic = ("package cars\nclass Box<T> { public var item: T }\n"
               "interface Reader { method get(x: Box<int>): " + void + "; }\n"
               "class Test : Reader {\n\tpublic method stop(): " + void + " {}\n}\n")
    errors = change(8, generic)
    actions = at("codeAction", errors[0]["range"]["start"], range=errors[0]["range"],
                 context={"diagnostics": errors})
    check("generic contract argument", len(actions) == 1)
    if actions:
        edit, = actions[0]["edit"]["changes"][uri]
        check("preserve generic argument and tab indentation",
              edit["newText"].startswith("\tpublic override method get(x: Box<int>): " + void + " {\n\t\t")
              and not change(9, generic[:-2] + edit["newText"] + generic[-2:]))
    model = """package cars
import moilang.library.collections.array.Array
import moilang.library.collections.map.Map
class Car {}
//@example User(23)
//@return User
public class User {
    cars: Array<Car>
    index: Map<string, Array<Car>>
}
"""
    change(10, model)
    def hover_text(text, name):
        return (at("hover", position(text, name)) or {}).get("contents", {}).get("value", "")
    doc = hover_text(model, "User {")
    check("compact tagged Moidoc", "**Example**" in doc and "User(23)" in doc and "**Returns** User" in doc)
    doc = hover_text(model, "Array<Car>")
    check("specialized library hover and fence", "```moislang\nclass Array<Car>" in doc and "Resizable" in doc)
    check("nested library hover", "Map<string, Array<Car>>" in hover_text(model, "Map<string"))
    check("inner generic excludes outer bracket", "class Array<Car>\n" in hover_text(model, "Array<Car>>"))
    tagged = "package cars\n///@returns Car\n///@comment: Oi!\npublic class Car {}\n"
    change(11, tagged)
    doc = hover_text(tagged, "Car {")
    check("Moidoc comment tag", "**Returns** Car" in doc and "Oi!" in doc and "@comment" not in doc)
    tags = complete_after(tagged, "///@")
    check("all Moidoc tags", set(tags) == {"@param","@return","@returns","@example","@throws","@deprecated","@see","@comment"})
    check("Moidoc edit replaces marker and suffix", tags.get("@param", {}).get("textEdit") ==
          {"range": span(tagged, "@returns"), "newText": "@param"})
    check("Moidoc partial tag", set(complete_after(tagged, "///@ret")) == {"@return", "@returns"})
    partial = "package cars\n    /// @"
    change(12, partial)
    check("Moidoc completion at EOF", "@example" in complete_after(partial, "/// @"))
    poly = """package cars
import moilang.library.collections.list.MutableList
import moilang.library.collections.list.ArrayList
import moilang.library.collections.map.HashMap
class Car {}
func main(): int {
    let cars: MutableList<Car> = ArrayList<Car>()
    cars.add(Car())
    let ids = HashMap<int, string>((id: int) -> id)
    ids.put(1, "a")
    return cars.count()
}
"""
    check("polymorphic library analysis", not change(13, poly))
    check("specialized list interface hover", "interface MutableList<Car>" in hover_text(poly, "MutableList<Car>"))
    check("specialized map class hover", "class HashMap<int, string>" in hover_text(poly, "HashMap<int"))
    check("specialized list method", "value: Car" in hover_text(poly, "add(Car"))
    readonly = poly.replace("MutableList", "List")
    errors = change(14, readonly)
    check("read-only List rejects add", len(errors) == 1 and errors[0]["code"] == 3001
          and errors[0]["range"] == span(readonly, "add"))
    if scoped_compiler:
        generic_input = annotation.replace(type_name, map_type)
        errors = change(15, generic_input)
        check("missing generic type import", errors and errors[0]["code"] == 4027
              and errors[0]["range"] == span(generic_input, map_name))
        actions = fixes(generic_input, map_name)
        check("generic import fix", len(actions) == 1)
        if actions:
            edit, = actions[0]["edit"]["changes"][uri]
            check("generic import path", edit["newText"].strip() == "import moilang.library.collections.map.LinearMap")
            fixed = generic_input.replace("package demo\n", "package demo\n" + edit["newText"])
            check("generic import clears diagnostics", change(16, fixed) == [])
    uri = other_uri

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
