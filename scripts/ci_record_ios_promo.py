#!/usr/bin/env python3
"""
Checkpointed, Pipe-Free, POSIX-Spawn-Safe 60fps iOS Simulator Promo Recorder for FaDianBao v4.0.30.

Phases (each isolated with its own timeout & GitHub Artifact checkpoint so even a WebKit/Metal VM freeze
on the final optional MiniApp video step can NEVER lose the core 10 chapters):
  --phase setup         : Boot Simulator, zh-Hans-CN + 09:41 bar, install app, ch02a, off-camera login
  --phase batch1        : ch02b, ch03, ch04
  --phase batch_safe    : ch08, ch09, ch10, ch07a_stories_ribbon, ch07b_stories_grid
  --phase ch05          : ch05_voice_saved
  --phase ch06          : ch06_group_polls
  --phase ch07_shots    : Capture safe PNG burst of promo_ch07 (Stories + Half-Sheet MiniApp, zero recordVideo GPU collision)
  --phase ch07_video    : Optional 60fps recordVideo of promo_ch07 + final manifest + shutdown
"""

from __future__ import annotations

import argparse
import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Optional

BUNDLE_ID = "com.fadianbao.im"


def find_simctl() -> str:
    return subprocess.check_output(["xcrun", "--find", "simctl"], text=True, timeout=20).strip()


def run_cmd(cmd: list[str], *, timeout: int = 120, env: Optional[dict] = None) -> int:
    t0 = time.monotonic()
    try:
        r = subprocess.run(cmd, stdin=subprocess.DEVNULL, timeout=timeout, env=env)
        return r.returncode
    except subprocess.TimeoutExpired:
        print(f"[WARN] Timed out after {timeout}s ({time.monotonic()-t0:.1f}s): {' '.join(cmd)}", flush=True)
        return 124


def pick_simulator_udid(simctl: str) -> str:
    raw = subprocess.check_output([simctl, "list", "devices", "available", "-j"], text=True, timeout=30)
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


def set_appearance(simctl: str, udid: str, mode: str) -> None:
    run_cmd([simctl, "ui", udid, "appearance", mode], timeout=20)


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


