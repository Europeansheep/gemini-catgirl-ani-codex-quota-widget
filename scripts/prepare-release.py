"""Verify the finished Windows ZIP and generate its checksum and release notes."""
import argparse
import hashlib
import json
import re
import zipfile
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--tag", help="Verify the pushed release tag against the package version")
args = parser.parse_args()

root = Path(__file__).resolve().parents[1]
app = "gpt-niang-usage/"
project = "gemini-catgirl-ani-codex-quota-widget"
version_files = (app + "package.json", app + ".codex-plugin/plugin.json")
version = json.loads((root / version_files[0]).read_text(encoding="utf-8-sig"))["version"]
if not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", version):
    raise SystemExit("Expected a stable major.minor.patch version")
if json.loads((root / version_files[1]).read_text(encoding="utf-8-sig"))["version"] != version:
    raise SystemExit("Package and plugin versions differ")
if args.tag is not None and args.tag != f"v{version}":
    raise SystemExit("Tag does not match the release version")

changelog = (root / "更新记录.md").read_text(encoding="utf-8-sig")
sections = re.split(r"^##[ \t]+", changelog, flags=re.MULTILINE)
if len(sections) < 2 or sections[1].splitlines()[0] != version:
    raise SystemExit("The first changelog entry must match the release version")
changes = sections[1].partition("\n")[2].strip()
if not changes:
    raise SystemExit("The release changelog entry is empty")

dist = root / "dist"
name = f"{project}-v{version}-windows-portable.zip"
path = dist / name
prefix = project + "/"
shipped_files = (
    "LICENSE", app + "LICENSE", "更新记录.md",
    app + "打開雙生桌寵(鏡像版).cmd", app + "runtime/start-mirror.ps1",
    app + "local-build.json", app + "assets/quotes.json",
    app + "assets/CHARACTER-NOTICE.txt", app + "assets/V9-NOTICE.txt",
    app + "assets/quotes-LICENSE.txt", app + "assets/gemini-cat-niang-bust.png",
)
with zipfile.ZipFile(path) as archive:
    names = archive.namelist()
    if len({entry.casefold() for entry in names}) != len(names) or any(
        not entry.startswith(prefix) for entry in names
    ):
        raise SystemExit("Invalid or duplicate archive paths")
    if archive.testzip() is not None:
        raise SystemExit(f"Corrupt archive: {name}")
    for entry in version_files:
        if json.loads(archive.read(prefix + entry))["version"] != version:
            raise SystemExit(f"Archive version differs: {entry}")
    for entry in shipped_files:
        if archive.read(prefix + entry) != (root / entry).read_bytes():
            raise SystemExit(f"Archive content differs: {entry}")

digest = hashlib.sha256(path.read_bytes()).hexdigest().upper()
(dist / "SHA256SUMS.txt").write_text(f"{digest}  {name}\n", encoding="utf-8", newline="\n")
notes = f"""## {version}

{changes}

### 下載與啟動

1. 從本頁 Assets 下載 `{name}` 與 `SHA256SUMS.txt`。
2. 用 PowerShell 的 `Get-FileHash -Algorithm SHA256` 核對 ZIP，將校驗值與 `SHA256SUMS.txt` 比對後完整解壓。
3. 進入 `gpt-niang-usage`，雙擊 `打開雙生桌寵(鏡像版).cmd`。已安裝上游 GPT-Niang 的使用者也請選擇這個入口。

從首版預覽更新時，先關閉舊版桌寵，備份舊資料夾中的自訂內容，再將新版解壓到新資料夾。請保留舊資料夾供日後取回設定。GitHub 附帶的 Source code 為原始碼封存，日常使用請下載上列 Windows 可攜包。
"""
(dist / "release-notes.md").write_text(notes, encoding="utf-8", newline="\n")
print(f"Verified {name}: SHA256 {digest}")
