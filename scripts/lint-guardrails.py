#!/usr/bin/env python3
"""Mechanical guardrail enforcer for the Charkle monorepo.

Replaces prose-only rules from AGENTS.md, windows/AGENTS.md, CONTRIBUTING.md,
DESIGN.md, ship skills, and .trellis/spec/** with fast, deterministic checks.

Usage:
    python3 scripts/lint-guardrails.py           # full repository audit
    python3 scripts/lint-guardrails.py --changed # scope purity scan to changed files
"""

from __future__ import annotations

import argparse
import filecmp
import json
import pathlib
import re
import subprocess
import sys
from typing import Iterable

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent

TEXT_SKIP_EXTS = {
    ".png", ".jpg", ".jpeg", ".gif", ".webp", ".icns", ".ico", ".svg",
    ".pdf", ".woff", ".woff2", ".ttf", ".otf", ".mp4", ".mov", ".zip",
    ".dmg", ".exe", ".dll", ".so", ".dylib", ".a", ".o", ".sqlite", ".db",
}

FORBIDDEN_TRACKED_PATTERNS = (
    re.compile(r"(^|/)GoogleOAuthClient\.json$", re.I),
    re.compile(r"(^|/)GoogleOAuthClient[^/]*\.plist$", re.I),
    re.compile(r"(^|/)\.env(?!\.(?:example|sample|template)$)(\..+)?$", re.I),
    re.compile(r"(^|/)\.dev\.vars(?!\.(?:example|sample|template)$)(\..+)?$", re.I),
    re.compile(r"^android/local\.properties$"),
    re.compile(r"\.(keystore|jks)$", re.I),
    re.compile(r"^Charkle[^/]*\.svg$"),
)

# Keep /Users/ case-sensitive so URL paths like pixiv.net/users/12345 do not false-positive
SECRET_OR_PATH_REGEX = re.compile(
    r"((?<![A-Za-z0-9._-])/Users/[A-Za-z][A-Za-z0-9._-]*/"
    r"|C:\\Users\\[A-Za-z][A-Za-z0-9._-]*\\"
    r"|BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY"
    r"|AIza[0-9A-Za-z_-]{35}"
    r"|sk-[A-Za-z0-9]{20,}"
    r"|ghp_[A-Za-z0-9]{36})"
)

ALLOWED_PATH_PLACEHOLDERS = (
    "<name>", "<user>", "example", "demo", "alice", "bob", "your-name",
)


def git_ls_files() -> list[str]:
    out = subprocess.check_output(
        ["git", "ls-files"], cwd=REPO_ROOT, text=True
    )
    return [line for line in out.splitlines() if line]


def git_changed_files() -> list[str]:
    out = subprocess.check_output(
        ["git", "status", "--porcelain"], cwd=REPO_ROOT, text=True
    )
    result: list[str] = []
    for line in out.splitlines():
        if not line:
            continue
        p = line[3:].strip().split(" -> ")[-1]
        if p and not p.startswith("Charkle") and (REPO_ROOT / p).is_file():
            result.append(p)
    return result


def iter_files(rel_roots: Iterable[str], suffix: str) -> Iterable[pathlib.Path]:
    for root in rel_roots:
        base = REPO_ROOT / root
        if not base.exists():
            continue
        for p in sorted(base.rglob(f"*{suffix}")):
            if p.is_file():
                yield p


def rel(p: pathlib.Path) -> str:
    return p.relative_to(REPO_ROOT).as_posix()


def check_repo_purity(changed_only: bool) -> list[str]:
    errors: list[str] = []
    tracked = git_ls_files()
    for p in tracked:
        for rx in FORBIDDEN_TRACKED_PATTERNS:
            if rx.search(p):
                errors.append(f"[purity] Forbidden tracked file: {p}")

    scan_paths = git_changed_files() if changed_only else tracked
    for p in scan_paths:
        fp = REPO_ROOT / p
        if not fp.is_file() or fp.suffix.lower() in TEXT_SKIP_EXTS:
            continue
        # Skip self (contains the secret regex definition itself)
        if p == "scripts/lint-guardrails.py":
            continue
        content = fp.read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(content.splitlines(), 1):
            m = SECRET_OR_PATH_REGEX.search(line)
            if not m:
                continue
            low = line.lower()
            if any(tok in low for tok in ALLOWED_PATH_PLACEHOLDERS):
                continue
            # Allow test fixture fake keys explicitly marked as fake/test/dummy
            if any(tok in p.lower() for tok in ("tests/", "__tests__", "_tests.rs")):
                if any(tok in low for tok in ("test", "fake", "dummy", "mock", "demo", "example")):
                    continue
            errors.append(f"[purity] Potential personal path or secret in {p}:{lineno}")
    return errors


