# mois-lsp

Language server for Moislang (`.moi`). The server is written in Moislang and speaks LSP over stdin and stdout.

## Install without cloning

The POSIX installer selects Linux x86-64, Linux ARM64 or Apple Silicon macOS from the host. Downloads require a release whose SHA256SUMS contains that exact archive. Earlier releases only contain the macOS archive. For a prerelease, select its exact version or use a trusted local build.

```sh
curl -fsSL https://raw.githubusercontent.com/moislang/snova-lsp/master/install.sh | sh
"$HOME/.local/bin/mois-lsp" --self-test
```

To select a published version, including a prerelease, set `MOIS_LSP_VERSION` on the receiving shell. Replace the example tag with an available release.

```sh
curl -fsSL https://raw.githubusercontent.com/moislang/snova-lsp/master/install.sh | MOIS_LSP_VERSION=v1.1.0 sh
```

The installer checks the archive against the release SHA-256 manifest and runs the server self-test before replacing the executable. Until the first stable release, the default installation builds a pinned source snapshot using Apple Command Line Tools (`xcode-select --install`). Explicit versions always require a binary release. Add `$HOME/.local/bin` to PATH or configure the absolute path in your editor, then restart its language server.

To remove only the server, run

```sh
curl -fsSL https://raw.githubusercontent.com/moislang/snova-lsp/master/uninstall.sh | sh
```

For a custom location, replace `| sh` in both commands with `| PREFIX="$HOME/tools" sh`. This installs into `$HOME/tools/bin`. Neither script edits shell profiles or editor settings.

## Local builds and other operating systems

Install a trusted executable from disk on any compatible POSIX host.
The installer tests it in a staging directory before replacing the old server.

```sh
MOIS_LSP_BINARY=./build/mois-lsp sh install.sh
```

On Windows, use PowerShell and Docker Desktop in Linux container mode.
Choose the architecture of the supplied **Linux** server. With a release
containing that platform, omit `-Binary` and optionally pass `-Version`.

```powershell
.\install.ps1 -Binary .\build\mois-lsp -Platform linux-x86_64
& "$HOME\.local\bin\mois-lsp.cmd" --self-test
.\install.ps1 -Uninstall
```

Use `-Prefix` to change the installation root. A compatible Windows executable
can be supplied with `-Platform native -Binary .\mois-lsp.exe` and removed with
`-Platform native -Uninstall`. The current compiler does not emit Windows PE.

On other hosts with Docker, select `linux-x86_64` or `linux-aarch64`.
Cross-architecture execution requires emulation support.

```sh
MOIS_LSP_DOCKER=linux-aarch64 MOIS_LSP_BINARY=./build/mois-lsp sh install.sh
```

The container launcher uses a local scratch image with the server as its only
file. Docker must be running. The editor sends document contents over stdio.
The container has no network or host filesystem mounts, so unopened sibling
files cannot be indexed. Removing the launcher leaves the tagged image in
Docker for other installations. Prefer a native build for project navigation.

## Run

Run the independent server over stdin and stdout with no arguments.

```sh
./build/mois-lsp
```

Use `make install` to install only the server into `~/.local/bin` or override `PREFIX` to choose another directory. The executable is self-contained. Clients can start it from any working directory. All editor settings, extension packages and syntax resources belong to the separate editor-extensions repository.

## Build and test

Native builds require the matching self-hosted compiler, Moil sources and Make. Use Apple command line tools on Apple Silicon or GNU binutils on Linux x86-64 and ARM64. Packaging verifies the ELF architecture with od. Override `MOIL` and `MOIL_SOURCE` to select the compiler and source tree.

```sh
make MOIL=moil MOIL_SOURCE=../moil
./build/mois-lsp --self-test
make test
make test-compiler
```

The two test targets use Python 3 as a test client, starting the server with an empty PATH. The compiler test checks navigation against the schema 4 fixture. Run `make test-install` to package the binary and exercise the installer with local release assets, checksum failure handling, a real LSP session and removal under an isolated prefix.