class SimRecorder:
    def __init__(self, simctl: str, udid: str, out_mp4: Path):
        self.simctl = simctl
        self.udid = udid
        self.out_mp4 = out_mp4
        self.proc: Optional[subprocess.Popen] = None
        self.t0 = 0.0

    def start(self, settle_sec: float = 2.0) -> None:
        self.out_mp4.unlink(missing_ok=True)
        cmd = [
            "/bin/sh", "-c",
            'trap - INT TERM; exec "$@"', "_",
            self.simctl, "io", self.udid, "recordVideo", "--codec=h264", "--force", str(self.out_mp4),
        ]
        self.proc = subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=None,
            stderr=None,
            start_new_session=True,
        )
        time.sleep(settle_sec)
        self.t0 = time.monotonic()
        print(f"[REC START] {self.out_mp4.name} (pid={self.proc.pid}, alive={self.proc.poll() is None})", flush=True)

    def stop(self) -> int:
        if self.proc is None:
            return 0
        if self.proc.poll() is None:
            pgid = self.proc.pid
            try:
                os.killpg(pgid, signal.SIGINT)
                self.proc.wait(timeout=20)
            except subprocess.TimeoutExpired:
                print(f"[WARN] SIGINT timed out for {self.out_mp4.name}; SIGTERM pgid {pgid}...", flush=True)
                try:
                    os.killpg(pgid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    self.proc.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(pgid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    self.proc.wait(timeout=5)
            except ProcessLookupError:
                pass
        elapsed = time.monotonic() - self.t0
        sz = self.out_mp4.stat().st_size if self.out_mp4.is_file() else 0
        has_ftyp = (b"ftyp" in self.out_mp4.read_bytes()[:32]) if sz >= 32 else False
        print(f"[REC DONE]  {self.out_mp4.name} wall={elapsed:.1f}s bytes={sz} ftyp={has_ftyp}", flush=True)
        return sz


def launch_app(simctl: str, udid: str, env_extra: dict[str, str]) -> int:
    run_cmd([simctl, "terminate", udid, BUNDLE_ID], timeout=15)
    time.sleep(0.35)
    env = os.environ.copy()
    for k, v in env_extra.items():
        env[f"SIMCTL_CHILD_{k}"] = v
    rc = run_cmd([simctl, "launch", "--terminate-running-process", udid, BUNDLE_ID], timeout=60, env=env)
    if rc != 0:
        print(f"[LAUNCH WARN] rc={rc}", flush=True)
    return rc


def state_path(promo_dir: Path) -> Path:
    return promo_dir / "_sim_state.json"


def load_state(promo_dir: Path) -> dict:
    return json.loads(state_path(promo_dir).read_text(encoding="utf-8"))


def save_state(promo_dir: Path, st: dict) -> None:
    state_path(promo_dir).write_text(json.dumps(st, indent=2), encoding="utf-8")


def write_manifest(promo_dir: Path, st: dict) -> list[dict]:
    items = []
    for p in sorted(promo_dir.glob("ch*.mp4")):
        sz = p.stat().st_size
        has_ftyp = (b"ftyp" in p.read_bytes()[:32]) if sz >= 32 else False
        items.append({
            "file": p.name,
            "bytes": sz,
            "has_ftyp": has_ftyp,
            "choreo_start_sec": st["rec_offsets"].get(p.name, 0.0),
        })
    (promo_dir / "promo_manifest.json").write_text(
        json.dumps({"platform": "ios", "version": "4.0.30", "clips": items}, indent=2),
        encoding="utf-8",
    )
    return items


def record_clip(promo_dir: Path, st: dict, fname: str, screen_key: str, max_dur: float, flip_dark_at: float = 0.0, flip_light_after: float = 0.0, wait_rec_start: bool = True) -> int:
    simctl, udid, app_data = st["simctl"], st["udid"], st["app_data"]
    ready_marker = Path(app_data) / "tmp" / "fdb_sim_ready.txt"
    rec_start_marker = Path(app_data) / "tmp" / "fdb_sim_rec_start.txt"

    set_appearance(simctl, udid, "light")
    ready_marker.unlink(missing_ok=True)
    rec_start_marker.unlink(missing_ok=True)
    tok = f"{screen_key}_rec"
    launch_app(simctl, udid, {"FDB_SIM_DEMO_SCREEN": screen_key, "FDB_SIM_READY_TOKEN": tok, "FDB_SIM_CHAT_PEER": "test02"})
    rec = SimRecorder(simctl, udid, promo_dir / fname)
    rec.start(settle_sec=2.0)

    if wait_rec_start:
        s_ok, s_dt = wait_marker(rec_start_marker, tok, 20.0)
        st["rec_offsets"][fname] = round(max(0.0, time.monotonic() - rec.t0 + 2.0), 2)
        print(f"[CH] {fname}: rec_start={s_ok} ({s_dt:.2f}s, offset={st['rec_offsets'][fname]}s)", flush=True)
    else:
        s_ok, s_dt = wait_marker(ready_marker, tok, 18.0)
        st["rec_offsets"][fname] = round(max(0.0, time.monotonic() - rec.t0 + 1.0), 2)
        print(f"[CH] {fname}: ready_start={s_ok} ({s_dt:.2f}s, offset={st['rec_offsets'][fname]}s)", flush=True)

    t_choreo = time.monotonic()
    flipped_dark = False
    flipped_light = False
    while time.monotonic() - t_choreo < max_dur:
        el = time.monotonic() - t_choreo
        if flip_dark_at > 0 and not flipped_dark and el >= flip_dark_at:
            set_appearance(simctl, udid, "dark")
            flipped_dark = True
        if flip_dark_at > 0 and flip_light_after > 0 and flipped_dark and not flipped_light and el >= (flip_dark_at + flip_light_after):
            set_appearance(simctl, udid, "light")
            flipped_light = True
        if wait_rec_start and ready_marker.is_file():
            try:
                if ready_marker.read_text(encoding="utf-8").strip() == tok:
                    break
            except OSError:
                pass
        time.sleep(0.15)
    time.sleep(0.5)
    sz = rec.stop()
    set_appearance(simctl, udid, "light")
    save_state(promo_dir, st)
    write_manifest(promo_dir, st)
    return sz


def phase_setup(promo_dir: Path) -> int:
    simctl = find_simctl()
    app_bundle = Path(os.environ["FDB_SIM_APP_BUNDLE"])
    test_user = os.environ.get("FDB_CI_TEST_USER", "").strip()
    test_pass = os.environ.get("FDB_CI_TEST_PASS", "").strip()
    promo_dir.mkdir(parents=True, exist_ok=True)
    assert app_bundle.is_dir(), f"Missing app bundle: {app_bundle}"

    udid = pick_simulator_udid(simctl)
    t0 = time.monotonic()
    print(f"[SIM] Using simctl={simctl}", flush=True)
    rc_boot = run_cmd([simctl, "boot", udid], timeout=90)
    print(f"[SIM] boot rc={rc_boot} ({time.monotonic()-t0:.1f}s)", flush=True)
    rc_bs = run_cmd([simctl, "bootstatus", udid, "-b"], timeout=360)
    print(f"[SIM] bootstatus rc={rc_bs} ({time.monotonic()-t0:.1f}s)", flush=True)
    if rc_bs != 0:
        run_cmd([simctl, "shutdown", udid], timeout=30)
        run_cmd([simctl, "erase", udid], timeout=90)
        run_cmd([simctl, "boot", udid], timeout=90)
        rc_bs = run_cmd([simctl, "bootstatus", udid, "-b"], timeout=360)

    for cmd in (
        [simctl, "spawn", udid, "defaults", "write", "Apple Global Domain", "AppleLanguages", "-array", "zh-Hans-CN"],
        [simctl, "spawn", udid, "defaults", "write", "Apple Global Domain", "AppleLocale", "-string", "zh_CN"],
        [simctl, "spawn", udid, "defaults", "write", "com.apple.Preferences", "DidShowContinuousPathIntroduction", "-bool", "true"],
        [simctl, "spawn", udid, "defaults", "write", "com.apple.Preferences", "KeyboardDidShowContinuousPathIntroduction", "-bool", "true"],
        [simctl, "spawn", udid, "defaults", "write", "com.apple.keyboard.preferences", "DidShowContinuousPathIntroduction", "-bool", "true"],
        [
            simctl, "status_bar", udid, "override",
            "--time", "09:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
            "--cellularMode", "active", "--cellularBars", "4", "--batteryState", "charged", "--batteryLevel", "100",
        ],
    ):
        run_cmd(cmd, timeout=90)

    run_cmd([simctl, "terminate", udid, BUNDLE_ID], timeout=15)
    run_cmd([simctl, "uninstall", udid, BUNDLE_ID], timeout=45)
    rc_inst = run_cmd([simctl, "install", udid, str(app_bundle)], timeout=180)
    print(f"[SIM] install rc={rc_inst}", flush=True)
    if rc_inst != 0:
        return 1
    run_cmd([simctl, "privacy", udid, "grant", "all", BUNDLE_ID], timeout=45)

    app_data = subprocess.check_output([simctl, "get_app_container", udid, BUNDLE_ID, "data"], text=True, timeout=20).strip()
    ready_marker = Path(app_data) / "tmp" / "fdb_sim_ready.txt"

    # Warmup launch
    set_appearance(simctl, udid, "light")
    ready_marker.unlink(missing_ok=True)
    launch_app(simctl, udid, {"FDB_SIM_DEMO_SCREEN": "cold_launch_zh", "FDB_SIM_READY_TOKEN": "warmup_0"})
    wait_marker(ready_marker, "warmup_0", 25.0)

    # CLIP 02A
    set_appearance(simctl, udid, "light")
    ready_marker.unlink(missing_ok=True)
    launch_app(simctl, udid, {"FDB_SIM_DEMO_SCREEN": "cold_launch_zh", "FDB_SIM_READY_TOKEN": "cold_02a"})
    ok, dt = wait_marker(ready_marker, "cold_02a", 20.0)
    print(f"[02A] cold_launch ready={ok} ({dt:.2f}s)", flush=True)
    if not ok:
        return 1
    time.sleep(0.5)
    rec = SimRecorder(simctl, udid, promo_dir / "ch02a_login_theme.mp4")
    rec.start(settle_sec=2.0)
    time.sleep(3.5)
    set_appearance(simctl, udid, "dark")
    time.sleep(3.8)
    set_appearance(simctl, udid, "light")
    time.sleep(2.5)
    sz_02a = rec.stop()
    if sz_02a < 50_000:
        return 1

    # OFF-CAMERA LOGIN
    set_appearance(simctl, udid, "light")
    ready_marker.unlink(missing_ok=True)
    launch_app(simctl, udid, {
        "FDB_SIM_DEMO_SCREEN": "chat_list",
        "FDB_SIM_READY_TOKEN": "login_warmup",
        "FDB_SIM_USER": test_user,
        "FDB_SIM_PASS": test_pass,
    })
    ok, dt = wait_marker(ready_marker, "login_warmup", 40.0)
    print(f"[LOGIN] warmup ready={ok} ({dt:.2f}s)", flush=True)
    ready_marker.unlink(missing_ok=True)
    launch_app(simctl, udid, {"FDB_SIM_DEMO_SCREEN": "chat_list", "FDB_SIM_READY_TOKEN": "login_hydrate"})
    ok, dt = wait_marker(ready_marker, "login_hydrate", 20.0)
    print(f"[LOGIN] hydrate ready={ok} ({dt:.2f}s)", flush=True)

    st = {
        "simctl": simctl,
        "udid": udid,
        "app_data": app_data,
        "rec_offsets": {"ch02a_login_theme.mp4": 0.0},
    }
    save_state(promo_dir, st)
    write_manifest(promo_dir, st)
    print(f"[SETUP DONE] total={time.monotonic()-t0:.1f}s", flush=True)
    return 0


def phase_ch07_shots(promo_dir: Path) -> int:
    """Capture crisp real iOS Simulator PNG frames of Stories + Half-Sheet MiniApp WITHOUT running recordVideo."""
    st = load_state(promo_dir)
    simctl, udid, app_data = st["simctl"], st["udid"], st["app_data"]
    ready_marker = Path(app_data) / "tmp" / "fdb_sim_ready.txt"
    rec_start_marker = Path(app_data) / "tmp" / "fdb_sim_rec_start.txt"

    set_appearance(simctl, udid, "light")
    ready_marker.unlink(missing_ok=True)
    rec_start_marker.unlink(missing_ok=True)
    tok = "promo_ch07_shots"
    launch_app(simctl, udid, {"FDB_SIM_DEMO_SCREEN": "promo_ch07", "FDB_SIM_READY_TOKEN": tok, "FDB_SIM_CHAT_PEER": "test02"})
    wait_marker(rec_start_marker, tok, 18.0)
    # Snap 8 frames across the 16.5s choreography (Stories ribbon -> My Grid -> Half-Sheet MiniApp!)
    for idx, dt in enumerate((1.5, 2.0, 2.0, 3.0, 2.5, 2.0, 2.0, 2.0), start=1):
        time.sleep(dt)
        out_png = promo_dir / f"ch07_miniapp_{idx:02d}.png"
        rc = run_cmd([simctl, "io", udid, "screenshot", "--type=png", str(out_png)], timeout=30)
        sz = out_png.stat().st_size if out_png.is_file() else 0
        print(f"[SHOT] {out_png.name} rc={rc} bytes={sz}", flush=True)
    run_cmd([simctl, "terminate", udid, BUNDLE_ID], timeout=15)
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--phase", choices=["setup", "batch1", "batch_safe", "ch05", "ch06", "ch07_shots", "ch07_video"], required=True)
    args = ap.parse_args()
    promo_dir = Path(os.environ["FDB_PROMO_DIR"])

    if args.phase == "setup":
        return phase_setup(promo_dir)

    st = load_state(promo_dir)
    if args.phase == "batch1":
        record_clip(promo_dir, st, "ch02b_chatlist_theme.mp4", "promo_ch02_chatlist_theme", 15.0, 2.8, 4.2)
        record_clip(promo_dir, st, "ch03_chatlist_search.mp4", "promo_ch03", 20.0)
        record_clip(promo_dir, st, "ch04_chat_stickers.mp4", "promo_ch04", 22.0)
    elif args.phase == "batch_safe":
        record_clip(promo_dir, st, "ch08_qr_card.mp4", "promo_ch08", 19.0, 6.2, 4.2)
        record_clip(promo_dir, st, "ch09_privacy_security.mp4", "promo_ch09", 21.0)
        record_clip(promo_dir, st, "ch10_theme_update.mp4", "promo_ch10", 20.0, 2.4, 3.0)
        record_clip(promo_dir, st, "ch07a_stories_ribbon.mp4", "stories_ribbon", 7.0, 2.5, 2.5, wait_rec_start=False)
        record_clip(promo_dir, st, "ch07b_stories_grid.mp4", "stories_my_grid", 7.0, 2.5, 2.5, wait_rec_start=False)
    elif args.phase == "ch05":
        record_clip(promo_dir, st, "ch05_voice_saved.mp4", "promo_ch05", 20.0)
    elif args.phase == "ch06":
        record_clip(promo_dir, st, "ch06_group_polls.mp4", "promo_ch06", 20.0)
    elif args.phase == "ch07_shots":
        return phase_ch07_shots(promo_dir)
    elif args.phase == "ch07_video":
        record_clip(promo_dir, st, "ch07_stories_miniapp.mp4", "promo_ch07", 21.0)
        items = write_manifest(promo_dir, st)
        print("\n=== iOS PROMO RAW CAPTURE SUMMARY ===", flush=True)
        for it in items:
            print(" ", it, flush=True)
        run_cmd([st["simctl"], "shutdown", st["udid"]], timeout=30)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
