"""Smoke-test parts of BossKey.ahk that need no foreground focus.

    python smoke_nofocus.py <BossKey.ahk-or.exe>

1. default ini generation (encoding, line endings, comments kept)
2. --autostart on/off via command line (shortcut contents)
3. odd configs (empty / binary garbage) fall back to defaults without crashing

Nothing here activates windows or sends keys, so it can run while you are using the
computer. Temporary files go to the "smoke" folder under %TEMP%/bosskey-probe. Processes are killed by PID only.
If a BossKey.lnk already exists in the Startup folder it is moved aside and restored.
The interpreter is only needed for a .ahk target: it is taken from %AHKROOT% (the AutoHotkey
install dir), defaulting to the standard location.
"""
import os
import shutil
import subprocess
import sys
import time

sys.stdout.reconfigure(encoding="utf-8", errors="backslashreplace")
AHK = os.path.join(os.environ.get("AHKROOT") or r"C:\Program Files\AutoHotkey", "v2", "AutoHotkey64.exe")
target = os.path.abspath(sys.argv[1])
is_exe = target.lower().endswith(".exe")
tmp = os.path.join(os.environ["TEMP"], "bosskey-probe", "smoke")
startup = os.path.join(os.environ["APPDATA"], r"Microsoft\Windows\Start Menu\Programs\Startup")
lnk = os.path.join(startup, "BossKey.lnk")

if os.path.isdir(tmp):
    shutil.rmtree(tmp)
os.makedirs(tmp)
had_lnk = os.path.exists(lnk)
if had_lnk:
    os.replace(lnk, lnk + ".bak-smoke")
fails = 0


def check(desc, ok, detail=""):
    global fails
    fails += not ok
    print("  [%s] %s%s" % ("PASS" if ok else "FAIL", desc, ("  <<< " + str(detail)) if detail and not ok else ""))


def cmd(*args):
    return ([target] if is_exe else [AHK, "/ErrorStdOut", "/force", target]) + list(args)


print("1. default ini generation")
cfg = os.path.join(tmp, "sub", "BossKey.ini")     # 子目录不存在：顺带验证会自动建目录
p = subprocess.Popen(cmd("--config", cfg, "--startup"))
time.sleep(2.0)
alive = p.poll() is None
p.kill()
p.wait()
check("script still running after 2s (no startup crash)", alive)
check("ini created (and missing dir auto-created)", os.path.exists(cfg))
if os.path.exists(cfg):
    b = open(cfg, "rb").read()
    check("UTF-16 LE BOM", b[:2] == b"\xff\xfe", b[:4].hex())
    check("odd length ruled out: byte count even", len(b) % 2 == 0, len(b))
    text = b[2:].decode("utf-16-le")
    check("CRLF line endings, no bare LF", "\n" not in text.replace("\r\n", ""), repr(text[-40:]))
    check("comment lines kept", "; 热键，AutoHotkey v2 写法" in text and "; 掩护窗口" in text)
    check("last line is Run= (continuation section closed cleanly)", text.splitlines()[-1] == "Run=", repr(text.splitlines()[-1]))
    print("  --- generated ini (repr of first 300 chars) ---")
    print("  " + repr(text[:300]))
    print("  --- last line:", repr(text.splitlines()[-1]))

print("2. --autostart on / off")
cfg2 = os.path.join(tmp, "BossKey.ini")
r = subprocess.run(cmd("--config", cfg2, "--autostart", "on"), capture_output=True, timeout=30)
check("on: exit code 0", r.returncode == 0, (r.returncode, r.stdout[:300], r.stderr[:300]))
check("on: lnk exists", os.path.exists(lnk))
if os.path.exists(lnk):
    ps = ("$s=(New-Object -ComObject WScript.Shell).CreateShortcut('%s'); "
          "'TARGET=' + $s.TargetPath; 'ARGS=' + $s.Arguments; 'DIR=' + $s.WorkingDirectory; "
          "'ICON=' + $s.IconLocation; 'DESC=' + $s.Description") % lnk.replace("'", "''")
    o = subprocess.run(["powershell", "-NoProfile", "-Command", ps], capture_output=True, timeout=30)
    info = o.stdout.decode("gbk", "replace").strip()
    print("  " + info.replace("\n", "\n  "))
    want_target = target if is_exe else AHK
    check("on: target is %s" % ("exe" if is_exe else "AutoHotkey64.exe"), ("TARGET=" + want_target) in info, want_target)
    check("on: args contain --startup", "--startup" in info)
    check("on: args contain script path (script build)", is_exe or target in info)
    check("on: args contain --config for non-default config", cfg2 in info)
r = subprocess.run(cmd("--config", cfg2, "--autostart", "on"), capture_output=True, timeout=30)
check("on again (idempotent): exit 0", r.returncode == 0, r.returncode)
r = subprocess.run(cmd("--config", cfg2, "--autostart", "off"), capture_output=True, timeout=30)
check("off: exit code 0", r.returncode == 0, r.returncode)
check("off: lnk removed", not os.path.exists(lnk))
r = subprocess.run(cmd("--config", cfg2, "--autostart", "off"), capture_output=True, timeout=30)
check("off again (idempotent): exit 0", r.returncode == 0, r.returncode)
p = subprocess.Popen(cmd("--config", cfg2, "--autostart", "banana"))
time.sleep(1.5)
alive = p.poll() is None
p.kill()
p.wait()
check("invalid value: not treated as a command (script just runs normally)", alive)
log = os.path.join(tmp, "BossKey.log")
check("no error log written", not os.path.exists(log), open(log, encoding="utf-8").read() if os.path.exists(log) else "")

if had_lnk:
    os.replace(lnk + ".bak-smoke", lnk)

print("3. odd configs must fall back to defaults without crashing")
for label, data in (("empty (0-byte) config", None), ("random binary config", bytes(range(256)) * 9 + b"\xff\xfe\x00")):
    cfgx = os.path.join(tmp, "odd.ini")
    if data is None:
        open(cfgx, "wb").close()
    else:
        open(cfgx, "wb").write(data)
    logx = os.path.join(tmp, "BossKey.log")
    if os.path.exists(logx):
        os.remove(logx)
    p = subprocess.Popen(cmd("--config", cfgx, "--startup"))
    time.sleep(2.0)
    alive = p.poll() is None
    p.kill()
    p.wait()
    check("%s: still running after 2s" % label, alive)
    check("%s: no error log" % label, not os.path.exists(logx),
          open(logx, encoding="utf-8").read()[:300] if os.path.exists(logx) else "")
print("SMOKE (all sections): %d failed" % fails)
sys.exit(1 if fails else 0)
