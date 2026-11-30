"""Build the Windows script bundle from tracked repository files."""
import json
import re
import subprocess
import zipfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
package = json.loads((root / "gpt-niang-usage/package.json").read_text(encoding="utf-8"))
version = package["version"]
if not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", version):
    raise SystemExit("Expected a stable major.minor.patch version")
manifest_path = "gpt-niang-usage/.codex-plugin/plugin.json"
manifest = json.loads((root / manifest_path).read_text(encoding="utf-8"))
if manifest["version"] != version:
    raise SystemExit("Package and plugin versions differ")
tracked = subprocess.check_output(
    ["git", "ls-files", "-z"], cwd=root
).decode("utf-8").split("\0")
# Keep maintainer docs in Git. The updater preserves an existing docs directory
# as personal data, so shipping another docs tree would collide on upgrade.
files = sorted(p for p in tracked if p and not p.startswith((".github/", "scripts/", ".codex/", "macos/", "script/", "docs/")))
required = {
    "LICENSE", "gpt-niang-usage/LICENSE",
    "gpt-niang-usage/package.json", "gpt-niang-usage/assets/CHARACTER-NOTICE.txt",
    "gpt-niang-usage/assets/V9-NOTICE.txt", "gpt-niang-usage/assets/quotes-LICENSE.txt",
    "gpt-niang-usage/assets/gemini-cat-niang-bust.png", "gpt-niang-usage/local-build.json",
    "gpt-niang-usage/打開雙生桌寵(鏡像版).cmd", "gpt-niang-usage/runtime/start-mirror.ps1",
    ".agents/plugins/marketplace.json", manifest_path,
    "安装GPT娘.cmd", "停用GPT娘.cmd", "打开GPT娘.cmd",
    "检测套餐.cmd", "gpt-niang-usage/Detect-Plan.ps1",
    "gpt-niang-usage/runtime/audio-import.mjs",
    "gpt-niang-usage/runtime/characters.ps1",
    "gpt-niang-usage/runtime/character-gallery.ps1",
    "gpt-niang-usage/assets/characters.json",
    "gpt-niang-usage/runtime/plan.mjs", "gpt-niang-usage/runtime/detect-plan.mjs",
    "gpt-niang-usage/runtime/start-widget.ps1",
    "gpt-niang-usage/runtime/refresh-client.mjs",
    "gpt-niang-usage/runtime/worker-state.mjs",
    "gpt-niang-usage/runtime/update.mjs",
    "gpt-niang-usage/runtime/update-helper.ps1",
    "gpt-niang-usage/runtime/update-agent.ps1",
    "gpt-niang-usage/runtime/update-common.ps1",
    "gpt-niang-usage/runtime/update-lock.ps1",
    "gpt-niang-usage/runtime/update-ui.ps1",
    "gpt-niang-usage/runtime/install-preflight.ps1",
    "gpt-niang-usage/runtime/install-files.json",
    "gpt-niang-usage/runtime/agent-launch.vbs",
    "gpt-niang-usage/runtime/agent-supervisor.vbs",
    "gpt-niang-usage/assets/gpt-dragon-niang-bust.png",
}
required.update("gpt-niang-usage/" + name for name in json.loads(
    (root / "gpt-niang-usage/runtime/install-files.json").read_text(encoding="utf-8")
))
missing = sorted(name for name in required if name not in files or not (root / name).is_file())
if missing:
    raise SystemExit("Required runtime files missing from the bundle: " + ", ".join(missing))
private_names = {
    "installation.json", "settings.json", "runtime.json", "presence.json", "status.json", ".mcp.json",
    "update-preferences.json", "update-status.json", "update-transaction.json", "binding.json", "update-idle.json", "update-installing.json",
}
for name in files:
    path = Path(name)
    if any(part in {"node_modules", ".test-state", "dist", "state", "logs", "update-agent"} for part in path.parts):
        raise SystemExit(f"Unexpected generated directory: {name}")
    if path.name in private_names or path.suffix in {".flag", ".tmp", ".bak", ".zip"}:
        raise SystemExit(f"Unexpected local state: {name}")
dist = root / "dist"
dist.mkdir(exist_ok=True)
archive_name = f"gemini-catgirl-ani-codex-quota-widget-v{version}-windows-portable.zip"
archive_path = dist / archive_name
prefix = "gemini-catgirl-ani-codex-quota-widget/"
with zipfile.ZipFile(archive_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
    for name in files:
        info = zipfile.ZipInfo(prefix + name, date_time=(2026, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o100644 << 16
        archive.writestr(info, (root / name).read_bytes())
print(f"Built {archive_name}: {len(files)} files")
