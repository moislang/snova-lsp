from pathlib import Path
from runpy import run_path

select_version = run_path(str(Path(__file__).resolve().parents[1] / "scripts/next-version.py"))["select_version"]
tags = ["1.0.0", "v1.0.0", "unrelated"]
for request, expected in (("major", "2.0.0"), ("minor", "1.1.0"), ("patch", "1.0.1"),
                          ("v1.1.0-beta.2", "1.1.0-beta.2")):
    assert select_version(request, "0.1.0", tags) == expected
assert select_version("1.1.0", "1.1.0-rc.2", tags) == "1.1.0"
assert select_version("patch", "1.9.0", ["v1.10.0"]) == "1.10.1"
for invalid in ["0.2.0", "v1.0.0", "1.0.1-rc.1", "01.2.3", "bad", "2.0.0\nunsafe"]:
    try:
        select_version(invalid, "0.1.0", tags + ["v1.0.1-rc.2"])
    except ValueError:
        continue
    raise AssertionError(invalid)
print("PASS release selection")
