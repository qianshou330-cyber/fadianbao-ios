#!/usr/bin/env python3
"""
Rewrite and re-sign build-system/fake-codesigning/profiles/*.mobileprovision
for the FaDianBao bundle ID (com.fadianbao.im) on macOS CI runners using
the bundled self-signed fake certificate (SelfSigned.p12).

This allows Bazel/rules_apple to build an unsigned/self-signed release_arm64
.ipa with CFBundleIdentifier=com.fadianbao.im cleanly without Apple Developer
Portal credentials, while keeping optional real Apple distribution signing
slots available in release-ios.yml.
"""

import argparse
import os
import subprocess
import sys
import tempfile

# Allow importing GenerateProfiles helpers from build-system/Make
REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(REPO_ROOT, "build-system", "Make"))

from BuildEnvironment import run_executable_with_output  # noqa: E402
from GenerateProfiles import (  # noqa: E402
    cleanup_temp_keychain,
    get_certificate_base64_from_p12,
    get_signing_identity_from_p12,
    setup_temp_keychain,
)


import re

def rewrite_profile(
    src_path: str,
    dst_path: str,
    old_bundle_id: str,
    new_bundle_id: str,
    certificate_b64: str,
    signing_identity: str,
    keychain_name: str,
) -> None:
    parsed_plist = run_executable_with_output(
        "security", arguments=["cms", "-D", "-i", src_path], check_result=True
    )
    updated_plist = parsed_plist.replace(old_bundle_id, new_bundle_id)
    updated_plist = updated_plist.replace("<string>Telegraph</string>", "<string>FaDianBao</string>")
    # Extend ExpirationDate well into the future (within SelfSigned.p12 validity until 2030-10-29)
    updated_plist = re.sub(
        r"(<key>ExpirationDate</key>\s*<date>)[^<]+(</date>)",
        r"\g<1>2030-10-28T00:00:00Z\g<2>",
        updated_plist,
    )

    fd, tmp_plist = tempfile.mkstemp(suffix=".plist")
    os.close(fd)
    try:
        with open(tmp_plist, "w", encoding="utf-8") as f:
            f.write(updated_plist)

        while True:
            check = run_executable_with_output(
                "plutil",
                arguments=["-extract", "DeveloperCertificates.0", "raw", tmp_plist],
                check_result=False,
            )
            if check is None or "Could not" in str(check) or "No value" in str(check):
                break
            run_executable_with_output(
                "plutil",
                arguments=["-remove", "DeveloperCertificates.0", tmp_plist],
                check_result=False,
            )

        run_executable_with_output(
            "plutil",
            arguments=["-insert", "DeveloperCertificates.0", "-data", certificate_b64, tmp_plist],
            check_result=True,
        )
        run_executable_with_output(
            "plutil",
            arguments=["-remove", "DER-Encoded-Profile", tmp_plist],
            check_result=False,
        )
        run_executable_with_output(
            "security",
            arguments=[
                "cms",
                "-S",
                "-k",
                keychain_name,
                "-N",
                signing_identity,
                "-i",
                tmp_plist,
                "-o",
                dst_path,
            ],
            check_result=True,
        )
    finally:
        if os.path.exists(tmp_plist):
            os.unlink(tmp_plist)


def main() -> int:
    parser = argparse.ArgumentParser(description="Rewrite fake provisioning profiles for FaDianBao bundle ID")
    parser.add_argument("--bundle-id", default="com.fadianbao.im")
    parser.add_argument("--old-bundle-id", default="ph.telegra.Telegraph")
    parser.add_argument(
        "--profiles-dir",
        default=os.path.join(REPO_ROOT, "build-system", "fake-codesigning", "profiles"),
    )
    parser.add_argument(
        "--certs-dir",
        default=os.path.join(REPO_ROOT, "build-system", "fake-codesigning", "certs"),
    )
    args = parser.parse_args()

    p12_path = os.path.join(args.certs_dir, "SelfSigned.p12")
    if not os.path.isfile(p12_path):
        print(f"ERROR: missing {p12_path}", file=sys.stderr)
        return 1

    cert_b64 = get_certificate_base64_from_p12(p12_path, "")
    signing_identity = get_signing_identity_from_p12(p12_path, "")
    if not signing_identity:
        print("ERROR: failed to read signing identity from SelfSigned.p12", file=sys.stderr)
        return 1

    print(f"[gen_fdb_fake_profiles] Re-signing profiles for {args.bundle_id} with {signing_identity}")
    keychain_name = setup_temp_keychain(p12_path, "")
    try:
        count = 0
        for name in sorted(os.listdir(args.profiles_dir)):
            if not name.endswith(".mobileprovision"):
                continue
            path = os.path.join(args.profiles_dir, name)
            rewrite_profile(
                src_path=path,
                dst_path=path,
                old_bundle_id=args.old_bundle_id,
                new_bundle_id=args.bundle_id,
                certificate_b64=cert_b64,
                signing_identity=signing_identity,
                keychain_name=keychain_name,
            )
            count += 1
            print(f"  -> updated {name}")
        print(f"[gen_fdb_fake_profiles] Done ({count} profiles)")
    finally:
        cleanup_temp_keychain(keychain_name)

    return 0


if __name__ == "__main__":
    sys.exit(main())
