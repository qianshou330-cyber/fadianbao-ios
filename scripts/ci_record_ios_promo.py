#!/usr/bin/env python3
"""
Bulletproof 60fps Apple Silicon iOS Simulator Promo Recording Controller for FaDianBao v4.0.30.

Proven CI fixes:
1. Never invoke `open -a Simulator` on headless GitHub macOS runners (matches release-ios.yml & Run 52532302082).
2. Allow generous 300s timeout on initial `simctl spawn defaults write` / `status_bar` / `install`
   so CoreSimulator post-boot Data Migration & LaunchServices finish cleanly (takes 2-5 min on fresh macOS VMs).
3. Explicitly reset SIGINT/SIGTERM to SIG_DFL via preexec_fn on `xcrun simctl io <UDID> recordVideo`
   so SIGINT gracefully finalizes every MP4 moov atom with zero hangs.
4. Wait for `"Recording started"` before choreography begins and record exact `choreo_start_sec` offsets.
"""

from __future__ import annotations

import json
import os
import select
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Optional

BUNDLE_ID = "com.fadianbao.im"


def run_cmd(cmd: list[str], *, timeout: int = 120, check: bool = False, env: Optional[dict] = None) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, check=check, env=env)
    except subprocess.TimeoutExpired:
        print(f"[WARN] Command timed out after {timeout}s: {' '.join(cmd)}", flush=True)
        return subprocess.CompletedProcess(cmd, 124, "", "timeout")


def pick_simulator_udid() -> str:
    raw = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"], text=True)
    data = json.loads(raw)
    cands = []
    for runtime, devices in sorted(data.get("devices", {}).items(), reverse=True):
        if "iOS" not in runtime:
            continue
        for dev in devices:
            name = dev.get("name", "")
            if dev.get("isAvailable") and "iPhone" in name and "Duo" not in name and "Fold" not in name:
                cands.append((runtime, name, dev["udid"]))
    for pref in ("iPhone 17 Pro", "iPhone 17", "iPhone 16 Pro", "iPhone 16", "iPhone 15 Pro", "iPhone 15"):
        for rt, name, udid in cands:
            if name == pref:
                print(f"[SIM] Selected {name} ({udid}) [{rt}]", flush=True)
                return udid
    print(f"[SIM] Selected fallback {cands[0][1]} ({cands[0][2]}) [{cands[0][0]}]", flush=True)
    return cands[0][2]


def boot_and_configure_sim(udid: str) -> None:
    t_start = time.monotonic()
    r_boot = run_cmd(["xcrun", "simctl", "boot", udid], timeout=120)
    print(f"[SIM] boot rc={r_boot.returncode} err={r_boot.stderr.strip()[:120]}", flush=True)
    r_bs = run_cmd(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout=600)
    print(f"[SIM] bootstatus rc={r_bs.returncode} elapsed={time.monotonic()-t_start:.1f}s", flush=True)
    if r_bs.returncode != 0:
        print("[SIM] bootstatus failed; erasing & retrying boot...", flush=True)
        run_cmd(["xcrun", "simctl", "shutdown", udid], timeout=30)
        run_cmd(["xcrun", "simctl", "erase", udid], timeout=120)
        run_cmd(["xcrun", "simctl", "boot", udid], timeout=120)
        r_bs = run_cmd(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout=600)
        print(f"[SIM] retry bootstatus rc={r_bs.returncode} elapsed={time.monotonic()-t_start:.1f}s", flush=True)

    # Initial simctl spawn naturally waits for CoreSimulator post-boot LaunchServices/SpringBoard warmup (can take 2-5 min).
    for cmd in (
        ["xcrun", "simctl", "spawn", udid, "defaults", "write", "Apple Global Domain", "AppleLanguages", "-array", "zh-Hans-CN"],
        ["xcrun", "simctl", "spawn", udid, "defaults", "write", "Apple Global Domain", "AppleLocale", "-string", "zh_CN"],
        ["xcrun", "simctl", "spawn", udid, "defaults", "write", "com.apple.Preferences", "DidShowContinuousPathIntroduction", "-bool", "true"],
        ["xcrun", "simctl", "spawn", udid, "defaults", "write", "com.apple.Preferences", "KeyboardDidShowContinuousPathIntroduction", "-bool", "true"],
        ["xcrun", "simctl", "spawn", udid, "defaults", "write", "com.apple.keyboard.preferences", "DidShowContinuousPathIntroduction", "-bool", "true"],
        [
            "xcrun", "simctl", "status_bar", udid, "override",
            "--time", "09:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
            "--cellularMode", "active", "--cellularBars", "4", "--batteryState", "charged", "--batteryLevel", "100",
        ],
    ):
        t_c = time.monotonic()
        res = run_cmd(cmd, timeout=360)
        print(f"[SIM] {' '.join(cmd[3:6])} rc={res.returncode} ({time.monotonic()-t_c:.1f}s) {res.stderr.strip()[:80]}", flush=True)
    print(f"[SIM] Booted & configured zh-Hans-CN + 09:41 status bar (total {time.monotonic()-t_start:.1f}s)", flush=True)


