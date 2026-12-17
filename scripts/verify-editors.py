"""Validate the packaged clients, including their LSP registrations, before upload."""
import io
import json
import sys
import tarfile
import tomllib
import xml.etree.ElementTree as ET
from pathlib import Path
from zipfile import ZipFile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_language(manifest):
    languages = manifest["contributes"]["languages"]
    require(any(lang["id"] == "moislang" and ".moi" in lang["extensions"]
                for lang in languages), "Missing .moi language registration")


def vscode(path):
    with ZipFile(path) as package:
        manifest = json.loads(package.read("extension/package.json"))
        check_language(manifest)
        require(manifest["publisher"] == "aggitech" and manifest["name"] == "snovalang",
                "Unexpected VS Code extension ID")
        settings = manifest["contributes"]["configuration"]["properties"]
        require(settings["mois.lsp.serverPath"]["default"] == "mois-lsp",
                "Incorrect default VS Code language server")
        require(package.read("extension/" + manifest["main"].removeprefix("./")),
                "Empty VS Code entry point")
        return manifest["version"]


def jetbrains(path):
    with ZipFile(path) as package:
        root = "snovalang-jetbrains/"
        check_language(json.loads(package.read(root + "textmate/snovalang/package.json")))
        for name in package.namelist():
            if not name.startswith(root + "lib/") or not name.endswith(".jar"):
                continue
            with ZipFile(io.BytesIO(package.read(name))) as jar:
                if "META-INF/plugin.xml" not in jar.namelist():
                    continue
                plugin = ET.fromstring(jar.read("META-INF/plugin.xml"))
                if plugin.findtext("id") != "io.github.snovalang":
                    continue
                require("com.intellij.modules.lsp" in [node.text for node in plugin.findall("depends")],
                        "Missing JetBrains LSP dependency")
                provider = plugin.find("./extensions/platform.lsp.serverSupportProvider")
                require(provider is not None, "Missing JetBrains LSP provider")
                jar.getinfo(provider.attrib["implementation"].replace(".", "/") + ".class")
                return plugin.findtext("version")
    raise ValueError("Missing JetBrains plugin descriptor")


def zed(path, revision):
    with tarfile.open(path) as package:
        def read(name):
            return package.extractfile("snovalang/" + name).read()

        manifest = tomllib.loads(read("extension.toml").decode())
        config = tomllib.loads(read("languages/snovalang/config.toml").decode())
        server = manifest["language_servers"]["mois"]
        require(manifest["id"] == "snovalang" and "moi" in config["path_suffixes"]
                and config["name"] in server["languages"]
                and server["language_ids"][config["name"]] == "moislang",
                "Incorrect Zed language registration")
        component = read("extension.wasm")
        require(component.startswith(b"\0asm") and b"zed:api-version" in component
                and b"mois-lsp" in component, "Invalid Zed extension component")
        for grammar in ("snovalang", "snovalang_manifest"):
            require(read(f"languages/{grammar}/config.toml") and read(f"languages/{grammar}/highlights.scm"),
                    f"Missing Zed language assets for {grammar}")
            wasm = read(f"grammars/{grammar}.wasm")
            require(manifest["grammars"][grammar]["rev"] == revision
                    and wasm.startswith(b"\0asm") and f"tree_sitter_{grammar}".encode() in wasm,
                    f"Invalid or stale Zed grammar {grammar}")
        return manifest["version"]


if __name__ == "__main__":
    directory = Path(sys.argv[1])
    versions = {
        "VS Code": vscode(directory / "snovalang.vsix"),
        "JetBrains": jetbrains(directory / "snovalang-jetbrains.zip"),
        "Zed": zed(directory / "snovalang-zed.tar.gz", sys.argv[2]),
    }
    require(all(versions.values()) and len(set(versions.values())) == 1,
            f"Inconsistent editor versions {versions}")
    print("Verified editor packages", versions)
