#!/usr/bin/env python3
"""Offline checks for the macOS CLI. Never starts Sony Edit.

    python3 mac/test.py            all checks, run in parallel, about 1 s
Uses small synthetic files, so no RAW samples are needed. Needs Python 3.9+; no packages.
"""
import concurrent.futures, hashlib, json, os, pathlib, plistlib, shutil, struct, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
XML = ROOT / "VV-5500K.xml"
if not (ROOT / "iedt").exists():
    sys.exit("Build first: mac/build.sh")

def arw(path, cut=0, orientation=1, size=(6000, 4000)):
    """Smallest file the RAW checks accept: one strip, an orientation and the EXIF picture size."""
    data = os.urandom(4096)
    ifd, exif = 8, 8 + 2 + 4 * 12 + 4
    start = exif + 2 + 2 * 12 + 4
    e = lambda tag, kind, value: struct.pack("<HHI", tag, kind, 1) + (struct.pack("<HH", value, 0) if kind == 3 else struct.pack("<I", value))
    b = b"II*\0" + struct.pack("<I", ifd)
    b += struct.pack("<H", 4) + e(0x111, 4, start) + e(0x112, 3, orientation) + e(0x117, 4, len(data)) + e(0x8769, 4, exif) + b"\0" * 4
    b += struct.pack("<H", 2) + e(0xA002, 4, size[0]) + e(0xA003, 4, size[1]) + b"\0" * 4
    path.write_bytes((b + data)[:len(b) + len(data) - cut])

class Case:
    """Each case has its own folder, its own copy of iedt (so trust records stay apart) and a fake Edit.app."""
    def __init__(self):
        self.dir = pathlib.Path(tempfile.mkdtemp(prefix="iedt-test-")).resolve()
        shutil.copy2(ROOT / "iedt", self.dir / "iedt")
        app = self.dir / "Fake.app/Contents"
        (app / "MacOS").mkdir(parents=True)
        (app / "MacOS/Fake").write_text("#!/bin/sh\nexit 0\n"); (app / "MacOS/Fake").chmod(0o755)
        (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "local.iedt.fake", "CFBundleExecutable": "Fake", "CFBundleShortVersionString": "0"}))
        self.raw = self.dir / "raw"; self.raw.mkdir()
        for n in ("a", "b"): arw(self.raw / f"{n}.ARW")
    def run(self, *args, **env):
        e = {k: v for k, v in os.environ.items() if not k.startswith(("IEDT_", "CREATIVE_UPDATE_"))} | {"IEDT_EDIT": str(self.dir / "Fake.app")} | env
        p = subprocess.run([str(self.dir / "iedt"), *map(str, args)], cwd=self.dir, env=e, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=50)
        try: out = json.loads(p.stdout)
        except ValueError: out = {"text": p.stdout, "stderr": p.stderr}
        return p.returncode, out
    def plan(self, *args, name="p.json", **env):
        code, out = self.run(*args, "--plan", name, **env)
        assert code == 0, out
        return out

def refused(result, text, code=2):
    assert result[0] == code and text in json.dumps(result[1], ensure_ascii=False), result

CASES = []
def case(f): CASES.append(f); return f

@case
def parameters(c):
    ok = c.run("export", "raw/a.ARW", "x.jpg", "--set", "look=fl", "--set", "exposure=-0.29", "--set", "wb=4800", "--set", "dro=60", "--set", "nr-gain=62", "--set", "curve-b=0:0.02,0.5:0.54,1:1")
    assert ok[0] == 0 and ok[1]["expected"] == {"ColorModeByNum": 18, "Exposure": -87, "WhiteBalanceMode": 2, "ColorTemperature": 4800, "enableDRO": 2, "DROAnkle": 60} and ok[1]["nr"] == {"nr-gain": 62}, ok
    assert not (c.dir / "x.jpg").exists()
    for bad, why in [("look=XX", "Unknown Creative Look"), ("exposure=2.01", "Exposure"), ("exposure=0.001", "Exposure"), ("exposure=1x", "Exposure"), ("wb=2000", "Expected"),
                     ("contrast=101", "Expected"), ("clarity=-1", "Expected"), ("curve-y=0:0,0:1", "increasing"), ("curve-q=0:0,1:1", "channel"), ("rotate=45", "rotate requires"),
                     ("crop-width=100", "both crop"), ("nope=1", "Unknown setting"), ("display-gamut=on", "JPEG read"), ("distortion=1", "on|off")]:
        refused(c.run("export", "raw/a.ARW", "x.jpg", "--set", bad), why)
    refused(c.run("export", "raw/a.ARW", "x.jpg", "--set", "nr=auto", "--set", "nr-gain=1"), "NR sliders")
    refused(c.run("export", "raw/a.ARW", "x.jpg", "--set", "wb=4800", "--set", "wb=5000"), "Duplicate")
    refused(c.run("preset", "raw/a.ARW", "x.xml", "--set", "rotate=90"), "does not store rotate")