def set_appearance(udid: str, mode: str) -> None:
    run_cmd(["xcrun", "simctl", "ui", udid, "appearance", mode], timeout=30)


def wait_marker(marker: Path, token: str, max_secs: float) -> tuple[bool, float]:
    t0 = time.monotonic()
    while time.monotonic() - t0 < max_secs:
        if marker.is_file():
            try:
                if marker.read_text(encoding="utf-8").strip() == token:
                    return True, time.monotonic() - t0
            except OSError:
                pass
        time.sleep(0.15)
    return False, time.monotonic() - t0


def _reset_sigint() -> None:
    """Crucial: restore SIGINT/SIGTERM to SIG_DFL so simctl recordVideo handles SIGINT even under non-interactive CI."""
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    signal.signal(signal.SIGTERM, signal.SIG_DFL)


class SimRecorder:
    def __init__(self, udid: str, out_mp4: Path):
        self.udid = udid
        self.out_mp4 = out_mp4
        self.proc: Optional[subprocess.Popen] = None
        self.t0 = 0.0
        self.ready = False
        self.start_logs: list[str] = []

    def start(self) -> None:
        self.out_mp4.unlink(missing_ok=True)
        cmd = ["xcrun", "simctl", "io", self.udid, "recordVideo", "--codec=h264", "--force", str(self.out_mp4)]
        self.proc = subprocess.Popen(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
            preexec_fn=_reset_sigint,
        )
        deadline = time.monotonic() + 25.0
        self.ready = False
        self.start_logs = []
        assert self.proc.stdout is not None
        fd = self.proc.stdout.fileno()
        while time.monotonic() < deadline:
            r, _, _ = select.select([fd], [], [], 0.25)
            if r:
                line = self.proc.stdout.readline()
                if not line:
                    break
                s = line.strip()
                if s:
                    self.start_logs.append(s)
                if "Recording started" in line:
                    self.ready = True
                    break
        self.t0 = time.monotonic()
        print(f"[REC START] {self.out_mp4.name} (pid={self.proc.pid}, ready={self.ready})", flush=True)
        if not self.ready and self.start_logs:
            print(f"[REC START LOGS] {' | '.join(self.start_logs[:4])}", flush=True)

    def stop(self) -> int:
        if self.proc is None:
            return 0
        out = ""
        try:
            self.proc.send_signal(signal.SIGINT)
            out, _ = self.proc.communicate(timeout=25)
        except subprocess.TimeoutExpired:
            print(f"[WARN] SIGINT timed out for {self.out_mp4.name}; sending SIGTERM...", flush=True)
            self.proc.terminate()
            try:
                out, _ = self.proc.communicate(timeout=10)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                out, _ = self.proc.communicate(timeout=5)
        elapsed = time.monotonic() - self.t0
        sz = self.out_mp4.stat().st_size if self.out_mp4.is_file() else 0
        has_ftyp = (b"ftyp" in self.out_mp4.read_bytes()[:32]) if sz >= 32 else False
        print(f"[REC DONE]  {self.out_mp4.name} wall={elapsed:.1f}s bytes={sz} ftyp={has_ftyp}", flush=True)
        if sz < 20_000 and out.strip():
            print(f"[REC LOG]   out={out.strip()[:300]}", flush=True)
        return sz


def launch_app(udid: str, env_extra: dict[str, str]) -> subprocess.CompletedProcess:
    run_cmd(["xcrun", "simctl", "terminate", udid, BUNDLE_ID], timeout=20)
    time.sleep(0.4)
    env = os.environ.copy()
    for k, v in env_extra.items():
        env[f"SIMCTL_CHILD_{k}"] = v
    res = run_cmd(
        ["xcrun", "simctl", "launch", "--terminate-running-process", udid, BUNDLE_ID],
        timeout=90,
        env=env,
    )
    if res.returncode != 0:
        print(f"[LAUNCH WARN] rc={res.returncode} out={res.stdout.strip()[:120]} err={res.stderr.strip()[:200]}", flush=True)
    return res