Run `make benchmark` to time stdio requests against `src/Main.moi`. Each row reports the first round trip, the median of seven requests (one for opening), and a digest of the decoded results. Compare binaries using the same source tree and workspace path. The edit benchmark changes a trailing comment on each iteration and waits for diagnostics for that version.

## Release the server

The release workflow uses the macOS ARM64 compiler to generate assembly for all three targets. Linux runners link and test each Linux archive on its own architecture. To reproduce the checks locally, run `sh tests/version.sh`, `scripts/ci-toolchain` and `make test-install` in order. The CI build downloads the matching Moil CLI and compiler sources pinned by SHA-256 in `scripts/ci-toolchain`. Update the revision, CLI URL and both digests together when changing Moil.

Open **Actions → LSP CI and release → Run workflow**, select `master` and enter a version. The same operation is available from GitHub CLI.

```sh
gh workflow run release.yml --ref master -f version=minor
```

| Input | Result when the highest version is 1.0.0 |
| --- | --- |
| `patch` (default) | 1.0.1 |
| `minor` | 1.1.0 |
| `major` | 2.0.0 |
| `1.1.0-rc.1` | A prerelease that leaves the latest stable version unchanged |
| `1.1.0` | An explicit stable release |

Automatic increments use the highest version across `VERSION` and tags with or without a leading `v`. Explicit versions must be newer. Numbered `alpha`, `beta` and `rc` builds are supported. To promote a release candidate, enter its exact stable version.

The workflow embeds the selected version in LSP `serverInfo.version`, runs the full suite and verifies the packaged archive. Only then does it commit `VERSION` using the initiating GitHub account and push the commit and annotated tag together. The publish job needs permission to write to `master` and create tags and releases. It uses the built-in GitHub token. If the branch advanced during testing, start a new workflow from the updated branch.

The same run publishes `mois-lsp-darwin-aarch64.tar.gz`, `mois-lsp-linux-aarch64.tar.gz`, `mois-lsp-linux-x86_64.tar.gz`, `SHA256SUMS` and generated release notes. If publication fails after the tag push, use **Re-run failed jobs** on that run to reuse the verified commit. A direct push of a `vX.Y.Z` tag matching the committed `VERSION` also runs the build and publication steps.

### Editor plugins

Each successful build provides the `editor-plugins` artifact. Releases attach the same three files alongside the standalone server. Run `shasum -a 256 -c EDITOR-SHA256SUMS` from the directory containing the three downloads and their checksum file.

| Editor | Download | Installation |
| --- | --- | --- |
| VS Code | `snovalang.vsix` | Run **Extensions: Install from VSIX…** or `code --install-extension snovalang.vsix`. |
| JetBrains | `snovalang-jetbrains.zip` | Use **Plugins → Install Plugin from Disk** in an IDE with the LSP API and TextMate support (2025.2+). |
| Zed | `snovalang-zed.tar.gz` | Quit Zed and extract the archive into its installed extensions directory. It contains the `snovalang/` directory with the WASM extension and both grammars. |

Install `mois-lsp` separately and reopen a `.moi` file. If a GUI editor cannot find the executable on PATH, set its absolute path in VS Code (`mois.lsp.serverPath`), JetBrains (**Languages & Frameworks → Snovalang → Language Server**) or Zed (`lsp.mois.binary.path`).