@case
def template(c):
    assert c.run("export", "raw/a.ARW", "x.tif", "--preset", XML)[0] == 0
    bad = c.dir / "bad.xml"
    bad.write_text(XML.read_text().replace("<key>Exposure</key>", "<key>Exposed</key>")); refused(c.run("export", "raw/a.ARW", "x.tif", "--preset", bad), "Invalid Sony settings")
    bad.write_text('<!DOCTYPE plist [<!ENTITY x "1">]>' + XML.read_text().split("?>", 1)[1]); refused(c.run("export", "raw/a.ARW", "x.tif", "--preset", bad), "entities")

@case
def raw_and_disk(c):
    arw(c.raw / "c.ARW", cut=100)
    (c.raw / "._a.ARW").write_bytes(b"finder"); (c.raw / "note.txt").write_text("x")
    code, out = c.run("batch", "raw", "out", "--format", "tif")
    assert code == 0 and len(out["outputs"]) == 3 and len(out["damaged"]) == 1 and "c.ARW" in out["damaged"][0], out
    assert out["disk"]["needBytes"] == 3 * (6000 * 4000 * 6 + 2**20) + (c.raw / "a.ARW").stat().st_size + 2**29, out["disk"]
    assert not (c.dir / "out").exists()
    refused(c.run("batch", "raw", "out", "--format", "xml", "--reuse"), "--reuse requires")
    refused(c.run("batch", "raw", "out", "--format", "jpg", "--resume"), "No batch journal")
    refused(c.run("batch", "raw", "out", "--format", "jpg", "--strict-look"), "--strict-look requires")
    (c.dir / "out").mkdir(); (c.dir / "out/a.jpg").write_bytes(b"mine"); refused(c.run("batch", "raw", "out", "--format", "jpg"), "already exists")

@case
def jpeg(c):
    # Smallest JPEG macOS accepts, 1 x 1 grey.
    j = bytes.fromhex("ffd8ffdb004300" + "01" * 64 + "ffc0000b080001000101011100ffc40014000100000000000000000000000000000009ffc40014100100000000000000000000000000000000ffda0008010100003f0054dfffd9")
    (c.dir / "j.jpg").write_bytes(j)
    assert c.run("export", "j.jpg", "k.jpg", "--set", "center=30", "--set", "rotate=90")[0] == 0
    refused(c.run("export", "j.jpg", "k.jpg", "--set", "curve-y=0:0,0.5:0.6,1:1"), "not available on macOS")
    refused(c.run("export", "j.jpg", "k.jpg", "--set", "look=FL"), "require ARW")
    refused(c.run("export", "j.jpg", "k.tif"), "Choose JPEG output")
    (c.dir / "cut.jpg").write_bytes(j[:-2]); refused(c.run("export", "cut.jpg", "k.jpg"), "ncomplete JPEG")

@case
def gate(c):
    refused(c.run("export", "raw/a.ARW", "x.jpg", "--apply"), "needs an approved plan")
    refused(c.run("export", "raw/a.ARW", "x.jpg", "--apply", "--plan", "p.json"), "instead of --apply")
    refused(c.run("read", "raw/a.ARW", "--plan", "p.json"), "--plan works with")
    refused(c.run("trust"), "interactive terminal")
    refused(c.run("open", "raw/a.ARW", "--silent"), "cannot run silently")
    assert c.run("trust", "status")[1]["trusted"] is None

