#!/bin/sh
# Update both parts of Moi for Zed on Apple Silicon.
set -eu
fail() { echo "$*" >&2; exit 1; }
[ "$(uname -sm)" = "Darwin arm64" ] || fail "Requires macOS ARM64"
ext="$HOME/Library/Application Support/Zed/extensions"
target="$ext/installed/snovalang"
bin="$HOME/.local/bin"
server="$bin/mois-lsp"
[ ! -L "$server" ] && { [ ! -e "$server" ] || [ -f "$server" ]; } || fail "Check $server"
mkdir -p "$ext/installed" "$bin"
backup=$(mktemp -d "$ext/moi-backup.XXXXXXXX")
stage=$(mktemp -d "$bin/.moi-update.XXXXXXXX")
active=no
cleanup() {
    if [ "$active" = yes ]; then
        if [ ! -e "$backup/snovalang" ]; then mv "$target" "$backup/failed-plugin"; fi
        if [ -L "$backup/previous" ] || [ -e "$backup/previous" ]; then mv "$backup/previous" "$target"; fi
        if [ -f "$backup/mois-lsp" ]; then
            cp -p "$backup/mois-lsp" "$stage/restore"
            mv -f "$stage/restore" "$server"
        elif [ ! -e "$stage/mois-lsp" ]; then
            mv "$server" "$stage/mois-lsp"
        fi
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
cd "$stage"
plugin=snovalang-zed.tar.gz
archive=mois-lsp-darwin-aarch64.tar.gz
repo=moislang/snova-lsp
gh run download 49975616192 -R "$repo" -n editor-plugins -D editors
gh release download v1.1.0 -R "$repo" -p "$archive"
shasum -a 256 -c <<EOF
299a3bb8dd804509e11bdcb9d596d5ab48f85c07668c5ba3a6b5c242b0b159a2  editors/$plugin
f45d05e946d9d73904fae976c549b71b3a75552d2595d3fdc628fc63e75cc81c  $archive
EOF
tar -xzf "editors/$plugin" -C "$backup"
tar -xzf "$archive" mois-lsp VERSION
grep -qx 'version = "1.0.1"' "$backup/snovalang/extension.toml"
[ "$(cat VERSION)" = 1.1.0 ]
./mois-lsp --self-test </dev/null
if [ -f "$server" ]; then cp -p "$server" "$backup/mois-lsp"; fi
active=yes
if [ -L "$target" ] || [ -e "$target" ]; then mv "$target" "$backup/previous"; fi
mv "$backup/snovalang" "$target"
mv -f "$stage/mois-lsp" "$server"
python3 - "$server" <<'PY'
import json, subprocess, sys
p = subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
def send(method, params, number=None):
    msg = dict(jsonrpc="2.0", method=method, params=params)
    if number:
        msg["id"] = number
    data = json.dumps(msg).encode()
    p.stdin.write(b"Content-Length: %d\r\n\r\n" % len(data) + data)
    p.stdin.flush()
    if number:
        while True:
            headers = {}
            while True:
                line = p.stdout.readline()
                if not line:
                    raise EOFError("mois-lsp exited")
                if not line.strip():
                    break
                key, value = line.split(b":", 1)
                headers[key.lower()] = value
            reply = json.loads(p.stdout.read(int(headers[b"content-length"])))
            if reply.get("id") == number:
                return reply["result"]
try:
    import signal
    signal.alarm(15)
    info = send("initialize", {"capabilities": {}}, 1)
    if info["serverInfo"]["version"] != "1.1.0":
        raise SystemExit("Unexpected server version")
    send("initialized", {})
    for name, source in [
        ("model/User", "package com.aggitech.model\npublic class User { public var id: string }\n"),
        ("Main", "package com.aggitech\nfunc main() { let user = User() }\n")
    ]:
        uri = "file:///tmp/moi-update/" + name + ".moi"
        send("textDocument/didOpen", {"textDocument": dict(uri=uri, languageId="moislang", version=1, text=source)})
    result = send("textDocument/completion", {"textDocument": {"uri": uri},
                  "position": {"line": 1, "character": source.splitlines()[1].index("User")+4}}, 2)
    items = result if isinstance(result, list) else result["items"]
    expected = "import com.aggitech.model.User"
    if not any(edit["newText"].strip() == expected for item in items if item["label"] == "User"
               for edit in item.get("additionalTextEdits", [])):
        raise SystemExit("Auto-import verification failed")
    print(expected)
finally:
    p.terminate()
    p.wait(timeout=3)
PY
if [ -f "$ext/index.json" ]; then mv "$ext/index.json" "$backup/index.json"; fi
active=no
echo "Zed 1.0.1 + mois-lsp 1.1.0 OK. Backup: $backup"
echo "Restart Zed. Server: $server"
