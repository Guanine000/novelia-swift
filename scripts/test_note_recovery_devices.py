#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""在两个已启动的模拟器上运行独立 Debug 验证包。仅重置该验证包的数据。"""
import argparse
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import time
import zipfile

BUNDLE = "cc.novelia.ios.architecture-validation"


def sim(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True).strip()


def run(app, devices, work):
    with (app / "Info.plist").open("rb") as f:
        if plistlib.load(f)["CFBundleIdentifier"] != BUNDLE or devices[0] == devices[1]:
            raise ValueError("需要独立验证包和两个不同的模拟器")
    dirs = []
    for device in devices:
        sim("install", device, str(app))
        docs = Path(sim("get_app_container", device, BUNDLE, "data")) / "Documents"
        docs.mkdir(exist_ok=True)
        # 不复用上轮测试的远端清单。
        if (docs / "remote").exists():
            shutil.move(str(docs / "remote"), str(work / ("previous-" + device)))
        dirs.append(docs)

    def step(i, op, reset=False, invalid=False, **expected):
        result = dirs[i] / "result.json"
        result.unlink(missing_ok=True)
        flags = ["-architectureValidation", "-architectureToolbarPreview", "-recoveryFixture", op]
        if reset:
            flags.append("-resetArchitectureValidation")
        if op == "seed":
            flags.append("-architectureTXT")
        sim("launch", "--terminate-running-process", devices[i], BUNDLE, *flags)
        for _ in range(400):
            if result.exists():
                break
            time.sleep(.1)
        report = json.loads(result.read_text())
        print("AB"[i], op, report, flush=True)
        valid = report.get("error") == "invalidArchive" if invalid else report.get("operation") == op
        if not valid or any(report.get(k) != str(v) for k, v in expected.items()):
            raise AssertionError((op, expected, report))
        return report

    def send(i):
        # 仅传递模拟 WebDAV 远端文件，不复制两端的笔记索引和回收站。
        shutil.copytree(dirs[i] / "remote", dirs[1-i] / "remote", dirs_exist_ok=True)

    key = step(0, "seed", reset=True, active=1)["id"]
    step(0, "sync", active=1)
    send(0)
    step(1, "sync", reset=True, id=key, active=1, books=1)
    step(0, "export")
    shutil.copyfile(dirs[0] / "test.zip", work / "before.zip")
    step(1, "edit", text="离线编辑保留")
    step(0, "delete", active=0, snapshots=1)
    step(0, "sync", active=0)
    send(0)
    step(1, "retry", reads=2, active=0, snapshots=1, snapshotText="离线编辑保留")
    step(1, "export")
    backup = work / "deleted.zip"
    shutil.copyfile(dirs[1] / "test.zip", backup)
    with zipfile.ZipFile(backup) as archive:
        assert archive.testzip() is None
        assert json.loads(archive.read("note-recovery.json"))[key]["item"]["note"] == "离线编辑保留"
    step(1, "restore", active=1, snapshots=0, generation=2)
    step(1, "sync", text="离线编辑保留")
    send(1)
    step(0, "sync", id=key, active=1, snapshots=0, favorite="true", tags="伏笔", text="离线编辑保留")
    step(0, "delete", generation=3)
    step(0, "sync")
    send(0)
    step(1, "sync", active=0, snapshots=1)
    step(1, "purge", snapshots=0)
    step(1, "import", active=0, snapshots=0, imported=0)
    shutil.copyfile(work / "before.zip", dirs[1] / "test.zip")
    step(1, "import", active=0, snapshots=0, generation=3)
    # 空库恢复后重复导入同一个 ZIP，既不能复活已删正文，也不能重复生成快照。
    shutil.copyfile(backup, dirs[1] / "test.zip")
    step(1, "import", reset=True, active=0, snapshots=1, books=1, imported=1, id=key)
    step(1, "import", active=0, snapshots=1, books=1, imported=0)
    step(1, "restore", active=1, text="离线编辑保留", favorite="true", tags="伏笔")
    step(1, "import", active=1, snapshots=0, imported=0, generation=2)
    # 限定在验证包生成的合成 ZIP。破坏快照归属，校验必须在写入书库前失败。
    with zipfile.ZipFile(backup) as source, zipfile.ZipFile(dirs[1] / "test.zip", "w") as target:
        for path in source.namelist():
            data = source.read(path)
            if path == "note-recovery.json":
                records = json.loads(data)
                records[key]["item"]["bookKey"] = "txt:other"
                data = json.dumps(records).encode()
            target.writestr(path, data)
    step(1, "import", invalid=True, active=1, snapshots=0, id=key, text="离线编辑保留")
    step(1, "import", reset=True, invalid=True, active=0, snapshots=0, books=0)
    # 文件长度不变但校验和错误，仍须在写盘前拒绝。
    with zipfile.ZipFile(backup) as source, zipfile.ZipFile(dirs[1] / "test.zip", "w") as target:
        for path in source.namelist():
            target.writestr(path, source.read(path))
    damaged = dirs[1] / "test.zip"
    raw = damaged.read_bytes()
    assert "离线编辑保留".encode() in raw
    damaged.write_bytes(raw.replace("离线编辑保留".encode(), "快照校验失败".encode(), 1))
    step(1, "import", invalid=True, active=0, snapshots=0, books=0)
    # 旧备份没有独立快照，也没有代次字段，不能由删除标记反向制造历史快照。
    with zipfile.ZipFile(backup) as source, zipfile.ZipFile(dirs[1] / "test.zip", "w") as target:
        for path in source.namelist():
            if path == "note-recovery.json":
                continue
            data = source.read(path)
            if path == "manifest.json":
                manifest = json.loads(data)
                manifest["annotations"][key].pop("recoveryGeneration")
                data = json.dumps(manifest).encode()
            target.writestr(path, data)
    step(1, "import", active=0, snapshots=0, id=key, books=1, generation=0)
    print("Recovery device checks passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--devices", required=True, nargs=2)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        run(args.app, args.devices, Path(directory))
