# mois-lsp

Language server for Moislang (`.moi`). The server is written in Moislang and speaks LSP over stdin and stdout.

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

The last two commands use Python 3 as a test client, starting the server with an empty PATH. The compiler test checks navigation against the schema 4 fixture.

`scripts/build-server` links the analysis pipeline into the server in manifest order and stages a private runtime copy for streaming stdin. The compiler checkout and its CLI stay unchanged. The server has its own entry point and contains no compiler command dispatcher.

The server calls `AnalysisApi.analyzeAtPath` directly on in-memory buffers. It matches compiler declarations and references by UTF-8 byte offset. The local binder supplies members, completion details and incomplete constructs. Single-file diagnostics can report unresolved project dependencies.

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
| `src/Lexer.moi` | Tokens and lexical diagnostics |
| `src/CompilerAnalysis.moi` | Compiler diagnostics, declarations, scopes and use targets |
| `src/Binder.moi` | Declarations, scopes, and name uses |
| `src/Query.moi` | Hover, completion, navigation, semantic tokens |
| `src/Json.moi` | JSON codec |
| `runtime/Stdin.moi` | Native chunk reader for stdio |
| `src/Transport.moi` | `Content-Length` framing |
| `src/Protocol.moi` | Capability and result encoding |