@case
def approval(c):
    p = c.plan("batch", "raw", "out", "--format", "jpg", "--set", "look=FL")
    digest = hashlib.sha256((c.dir / "p.json").read_bytes()).hexdigest()
    assert p["status"] == "pending" and p["sha256"] == digest and p["code"] == digest[:6] and p["inputs"] == 2, p
    refused(c.run("batch", "raw", "out", "--format", "jpg", "--plan", "p.json"), "already exists")
    refused(c.run("approve", "p.json"), "interactive terminal")
    refused(c.run("approve", "p.json", "--code", "zzzzzz"), "does not match")
    code, out = c.run("apply", "p.json"); assert code == 2 and out["status"] == "pending" and not out["ready"], out
    assert c.run("approve", "p.json", "--code", p["code"])[1]["via"] == "chat"
    code, out = c.run("apply", "p.json"); assert code == 0 and out["ready"], out
    # Any change to the plan withdraws the approval; any change to an input stops the run before the plan is used up.
    text = (c.dir / "p.json").read_text()
    (c.dir / "p.json").write_text(text + " "); assert c.run("apply", "p.json")[1]["status"] == "approval-mismatch"
    (c.dir / "p.json").write_text(text)
    with open(c.raw / "a.ARW", "ab") as f: f.write(b"x")
    refused(c.run("apply", "p.json", "--apply"), "no longer matches inputs"); assert not (c.dir / "p.json.applied").exists()

@case
def expiry(c):
    c.plan("export", "raw/a.ARW", "x.jpg")
    doc = json.loads((c.dir / "p.json").read_text()); doc["expires"] = "2020-01-01T00:00:00.000Z"
    (c.dir / "p.json").write_text(json.dumps(doc))
    refused(c.run("approve", "p.json", "--code", hashlib.sha256((c.dir / "p.json").read_bytes()).hexdigest()[:6]), "expired")

@case
def trust(c):
    t = c.dir / ".test"; shutil.copytree(c.raw, t / "raw")
    (c.dir / "iedt-trust.json").write_text(json.dumps({"kind": "iedt-trust", "dir": str(t)}))
    assert c.run("trust", "status")[1]["trusted"] == str(t)
    assert c.plan("batch", ".test/raw", ".test/out", "--format", "jpg", name=".test/in.json")["status"] == "trusted"
    assert c.plan("batch", "raw", ".test/out", "--format", "jpg", name=".test/src.json")["status"] == "pending"
    assert c.plan("batch", ".test/raw", "out", "--format", "jpg", name=".test/dst.json")["status"] == "pending"
    (t / "link").symlink_to(c.dir / "raw")
    assert c.plan("batch", ".test/link", ".test/out", "--format", "jpg", name=".test/link.json")["status"] == "pending"
    assert c.run("trust", "remove")[1]["removed"] and c.run("trust", "status")[1]["trusted"] is None

@case
def rollback(c):
    c.plan("export", "raw/a.ARW", "x.jpg")
    refused(c.run("rollback", "p.json"), "has not been applied")
    keep, gone = c.dir / "x.jpg", c.dir / "gone.jpg"; keep.write_bytes(b"edited since")
    (c.dir / "p.json.applied").write_text(json.dumps({"created": [{"path": str(keep), "sha256": "0" * 64}, {"path": str(gone), "sha256": "0" * 64}]}))
    code, out = c.run("rollback", "p.json"); assert code == 0 and out["changed"] == [str(keep)] and out["missing"] == [str(gone)] and out["remove"] == [], out
    code, out = c.run("rollback", "p.json", "--apply"); assert code == 0 and out["status"] == "rolled-back" and keep.exists(), out
    refused(c.run("rollback", "p.json", "--apply"), "already rolled back")

