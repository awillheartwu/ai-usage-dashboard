"""Local preflight only. Report categories and filenames, never matching values."""
import os, re, subprocess, sys
from pathlib import Path

def git(*args):
    return subprocess.check_output(["git", *args])

rules = {
    "home": rb"/Users/[\w.-]+/|/home/[\w.-]+/",
    "email": rb"@(?:gmail|qq|icloud|outlook|hotmail|163)\.com",
    "credential": rb"sk-[\w-]{24,}|gh[pousr]_\w{24,}|-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----|AIza[\w-]{32,}",
    "network": rb"\b(?:192\.168|10\.\d+|172\.(?:1[6-9]|2\d|3[01]))\.\d+\.\d+\b",
}
user = Path.home().name
if len(user) >= 5:
    rules["username"] = rb"\b" + re.escape(user.encode()) + rb"\b"
failed = False

def scan(label, data):
    global failed
    for key, pattern in rules.items():
        if re.search(pattern, data, 0 if key == "credential" else re.I):
            print(label, key, file=sys.stderr)
            failed = True

if len(sys.argv) > 1:
    for path in Path(sys.argv[1]).rglob("*"):
        if not path.is_symlink() and path.is_file():
            scan(path.name, path.read_bytes())
else:
    for name in git("ls-files", "-z", "--cached", "--others", "--exclude-standard").split(b"\0"):
        if not name:
            continue
        path = Path(os.fsdecode(name))
        if path.is_symlink() or path.name in {"monitor.config.json", ".env"} or path.suffix in {
            ".sqlite", ".db", ".pem", ".p12", ".dmg", ".zip"
        } or ".cache" in path.parts:
            print("Unexpected file:", path, file=sys.stderr)
            failed = True
        else:
            scan(str(path), path.read_bytes())
    scan("HEAD metadata", git("log", "HEAD", "--format=%an %ae %cn %ce %B"))
    emails = set(git("log", "HEAD", "--format=%ae%n%ce").splitlines())
    if any(not email.lower().endswith(b"@users.noreply.github.com") for email in emails):
        print("Review non-noreply Git identities", file=sys.stderr)
        failed = True
    for line in git("rev-list", "--objects", "HEAD").splitlines():
        oid, _, path = line.partition(b" ")
        if path and git("cat-file", "-t", oid).strip() == b"blob":
            scan(os.fsdecode(path), git("cat-file", "blob", oid))
sys.exit(int(failed))