def check_swift_core_and_logging() -> list[str]:
    errors: list[str] = []
    for fp in iter_files(["Sources/CharkleCore"], ".swift"):
        lines = fp.read_text(encoding="utf-8", errors="replace").splitlines()
        for i, line in enumerate(lines, 1):
            if re.match(r"^\s*import\s+SwiftUI\b", line):
                errors.append(f"[core-boundary] CharkleCore must not import SwiftUI: {rel(fp)}:{i}")
            if re.match(r"^\s*import\s+AppKit\b", line):
                prev_window = "\n".join(lines[max(0, i - 4): i - 1])
                if "#if canImport(AppKit)" not in prev_window and "#if os(macOS)" not in prev_window:
                    errors.append(f"[core-boundary] Unguarded import AppKit in CharkleCore: {rel(fp)}:{i}")

    print_rx = re.compile(r"(?<![A-Za-z0-9_.])print\s*\(")
    for fp in iter_files(["Sources/CharkleCore", "Sources/CharkleCanvas", "Sources/CharkleApp"], ".swift"):
        for i, line in enumerate(fp.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            stripped = line.lstrip()
            if stripped.startswith("//") or stripped.startswith("*"):
                continue
            if print_rx.search(line):
                errors.append(f"[logging] Bare print() forbidden in app/core/canvas (use os.Logger): {rel(fp)}:{i}")
    return errors


def check_macos_ui_and_event_invariants() -> list[str]:
    errors: list[str] = []
    bare_disclosure_rx = re.compile(r"(?<![A-Za-z0-9_])DisclosureGroup\s*[\(\{]")
    is_flipped_rx = re.compile(r"^\s*override\s+(?!nonisolated\b)var\s+isFlipped\b")
    skeuo_rx = re.compile(r"\bCharkleSkeuoButtonStyle\b")

    for fp in iter_files(["Sources"], ".swift"):
        text = fp.read_text(encoding="utf-8", errors="replace")
        rpath = rel(fp)
        for i, line in enumerate(text.splitlines(), 1):
            stripped = line.lstrip()
            if stripped.startswith("//"):
                continue
            if "intersection(.deviceIndependentFlagsMask).isEmpty" in line:
                errors.append(
                    f"[macos-keys] Never use modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty "
                    f"(mask [.command, .option, .control, .shift] instead): {rpath}:{i}"
                )
            if is_flipped_rx.search(line):
                errors.append(
                    f"[swift6-isflipped] Flipped NSView override must be `override nonisolated var isFlipped`: {rpath}:{i}"
                )

    for fp in iter_files(["Sources/CharkleApp", "Sources/CharkleCanvas"], ".swift"):
        text = fp.read_text(encoding="utf-8", errors="replace")
        rpath = rel(fp)
        for i, line in enumerate(text.splitlines(), 1):
            stripped = line.lstrip()
            if stripped.startswith("//"):
                continue
            if bare_disclosure_rx.search(line):
                errors.append(f"[macos-ui] Bare DisclosureGroup forbidden (use CharkleDisclosureGroup): {rpath}:{i}")
            if rpath != "Sources/CharkleApp/DesignSystem/CharkleMotion.swift" and skeuo_rx.search(line):
                errors.append(f"[macos-ui] Retired CharkleSkeuoButtonStyle referenced: {rpath}:{i}")

        if ".menuStyle(.borderlessButton)" in text:
            parts = text.split(".menuStyle(.borderlessButton)")
            for idx in range(1, len(parts)):
                window = parts[idx - 1][-240:] + parts[idx][:240]
                if ".menuIndicator(.hidden)" not in window or ".fixedSize()" not in window:
                    errors.append(
                        f"[macos-ui] .menuStyle(.borderlessButton) must pair with .menuIndicator(.hidden) and .fixedSize(): {rpath}"
                    )

    # Full-bleed overlays must ignore safe areas; titlebar-spanning overlays must host CharkleWindowDragArea
    overlays_safe_area = [
        "Sources/CharkleApp/Views/QuickLookOverlayView.swift",
        "Sources/CharkleApp/Views/Settings/SettingsOverlayView.swift",
        "Sources/CharkleApp/Views/JumpAnywhereView.swift",
        "Sources/CharkleApp/Views/OnboardingView.swift",
        "Sources/CharkleApp/Views/LibraryRecoveryView.swift",
    ]
    overlays_titlebar = [
        "Sources/CharkleApp/Views/QuickLookOverlayView.swift",
        "Sources/CharkleApp/Views/OnboardingView.swift",
        "Sources/CharkleApp/Views/LibraryRecoveryView.swift",
    ]
    for p in overlays_safe_area:
        fp = REPO_ROOT / p
        if fp.is_file() and ".ignoresSafeArea(" not in fp.read_text(encoding="utf-8", errors="replace"):
            errors.append(f"[macos-overlay] Full-bleed overlay missing .ignoresSafeArea: {p}")
    for p in overlays_titlebar:
        fp = REPO_ROOT / p
        if fp.is_file() and "CharkleWindowDragArea(" not in fp.read_text(encoding="utf-8", errors="replace"):
            errors.append(f"[macos-overlay] Titlebar-spanning overlay missing CharkleWindowDragArea(): {p}")

    # Violet hue ban in core theme token files
    forbidden_violet = ("#8B5CF6", "#7C3AED", "#A855F7", "#9333EA")
    for p in (
        "Sources/CharkleApp/DesignSystem/CharkleTheme.swift",
        "ios/CharkleMobile/DesignSystem/MobileTheme.swift",
        "web/packages/client/src/design-system/tokens.css",
    ):
        fp = REPO_ROOT / p
        if fp.is_file():
            low = fp.read_text(encoding="utf-8", errors="replace").upper()
            for hx in forbidden_violet:
                if hx in low:
                    errors.append(f"[design-tokens] Forbidden violet hex {hx} in {p}")
    return errors


def check_ios_pbxproj_registration() -> list[str]:
    errors: list[str] = []
    pbx = REPO_ROOT / "ios/CharkleMobile.xcodeproj/project.pbxproj"
    if not pbx.is_file():
        return errors
    pbx_text = pbx.read_text(encoding="utf-8", errors="replace")
    for fp in iter_files(["ios/CharkleMobile", "ios/CharkleShareExtension"], ".swift"):
        if fp.name not in pbx_text:
            errors.append(f"[ios-pbxproj] Swift file not registered in project.pbxproj: {rel(fp)}")
    return errors


def check_rust_and_windows_invariants() -> list[str]:
    errors: list[str] = []
    win_cargo = REPO_ROOT / "windows/Cargo.toml"
    if win_cargo.is_file():
        txt = win_cargo.read_text(encoding="utf-8", errors="replace")
        if "charkle-android-ffi" in txt:
            errors.append("[rust-workspace] windows/Cargo.toml must never include android/rust/charkle-android-ffi")

    core_cargo = REPO_ROOT / "windows/crates/charkle-core/Cargo.toml"
    if core_cargo.is_file():
        txt = core_cargo.read_text(encoding="utf-8", errors="replace")
        for forbidden_dep in ("windows-core", "charkle-platform-win", "tauri"):
            if re.search(rf"^\s*{re.escape(forbidden_dep)}\s*=", txt, re.M):
                errors.append(f"[rust-core] charkle-core must stay platform-agnostic (found {forbidden_dep})")
        if re.search(r"^\s*windows\s*=", txt, re.M):
            errors.append("[rust-core] charkle-core must not depend on Win32 `windows` crate")

    # Windows UI invariants
    for fp in iter_files(["windows/ui/src"], ".tsx"):
        rpath = rel(fp)
        if "__tests__" in rpath or ".test." in rpath:
            continue
        txt = fp.read_text(encoding="utf-8", errors="replace")
        if re.search(r"<select[\s>]", txt):
            errors.append(f"[windows-ui] Native <select> forbidden (use CustomSelect): {rpath}")
        if re.search(r"\btransition-all\b", txt):
            errors.append(f"[windows-ui] Tailwind transition-all forbidden: {rpath}")

    for fp in iter_files(["windows/ui/src"], ".css"):
        rpath = rel(fp)
        if re.search(r"transition\s*:\s*all\b", fp.read_text(encoding="utf-8", errors="replace")):
            errors.append(f"[windows-ui] CSS `transition: all` forbidden: {rpath}")

    asset_card = REPO_ROOT / "windows/ui/src/features/gallery/AssetCard.tsx"
    if asset_card.is_file() and "memo(" not in asset_card.read_text(encoding="utf-8", errors="replace"):
        errors.append("[windows-ui] AssetCard.tsx must stay wrapped in React.memo")

    return errors


def check_companion_parity() -> list[str]:
    errors: list[str] = []

    # 1. Figma plugin byte parity
    f1 = REPO_ROOT / "Resources/FigmaPlugin"
    f2 = REPO_ROOT / "web/figma-plugin"
    if f1.is_dir() and f2.is_dir():
        dc = filecmp.dircmp(f1, f2, ignore=[".DS_Store"])
        if dc.diff_files or dc.left_only or dc.right_only:
            errors.append(
                f"[figma-parity] Resources/FigmaPlugin and web/figma-plugin diverged: "
                f"diff={dc.diff_files} left_only={dc.left_only} right_only={dc.right_only}"
            )

    # 2. Browser extension 3-way parity + classic scripts check
    b1 = REPO_ROOT / "Resources/BrowserExtension"
    b2 = REPO_ROOT / "windows/src-tauri/resources/BrowserExtension"
    tauri_conf = REPO_ROOT / "windows/src-tauri/tauri.conf.json"

    def collect_ext(root: pathlib.Path) -> dict[str, bytes]:
        out: dict[str, bytes] = {}
        for p in sorted(root.rglob("*")):
            if not p.is_file() or p.name == ".DS_Store":
                continue
            relp = p.relative_to(root).as_posix()
            if relp.startswith("tests/"):
                continue
            out[relp] = p.read_bytes()
        return out

    if b1.is_dir() and b2.is_dir():
        m1 = collect_ext(b1)
        m2 = collect_ext(b2)
        if set(m1) != set(m2):
            errors.append(
                f"[extension-parity] File list mismatch between Resources/BrowserExtension and Windows mirror: "
                f"only_mac={sorted(set(m1) - set(m2))} only_win={sorted(set(m2) - set(m1))}"
            )
        for k in sorted(set(m1) & set(m2)):
            if m1[k] != m2[k]:
                errors.append(f"[extension-parity] Byte mismatch on {k}")

        if tauri_conf.is_file():
            conf = json.loads(tauri_conf.read_text(encoding="utf-8"))
            resources = conf.get("bundle", {}).get("resources", {})
            for k in sorted(m1):
                expected_key = f"resources/BrowserExtension/{k}"
                if expected_key not in resources:
                    errors.append(f"[extension-parity] Missing tauri.conf.json bundle.resources entry: {expected_key}")

        for classic in ("content.js", "page-bridge.js", "x-bridge-loader.js"):
            cp = b1 / classic
            if cp.is_file():
                txt = cp.read_text(encoding="utf-8", errors="replace")
                if re.search(r"^\s*(?:import|export)\s", txt, re.M):
                    errors.append(f"[extension-classic] Classic script {classic} must stay import/export-free")

    return errors


SPECIAL_KIND_RX = re.compile(r"""\bkind\s*:\s*['"]([a-z][a-z0-9_-]*)['"]""")
WEB_EXEMPTIONS = REPO_ROOT / "scripts/web-extension-source-exemptions.json"
NON_SOURCE_KINDS = {"web", "unknown", "unsupported"}


def check_web_extension_source_registry() -> list[str]:
    """Every special source recognized by the shared extension must either be recognized by the
    Web edition fork (`web/packages/extension`) or be listed as a deliberate exemption."""
    errors: list[str] = []
    shared = REPO_ROOT / "Resources/BrowserExtension/lib/url-detect.js"
    web = REPO_ROOT / "web/packages/extension/lib/url-detect.js"
    if not (shared.is_file() and web.is_file()):
        return ["[extension-web] Both shared and Web URL detectors are required"]
    shared_kinds = set(SPECIAL_KIND_RX.findall(shared.read_text(encoding="utf-8"))) - NON_SOURCE_KINDS
    web_kinds = set(SPECIAL_KIND_RX.findall(web.read_text(encoding="utf-8"))) - NON_SOURCE_KINDS
    exempt = set(json.loads(WEB_EXEMPTIONS.read_text(encoding="utf-8"))["not_supported_in_web_edition"]) \
        if WEB_EXEMPTIONS.is_file() else set()
    for kind in sorted(shared_kinds - web_kinds - exempt):
        errors.append(
            f"[extension-web] Special source '{kind}' exists in Resources/BrowserExtension but not in "
            f"web/packages/extension; implement it there or add it to scripts/{WEB_EXEMPTIONS.name}"
        )
    for kind in sorted(exempt & web_kinds):
        errors.append(f"[extension-web] '{kind}' is supported by the Web edition; remove its stale exemption")
    for kind in sorted(exempt - shared_kinds):
        errors.append(f"[extension-web] Exemption '{kind}' matches no shared special source; remove it")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description="Charkle mechanical guardrail linter")
    parser.add_argument("--changed", action="store_true", help="Scope purity scan to git-changed files")
    args = parser.parse_args()

    errors: list[str] = []
    errors.extend(check_repo_purity(changed_only=args.changed))
    errors.extend(check_swift_core_and_logging())
    errors.extend(check_macos_ui_and_event_invariants())
    errors.extend(check_ios_pbxproj_registration())
    errors.extend(check_rust_and_windows_invariants())
    errors.extend(check_companion_parity())
    errors.extend(check_web_extension_source_registry())

    if errors:
        print(f"GUARDRAIL AUDIT FAILED ({len(errors)} violation(s)):", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print("GUARDRAIL AUDIT PASSED (0 violations)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
