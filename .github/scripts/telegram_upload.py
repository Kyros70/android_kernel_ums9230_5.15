import hashlib
import html
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone

token = os.environ["BOT_TOKEN"]
chat_id = os.environ["CHAT_ID"]
topic_id = os.environ.get("TOPIC_ID", "")
dry_run = os.environ.get("DRY_RUN") == "1"
zip_path = os.environ.get("ZIP_PATH", "")
repo = os.environ.get("GITHUB_REPOSITORY", "")
run_number = os.environ.get("RUN_NUMBER", "0")
run_url = os.environ.get("RUN_URL", f"https://github.com/{repo}")
release_url = os.environ.get("RELEASE_URL", f"https://github.com/{repo}/releases")
commit_url = os.environ.get("COMMIT_URL") or f"https://github.com/{repo}"
branch = os.environ.get("GITHUB_REF_NAME", "")
summary_path = os.environ.get("SUMMARY_PATH", "dist/build-summary.txt")
pulsecore_header = os.environ.get("PULSECORE_HEADER", "common/include/linux/pulsecore.h")


def read(path):
    try:
        with open(path, errors="ignore") as f:
            return f.read()
    except OSError:
        return ""


summary = read(summary_path)


def field(pattern, default="unknown"):
    m = re.search(pattern, summary)
    return m.group(1).strip() if m else default


kernel_release = field(r"Kernel Release:\*\*\s*`([^`]+)`")
lto = field(r"LTO Mode:\*\*\s*`(\w+)`", "thin")
mods_total = field(r"Total \.ko modules:\*\*\s*(\d+)", "")
mods_boot = field(r"vendor_boot:\s*(\d+)", "")
mods_dlkm = field(r"vendor_dlkm:\s*(\d+)", "")

m = re.search(r'#define\s+PULSECORE_VERSION\s+"([^"]+)"', read(pulsecore_header))
pulsecore = m.group(1) if m else "unknown"

size_text = "n/a"
sha_text = "n/a"
has_file = bool(zip_path) and os.path.isfile(zip_path)
if has_file:
    size = os.path.getsize(zip_path)
    size_text = f"{size / 1048576:.1f} MB"
    h = hashlib.sha256()
    with open(zip_path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    sha_text = h.hexdigest()[:16]
    has_file = size < 49 * 1024 * 1024

version = ""
if zip_path:
    m = re.search(r"-(v\d[\w.\-]*?)-r\d+-AK3", os.path.basename(zip_path))
    if m:
        version = m.group(1)

built = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")

changes = []
event_path = os.environ.get("GITHUB_EVENT_PATH", "")
if event_path:
    try:
        with open(event_path) as f:
            event = json.load(f)
        for c in event.get("commits", []) or []:
            line = c.get("message", "").split("\n")[0].strip()
            if not line or line.startswith("Merge "):
                continue
            changes.append((c.get("id", "")[:7], c.get("url", ""), line))
    except (OSError, ValueError):
        pass

esc = html.escape

specs = [
    ("Kernel", kernel_release),
    ("PulseCore", pulsecore),
    ("Root", "SukiSU Nova"),
    ("Features", "NoMount, Performance mode, Droidspaces"),
    ("Toolchain", f"Clang, {lto} LTO"),
]
if mods_total:
    specs.append(("Modules", f"{mods_total} ({mods_boot} boot / {mods_dlkm} dlkm)"))
specs += [("Built", built), ("Size", size_text), ("SHA-256", sha_text)]
spec_block = "\n".join(f"<b>{esc(k)}</b>  {esc(v)}" for k, v in specs)

title = f"<b>KyroKernel</b>{(' ' + esc(version)) if version else ''}  |  Build #{esc(run_number)}"
sub = "<i>UMS9230  |  FreeYond M5A, X6525, X6528</i>"
links = (
    f"<a href=\"{release_url}\">Release</a>  |  "
    f"<a href=\"{commit_url}\">Commit</a>  |  "
    f"<a href=\"{run_url}\">Workflow</a>"
)
tags = f"#KyroKernel #UMS9230 #ci_{esc(run_number)}"


def build(change_lines):
    parts = [title, sub, "", f"<blockquote>{spec_block}</blockquote>"]
    if change_lines:
        parts += ["", "<b>Changes</b>", "<blockquote>" + "\n".join(change_lines) + "</blockquote>"]
    parts += ["", links, tags]
    return "\n".join(parts)


def fmt(change):
    sha, url, line = change
    line = line if len(line) <= 90 else line[:87] + "..."
    return f"- {esc(line)} (<a href=\"{url}\">{esc(sha)}</a>)" if url else f"- {esc(line)}"


limit = 1000 if has_file else 3900
shown = [fmt(c) for c in changes[:8]]
caption = build(shown)
while len(re.sub(r"<[^>]+>", "", caption)) > limit and shown:
    shown.pop()
    caption = build(shown)
if len(changes) > len(shown) and shown:
    shown[-1] = shown[-1]
    caption = build(shown + [f"and {len(changes) - len(shown)} more"])
    if len(re.sub(r"<[^>]+>", "", caption)) > limit:
        caption = build(shown)

if dry_run:
    print(caption)
    print("---", len(re.sub(r"<[^>]+>", "", caption)), "chars, file:", has_file)
    sys.exit(0)

if has_file:
    cmd = [
        "curl", "-sS", "-X", "POST",
        f"https://api.telegram.org/bot{token}/sendDocument",
        "-F", f"chat_id={chat_id}",
        "--form-string", f"caption={caption}",
        "-F", "parse_mode=HTML",
        "-F", f"document=@{zip_path}",
    ]
else:
    cmd = [
        "curl", "-sS", "-X", "POST",
        f"https://api.telegram.org/bot{token}/sendMessage",
        "-F", f"chat_id={chat_id}",
        "--form-string", f"text={caption}",
        "-F", "parse_mode=HTML",
        "-F", "disable_web_page_preview=true",
    ]

if topic_id:
    cmd.extend(["-F", f"message_thread_id={topic_id}"])

result = subprocess.run(cmd, capture_output=True, text=True)
if result.returncode != 0:
    sys.exit(f"curl failed ({result.returncode})")

try:
    response = json.loads(result.stdout)
except json.JSONDecodeError:
    sys.exit("Telegram returned a non-JSON response")

if not response.get("ok"):
    sys.exit(f"Telegram API error: {response.get('description', 'unknown')}")

print("Posted to Telegram")
