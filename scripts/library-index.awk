# Index file imports for the library and package imports for compiler modules.
# Multiple types can share one source file (Regex and RegexProgram, for example).
function closeType() {
    if (inType) body = body "}\\n"
    inType = contract = 0
}
function record(kind, name) {
    sub(/[^[:alnum:]_].*/, "", name)
    names = names kind name " "
}
function emit() {
    closeType()
    if (!body) return
    if (!pkg) exit 1
    path = pkg "." file
    print "    Library.register(modules, \"" pkg "\", \"" path "\", \"" names "\", \"" body "\")"
}
BEGIN {
    print "func lspLibraryIndex(modules: Document[]): unit {"
    kinds["func"] = 1
    kinds["struct"] = 2
    kinds["class"] = 5
    kinds["trait"] = 6
    kinds["enum"] = 7
    kinds["interface"] = 8
}
FNR == 1 {
    if (NR > 1) emit()
    body = pkg = names = ""
    file = FILENAME
    sub(/^.*\//, "", file)
    sub(/\.moi$/, "", file)
}
/^package / { pkg = $2 }
/^(public )?(class|struct|trait|interface|enum|func) / {
    closeType()
    sub(/^public /, "")
    sub(/[ \t]*\{.*/, "")
    if ($1 == "func" && $2 ~ /^main\(/) next
    record(kinds[$1], $2)
    if ($1 == "func") {
        body = body $0 " {}\\n"
    } else {
        body = body $0 " {\\n"
        inType = 1
        contract = ($1 == "trait" || $1 == "interface")
    }
    next
}
/^}/ { closeType() }
inType && /^[ \t]+public[ \t]+((var|let)[ \t]+|[[:alnum:]_]+[ \t]*:)/ {
    sub(/[ \t]*=.*/, "")
    sub(/[ \t]*\/\/.*/, "")
    body = body $0 "\\n"
}
inType && (/^[ \t]+public[ \t]+(constructor[ \t]*\(|((static|async|pulsar|override)[ \t]+)*(method|func)[ \t]+)/ || (contract && /^[ \t]+(method|func)[ \t]+/)) {
    sub(/[ \t]*\{.*/, "")
    body = body $0 (contract ? "" : " {}") "\\n"
}
END {
    emit()
    print "}"
}
