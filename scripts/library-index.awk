# Index file imports for the library and package imports for compiler modules.
# Multiple types can share one source file (Regex and RegexProgram, for example).
# Encode Moidoc as literal text inside the generated Moi string.
function quoted(line,    i,c,out) {
    for (i=1; i<=length(line); i++) {
        c=substr(line,i,1)
        if (c=="\\" || c=="\"" || substr(line,i,2)=="${") out=out "\\"
        out=out c
    }
    return out "\\n"
}
function closeType() {
    if (inType) body = body "}\\n"
    inType = contract = variants = 0
}
function record(kind, name) {
    sub(/[^[:alnum:]_].*/, "", name)
    names = names kind name " "
}
function emit() {
    closeType()
    if (!body) return
    if (!pkg) exit 1
    if (count % 30 == 0) {
        if (count) print "}"
        print "func lspLibraryPage" (++pages) "(modules: Document[]): void {"
    }
    count++
    path = pkg "." file
    print "    Library.register(modules, \"" pkg "\", \"" path "\", \"" names "\", \"" body bindings "\", \"" deps "\")"
}
BEGIN {
    kinds["func"] = 1
    kinds["struct"] = 2
    kinds["class"] = 5
    kinds["trait"] = 6
    kinds["enum"] = 7
    kinds["interface"] = 8
}
FNR == 1 {
    if (NR > 1) emit()
    body = pkg = names = pending = deps = owner = bindings = ""
    block = 0
    file = FILENAME
    sub(/^.*[\/\\]/, "", file)
    sub(/\.moi$/, "", file)
}
{ sub(/\r$/, "") }
block || /^[ \t]*\/\/[ \t]*@/ || /^[ \t]*\/\/\// || /^[ \t]*\/\*\*/ {
    if (!block && $0 ~ /^[ \t]*\/\*\*/) block = 1
    pending = pending quoted($0)
    if (block && /\*\//) block = 0
    next
}
{ doc = pending; pending = "" }
/^package / { pkg = $2 }
/^import moilang[.]library[.]/ { deps = deps "/" $2 "/" }
/^(public )?(class|struct|trait|interface|enum|func) / {
    closeType()
    sub(/^public /, "")
    enumLine = $0
    sub(/[ \t]*\{.*/, "")
    if ($1 == "func" && $2 ~ /^main\(/) next
    record(kinds[$1], $2)
    if ($1 == "func") {
        body = body doc quoted($0 " {}")
        owner = ""
    } else {
        body = body doc quoted($0 " {")
        owner = $2
        sub(/[^[:alnum:]_].*/, "", owner)
        inType = 1
        contract = ($1 == "trait" || $1 == "interface")
        variants = ($1 == "enum")
        if (variants && enumLine ~ /\{/) {
            sub(/^[^{]*\{[ \t]*/, "", enumLine)
            sub(/\}.*/, "", enumLine)
            if (enumLine != "") body = body quoted(enumLine)
        }
    }
    next
}
/^}/ { closeType() }
# A separate impl contributes public methods to its owner. Keep an empty
# implementation header as evidence of the contract for compiler analysis.
/^impl .* for / {
    closeType()
    declaration = $0
    sub(/[ \t]*\{.*/, "", declaration)
    target = declaration
    sub(/^.* for /, "", target)
    sub(/[^[:alnum:]_].*/, "", target)
    if (target == owner) {
        bindings = bindings quoted(declaration " {}")
        if ($0 !~ /\}/ && sub(/}\\n$/, "", body)) inType = 1
    }
    next
}
variants && /^[ \t]+[[:alpha:]_]/ {
    sub(/[ \t]*\/\/.*/, "")
    body = body doc quoted($0)
    next
}
inType && /^[ \t]+public[ \t]+((var|let)[ \t]+|[[:alnum:]_]+[ \t]*:)/ {
    sub(/[ \t]*=.*/, "")
    sub(/[ \t]*\/\/.*/, "")
    body = body doc quoted($0)
}
inType && (/^[ \t]+public[ \t]+(constructor[ \t]*\(|((static|pulsar|override)[ \t]+)*(method|func)[ \t]+)/ || (contract && /^[ \t]+(method|func)[ \t]+/)) {
    sub(/[ \t]*\{.*/, "")
    body = body doc quoted($0 (contract ? "" : " {}"))
}
END {
    emit()
    if (count) print "}"
    print "func lspLibraryIndex(modules: Document[]): void {"
    for (page = 1; page <= pages; page++) print "    lspLibraryPage" page "(modules)"
    print "}"
}
