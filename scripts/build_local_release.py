#!/usr/bin/env python3
"""构建本地未签名的 iPhoneOS 分发包，并附上对应源码与许可声明。

不修改版本号，不提交、推送或发布；请先更新项目版本。
输出目录已存在时拒绝执行，确保已交付的构建保持不变。
"""
import argparse
from typing import NamedTuple
import importlib.util
import sys
import time
import base64
import hashlib
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tarfile
import tempfile
import urllib.request
import zipfile

sys.dont_write_bytecode = True

ROOT = Path(__file__).resolve().parents[1]
PIN_FILE = Path("NoveliaIOS.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
NOTICES = Path("iOSApp/Resources/ThirdPartyLicenses")
PREFERRED_SOURCES = Path("scripts/vendor-npm-sources")

_cache_spec = importlib.util.spec_from_file_location("local_build_cache", ROOT / "scripts/local_build_cache.py")
cache = importlib.util.module_from_spec(_cache_spec)
_cache_spec.loader.exec_module(cache)
TIMINGS = []


def verify_preferred_sources(directory, packages):
    """核对补充生成型 npm 发行包的上游源码归档是否完全一致。"""
    locked = {(name, version) for name, version, _ in packages}
    entries = json.loads((directory / "INDEX.json").read_text())
    expected = {("@juggle/resize-observer", "3.4.0"), ("approx-string-match", "1.1.0")}
    if {(entry["name"], entry["version"]) for entry in entries} != expected or not expected <= locked:
        raise RuntimeError("Preferred-source manifest must match the reviewed npm versions")
    for entry in entries:
        archive = directory / entry["file"]
        if archive.parent != directory or hashlib.sha256(archive.read_bytes()).hexdigest() != entry["sha256"]:
            raise RuntimeError(f"Preferred-source archive mismatch: {entry['name']}")
        with tarfile.open(archive) as source:
            members = {member.name.split("/", 1)[-1]: member for member in source if member.isfile()}
            for required in entry["required"]:
                if required not in members:
                    raise RuntimeError(f"Missing preferred source: {entry['name']} {required}")
            metadata = json.load(source.extractfile(members["package.json"]))
            if (metadata["name"], metadata["version"]) != (entry["name"], entry["sourcePackageVersion"]):
                raise RuntimeError(f"Preferred-source package version mismatch: {entry['name']}")
    return entries


def public_source_note(version, build, ipa_name, source_name, dependencies_name, legacy_ipa_name=None, release_tag=None):
    """指定公开版本的源码获取说明，可与其 IPA 一同分享。"""
    tag = release_tag or f"v{version}"
    if not re.fullmatch(r"v" + re.escape(version) + r"(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?", tag):
        raise ValueError("Public release tag must match the App version")
    listed = ipa_name if not legacy_ipa_name else f"{ipa_name}\n{legacy_ipa_name}"
    variant = ""
    if legacy_ipa_name:
        variant = (
            "文件名含 ios15 的安装包面向 iOS 15，分页只使用 Readium，不包含 YueduCoreText。\n"
            "主安装包支持 iOS 15，iOS 17 起可使用原生分页。修改后的 YueduCoreText 源码位于项目源码包的 Vendor/YueduCoreText。两个安装包均链接 libmobi，支持 AZW3／MOBI 导入。\n\n"
        )
    return (
        f"Novelia {version}（构建 {build}）源码与许可说明\n\n"
        f"对应安装包：\n{listed}\n\n"
        f"{variant}"
        "本安装包的对应项目源码、第三方依赖源码及许可材料，可从以下公开发行页面免费取得：\n"
        f"https://github.com/Guanine000/novelia-swift/releases/tag/{tag}\n\n"
        "请在该页面的 Assets（附件）中下载：\n"
        f"- {source_name}\n- {dependencies_name}\n\n"
        "本应用代码采用 GPL-3.0-only；第三方组件适用各自的许可证。\n"
        "IPA 未签名，安装前需自行签名。\n"
        "通过网盘分享时，请把本说明与上述安装包放在同一目录，并在分享说明中提示源码地址见本文件。\n"
        "本说明仅对应上述安装包；分发其他版本或构建时，请使用其配套说明。\n"
    )


def run(command, *, cwd=ROOT, log=None):
    started = time.monotonic()
    if log:
        print(f"RUN {log.name}", flush=True)
        with log.open("w") as stream:
            result = subprocess.run(command, cwd=cwd, stdout=stream, stderr=subprocess.STDOUT)
        if result.returncode:
            raise RuntimeError(f"Check/build failed; see {log.name}")
    else:
        subprocess.run(command, cwd=cwd, check=True)
    if log:
        reused = "Validation cache: HIT; exact source, environment and command matched" in log.read_text(errors="replace")
        TIMINGS.append({"stage": log.name, "seconds": round(time.monotonic() - started, 3), "reused": reused})
        print(f"DONE {log.name}: {TIMINGS[-1]['seconds']}s", flush=True)


NPM_REGISTRY = "https://registry.npmjs.org"
READIUM_SCRIPTS_LOCK = "Sources/Navigator/EPUB/Scripts/pnpm-lock.yaml"
MODIFIED_DATE = re.compile(r'static let modifiedDate = "(\d{4}-\d{2}-\d{2})"')


def modified_date(settings_source: str) -> str:
    """App 许可页面显示的 GPL 修改日期。"""
    match = MODIFIED_DATE.search(settings_source)
    if not match:
        raise RuntimeError("AboutAndDiagnosticsView.swift has no modifiedDate")
    return match.group(1)


def npm_packages(lockfile: str) -> list[tuple[str, str, str]]:
    """pnpm v6 锁文件中每个非开发依赖包的 (名称, 版本, 完整性校验值)。"""
    packages = lockfile[lockfile.index("\npackages:"):]
    result = []
    for entry in re.split(r"\n  (?=/)", packages)[1:]:
        if not re.search(r"\n    dev: false", entry):
            continue
        name, version = re.match(r"/(.+)@([^@:]+):", entry.strip()).groups()
        integrity = re.search(r"integrity: (sha512-[A-Za-z0-9+/=]+)", entry).group(1)
        result.append((name, version, integrity))
    return result


def matches_integrity(data: bytes, integrity: str) -> bool:
    algorithm, expected = integrity.split("-", 1)
    return algorithm == "sha512" and base64.b64encode(hashlib.sha512(data).digest()).decode() == expected


def npm_tarball(name: str, version: str, integrity: str, cache: Path) -> Path:
    """已发布的 npm 压缩包：只下载一次，且仅在与锁文件一致时接受。"""
    cache.mkdir(parents=True, exist_ok=True)
    path = cache / (hashlib.sha256(integrity.encode()).hexdigest()[:24] + ".tgz")
    if path.exists() and matches_integrity(path.read_bytes(), integrity):
        return path
    url = f"{NPM_REGISTRY}/{name}/-/{name.rsplit('/', 1)[-1]}-{version}.tgz"
    with urllib.request.urlopen(url, timeout=60) as response:
        data = response.read()
    if not matches_integrity(data, integrity):
        raise RuntimeError(f"npm tarball does not match the lockfile integrity: {name}@{version}")
    path.write_bytes(data)
    return path


def git(*args, cwd=ROOT):
    return subprocess.check_output(["git", *args], cwd=cwd).decode().strip()


def source_files():
    names = subprocess.check_output(["git", "ls-files", "-co", "--exclude-standard", "-z"], cwd=ROOT).decode().split("\0")
    result = []
    for name in sorted(set(filter(None, names))):
        file = ROOT / name
        if file.is_symlink() or Path(name) in cache.ECH_LINKS:
            cache.source_hash(ROOT, name)
        elif not file.is_file():
            continue  # 已暂存或未暂存的删除文件不随包分发
        if file.name.startswith(".env") or file.suffix in {".p12", ".p8", ".mobileprovision"}:
            raise RuntimeError(f"Credential-like source file requires review: {name}")
        result.append((name, file))
    return result


def verify_engine_source(archive):
    """逐文件核对引擎源码、测试、构建清单和上游声明，防止被忽略规则漏掉。"""
    engine = ROOT / "Vendor/YueduCoreText"
    files = [engine / name for name in ("Package.swift", "Package.resolved", "README.md", "LICENSE", "NOTICE", "ENGINE-NOTICE.md")]
    for folder in ("Sources", "Tests"):
        sources = list((engine / folder).rglob("*.swift"))
        if not sources:
            raise RuntimeError(f"Missing engine {folder}")
        files.extend(sources)
    for file in files:
        name = "novelia/" + file.relative_to(ROOT).as_posix()
        if archive.extractfile(name).read() != file.read_bytes():
            raise RuntimeError(f"Engine source differs: {name}")


def fingerprint(files):
    return {name: cache.source_hash(ROOT, name) for name, file in files}


def project_version(text):
    versions = re.findall(r"MARKETING_VERSION = ([^;]+);", text)
    builds = re.findall(r"CURRENT_PROJECT_VERSION = ([^;]+);", text)
    # 主目标与 iOS 15 目标各有 Debug/Release，共 4 处；测试夹具仍使用 2 处。
    if len(versions) not in (2, 4) or len(set(versions)) != 1 or len(builds) != len(versions) or len(set(builds)) != 1:
        raise RuntimeError("Debug/Release versions or build numbers differ")
    if not re.fullmatch(r"\d+\.\d+\.\d+", versions[0]) or not re.fullmatch(r"[1-9]\d*", builds[0]):
        raise RuntimeError("Invalid project version/build number")
    return versions[0], builds[0]


def check_derived_data(path):
    # 未剥离符号的 Release 二进制会记录 DerivedData 下的目标文件路径（调试映射），
    # 因此 DerivedData 放在用户主目录下会导致 IPA 隐私检查失败。
    if re.match(r"/(?:Users|home)/[^/]+/", str(path) + "/"):
        raise RuntimeError("Derived data must be outside home folders (Release binary records its object-file paths)")
    return path


def validate_kindle_types(info):
    # 导入类型让系统识别扩展名，文档角色让“打开方式”能找到应用，两项缺一不可。
    viewers = {uti for item in info.get("CFBundleDocumentTypes", []) if item.get("CFBundleTypeRole") == "Viewer"
               for uti in item.get("LSItemContentTypes", [])}
    imported = {item["UTTypeIdentifier"]: item["UTTypeTagSpecification"]
                for item in info.get("UTImportedTypeDeclarations", [])}
    for uti, expected in (("com.amazon.azw3", {"azw3"}), ("com.amazon.mobi", {"mobi", "azw", "prc"})):
        extensions = imported.get(uti, {}).get("public.filename-extension", [])
        if uti not in viewers or not expected.issubset(extensions):
            raise RuntimeError(f"Missing Kindle document registration: {uti}")


class AppTarget(NamedTuple):
    scheme: str
    bundle_id: str
    suffix: str
    readium_only: bool
    minimum_os: str = "15.0"


# 本地分发沿用已有文件后缀，手动验证按 scheme 命名。两个入口共享相同的身份和引擎限制。
MAIN = AppTarget("Novelia", "cc.novelia.ios.port", "", False)
LEGACY = AppTarget("NoveliaLegacy", "cc.novelia.ios.port.ios15", "-ios15", True)
TARGETS = (MAIN, LEGACY)


def validate_ipa(ipa, version, build, app_name=MAIN.scheme, minimum_os=None):
    target = next(t for t in TARGETS if t.scheme == app_name)
    if minimum_os is None:
        minimum_os = target.minimum_os
    with zipfile.ZipFile(ipa) as archive:
        if archive.testzip() is not None:
            raise RuntimeError("IPA ZIP verification failed")
        names = archive.namelist()
        info = plistlib.loads(archive.read(f"Payload/{app_name}.app/Info.plist"))
        if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (version, build):
            raise RuntimeError("Built IPA version does not match project")
        if info["MinimumOSVersion"] != minimum_os:
            raise RuntimeError("Unexpected minimum iOS version")
        # 两个软件源条目对应不同的数据容器，两个方向的标识误配都应拦截。
        if info.get("CFBundleIdentifier") != target.bundle_id:
            raise RuntimeError(f"Unexpected {app_name} bundle identifier")
        if any("/_CodeSignature/" in name or name.endswith("embedded.mobileprovision") for name in names):
            raise RuntimeError("Expected an unsigned IPA")
        validate_kindle_types(info)
        for file in (ROOT / NOTICES).iterdir():
            if not file.is_file():
                continue
            matches = [name for name in names if name.endswith("/ThirdPartyLicenses/" + file.name)]
            if len(matches) != 1 or archive.read(matches[0]) != file.read_bytes():
                raise RuntimeError(f"Missing/mismatched bundled notice: {file.name}")


def build_unsigned_ipas(out, derived, version, build, before, *, prefix=None, packages=None, main_test=False):
    """调用方持有构建目录锁且提供全新输出目录。任一目标失败均阻止后续分发或上传。"""
    products = derived / "Build/Products/Release-iphoneos"
    package_args = ["-clonedSourcePackagesDirPath", str(packages)] if packages else []
    checkouts = (packages or derived / "SourcePackages") / "checkouts"
    for target in TARGETS:
        run(["xcodebuild", "-project", "NoveliaIOS.xcodeproj", "-scheme", target.scheme,
             "-configuration", "Release", "-sdk", "iphoneos", "-destination", "generic/platform=iOS",
             "-derivedDataPath", str(derived), *package_args, "-disableAutomaticPackageResolution",
             "CODE_SIGNING_ALLOWED=NO", "build"], log=out / f"release-build{target.suffix}.log")

    def executable(target):
        return str(products / f"{target.scheme}.app" / target.scheme)

    for target in TARGETS:
        flags = ["--readium-only"] if target.readium_only else []
        run(["python3", "-I", "scripts/check_architecture_release.py", *flags, executable(target)],
            log=out / f"architecture-release-check{target.suffix}.log")
    run(["python3", "-I", "scripts/verify_third_party_notices.py", "--source-packages", str(checkouts),
         "--legacy-executable", executable(LEGACY)], log=out / "licenses.log")
    if before != fingerprint(source_files()):
        raise RuntimeError("Source changed during the build; do not distribute this output")

    # 单包测试仍编译和检查两个目标，只减少最终分发的 IPA。
    ipas = []
    for target in ((MAIN,) if main_test else TARGETS):
        name = prefix + target.suffix if prefix else target.scheme
        destination = out / f"{name}-unsigned.ipa"
        with tempfile.TemporaryDirectory(prefix="novelia-ipa-") as stage:
            payload = Path(stage) / "Payload"
            payload.mkdir()
            app = f"{target.scheme}.app"
            run(["ditto", str(products / app), str(payload / app)])
            run(["zip", "-qry", str(destination), "Payload"], cwd=stage)
        validate_ipa(destination, version, build, target.scheme, target.minimum_os)
        run(["python3", "-I", "scripts/verify_release_privacy.py", str(destination)],
            log=out / f"privacy{target.suffix}.log")
        ipas.append(destination)
    return ipas


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--main-test", action="store_true", help="Package only the main test IPA after checking both targets")
    parser.add_argument("--allow-dirty", action="store_true", help="Explicitly package the current uncommitted source snapshot")
    parser.add_argument("--public-release", action="store_true",
                        help="Also generate a source-directions TXT for the public v<version> release; private builds omit it")
    parser.add_argument("--public-release-tag", help="Exact public release tag, including a prerelease suffix; requires --public-release")
    parser.add_argument("--simulator", default="iPhone 18 Pro Max", help="Swift package test simulator name or UDID; no UI tests")
    parser.add_argument("--derived-data", type=Path,
                        help="Xcode derived data outside home folders; default is a persistent cache per checkout")
    parser.add_argument("--force-checks", action="store_true", help="Rerun checks even when exact-input success records exist")
    parser.add_argument("--fresh-build", action="store_true", help="Use fresh Release/test build directories and rerun all checks")
    parser.add_argument("--output", type=Path, help="New ignored directory under this repository's build/ directory")
    args = parser.parse_args()
    if args.main_test and args.public_release:
        parser.error("--main-test cannot be combined with --public-release")
    if args.public_release_tag and not args.public_release:
        parser.error("--public-release-tag requires --public-release")
    if args.fresh_build and args.derived_data:
        parser.error("--fresh-build cannot be combined with --derived-data")
    TIMINGS.clear()
    started = time.monotonic()
    version, build = project_version((ROOT / "NoveliaIOS.xcodeproj/project.pbxproj").read_text())
    if args.public_release:
        public_source_note(version, build, "", "", "", release_tag=args.public_release_tag)
    status = git("status", "--porcelain=v1")
    if status and args.public_release:
        parser.error("Public release source directions require a clean committed source snapshot")
    if status and not args.allow_dirty:
        parser.error("Worktree is dirty; commit first or explicitly use --allow-dirty")
    commit_date = git("log", "-1", "--format=%cd", "--date=format:%Y-%m-%d")
    shown_date = modified_date((ROOT / "iOSApp/Features/Settings/AboutAndDiagnosticsView.swift").read_text())
    if not status and shown_date != commit_date:
        parser.error(f"GPL modification date {shown_date} in AboutAndDiagnosticsView.swift must equal the commit date {commit_date}")
    out = (args.output or ROOT / f"build/local-releases/{version}-{build}").resolve()
    if not out.is_relative_to((ROOT / "build").resolve()):
        parser.error("Output must be under the ignored repository build/ directory")
    if out.exists():
        parser.error("Output already exists; use a new build number/directory instead of replacing it")
    directory = cache.cache_directory(ROOT)
    try:
        derived = check_derived_data((args.derived_data or directory / "release-derived").resolve())
    except RuntimeError as error:
        parser.error(str(error))
    if args.fresh_build:
        derived = Path(tempfile.mkdtemp(prefix="novelia-fresh-release-", dir="/private/tmp")).resolve()
    # 同一路径的 Release 编译与源码打包串行，防止另一个进程覆盖正在打包的 App。
    with cache.file_lock(derived.parent / (derived.name + ".lock")):
        perform_build(args, version, build, status, out, derived, directory, started)


def perform_build(args, version, build, status, out, derived, directory, started):
    out.mkdir(parents=True)
    files = source_files()
    before = fingerprint(files)
    prefix = f"novelia-{version}-test-build{build}" if status or args.main_test else f"novelia-{version}-build{build}"
    try:
        run(["python3", "-I", "scripts/test_local_release.py"], log=out / "packaging-tests.log")
        run(["git", "diff", "--check"])
        run(["git", "diff", "--cached", "--check"])
        package_command = [str(ROOT / "scripts/run_package_tests.sh"), args.simulator]
        if args.force_checks: package_command.append("--force-checks")
        if args.fresh_build: package_command.append("--fresh-build")
        run(package_command, log=out / "package-tests.log")
        checks = cache.Checks(ROOT, directory / "checks/offline", {"toolchain": cache.toolchain_identity()},
                              force=args.force_checks or args.fresh_build)
        for script in [
            "check_architecture_boundaries.py", "test_forum_filters.py", "test_unified_login.py",
            "test_auth_login_bridge.py", "test_auth_refresh_queue.py", "test_library_store.py",
            "test_library_transactions.py", "test_reading_statistics_store.py",
            "test_service_consumers.py", "test_speech_playback.py",
        ]:
            checks.run(["python3", "-I", str(ROOT / "scripts" / script)], log=out / f"{script}.log")
        cache.discard_broken_source_packages(derived / "SourcePackages", ROOT / PIN_FILE)
        targets = (MAIN,) if args.main_test else TARGETS
        ipas = build_unsigned_ipas(out, derived, version, build, before, prefix=prefix, main_test=args.main_test)
        checkouts = derived / "SourcePackages/checkouts"
        source = out / f"{prefix}-source.tar.gz"
        with tarfile.open(source, "w:gz") as archive:
            for name, file in files:
                archive.add(file, arcname="novelia/" + name, recursive=False)
        # 本地修改版不再出现在远程依赖归档里，必须从实际项目源码包校验。
        with tarfile.open(source) as archive:
            verify_engine_source(archive)
        dependencies = out / f"{prefix}-dependencies.tar.gz"
        pins = json.loads((ROOT / PIN_FILE).read_text())["pins"]
        with tarfile.open(dependencies, "w:gz") as archive:
            for pin in pins:
                # SwiftPM 以仓库名作为依赖包的检出目录名。
                name = pin["location"].rstrip("/").removesuffix(".git").rsplit("/", 1)[-1]
                checkout = checkouts / name
                if git("rev-parse", "HEAD", cwd=checkout) != pin["state"]["revision"]:
                    raise RuntimeError(f"Dependency revision mismatch: {name}")
                names = subprocess.check_output(["git", "ls-files", "-z"], cwd=checkout).decode().split("\0")
                for relative in filter(None, names):
                    archive.add(checkout / relative, arcname=name + "/" + relative, recursive=False)
            # Readium 的 navigator 脚本是压缩打包产物；将构建它们所用的 npm 包
            # （锁文件中的生产依赖集合，已校验完整性）作为对应源码一并分发。
            toolkit_pins = [pin for pin in pins if pin["identity"] == "swift-toolkit"]
            if toolkit_pins:
                toolkit = checkouts / toolkit_pins[0]["location"].rstrip("/").removesuffix(".git").rsplit("/", 1)[-1]
                # 命名区分：`version` 是下方写入 BUILD.json 的 App 版本。
                script_packages = npm_packages((toolkit / READIUM_SCRIPTS_LOCK).read_text())
                verify_preferred_sources(ROOT / PREFERRED_SOURCES, script_packages)
                for package, package_version, integrity in script_packages:
                    tarball = npm_tarball(package, package_version, integrity, ROOT / "build/npm-cache")
                    archive.add(tarball, arcname=f"swift-toolkit-npm-sources/{package}-{package_version}.tgz", recursive=False)
                archive.add(ROOT / PREFERRED_SOURCES, arcname="npm-preferred-sources")
            archive.add(ROOT / NOTICES, arcname="ThirdPartyLicenses")
            archive.add(ROOT / PIN_FILE, arcname="Package.resolved")
        for file in [source, dependencies]:
            with tarfile.open(file) as archive:
                for member in archive:
                    if member.isfile():
                        archive.extractfile(member).read()
        if before != fingerprint(source_files()):
            raise RuntimeError("Source changed during packaging; do not distribute this output")
        # 再对照 IPA 核对，避免 BUILD.json 记录的版本与实际构建不一致。
        for target, path in zip(targets, ipas):
            validate_ipa(path, version, build, target.scheme, target.minimum_os)
        metadata = out / "BUILD.json"
        metadata.write_text(json.dumps({"version": version, "build": build, "configuration": "iPhoneOS Release unsigned",
                                       "apps": [target.scheme for target in targets],
                                       "commit": git("rev-parse", "HEAD"), "dirty": bool(status), "source": "uncommitted worktree snapshot" if status else "commit",
                                       "source_fingerprint": hashlib.sha256(json.dumps(before, sort_keys=True).encode()).hexdigest(),
                                       "pins": pins, "validation": checks.results + TIMINGS}, indent=2) + "\n")
        artifacts = [*ipas, source, dependencies, metadata]
        if args.public_release:
            ipa, legacy_ipa = ipas
            directions = out / f"{prefix}-source-info.txt"
            directions.write_text(public_source_note(version, build, ipa.name, source.name, dependencies.name, legacy_ipa.name, args.public_release_tag), encoding="utf-8")
            artifacts.append(directions)
        (out / "SHA256SUMS").write_text("".join(hashlib.sha256(file.read_bytes()).hexdigest() + "  " + file.name + "\n" for file in artifacts))
        (out / "SUCCESS").write_text("All checks passed. Requested IPA(s), source, dependencies and SHA256SUMS are ready.\n")
        (out / "TIMINGS.json").write_text(json.dumps({"totalSeconds": round(time.monotonic() - started, 3),
                                                       "stages": TIMINGS + checks.results}, indent=2) + "\n")
        if args.fresh_build:
            shutil.rmtree(derived)
        print(f"Local unsigned build ready: {out}", flush=True)
    except Exception:
        (out / "FAILED-DO-NOT-DISTRIBUTE").write_text("Build/check failed. This folder is not a distribution. Inspect local logs.\n")
        print(f"Derived data kept for inspection: {derived}")
        raise


if __name__ == "__main__":
    main()