def dump_crash_diag(udid: str) -> None:
    print("=== [DIAG] Checking Simulator app logs & recent crash reports ===", flush=True)
    r = run_cmd(["xcrun", "simctl", "get_app_container", udid, BUNDLE_ID, "groups"], timeout=20)
    if r.returncode == 0:
        for line in r.stdout.splitlines():
            parts = line.split()
            if len(parts) >= 2:
                log_dir = Path(parts[1]) / "telegram-data" / "logs"
                if log_dir.is_dir():
                    for p in sorted(log_dir.glob("*.txt"))[-2:]:
                        lines = [ln for ln in p.read_text(errors="ignore").splitlines() if "FdbSim" in ln]
                        for ln in lines[-20:]:
                            print("  [FdbSim]", ln[:160], flush=True)
    crash_dir = Path.home() / "Library" / "Logs" / "DiagnosticReports"
    if crash_dir.is_dir():
        crashes = sorted(crash_dir.glob("*Telegram*"), key=lambda p: p.stat().st_mtime, reverse=True)[:2]
        for c in crashes:
            print(f"  [CRASH] {c.name}:", flush=True)
            txt = c.read_text(errors="ignore")[:1200]
            print(txt, flush=True)


def main() -> int:
    app_bundle = Path(os.environ["FDB_SIM_APP_BUNDLE"])
    promo_dir = Path(os.environ["FDB_PROMO_DIR"])
    promo_dir.mkdir(parents=True, exist_ok=True)
    test_user = os.environ.get("FDB_CI_TEST_USER", "").strip()
    test_pass = os.environ.get("FDB_CI_TEST_PASS", "").strip()
    if not app_bundle.is_dir():
        print(f"[ERROR] Missing app bundle: {app_bundle}", file=sys.stderr)
        return 1

    udid = pick_simulator_udid()
    boot_and_configure_sim(udid)

    # Clean install + grant permissions BEFORE recording (matches working Run 52532302082!)
    run_cmd(["xcrun", "simctl", "terminate", udid, BUNDLE_ID], timeout=20)
    run_cmd(["xcrun", "simctl", "uninstall", udid, BUNDLE_ID], timeout=60)
    t_inst = time.monotonic()
    r_inst = run_cmd(["xcrun", "simctl", "install", udid, str(app_bundle)], timeout=300)
    print(f"[SIM] install rc={r_inst.returncode} ({time.monotonic()-t_inst:.1f}s) {r_inst.stderr.strip()[:200]}", flush=True)
    if r_inst.returncode != 0:
        return 1
    run_cmd(["xcrun", "simctl", "privacy", udid, "grant", "all", BUNDLE_ID], timeout=60)

    app_data = subprocess.check_output(
        ["xcrun", "simctl", "get_app_container", udid, BUNDLE_ID, "data"], text=True
    ).strip()
    ready_marker = Path(app_data) / "tmp" / "fdb_sim_ready.txt"
    rec_start_marker = Path(app_data) / "tmp" / "fdb_sim_rec_start.txt"

    rec_offsets: dict[str, float] = {}

    # Warmup launch (first launch builds Metal/dyld cache cleanly)
    set_appearance(udid, "light")
    ready_marker.unlink(missing_ok=True)
    launch_app(udid, {"FDB_SIM_DEMO_SCREEN": "cold_launch_zh", "FDB_SIM_READY_TOKEN": "warmup_0"})
    w_ok, w_dt = wait_marker(ready_marker, "warmup_0", 25.0)
    print(f"[WARMUP] cold_launch_zh ready={w_ok} ({w_dt:.2f}s)", flush=True)
    if not w_ok:
        dump_crash_diag(udid)

    # ── CLIP 02A: Animated Lottie Launch + Live Light <-> Dark ────────────────
    set_appearance(udid, "light")
    ready_marker.unlink(missing_ok=True)
    rec_start_marker.unlink(missing_ok=True)
    launch_app(udid, {"FDB_SIM_DEMO_SCREEN": "cold_launch_zh", "FDB_SIM_READY_TOKEN": "cold_02a"})
    ok, dt = wait_marker(ready_marker, "cold_02a", 20.0)
    print(f"[02A] cold_launch ready={ok} ({dt:.2f}s)", flush=True)
    if not ok:
        dump_crash_diag(udid)
        print("[ERROR] App failed to reach cold_launch_zh ready marker!", file=sys.stderr)
        return 1
    time.sleep(0.5)
    rec = SimRecorder(udid, promo_dir / "ch02a_login_theme.mp4")
    rec.start()
    rec_offsets["ch02a_login_theme.mp4"] = 0.0
    time.sleep(3.5)
    set_appearance(udid, "dark")
    time.sleep(3.8)
    set_appearance(udid, "light")
    time.sleep(2.5)
    sz_02a = rec.stop()
    if sz_02a < 50_000:
        print(f"[ERROR] Clip ch02a_login_theme.mp4 too small ({sz_02a} bytes); aborting early!", file=sys.stderr)
        return 1

    # ── OFF-CAMERA LOGIN (Zero credentials on video!) ─────────────────────────
    set_appearance(udid, "light")
    ready_marker.unlink(missing_ok=True)
    launch_app(
        udid,
        {
            "FDB_SIM_DEMO_SCREEN": "chat_list",
            "FDB_SIM_READY_TOKEN": "login_warmup",
            "FDB_SIM_USER": test_user,
            "FDB_SIM_PASS": test_pass,
        },
    )
    ok, dt = wait_marker(ready_marker, "login_warmup", 40.0)
    print(f"[LOGIN] warmup ready={ok} ({dt:.2f}s)", flush=True)
    ready_marker.unlink(missing_ok=True)
    launch_app(udid, {"FDB_SIM_DEMO_SCREEN": "chat_list", "FDB_SIM_READY_TOKEN": "login_hydrate"})
    ok, dt = wait_marker(ready_marker, "login_hydrate", 20.0)
    print(f"[LOGIN] hydrate ready={ok} ({dt:.2f}s)", flush=True)

    # ── RECORD CHAPTERS 02B & 03..10 ──────────────────────────────────────────
    plan = [
        ("ch02b_chatlist_theme.mp4", "promo_ch02_chatlist_theme", 15.0, 2.8, 4.2),
        ("ch03_chatlist_search.mp4", "promo_ch03", 20.0, 0.0, 0.0),
        ("ch04_chat_stickers.mp4", "promo_ch04", 22.0, 0.0, 0.0),
        ("ch05_voice_saved.mp4", "promo_ch05", 20.0, 0.0, 0.0),
        ("ch06_group_polls.mp4", "promo_ch06", 20.0, 0.0, 0.0),
        ("ch07_stories_miniapp.mp4", "promo_ch07", 21.0, 0.0, 0.0),
        ("ch08_qr_card.mp4", "promo_ch08", 19.0, 6.2, 4.2),
        ("ch09_privacy_security.mp4", "promo_ch09", 21.0, 0.0, 0.0),
        ("ch10_theme_update.mp4", "promo_ch10", 20.0, 2.4, 3.0),
    ]

    for fname, screen_key, max_dur, flip_dark_at, flip_light_after in plan:
        set_appearance(udid, "light")
        ready_marker.unlink(missing_ok=True)
        rec_start_marker.unlink(missing_ok=True)
        tok = f"{screen_key}_rec"
        launch_app(udid, {"FDB_SIM_DEMO_SCREEN": screen_key, "FDB_SIM_READY_TOKEN": tok, "FDB_SIM_CHAT_PEER": "test02"})
        rec = SimRecorder(udid, promo_dir / fname)
        rec.start()
        s_ok, s_dt = wait_marker(rec_start_marker, tok, 20.0)
        rec_offsets[fname] = round(max(0.0, time.monotonic() - rec.t0), 2)
        print(f"[CH] {fname}: rec_start={s_ok} ({s_dt:.2f}s, offset={rec_offsets[fname]}s)", flush=True)

        t_choreo = time.monotonic()
        flipped_dark = False
        flipped_light = False
        while time.monotonic() - t_choreo < max_dur:
            el = time.monotonic() - t_choreo
            if flip_dark_at > 0 and not flipped_dark and el >= flip_dark_at:
                set_appearance(udid, "dark")
                flipped_dark = True
            if flip_dark_at > 0 and flip_light_after > 0 and flipped_dark and not flipped_light and el >= (flip_dark_at + flip_light_after):
                set_appearance(udid, "light")
                flipped_light = True
            if ready_marker.is_file():
                try:
                    if ready_marker.read_text(encoding="utf-8").strip() == tok:
                        break
                except OSError:
                    pass
            time.sleep(0.15)
        time.sleep(0.5)
        rec.stop()
        set_appearance(udid, "light")

    items = []
    for p in sorted(promo_dir.glob("ch*.mp4")):
        sz = p.stat().st_size
        has_ftyp = (b"ftyp" in p.read_bytes()[:32]) if sz >= 32 else False
        items.append({
            "file": p.name,
            "bytes": sz,
            "has_ftyp": has_ftyp,
            "choreo_start_sec": rec_offsets.get(p.name, 0.0),
        })
    (promo_dir / "promo_manifest.json").write_text(
        json.dumps({"platform": "ios", "version": "4.0.30", "clips": items}, indent=2),
        encoding="utf-8",
    )
    print("\n=== iOS PROMO RAW CAPTURE SUMMARY ===", flush=True)
    for it in items:
        print(" ", it, flush=True)

    run_cmd(["xcrun", "simctl", "shutdown", udid], timeout=30)
    valid = [i for i in items if i["bytes"] > 50_000 and i["has_ftyp"]]
    return 0 if len(valid) >= 9 else 1


if __name__ == "__main__":
    raise SystemExit(main())
