#!/usr/bin/env python3
"""
Bulletproof 60fps Apple Silicon iOS Simulator Promo Recording Controller for FaDianBao v4.0.30.

Fixes POSIX bash SIG_IGN pitfall: explicitly resets SIGINT to SIG_DFL via preexec_fn on
`xcrun simctl io <UDID> recordVideo` so SIGINT gracefully finalizes every MP4 moov atom
with zero hangs.
"""

from __future__ import annotations

import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Optional

BUNDLE_ID = "com.fadianbao.im"


def run_cmd(cmd: list[str], *, timeout: int = 60, check: bool = False, env: Optional[dict] = None) -> subprocess.CompletedProcess:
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
        for _, name, udid in cands:
            if name == pref:
                print(f"[SIM] Selected {name} ({udid})", flush=True)
                return udid
    print(f"[SIM] Selected fallback {cands[0][1]} ({cands[0][2]})", flush=True)
    return cands[0][2]


def _verify_sim_responsive(udid: str) -> bool:
    chk = Path("/tmp/sim_boot_check.png")
    chk.unlink(missing_ok=True)
    r = run_cmd(["xcrun", "simctl", "io", udid, "screenshot", str(chk)], timeout=30)
    ok = r.returncode == 0 and chk.is_file() and chk.stat().st_size > 5_000
    print(f"[SIM] framebuffer check rc={r.returncode} bytes={chk.stat().st_size if chk.is_file() else 0}", flush=True)
    chk.unlink(missing_ok=True)
    return ok


def boot_and_configure_sim(udid: str) -> None:
    def _do_boot() -> bool:
        r_boot = run_cmd(["xcrun", "simctl", "boot", udid], timeout=90)
        print(f"[SIM] boot rc={r_boot.returncode} err={r_boot.stderr.strip()[:120]}", flush=True)
        # Wake Simulator.app GUI/framebuffer daemon in background so CoreSimulator video surface is active
        run_cmd(["open", "-g", "-a", "Simulator", "--args", "-CurrentDeviceUDID", udid], timeout=30)
        r_bs = run_cmd(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout=360)
        print(f"[SIM] bootstatus rc={r_bs.returncode} err={r_bs.stderr.strip()[:120]}", flush=True)
        time.sleep(4.0)
        return r_bs.returncode == 0 and _verify_sim_responsive(udid)

    if not _do_boot():
        print("[SIM] Simulator unresponsive after initial boot; resetting CoreSimulator & erasing device...", flush=True)
        run_cmd(["killall", "-9", "Simulator"], timeout=15)
        run_cmd(["xcrun", "simctl", "shutdown", "all"], timeout=30)
        run_cmd(["xcrun", "simctl", "erase", udid], timeout=90)
        run_cmd(["killall", "-9", "com.apple.CoreSimulator.CoreSimulatorService"], timeout=15)
        time.sleep(3.0)
        if not _do_boot():
            raise RuntimeError(f"Simulator {udid} failed framebuffer responsiveness check after reset!")

    for cmd in (
        ["xcrun", "simctl", "spawn", udid, "defaults", "write", "Apple Global Domain", "AppleLanguages", "-array", "zh-Hans-CN"],
        ["xcrun", "simctl", "spawn", udid, "defaults", "write", "Apple Global Domain", "AppleLocale", "-string", "zh_CN"],
        ["xcrun", "simctl", "spawn", udid, "defaults", "write", "com.apple.Preferences", "DidShowContinuousPathIntroduction", "-bool", "true"],
        ["xcrun", "simctl", "spawn", udid, "defaults", "write", "com.apple.Preferences", "KeyboardDidShowContinuousPathIntroduction", "-bool", "true"],
        [
            "xcrun", "simctl", "status_bar", udid, "override",
            "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
            "--cellularMode", "active", "--cellularBars", "4", "--batteryState", "charged", "--batteryLevel", "100",
        ],
    ):
        res = run_cmd(cmd, timeout=45)
        if res.returncode != 0:
            print(f"[SIM WARN] rc={res.returncode} cmd={' '.join(cmd[:5])} err={res.stderr.strip()[:120]}", flush=True)
    print("[SIM] Booted & configured zh-Hans-CN + 9:41 keynote status bar", flush=True)


def set_appearance(udid: str, mode: str) -> None:
    run_cmd(["xcrun", "simctl", "ui", udid, "appearance", mode], timeout=15)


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
    """Crucial: restore SIGINT to SIG_DFL so simctl recordVideo handles SIGINT even under non-interactive CI."""
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    signal.signal(signal.SIGTERM, signal.SIG_DFL)


