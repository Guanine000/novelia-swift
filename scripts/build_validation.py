#!/usr/bin/env python3
"""手动构建验证入口。两个目标仍编译并校验，仅产出主版未签名验证包，不能替代带对应源码的本地分发。"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("release", Path(__file__).with_name("build_local_release.py"))
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


def iphone():
    devices = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"]))
    for runtime, group in devices["devices"].items():
        if ".iOS-" in runtime:
            for device in group:
                if device["name"].startswith("iPhone"):
                    return device["udid"]
    raise RuntimeError("No available iPhone simulator for YueduCoreText tests")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="全新验证目录")
    parser.add_argument("--derived-data", type=Path, help="可复用的 Release 构建目录")
    parser.add_argument("--simulator", help="引擎测试使用的 iPhone 模拟器 UDID")
    parser.add_argument("--packages", type=Path, help="应用的离线 SwiftPM 检出目录")
    parser.add_argument("--engine-packages", type=Path, help="引擎的离线 SwiftPM 检出目录")
    args = parser.parse_args()
    out = args.output.resolve()
    # Runner 的临时目录可能在用户主目录内，Release 对象路径须独立于产物目录。
    default = release.cache.cache_directory(release.ROOT) / "validation-derived"
    derived = release.check_derived_data((args.derived_data or default).resolve())
    if out.is_relative_to(release.ROOT) and not out.is_relative_to(release.ROOT / "build"):
        parser.error("Use build/ or a directory outside the checkout")
    out.mkdir(parents=True, exist_ok=False)
    version, build = release.project_version((release.ROOT / "NoveliaIOS.xcodeproj/project.pbxproj").read_text())
    before = release.fingerprint(release.source_files())
    for script in ("check_architecture_boundaries.py", "test_local_release.py"):
        release.run(["python3", "-I", "scripts/" + script])
    # 引擎是独立 Swift 包，不能与应用共用 SwiftPM 工作区。
    engine_args = ["-clonedSourcePackagesDirPath", str(args.engine_packages.resolve())] if args.engine_packages else []
    release.run(["xcodebuild", "-scheme", "YueduCoreText-Package", "-destination",
                 f"platform=iOS Simulator,id={args.simulator or iphone()}", "-derivedDataPath", str(out / "Engine"),
                 *engine_args, "-disableAutomaticPackageResolution", "-parallel-testing-enabled", "NO", "test"],
                cwd=release.ROOT / "Vendor/YueduCoreText", log=out / "engine.log")
    with release.cache.file_lock(derived.parent / (derived.name + ".lock")):
        ipas = release.build_unsigned_ipas(out, derived, version, build, before,
                                          packages=args.packages.resolve() if args.packages else None,
                                          main_test=True)
    for ipa in ipas:
        print(hashlib.sha256(ipa.read_bytes()).hexdigest(), ipa.name)


if __name__ == "__main__":
    main()
