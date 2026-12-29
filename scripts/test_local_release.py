#!/usr/bin/env python3
"""离线检查本地发布脚本的安全关卡。"""
import importlib.util
import runpy
from pathlib import Path
import sys
import unittest
import tempfile
import subprocess
from unittest import mock
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("local_release", Path(__file__).with_name("build_local_release.py"))
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class LocalReleaseTests(unittest.TestCase):
    def test_framework_links_are_exact_and_internal(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            framework = root / release.cache.ECH_FRAMEWORK
            (framework / "Versions/A/Headers").mkdir(parents=True)
            (framework / "Versions/Current").symlink_to("A")
            entry = framework / "Headers"
            entry.symlink_to("Versions/Current/Headers")
            name = entry.relative_to(root)
            self.assertEqual(release.cache.source_hash(root, name), "link:Versions/Current/Headers")
            entry.unlink()
            entry.symlink_to("Versions/A/Headers")
            with self.assertRaises(RuntimeError):
                release.cache.source_hash(root, name)
            (root / "other").symlink_to("Versions/Current")
            with self.assertRaises(RuntimeError):
                release.cache.source_hash(root, "other")

    def test_release_pagination_and_validation_symbols(self):
        script = Path(__file__).with_name("check_architecture_release.py")
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory) / "App"
            binary.write_bytes(b"")
            # 优化后的可执行文件可能不导出静态库符号，分别覆盖可见和已剥离两种情况。
            def check(symbols, legacy):
                args = [str(script), str(binary)] + (["--readium-only"] if legacy else [])
                with mock.patch.object(sys, "argv", args), mock.patch.object(subprocess, "check_output", return_value=symbols):
                    runpy.run_path(str(script), run_name="__main__")

            for legacy in (False, True):
                check("", legacy)
                check("_mobi_init\n_mobi_load_filename", legacy)
                with self.assertRaisesRegex(SystemExit, "validation"):
                    check("ArchitectureFixtureBackend", legacy)
            check("YueduCoreText", False)
            with self.assertRaisesRegex(SystemExit, "YueduCoreText"):
                check("YueduCoreText", True)
            binary.write_bytes(b"-architectureValidation")
            with self.assertRaisesRegex(SystemExit, "validation"):
                check("", True)

    def test_feature_and_business_boundaries(self):
        check = runpy.run_path(str(Path(__file__).with_name("check_architecture_boundaries.py")))["violations"]
        page = "iOSApp/Features/Library/Detail.swift"
        cases = [
            (page, "let services: AppServices"),
            ("iOSApp/Features/Reader/View.swift", "let sync: WebDAVSyncStore"),
            ("Sources/NoveliaIOSCore/Domain/Book.swift", "import SwiftUI"),
            ("Sources/NoveliaIOSCore/Features/Library/ReadingHistoryRules.swift", "import UIKit"),
            (page, "let writer = LocalLibraryIndexWriter()"),
            (page, 'let url = dir.appendingPathComponent("library.json")'),
            (page, "try data.write(to: self.indexURL)"),
            (page, "let other = ReaderSettings()"),
            (page, "let tags = BlockedTagsStore.shared"),
            (page, "var backgrounds: ReaderBackgroundStore { .shared }"),
            (page, "let local: LibraryStateStore = .init()"),
        ]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, source in cases:
                with self.subTest(source=source):
                    path = root / name
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text("// 注释\n" + source)
                    errors = list(check(root))
                    self.assertTrue(any(error.startswith(name + ":2:") for error in errors), errors)
                    path.unlink()
            for name, source in [
                (page, '// AppServices\n/* ReaderSettings() */\nprint("LocalLibraryIndexWriter")'),
                (page, '@EnvironmentObject var settings: ReaderSettings'),
                ("iOSApp/App/AppServices.swift", "let tags = BlockedTagsStore()"),
                ("iOSApp/Features/Library/WenkuLocalLibraryStore.swift", "let writer = LocalLibraryIndexWriter()"),
                ("Tests/Fixture.swift", "let other = ReaderSettings()"),
            ]:
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(source)
                self.assertEqual(list(check(root)), [])
                path.unlink()

    def test_target_dependencies_are_not_just_relative(self):
        rules = runpy.run_path(str(Path(__file__).with_name("check_architecture_boundaries.py")))
        project = Path("NoveliaIOS.xcodeproj/project.pbxproj")
        text = (release.ROOT / project).read_text()
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / project).parent.mkdir()
            for name in ("CLibMobi in Frameworks", "KindleEPUBConverter.swift in Sources",
                         "LocalLibraryBackup.swift in Sources", "ReaderEnginePolicy.swift in Sources",
                         "ReadingHistoryRules.swift in Sources", "LocalLibraryIndexWriter.swift in Sources"):
                with self.subTest(name=name):
                    (root / project).write_text(text.replace(name, "Missing"))
                    errors = list(rules["target_membership_violations"](root))
                    self.assertTrue(any(name in error for error in errors), errors)

    def test_stage_timing_recognizes_cache_hit_after_toolchain_banner(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / 'stage.log'
            release.run([sys.executable, '-c', "print('toolchain banner'); print('Validation cache: HIT; exact source, environment and command matched')"], log=log)
            self.assertTrue(release.TIMINGS[-1]['reused'])

    def test_main_dispatches_to_build_with_persistent_cache(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "NoveliaIOS.xcodeproj").mkdir()
            (root / "NoveliaIOS.xcodeproj/project.pbxproj").write_text("MARKETING_VERSION = 1.1.0; CURRENT_PROJECT_VERSION = 101;\n" * 2)
            settings = root / "iOSApp/Features/Settings/AboutAndDiagnosticsView.swift"
            settings.parent.mkdir(parents=True)
            settings.write_text('static let modifiedDate = "2026-10-22"')
            with mock.patch.object(release, "ROOT", root), mock.patch.object(release, "git", return_value="dirty"), \
                 mock.patch.object(release.cache, "cache_directory", return_value=root / "cache"), \
                 mock.patch.object(release, "perform_build") as build, \
                 mock.patch.object(sys, "argv", ["build_local_release.py", "--allow-dirty"]):
                release.main()
                self.assertEqual(build.call_args.args[1:3], ("1.1.0", "101"))
                self.assertEqual(build.call_args.args[5], (root / "cache/release-derived").resolve())

    def test_preferred_sources_match_runtime_versions_and_have_implementation(self):
        directory = Path(__file__).parent / "vendor-npm-sources"
        packages = [("@juggle/resize-observer", "3.4.0", "unused"), ("approx-string-match", "1.1.0", "unused")]
        self.assertEqual(len(release.verify_preferred_sources(directory, packages)), 2)
        with self.assertRaisesRegex(RuntimeError, "versions"):
            release.verify_preferred_sources(directory, [("@juggle/resize-observer", "3.5.0", "unused")])

    def test_public_source_note_points_to_exact_release_and_artifacts(self):
        note = release.public_source_note("0.12.0", "57", "novelia-0.12.0-build57-unsigned.ipa",
                                          "novelia-0.12.0-build57-source.tar.gz",
                                          "novelia-0.12.0-build57-dependencies.tar.gz")
        self.assertIn("https://github.com/Guanine000/novelia-swift/releases/tag/v0.12.0\n", note)
        for filename in ["novelia-0.12.0-build57-unsigned.ipa", "novelia-0.12.0-build57-source.tar.gz",
                         "novelia-0.12.0-build57-dependencies.tar.gz"]:
            self.assertIn(filename, note)
        self.assertNotIn("releases/latest", note)
        self.assertNotIn("novelia-ios-port", note)

    def test_public_prerelease_note_matches_tag_and_both_ipas(self):
        note = release.public_source_note("1.3.0", "129", "main.ipa", "source.tar.gz",
                                          "dependencies.tar.gz", "legacy.ipa", "v1.3.0-rc.3")
        self.assertIn("releases/tag/v1.3.0-rc.3\n", note)
        self.assertIn("main.ipa\nlegacy.ipa", note)
        self.assertIn("两个安装包均链接 libmobi", note)
        self.assertNotIn("不包含 YueduCoreText 与 libmobi", note)
        for tag in ("v1.2.0-rc.3", "v1.3.0/../../main", "v1.3.0-rc.3?token=secret"):
            with self.assertRaises(ValueError):
                release.public_source_note("1.3.0", "129", "a", "s", "d", release_tag=tag)

    def test_modified_date_read_from_settings(self):
        self.assertEqual(release.modified_date('    static let modifiedDate = "2026-10-13"\n'), "2026-10-13")
        with self.assertRaises(RuntimeError):
            release.modified_date('static let modifiedDate = "13/10/2026"')
        settings = (Path(__file__).resolve().parents[1] / "iOSApp/Features/Settings/AboutAndDiagnosticsView.swift").read_text()
        self.assertRegex(release.modified_date(settings), r"^\d{4}-\d{2}-\d{2}$")

    def test_npm_production_packages_and_integrity(self):
        lock = """lockfileVersion: '6.0'

packages:

  /@juggle/resize-observer@3.4.0:
    resolution: {integrity: sha512-AAAA}
    dev: false

  /babel-loader@8.4.1(@babel/core@7.29.7):
    resolution: {integrity: sha512-BBBB}
    dev: true

  /approx-string-match@1.1.0:
    resolution: {integrity: sha512-CCCC}
    dev: false
"""
        self.assertEqual(release.npm_packages(lock), [("@juggle/resize-observer", "3.4.0", "sha512-AAAA"),
                                                      ("approx-string-match", "1.1.0", "sha512-CCCC")])
        import base64, hashlib
        data = b"package"
        integrity = "sha512-" + base64.b64encode(hashlib.sha512(data).digest()).decode()
        self.assertTrue(release.matches_integrity(data, integrity))
        self.assertFalse(release.matches_integrity(data + b"!", integrity))
        self.assertFalse(release.matches_integrity(data, "sha1-" + integrity[7:]))

    def test_matching_debug_and_release(self):
        text = "MARKETING_VERSION = 0.11.3; CURRENT_PROJECT_VERSION = 49;\n" * 2
        self.assertEqual(release.project_version(text), ("0.11.3", "49"))

    def test_mismatch_and_unsafe_version_rejected(self):
        for text in [
            "MARKETING_VERSION = 0.11.3; CURRENT_PROJECT_VERSION = 49;",
            "MARKETING_VERSION = 0.11.3; CURRENT_PROJECT_VERSION = 49; MARKETING_VERSION = 0.11.2; CURRENT_PROJECT_VERSION = 49;",
            "MARKETING_VERSION = ../../bad; CURRENT_PROJECT_VERSION = 49;" * 2,
            "MARKETING_VERSION = 0.11.3; CURRENT_PROJECT_VERSION = 0;" * 2,
        ]:
            with self.assertRaises(RuntimeError):
                release.project_version(text)

    def test_derived_data_outside_home_folders(self):
        for path in ["/Users/dev/project/build/local-release-cache", "/Users/dev", "/home/dev/cache"]:
            with self.assertRaisesRegex(RuntimeError, "home"):
                release.check_derived_data(Path(path))
        for path in ["/private/var/folders/ab/xyz/T/novelia-derived-1", "/private/tmp/novelia-derived"]:
            self.assertEqual(release.check_derived_data(Path(path)), Path(path))
        import tempfile
        release.check_derived_data(Path(tempfile.gettempdir()).resolve())

    def test_kindle_registration_requires_both_viewer_and_extensions(self):
        import plistlib
        for filename in ("Info.plist", "Info-Legacy.plist"):
            info = plistlib.loads((release.ROOT / "iOSApp" / filename).read_bytes())
            release.validate_kindle_types(info)
            for key in ("CFBundleDocumentTypes", "UTImportedTypeDeclarations"):
                with self.subTest(filename=filename, key=key), self.assertRaisesRegex(RuntimeError, "Kindle"):
                    release.validate_kindle_types({**info, key: []})
            mobi = next(t for t in info["UTImportedTypeDeclarations"] if t["UTTypeIdentifier"] == "com.amazon.mobi")
            mobi["UTTypeTagSpecification"]["public.filename-extension"].remove("prc")
            with self.assertRaisesRegex(RuntimeError, "com.amazon.mobi"):
                release.validate_kindle_types(info)

    def test_local_engine_source_archive(self):
        import tarfile
        # 与发布脚本共用真实清单，防止新增文件被 .gitignore 排除后仍通过测试。
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "engine.tar"
            with tarfile.open(path, "w") as archive:
                for name, file in release.source_files():
                    if name.startswith("Vendor/YueduCoreText/"):
                        archive.add(file, arcname="novelia/" + name, recursive=False)
            with tarfile.open(path) as archive:
                release.verify_engine_source(archive)
            with tarfile.open(path, "w"):
                pass
            with tarfile.open(path) as archive:
                with self.assertRaises(KeyError):
                    release.verify_engine_source(archive)

    def test_manual_workflow_uses_shared_builder_only(self):
        workflow = (release.ROOT / ".github/workflows/build-ipa.yml").read_text()
        self.assertEqual(workflow.split("\non:\n")[1].split("permissions:")[0].strip(), "workflow_dispatch:")
        self.assertIn("contents: read", workflow)
        self.assertEqual(workflow.count("scripts/build_validation.py"), 1)
        for duplicate in ("-scheme ", "ditto ", "zip -", "verify_release_privacy.py", "validate_ipa("):
            self.assertNotIn(duplicate, workflow)
        self.assertIn(f"/novelia-validation/{release.MAIN.scheme}-unsigned.ipa", workflow)
        self.assertNotIn(f"/novelia-validation/{release.LEGACY.scheme}-unsigned.ipa", workflow)

    def test_manual_validation_defaults_and_engine_failure(self):
        script = Path(__file__).with_name("build_validation.py")
        spec = importlib.util.spec_from_file_location("validation", script)
        validation = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(validation)
        module = validation.release
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "validation"
            argv = [str(script), "--output", str(out)]
            with mock.patch.object(sys, "argv", argv), mock.patch.object(validation, "iphone", return_value="UDID"), \
                    mock.patch.object(module, "source_files", return_value=[]), \
                    mock.patch.object(module, "build_unsigned_ipas", return_value=[]) as build, \
                    mock.patch.object(module, "run") as run:
                validation.main()
                self.assertEqual([call.args[0][-1] for call in run.call_args_list],
                                 ["scripts/check_architecture_boundaries.py", "scripts/test_local_release.py", "test"])
                self.assertIn("platform=iOS Simulator,id=UDID", run.call_args.args[0])
                self.assertIn("YueduCoreText-Package", run.call_args.args[0])
                self.assertEqual(build.call_args.args[0], out.resolve())
                self.assertIsNone(build.call_args.kwargs["packages"])
                self.assertTrue(build.call_args.kwargs["main_test"])
                with self.assertRaises(FileExistsError):
                    validation.main()
                argv[-1] = str(out.parent / "failed")
                run.side_effect = [None, None, RuntimeError("engine failed")]
                with self.assertRaisesRegex(RuntimeError, "engine failed"):
                    validation.main()
                build.assert_called_once()

    def test_both_ipa_modes_share_checks_and_preserve_names(self):
        cases = [
            (None, False, ["Novelia", "NoveliaLegacy"]),
            (None, True, ["Novelia"]),
            ("test", False, ["test", "test-ios15"]),
            ("main-test", True, ["main-test"]),
        ]
        for prefix, main_test, names in cases:
            with self.subTest(prefix=prefix, main_test=main_test), tempfile.TemporaryDirectory() as directory, \
                    mock.patch.object(release, "source_files", return_value=[]), \
                    mock.patch.object(release, "run") as run, mock.patch.object(release, "validate_ipa") as validate:
                out = Path(directory)
                paths = release.build_unsigned_ipas(out, out / "dd", "1.0.0", "12", {}, prefix=prefix, main_test=main_test)
                self.assertEqual(paths, [out / (name + "-unsigned.ipa") for name in names])
                commands = [call.args[0] for call in run.call_args_list]
                builds = [cmd for cmd in commands if cmd[0] == "xcodebuild"]
                self.assertEqual([cmd[cmd.index("-scheme") + 1] for cmd in builds], ["Novelia", "NoveliaLegacy"])
                for cmd in builds:
                    self.assertIn("CODE_SIGNING_ALLOWED=NO", cmd)
                    self.assertIn("-disableAutomaticPackageResolution", cmd)
                checks = [cmd for cmd in commands if "scripts/check_architecture_release.py" in cmd]
                self.assertEqual(["--readium-only" in cmd for cmd in checks], [False, True])
                self.assertEqual(sum("scripts/verify_third_party_notices.py" in cmd for cmd in commands), 1)
                self.assertEqual([cmd[-1] for cmd in commands if "scripts/verify_release_privacy.py" in cmd],
                                 list(map(str, paths)))
                self.assertEqual([call.args for call in validate.call_args_list],
                                 [(path, "1.0.0", "12", app, "15.0")
                                  for path, app in zip(paths, ["Novelia", "NoveliaLegacy"])])

    def test_failed_build_or_changed_source_never_packages(self):
        for failure in (0, 1, None):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as directory, \
                    mock.patch.object(release, "source_files", return_value=[]), mock.patch.object(release, "run") as run:
                if failure is not None:
                    run.side_effect = [None] * failure + [RuntimeError("build failed")]
                out = Path(directory)
                with self.assertRaisesRegex(RuntimeError, "Source changed" if failure is None else "build failed"):
                    release.build_unsigned_ipas(out, out / "dd", "1.0.0", "12", {"changed": "hash"})
                self.assertFalse(any(call.args[0][0] == "zip" for call in run.call_args_list))

    def test_main_rejects_old_deployment_target(self):
        import plistlib
        import zipfile
        with tempfile.TemporaryDirectory() as directory:
            ipa = Path(directory) / "old.ipa"
            with zipfile.ZipFile(ipa, "w") as archive:
                archive.writestr("Payload/Novelia.app/Info.plist", plistlib.dumps({
                    "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "MinimumOSVersion": "17.0"}))
            with self.assertRaisesRegex(RuntimeError, "minimum iOS"):
                release.validate_ipa(ipa, "1.0", "1")

    def test_swapped_bundle_ids_rejected(self):
        import plistlib
        import zipfile
        with tempfile.TemporaryDirectory() as directory:
            ipa = Path(directory) / "test.ipa"
            for app, minimum, wrong in (("Novelia", "15.0", "cc.novelia.ios.port.ios15"),
                                        ("NoveliaLegacy", "15.0", "cc.novelia.ios.port")):
                with zipfile.ZipFile(ipa, "w") as archive:
                    archive.writestr(f"Payload/{app}.app/Info.plist", plistlib.dumps({
                        "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
                        "MinimumOSVersion": minimum, "CFBundleIdentifier": wrong}))
                with self.assertRaisesRegex(RuntimeError, "bundle identifier"):
                    release.validate_ipa(ipa, "1.0", "1", app, minimum)

    def test_missing_notice_or_wrong_version_rejected(self):
        import plistlib
        import tempfile
        import zipfile
        with tempfile.TemporaryDirectory() as directory:
            ipa = Path(directory) / "test.ipa"
            with zipfile.ZipFile(ipa, "w") as archive:
                info = plistlib.loads((release.ROOT / "iOSApp/Info.plist").read_bytes())
                archive.writestr("Payload/Novelia.app/Info.plist", plistlib.dumps({
                    **info, "CFBundleIdentifier": "cc.novelia.ios.port",
                    "CFBundleShortVersionString": "0.11.3", "CFBundleVersion": "49", "MinimumOSVersion": "15.0"}))
            with self.assertRaisesRegex(RuntimeError, "notice"):
                release.validate_ipa(ipa, "0.11.3", "49")
            with self.assertRaisesRegex(RuntimeError, "version"):
                release.validate_ipa(ipa, "0.11.3", "50")


class ValidationCacheTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name) / "repo"
        self.root.mkdir()
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        self.source = self.root / "input.txt"
        self.source.write_text("one")
        self.cache = Path(self.temporary.name) / "cache"
        self.log = Path(self.temporary.name) / "test.log"
        self.counter = Path(self.temporary.name) / "counter"
        self.command = [sys.executable, "-c", "from pathlib import Path; p=Path(__import__('sys').argv[1]); p.write_text(p.read_text()+'x' if p.exists() else 'x'); print('passed')", str(self.counter)]

    def tearDown(self):
        self.temporary.cleanup()

    def checks(self, identity="toolchain-one", force=False):
        return release.cache.Checks(self.root, self.cache, identity, force)

    def test_exact_input_reuses_success_but_source_command_and_toolchain_changes_do_not(self):
        self.checks().run(self.command, self.log)
        checks = self.checks()
        checks.run(self.command, self.log)
        self.assertTrue(checks.results[0]["reused"])
        self.assertEqual(self.counter.read_text(), "x")
        self.source.write_text("two")
        self.checks().run(self.command, self.log)
        self.checks(identity="toolchain-two").run(self.command, self.log)
        self.checks(identity="toolchain-two").run(self.command + ["-only-testing:subset"], self.log)
        self.assertEqual(self.counter.read_text(), "xxxx")

    def test_executor_call_metadata_does_not_invalidate_success(self):
        with mock.patch.dict('os.environ', {'CODEX_TOOL_CALL_ID':'one'}):
            self.checks().run(self.command, self.log)
        with mock.patch.dict('os.environ', {'CODEX_TOOL_CALL_ID':'two'}):
            self.checks().run(self.command, self.log)
        self.assertEqual(self.counter.read_text(), 'x')

    def test_environment_change_invalidates_success(self):
        self.checks().run(self.command, self.log)
        with mock.patch.dict("os.environ", {"SDKROOT": "different-sdk"}):
            self.checks().run(self.command, self.log)
        self.assertEqual(self.counter.read_text(), "xx")

    def test_corrupt_or_missing_log_reexecutes(self):
        self.checks().run(self.command, self.log)
        next(self.cache.glob("*/output.log")).write_text("forged success")
        self.checks().run(self.command, self.log)
        next(self.cache.glob("*/output.log")).unlink()
        self.checks().run(self.command, self.log)
        self.assertEqual(self.counter.read_text(), "xxx")

    def test_force_reruns_and_failure_cannot_reuse_earlier_success(self):
        self.checks().run(self.command, self.log)
        self.checks(force=True).run(self.command, self.log)
        self.assertEqual(self.counter.read_text(), "xx")
        real_run = subprocess.run
        def fail_only_check(command, *args, **kwargs):
            if command == self.command: return subprocess.CompletedProcess(command, 1)
            return real_run(command, *args, **kwargs)
        with mock.patch.object(release.cache.subprocess, "run", side_effect=fail_only_check):
            with self.assertRaisesRegex(RuntimeError, "failed"):
                self.checks(force=True).run(self.command, self.log)
        self.assertFalse(list(self.cache.glob("*/success.json")))
        self.checks().run(self.command, self.log)
        self.assertEqual(self.counter.read_text(), "xxx")

    def test_source_mutation_during_check_is_not_saved(self):
        checks = self.checks()
        command = [sys.executable, "-c", "from pathlib import Path; Path('input.txt').write_text('changed')"]
        with self.assertRaisesRegex(RuntimeError, "changed during"):
            checks.run(command, self.log)
        self.assertFalse(list(self.cache.glob("*/success.json")))

    def test_expired_receipt_is_not_reused(self):
        import json
        self.checks().run(self.command, self.log)
        receipt = next(self.cache.glob("*/success.json"))
        data = json.loads(receipt.read_text())
        data['completedAt'] -= 24 * 60 * 60 + 1
        receipt.write_text(json.dumps(data))
        self.checks().run(self.command, self.log)
        self.assertEqual(self.counter.read_text(), "xx")

    def test_dependency_validation_is_required_before_reuse_and_before_saving(self):
        checks = release.cache.Checks(self.root, self.cache, "identity", validator=lambda: True)
        checks.run(self.command, self.log)
        checks = release.cache.Checks(self.root, self.cache, "identity", validator=lambda: False)
        with self.assertRaisesRegex(RuntimeError, "pinned revisions"):
            checks.run(self.command, self.log)
        self.assertFalse(list(self.cache.glob("*/success.json")))
        self.assertEqual(self.counter.read_text(), "xx")

    def test_concurrent_identical_checks_run_once(self):
        helper = Path(release.cache.__file__)
        command = self.command.copy()
        command[2] = "import time; time.sleep(0.2); " + command[2]
        code = "import importlib.util,sys,json; from pathlib import Path; s=importlib.util.spec_from_file_location('cache',sys.argv[1]); c=importlib.util.module_from_spec(s); s.loader.exec_module(c); c.Checks(Path(sys.argv[2]),Path(sys.argv[3]),'same').run(json.loads(sys.argv[5]),Path(sys.argv[4]))"
        args = [sys.executable, '-I', '-B', '-c', code, str(helper), str(self.root), str(self.cache), str(self.log)]
        import json
        first = subprocess.Popen(args + [json.dumps(command)], stdout=subprocess.DEVNULL)
        second = subprocess.Popen(args + [json.dumps(command)], stdout=subprocess.DEVNULL)
        self.assertEqual(first.wait(timeout=10), 0)
        self.assertEqual(second.wait(timeout=10), 0)
        self.assertEqual(self.counter.read_text(), 'x')

    def test_modified_dependency_is_rejected_and_wrong_revision_is_not_ready(self):
        import json
        directory = Path(self.temporary.name) / 'checkouts'
        checkout = directory / 'example'
        checkout.mkdir(parents=True)
        pinfile = Path(self.temporary.name) / 'pins.json'
        pinfile.write_text(json.dumps({'pins':[{'location':'https://example.test/example.git','state':{'revision':'missing'}}]}))
        subprocess.run(['git','init','-q',str(checkout)],check=True)
        (checkout/'file').write_text('one')
        subprocess.run(['git','add','file'],cwd=checkout,check=True)
        subprocess.run(['git','-c','user.name=Test','-c','user.email=test@example.test','commit','-qm','fixture'],cwd=checkout,check=True)
        self.assertFalse(release.cache.checkouts_ready(directory,pinfile))
        head = subprocess.check_output(['git','rev-parse','HEAD'],cwd=checkout,text=True).strip()
        pinfile.write_text(json.dumps({'pins':[{'location':'https://example.test/example.git','state':{'revision':head}}]}))
        self.assertTrue(release.cache.checkouts_ready(directory,pinfile))
        (checkout/'file').write_text('changed')
        with self.assertRaisesRegex(RuntimeError,'modified'):
            release.cache.checkouts_ready(directory,pinfile)

    def test_corrupted_git_metadata_is_not_ready_and_discarded(self):
        import json
        source_packages = Path(self.temporary.name) / 'SourcePackages'
        checkout = source_packages / 'checkouts' / 'example'
        (checkout / '.git').mkdir(parents=True)
        pinfile = Path(self.temporary.name) / 'pins-corrupt.json'
        pinfile.write_text(json.dumps({'pins':[{'location':'https://example.test/example.git','state':{'revision':'abc123'}}]}))
        self.assertFalse(release.cache.checkouts_ready(source_packages / 'checkouts', pinfile))
        self.assertTrue(release.cache.discard_broken_source_packages(source_packages, pinfile))
        self.assertFalse(source_packages.exists())

    def test_checkout_cache_is_stable_and_isolated(self):
        self.assertEqual(release.cache.cache_directory(self.root), release.cache.cache_directory(self.root))
        self.assertNotEqual(release.cache.cache_directory(self.root), release.cache.cache_directory(self.root / "other"))
        release.check_derived_data(release.cache.cache_directory(self.root))

    def test_filtered_checks_and_runtime_identity_do_not_satisfy_full_suite(self):
        self.checks(identity={"runtime": "one"}).run(self.command + ["subset"], self.log)
        self.checks(identity={"runtime": "one"}).run(self.command, self.log)
        self.checks(identity={"runtime": "two"}).run(self.command, self.log)
        self.assertEqual(self.counter.read_text(), "xxx")


if __name__ == "__main__":
    unittest.main()