class SimRecorder:
    def __init__(self, udid: str, out_mp4: Path):
        self.udid = udid
        self.out_mp4 = out_mp4
        self.proc: Optional[subprocess.Popen] = None
        self.t0 = 0.0

    def start(self) -> None:
        import select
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
        # Wait up to 12s for simctl to emit "Recording started" so SIGINT handler is guaranteed active
        deadline = time.monotonic() + 12.0
        started_seen = False
        assert self.proc.stdout is not None
        fd = self.proc.stdout.fileno()
        while time.monotonic() < deadline:
            r, _, _ = select.select([fd], [], [], 0.25)
            if r:
                line = self.proc.stdout.readline()
                if not line:
                    break
                if "Recording started" in line:
                    started_seen = True
                    break
        self.t0 = time.monotonic()
        print(f"[REC START] {self.out_mp4.name} (pid={self.proc.pid}, ready={started_seen})", flush=True)

    def stop(self) -> int:
        if self.proc is None:
            return 0
        out = ""
        try:
            self.proc.send_signal(signal.SIGINT)
            out, _ = self.proc.communicate(timeout=20)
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
            print(f"[REC LOG]   out={out.strip()[:200]}", flush=True)
        return sz


def launch_app(udid: str, env_extra: dict[str, str]) -> None:
    run_cmd(["xcrun", "simctl", "terminate", udid, BUNDLE_ID], timeout=15)
    time.sleep(0.4)
    env = os.environ.copy()
    for k, v in env_extra.items():
        env[f"SIMCTL_CHILD_{k}"] = v
    run_cmd(
        ["xcrun", "simctl", "launch", "--terminate-running-process", udid, BUNDLE_ID],
        timeout=45,
        env=env,
    )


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

    # Probe recordVideo SIGINT finalization with forced UI appearance transition so H.264 encoder emits real frames
    probe_mp4 = promo_dir / "_probe.mp4"
    rec = SimRecorder(udid, probe_mp4)
    rec.start()
    time.sleep(0.8)
    set_appearance(udid, "dark")
    time.sleep(1.2)
    set_appearance(udid, "light")
    time.sleep(1.2)
    probe_sz = rec.stop()
    probe_mp4.unlink(missing_ok=True)
    if probe_sz < 10_000:
        print(f"[ERROR] Simulator recordVideo probe failed (bytes={probe_sz})!", file=sys.stderr)
        return 1
    print(f"[PROBE] PASS simctl recordVideo + SIGINT finalization ({probe_sz} bytes)", flush=True)

    # Clean install + grant permissions
    run_cmd(["xcrun", "simctl", "terminate", udid, BUNDLE_ID], timeout=15)
    run_cmd(["xcrun", "simctl", "uninstall", udid, BUNDLE_ID], timeout=30)
    run_cmd(["xcrun", "simctl", "install", udid, str(app_bundle)], timeout=120, check=True)
    run_cmd(["xcrun", "simctl", "privacy", udid, "grant", "all", BUNDLE_ID], timeout=30)

    app_data = subprocess.check_output(
        ["xcrun", "simctl", "get_app_container", udid, BUNDLE_ID, "data"], text=True
    ).strip()
    ready_marker = Path(app_data) / "tmp" / "fdb_sim_ready.txt"
    rec_start_marker = Path(app_data) / "tmp" / "fdb_sim_rec_start.txt"

    rec_offsets: dict[str, float] = {}

    # ── CLIP 02A: Animated Lottie Launch + Live Light <-> Dark ────────────────
    set_appearance(udid, "light")
    ready_marker.unlink(missing_ok=True)
    rec_start_marker.unlink(missing_ok=True)
    launch_app(udid, {"FDB_SIM_DEMO_SCREEN": "cold_launch_zh", "FDB_SIM_READY_TOKEN": "cold_02a"})
    ok, dt = wait_marker(ready_marker, "cold_02a", 15.0)
    print(f"[02A] cold_launch ready={ok} ({dt:.2f}s)", flush=True)
    time.sleep(0.5)
    rec = SimRecorder(udid, promo_dir / "ch02a_login_theme.mp4")
    rec.start()
    rec_offsets["ch02a_login_theme.mp4"] = 0.0
    time.sleep(3.5)
    set_appearance(udid, "dark")
    time.sleep(3.8)
    set_appearance(udid, "light")
    time.sleep(2.5)
    rec.stop()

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
    ok, dt = wait_marker(ready_marker, "login_warmup", 35.0)
    print(f"[LOGIN] warmup ready={ok} ({dt:.2f}s)", flush=True)
    # Second hydrate pass ensures 777000 + stickers + attachMenuBots are fully cached
    ready_marker.unlink(missing_ok=True)
    launch_app(udid, {"FDB_SIM_DEMO_SCREEN": "chat_list", "FDB_SIM_READY_TOKEN": "login_hydrate"})
    ok, dt = wait_marker(ready_marker, "login_hydrate", 18.0)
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
        # Start recorder right after launch so "Recording started" is guaranteed ready BEFORE choreography begins!
        rec = SimRecorder(udid, promo_dir / fname)
        rec.start()
        s_ok, s_dt = wait_marker(rec_start_marker, tok, 18.0)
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

    # Manifest summary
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