@case
def version_and_update(c):
    log, helper = c.dir / "update.log", c.dir / "creative_update.py"
    def raw(*args, **extra):
        e = {k: v for k, v in os.environ.items() if not k.startswith(("IEDT_", "CREATIVE_UPDATE_"))} | {
            "IEDT_EDIT": str(c.dir / "Fake.app"), "CREATIVE_UPDATE_TEST_LOG": str(log)} | extra
        return subprocess.run([str(c.dir / "iedt"), *map(str, args)], cwd=c.dir, env=e, stdin=subprocess.DEVNULL,
                              capture_output=True, text=True, timeout=50)
    def calls():
        return [json.loads(line)["argv"] for line in log.read_text(encoding="utf-8").splitlines()] if log.exists() else []
    def clear():
        if log.exists(): log.unlink()
    p = raw("--version")
    assert p.returncode == 0 and p.stdout == "1.0.0\n" and p.stderr == "", (p.returncode, p.stdout, p.stderr)
    p = raw("version")
    assert p.returncode == 0 and p.stdout == "1.0.0\n" and p.stderr == "", (p.returncode, p.stdout, p.stderr)
    p = raw("--help")
    assert p.returncode == 0 and "1.0.0" in p.stdout and "update [--check|--rollback|--auto]" in p.stdout and "CREATIVE_UPDATE_IEDT" in p.stdout, p.stdout
    p = raw("status")
    assert p.returncode == 0 and json.loads(p.stdout)["cliVersion"] == "1.0.0", p.stdout
    helper.write_text(r"""import json, os, pathlib, shutil, sys
root = pathlib.Path(__file__).resolve().parent
args = sys.argv[1:]
with pathlib.Path(os.environ["CREATIVE_UPDATE_TEST_LOG"]).open("a", encoding="utf-8") as f:
    f.write(json.dumps({"argv": args}) + "\n")
if os.environ.get("CREATIVE_UPDATE_TEST_REPLACE") == "1":
    exe, old = root / "iedt", root / "iedt.previous"
    os.replace(str(exe), str(old))
    shutil.copy2(str(old), str(exe))
    print("replaced while running")
    sys.exit(0)
if "--auto" in args:
    print("fake update reminder", file=sys.stderr)
    sys.exit(0)
if "--json" in args:
    print(json.dumps({"project": args[0], "version": args[1], "options": args[2:]}))
else:
    print("fake update " + " ".join(args))
print("fake update note", file=sys.stderr)
sys.exit(int(os.environ.get("CREATIVE_UPDATE_TEST_EXIT") or "0"))
""", encoding="utf-8")
    p = raw("update")
    assert p.returncode == 0 and p.stdout == "fake update iedt 1.0.0\n" and p.stderr == "fake update note\n" and calls() == [["iedt", "1.0.0"]], (p, calls())
    clear()
    p = raw("update", "--yes", "--json", "--check")
    assert p.returncode == 0 and json.loads(p.stdout) == {"project": "iedt", "version": "1.0.0", "options": ["--check", "--json", "--yes"]}, p
    assert p.stderr == "fake update note\n" and calls() == [["iedt", "1.0.0", "--check", "--json", "--yes"]], (p, calls())
    clear()
    p = raw("update", "--rollback", "--yes")
    assert p.returncode == 0 and p.stdout == "fake update iedt 1.0.0 --rollback --yes\n" and calls() == [["iedt", "1.0.0", "--rollback", "--yes"]], (p, calls())
    clear()
    p = raw("update", "--auto")
    assert p.returncode == 0 and p.stdout == "" and p.stderr == "fake update reminder\n" and calls() == [["iedt", "1.0.0", "--auto"]], (p, calls())
    clear()
    p = raw("update", "--check", CREATIVE_UPDATE_TEST_EXIT="23")
    assert p.returncode == 23 and p.stdout == "fake update iedt 1.0.0 --check\n", p
    clear()
    for bad in [("update", "--check", "--rollback"), ("update", "--json", "--json"), ("update", "--apply"), ("update", "--unknown")]:
        p = raw(*bad)
        assert p.returncode == 2 and json.loads(p.stdout).get("error"), (bad, p.returncode, p.stdout, p.stderr)
    p = raw("update", "--help")
    assert p.returncode == 0 and "creative_update.py iedt 1.0.0" in p.stdout and calls() == [], (p, calls())
    helper.rename(helper.with_suffix(".bak"))
    try:
        p = raw("update")
        assert p.returncode == 2 and "creative_update.py" in json.loads(p.stdout)["error"], p
    finally:
        helper.with_suffix(".bak").rename(helper)
    p = raw("update", IEDT_PYTHON=str(c.dir / "missing-python"))
    assert p.returncode == 2 and "IEDT_PYTHON" in json.loads(p.stdout)["error"], p
    clear()
    p = raw("update", "--json", IEDT_SILENT="1")
    assert p.returncode == 0 and json.loads(p.stdout)["project"] == "iedt" and calls() == [["iedt", "1.0.0", "--json"]], (p, calls())
    clear()
    p = raw("status", CREATIVE_UPDATE_IEDT="1")
    assert p.returncode == 0 and json.loads(p.stdout)["cliVersion"] == "1.0.0" and calls() == [], (p, calls())
    clear()
    p = raw("update", CREATIVE_UPDATE_TEST_REPLACE="1")
    assert p.returncode == 0 and p.stdout == "replaced while running\n" and (c.dir / "iedt.previous").exists() and (c.dir / "iedt").exists(), p
    p = raw("--version")
    assert p.returncode == 0 and p.stdout == "1.0.0\n", p

def work(f):
    c = Case()
    try: f(c); return f.__name__, None
    except Exception as e: return f.__name__, f"{type(e).__name__}: {e}"
    finally: shutil.rmtree(c.dir)

with concurrent.futures.ThreadPoolExecutor(4) as pool:
    results = list(pool.map(work, CASES))
for n, error in results: print("FAIL" if error else "PASS", n, error or "")
sys.exit(any(e for _, e in results))
