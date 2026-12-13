# mois-lsp

Language server for Moislang (`.moi`). The server is written in Moislang and speaks LSP over stdin and stdout.

## Install without cloning

On Apple Silicon macOS, install the Apple Command Line Tools with `xcode-select --install` if needed. The installer uses the system tools and downloads a temporary Moil compiler. No Git checkout, existing Moil installation or editor extension is required.

```sh
curl -fsSL https://raw.githubusercontent.com/moislang/snova-lsp/master/install.sh | sh
"$HOME/.local/bin/mois-lsp" --self-test
```

The installer checks SHA-256 digests for the pinned server, compiler sources and CLI, builds in a temporary directory, and tests the new executable before replacing the existing one. Run it again to install the version selected by the current script. Add `$HOME/.local/bin` to PATH or configure the absolute executable path in your editor.

To remove only the server, run

```sh
curl -fsSL https://raw.githubusercontent.com/moislang/snova-lsp/master/uninstall.sh | sh
```

For a custom location, replace `| sh` in both commands with `| PREFIX="$HOME/tools" sh`. This installs into `$HOME/tools/bin`. Neither script edits shell profiles or editor settings.

## Run

Run the independent server over stdin and stdout with no arguments.

```sh
./build/mois-lsp
```

Use `make install` to install only the server into `~/.local/bin` or override `PREFIX` to choose another directory. The executable is self-contained. Clients can start it from any working directory. All editor settings, extension packages and syntax resources belong to the separate editor-extensions repository.

## Build and test

The current build targets Apple Silicon macOS. It requires the self-hosted compiler, the Moil source tree, Make and Apple command line tools. Override `MOIL` and `MOIL_SOURCE` to select the compiler and source tree.

```sh
make MOIL=moil MOIL_SOURCE=../moil
./build/mois-lsp --self-test
make test
make test-compiler
```

The two test targets use Python 3 as a test client, starting the server with an empty PATH. The compiler test checks navigation against the schema 4 fixture. Run `make test-install` separately to exercise the network installer, checksum failure handling, a real LSP session and removal under an isolated prefix.

When releasing a new server snapshot, update the source revision and corresponding archive digest in `install.sh` after pushing the source commit. The installer pins an already published revision so its own content is outside the checksum calculation.

`scripts/build-server` links the analysis pipeline into the server in manifest order and stages a private runtime copy for streaming stdin. The compiler checkout and its CLI stay unchanged. The server has its own entry point and contains no compiler command dispatcher.

The server calls `AnalysisApi.analyzeAtPath` directly on in-memory buffers. It matches compiler declarations and references by UTF-8 byte offset. The local binder supplies members, completion details and incomplete constructs. Single-file diagnostics can report unresolved project dependencies.

When Moil returns a whole line for error 3001, the server uses the compiler's name graph and local bindings to highlight a likely unresolved name or member. If there is no candidate, it marks a point at the start of the statement. These locations are estimates. Explicit compiler spans and insertion points take precedence. For unclosed strings and block comments, the server highlights the opening delimiter.

## What the editor gets

- Compiler diagnostics with numeric codes, severity, source and document version
- Completion for keywords, locals, declarations, and members after `.`
- An import edit when a completion comes from another open file's package
- Hover, go to definition, references, implementations, and document highlights
- A quick fix that inserts `import` for a name declared in another open file
- Document symbols and workspace symbols
- Signature help on `(` and `,`
- Rename across open files
- Semantic tokens
- A file watcher registration when the client allows it

Open files are the workspace. On startup the server also reads `bootstrap/compiler-modules.list` when that file is under the workspace root, which is how a Moil checkout is indexed before each file is opened.

Positions and semantic token lengths use UTF-16. The client must send full document changes.

## Layout

| Path | Role |
| --- | --- |
| `src/Main.moi` | Process entry and the offline self-test |
| `src/Server.moi` | LSP session, documents, and cross-file queries |
| `src/DiagnosticRanges.moi` | Diagnostic locations and contextual messages |
| `src/Lexer.moi` | Tokens and lexical diagnostics |
| `src/CompilerAnalysis.moi` | Compiler diagnostics, declarations, scopes and use targets |
| `src/Binder.moi` | Declarations, scopes, and name uses |
| `src/Query.moi` | Hover, completion, navigation, semantic tokens |
| `src/Json.moi` | JSON codec |
| `runtime/Stdin.moi` | Native chunk reader for stdio |
| `src/Transport.moi` | `Content-Length` framing |
| `src/Protocol.moi` | Capability and result encoding |