The clients retain their existing identifiers and versions for upgrade compatibility. To update them, change `EDITOR_REVISION` in the workflow to a tested commit of [moislang/editor-extensions](https://github.com/moislang/editor-extensions). The build checks the VS Code client against the exact server archive, runs JetBrains tests, and verifies all three package manifests. Publishing to editor marketplaces stays in the extensions repository.


`scripts/build-server` links the analysis pipeline into the server in manifest order and stages a private runtime copy for streaming stdin. The compiler checkout and its CLI stay unchanged. The server has its own entry point and contains no compiler command dispatcher.

The server calls `AnalysisApi.analyzeAtPath` directly on in-memory buffers. It matches compiler declarations and references by UTF-8 byte offset. The local binder supplies members, completion details and incomplete constructs. Single-file diagnostics can report unresolved project dependencies.

When Moil returns a whole line for error 3001, the server uses the compiler's name graph and local bindings to highlight a likely unresolved name or member. If there is no candidate, it marks a point at the start of the statement. These locations are estimates. Explicit compiler spans and insertion points take precedence. For unclosed strings and block comments, the server highlights the opening delimiter.

## Standard library completion

The build indexes classes, functions, interfaces, structs and traits from the selected Moil checkout under `bootstrap/library`. Member signatures are parsed on demand. The executable includes this snapshot and the intrinsic `Runtime`, `Console` and `Reflection` APIs. No compiler process or library checkout is needed for completion. Rebuild to refresh the snapshot.

The server links the compiler analysis API privately. Applications can import standard library packages and project dependencies. Imports under `builtin.*` are rejected with MOISL4033. The namespace `mois.compiler` and its descendants are reserved. Moil reports `MOISL4028` for these imports, including imports of individual files.

- Type `InMp` to find `IntMap` by abbreviation.
- Prefix matches rank ahead of subsequence matches. Within each group, local variables and visible declarations rank ahead of new imports. Start typing to include functions outside the current scope.
- Clients that advertise snippet support can insert a function or method call with the cursor between the parentheses. Existing parentheses are preserved.
- Type `IntM` and select `IntMap` to add `import moilang.library.collections.map.IntMap`. An existing package or type import is reused.
- On a missing method diagnostic (4012), place the cursor on the interface name in `class Car : Automobile` and choose **Implement 'beep' from 'Automobile'**. The quick fix inserts a public override with the declared signature and a TODO. Complete the body, including any required return value. If a method with that name already exists, correct its signature manually.
- On an unresolved class name, use the editor's quick fix to insert the import. Complete a path directly after `import moilang.library.`.
- For a variable of type `IntMap`, type `table.` to see its public methods.
- Type `User::` or `user::` for typed class and property references. Completion shows the receiver and result types and adds the matching `moilang.library.reflection` import. Use `User::name.getter()` as a Flow mapper.
- Type `user.` for instance reflection without imports. Literal names in `user.hasField("age")` and `user.get<int>("age", -1)` resolve at compile time. Runtime names require `@Reflect`. Import `moilang.library.reflection.Reflection` for static queries without an instance. Import `moilang.library.flow.Flow` to explore generic pipelines after `Flow.from(values).` or `collection.flow().`. A `Map<K, V>` streams values by default. Use `Flow.fromKeys(map)` for keys.

Migrate existing `mois.library.*` imports to `moilang.library.*` and use the matching standard library checkout. To build the program, the compiler still needs the matching package sources on the project's search paths (such as `library.paths` for the standard library). Editor suggestions do not change project configuration.

## Required imports

Use a Moil checkout with file-local import checks when building the server. Console output requires `import moilang.library.io.Console` and Runtime calls require `import moilang.library.runtime.Runtime` in each file that uses them. The LSP reports missing imports on the identifier. Accept a completion or use the import quick fix to add the declaration. Unresolved types in annotations are errors even when the variable is unused.

```moi
package com.aggitech

import moilang.library.io.Console

func main() {
    Console.printline("Olá!")
}
```

## Moidoc

Place a `/** ... */` block or consecutive `///` lines immediately above a declaration. Start with a short Markdown description, then put each tag on its own line. Use the parameter name from the signature.

```mois
package demo

/**
 * Adds two integers.
 *
 * @param left First value
 * @param right Second value
 * @return The sum of both values
 * @example add(1, 2)
 */
public func add(left: int, right: int): int {
    return left + right
}
```

Use `@throws ErrorType description` for an error, `@see` for related APIs and `@deprecated` to suggest a replacement. An `@example` section extends to the next tag or the end of the comment. Examples are displayed as Moi code. The server never executes them.

The Moil lexer already records these documentation comments. The server formats the attached text for hover, completion and signature help. Parameter hints use the matching `@param` entry. The generated library index preserves attached Moidoc for public declarations. For example, typing `Console.readln(` shows the return type and line-ending behavior. Imported types and their members use the same import priorities as completion. Ambiguous types do not borrow documentation from another module.

## Class constructors and program arguments

A class can declare one instance constructor with a block body. Its
parameters define the arguments of the class call. Field initializers and
defaults run before the constructor body. A class without an explicit
constructor retains positional field initialization. A method named
`new` is an ordinary method.

```mois
package demo
import moilang.library.runtime.Runtime
import moilang.library.io.Console

class User {
    id: int64
    public constructor(id: int64) {
        this.id = id
    }
    public method getId(): int64 { return this.id }
}

func main(): int {
    let user = User(42)
    Console.printline(user.getId())
    Console.printline(Runtime.argument("type"))
    return 0
}
```

Inside a constructor or instance method, `this` refers to the current
instance. A parameter or local with the same name takes precedence.
Use `this.id` to distinguish a field from a parameter named `id`.
Static methods have no implicit receiver. Constructor overloading and
private constructors are unsupported.

`Runtime.argument(0)` reads the first program argument. With a string
key, `Runtime.argument("type")` returns the first exact match for
`type=value`, `--type=value` or `--type value`, keeping any further equals
signs. A separate value cannot begin with `--`. An empty or absent value
yields an empty string. Known invalid key types report MOISL4029.

## Generic classes, structs and functions

```mois
package demo

struct Pair<K, V> {
    var key: K
    var value: V
}

class Box<T> {
    value: T
    public constructor(value: T) { this.value = value }
    public method get(): T { return this.value }
}

func identity<T>(value: T): T { return value }

func main(): int {
    let pair = Pair("id", 42)
    let box = Box(pair)
    let copy = identity<Box<Pair<string, int>>>(box)
    let result = copy.get()
    return result.value
}
```

`Pair("id", 42)` infers its two parameters from positional fields.
`Box(pair)` infers its parameter from the constructor signature. Type
arguments can also be supplied explicitly to functions and methods.
A binding or return type can supply a constructor's missing arguments,
as in `let e: Empty<int> = Empty()` for `class Empty<T> {}`.

An explicit type argument must satisfy all declared bounds, including
those on nested types. Repeated occurrences of the same inferred
parameter must agree. Use explicit arguments if the inputs do not
determine every parameter. MOISL4030 indicates a type argument count
mismatch in a call. MOISL4031 indicates missing inference information.

Hover and completion details for locals use the compiler's inferred
type, so `box` displays as `Box<Pair<string, int32>>`. Signature help
recognizes nested type arguments and keeps commas inside types separate
from value parameters. For a receiver of type `Box<Pair<string, int32>>`,
completion and signature help substitute the receiver arguments and
display `get(): Pair<string, int32>`.

## Completion and deep completion

The server scores the prefix before the cursor. When editing in the middle
of an identifier, accepting a candidate replaces the complete identifier.
The server ranks results by expected type, name match, scope, import cost
and path length. Ties use label order. Expected types come from simple
bindings, assignments, returns and resolved call parameters. The binder
supplies explicit type arguments when analysis of an unfinished file fails.

A class name exposes static methods. An instance exposes fields and
instance methods, including methods from an `impl` in the class file.
Constructors are excluded from selectors. Private members are visible
only inside their owner. For example, `Console.` offers `print`,
`printline`, `println` and `readln`. With `import moilang.library.io.Console`,
`let name = Console.readln()` reads one line as a string. With the scoped compiler,
file access goes through library APIs. The preview compiler also exposes
the earlier `readBytes(path)` builtin.

### Optional types and variadic calls

Build with matching Moi sources and compiler (tested against `3654096`).
The editor resolves `T?` as `Option<T>` and suggests `Some(value)` and
`None()` in optional contexts. Import the factories from `moilang.library.core`.
`T?[]` is an array of options and `T[]?` is an optional array.
For `func join(first: int, rest: int...)`, signature help keeps `rest`
active throughout `join(1, xs..., 3, 4)`. The editor flags each use of
`async`, `await`, `mut` or `null` as an identifier with `MOISL1003`.
Use `parallelForEach(1, consumer)` and `Pulsar.join()` for task execution.

Member lookup prefers a declaration in the current file, then the same
package, an explicit type or library file import, and finally a package
import. Equally ranked owners are ambiguous and yield no members.
The same lookup and visibility rules apply at every deep search step.

For `root: Root<Leaf>` with a field `child: T` and method `current(): T`,
typing `root.na` can offer `child.name` and `current().name`. Accepting the
second suggestion produces `root.current().name`. A method requiring an
argument can be the final suggestion but cannot be an intermediate step.

The search walks visible values breadth first, caches owners per request
and rejects repeated member declarations on the same path. It retains three
deep suggestions alongside direct matches. Without a prefix it only adds
chains matching a known expected type. Type annotations, imports, comments
and literal text bypass this search. Search limits are three generated
steps, 128 lexical roots and 512 examined deep members. The queue stops
growing at 435 examined members. Response time depends on the workspace. For a typed selector such as
`identity(entries).get("key", fallback).`, the server asks the compiler
to infer the receiver in the current scope. This supports nested arguments,
explicit or inferred generics and calls with arguments. A trailing dot
can be blanked in a private analysis copy to recover local types while
preserving original byte offsets. The result cache belongs to the current
buffer version. Incomplete expressions may still lack a type if preceding
errors prevent analysis.

For a string such as `Runtime.argument("type")`, the single-line postfix
suggestions `textBytes` and `byteLength` rewrite the receiver to
`textBytes(expr)` and `textBytes(expr).len()`. The latter counts UTF-8
bytes. Array suggestions include `get`, `push`, `pop`, `len` and `length`
with the inferred element type.

## Editing feedback

- For a field written as `int id`, diagnostic 2001 offers a quick fix to write `id: int`. The edit preserves visibility, initializers and surrounding text. After a declaration colon, completion suggests types.
- For `add(1)` with the declaration above, diagnostic 4006 names the callee and reports the expected and supplied counts. The expected count comes from the resolved compiler signature. A method's receiver is excluded.
- Functions and methods have reference lenses. The client resolves each count on demand. Activating a lens shows up to 20 reference line numbers in the current file. The server rejects stale lenses after an edit.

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

The server indexes open files and looks for unopened `Type.moi` siblings referenced by name inside the workspace. For files that group multiple declarations, list their filenames in an optional `mois.sources` next to the source, one sibling filename per line. This is an editor index hint and does not grant access to declarations in other packages. On startup the server also reads `bootstrap/compiler-modules.list` when that file is under the workspace root, which is how a Moil checkout is indexed before each file is opened.

Positions and semantic token lengths use UTF-16. The server accepts incremental UTF-16 edits in order and full document replacements.

## Layout

| Path | Role |
| --- | --- |
| `src/Main.moi` | Process entry and the offline self-test |
| `src/Server.moi` | LSP session, documents, and cross-file queries |
| `scripts/library-index.awk`, `src/Library.moi` | Embedded library signatures and import suggestions |
| `src/Moidoc.moi` | Documentation tags and Markdown rendering |
| `src/ReferenceLens.moi` | Deferred file-local reference counts |
| `src/DiagnosticRanges.moi` | Diagnostic locations and contextual messages |
| `src/Lexer.moi` | Tokens and lexical diagnostics |
| `src/CompilerAnalysis.moi` | Compiler diagnostics, declarations, scopes and use targets |
| `src/Binder.moi` | Declarations, scopes, and name uses |
| `src/Query.moi` | Hover, lexical candidates, navigation, semantic tokens |
| `src/Completion.moi` | Selection, type context and ranking |
| `src/Receiver.moi` | Typed selectors, calls and intrinsic operations |
| `src/DeepCompletion.moi` | Receiver resolution and bounded member search |
| `src/Json.moi` | JSON codec |
| `runtime/Stdin.moi` | Native chunk reader for stdio |
| `src/Transport.moi` | `Content-Length` framing |
| `src/Protocol.moi` | Capability and result encoding |
