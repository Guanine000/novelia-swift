#!/usr/bin/env python3
"""Novelia 阅读器目录抽屉视觉回归夹具（独立于 App 源码）。

用途：
  1. 生成三卷 / 24 章 / 含二级与三级嵌套的确定性合成 EPUB；
  2. 通过验证 App 的 -openEPUBPrototype 入口写入 Documents/prototype-sample.epub；
  3. 生成临时 XCUITest 工程，实际操作阅读器打开目录抽屉，采集浅色默认、
     全部展开、全部折叠、倒序、搜索、深色等状态截图与 XCUITest 元素 frame；
  4. 导出 xcresult 附件到 --out 目录并写出 report.json / report.md。

不修改 App 源码，不提交任何仓库改动。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import sys
import time
import zipfile
from pathlib import Path

BUNDLE = "cc.novelia.ios.architecture-validation"
BOOK_TITLE = "潮汐与灯塔：旧港纪事"
TARGET_CHAPTER_FRAGMENT = "第五章 十一月十七日"
DEFAULT_DEVICE = "F287AAED-34F9-4D14-B111-270CD8EC6531"
DEFAULT_APP = "/private/tmp/novelia-validation-build/Build/Products/Debug-iphonesimulator/Novelia.app"
DEFAULT_OUT = "/private/tmp/novelia-toc-ui-baseline"

# 目录结构：level 以 preorder 展平后由树的深度决定。
OUTLINE = [
    {
        "title": "第一卷 旧港潮声：那些被潮水带走的名字", "key": "v1-00", "words": 260,
        "children": [
            {"title": "第一章 雾还没散，码头上的第一封信已经潮了", "key": "c01", "words": 900},
            {"title": "第二章 旧钟楼里不肯停摆的十二年", "key": "c02", "words": 1100},
            {
                "title": "第一辑 潮汐与灯火交错的年代", "key": "v1-p1", "words": 160,
                "children": [
                    {"title": "第三章 在灯塔熄灭之前，我们沿着防波堤一直走到天亮", "key": "c03", "words": 1500},
                    {"title": "第四章 盐风、纸鸢与一封没有署名的回信", "key": "c04", "words": 1000},
                    {
                        "title": "第二辑 灯塔守夜人的手记：关于潮位、旧约与失踪者的全部记录",
                        "key": "v1-p2", "words": 140,
                        "children": [
                            {"title": "第五章 十一月十七日，港湾入口的第三盏灯没有亮", "key": "c05", "words": 1250},
                            {"title": "第六章 那本被海水泡皱的航海日志里，夹着一张褪色的船票", "key": "c06", "words": 800},
                        ],
                    },
                ],
            },
            {"title": "第七章 潮退以后，滩涂上只剩下半枚铜纽扣", "key": "c07", "words": 950},
            {"title": "第八章 渡口茶棚里的老人说，他等的那班船三十年前就沉了", "key": "c08", "words": 1200},
            {
                "title": "第三辑 归航前夜与一封迟到的电报", "key": "v1-p3", "words": 120,
                "children": [
                    {"title": "第九章 电报局的玻璃窗下，有人用铅笔写下了她的名字", "key": "c09", "words": 850},
                    {"title": "第十章 黎明前的最后一次值更", "key": "c10", "words": 1100},
                ],
            },
        ],
    },
    {
        "title": "第二卷 盐与星之间的漫长航线", "key": "v2-00", "words": 240,
        "children": [
            {"title": "第十一章 起锚日，风从西南方向来", "key": "c11", "words": 1000},
            {"title": "第十二章 甲板上的数星人", "key": "c12", "words": 1200},
            {"title": "第十三章 那座只在退潮时出现的礁石岛", "key": "c13", "words": 1100},
            {"title": "第十四章 船舱里传来很轻的歌声，像是有人在念一封很长的信", "key": "c14", "words": 1600},
            {"title": "第十五章 风暴前夜，船钟敲了十三下", "key": "c15", "words": 1400},
            {"title": "第十六章 淡水将尽时，我们望见了另一艘船的桅灯", "key": "c16", "words": 1200},
            {"title": "第十七章 无名港口的海关旧账", "key": "c17", "words": 900},
            {"title": "第十八章 返航途中，海面平静得让人不安", "key": "c18", "words": 1500},
        ],
    },
    {
        "title": "第三卷 潮落之后仍需记住的事", "key": "v3-00", "words": 220,
        "children": [
            {"title": "第十九章 给后来者的第一封信", "key": "c19", "words": 600},
            {"title": "第二十章 那些没有写进地方志的名字", "key": "c20", "words": 800},
            {"title": "第二十一章 旧码头遗址上的新碑", "key": "c21", "words": 700},
            {"title": "第二十二章 潮汐表之外的一天", "key": "c22", "words": 900},
            {"title": "第二十三章 回信：致仍在海边等船的人", "key": "c23", "words": 750},
            {"title": "第二十四章 尾声：灯塔熄灭之前，最后一班岗", "key": "c24", "words": 1100},
        ],
    },
]

PARAGRAPHS = [
    "海风从防波堤外吹来，带着盐粒和旧木头的味道。远处灯塔的光缓慢扫过水面，像谁用一支很旧的笔，在夜色里反复描着同一行字。",
    "码头边的石阶上还留着退潮后的水痕。老人把烟斗在鞋底敲了敲，说这条港最热闹的时候，一夜能进来十几条挂白帆的船。",
    "钟楼的声音穿过窄巷，落在每一扇半开的木窗上。有人在窗后翻动一册泛黄的账本，纸页发出很轻的响声，像潮水退去时沙滩的回应。",
    "她把信纸折成四折，夹进那本被海水泡皱的航海日志。最后一页的墨迹已经晕开，只能辨认出日期和一枚模糊的指印。",
    "天色将明未明，港湾入口只剩下一盏灯。值夜的人倚着栏杆，听见远处传来汽笛的长鸣，那声音在水面上散开，又慢慢沉下去。",
    "摊开的潮汐表上，十一月十七日被铅笔圈了很多遍。旁边写着一行小字：若风从西南来，第三盏灯应当在日落前点亮。",
    "渡口的茶棚换了新的竹帘。老人说，从前有人在这里等一班永远不会靠岸的船，后来茶棚拆了又建，那人的位置一直空着。",
    "电报局的玻璃窗被雨水敲得发亮。柜台上的发报机还在响，一串短促的滴答声里，藏着从很远的海上寄来的消息。",
]


def esc(text: str) -> str:
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def count_words(text: str) -> int:
    """与 BookWordCount 近似的中文/西文混排字数口径，用于核对夹具统计是否接近目标。"""
    total = 0
    in_word = False
    for ch in text:
        if ch.isspace():
            in_word = False
        elif "\u2e80" <= ch <= "\u9fff" or "\u3000" <= ch <= "\u303f" or "\uff00" <= ch <= "\uffef":
            total += 1
            in_word = False
        elif ch in "·‐–—―‘’‚‛“”„‟…":
            if not in_word:
                total += 1
        else:
            if not in_word:
                total += 1
                in_word = True
    return total


def html_word_count(html: str) -> int:
    import re
    text = re.sub(r"(?is)<head\b.*?</head\s*>", " ", html)
    text = re.sub(r"(?s)<[^>]+>", " ", text)
    text = text.replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">")
    return count_words(text)


def flatten_outline():
    flat = []

    def walk(items, level, parent):
        for it in items:
            index = len(flat)
            flat.append({
                "index": index, "title": it["title"], "key": it["key"], "level": level,
                "word_target": it.get("words", 0), "has_children": bool(it.get("children")),
                "parent": parent,
            })
            if it.get("children"):
                walk(it["children"], level + 1, index)

    walk(OUTLINE, 0, None)
    return flat


def nav_ol(items) -> str:
    rows = ["<ol>"]
    for it in items:
        rows.append('<li><a href="%s.xhtml">%s</a>' % (it["key"], esc(it["title"])))
        if it.get("children"):
            rows.append(nav_ol(it["children"]))
        rows.append("</li>")
    rows.append("</ol>")
    return "\n".join(rows)


def chapter_html(title: str, key: str, words: int, index: int) -> str:
    body = ["<h1>" + esc(title) + "</h1>"]
    # 每章从不同段落起笔，但内容与长度完全确定。
    n = 0
    while True:
        joined = "\n".join(body)
        current = html_word_count(joined)
        if current >= words:
            break
        para = PARAGRAPHS[(index + n) % len(PARAGRAPHS)]
        body.append("<p>" + esc(para) + "</p>")
        n += 1
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN" lang="zh-CN">\n'
        "<head><title>" + esc(title) + '</title><link rel="stylesheet" type="text/css" href="style.css"/></head>\n'
        "<body>\n" + "\n".join(body) + "\n</body>\n</html>\n"
    )


STYLE_CSS = """body { margin: 8pt; line-height: 1.7; }
h1 { font-size: 1.35em; font-weight: bold; margin: 0 0 1em 0; }
p { text-indent: 2em; margin: 0 0 0.7em 0; }
"""


def build_epub(path: Path) -> dict:
    flat = flatten_outline()
    path.parent.mkdir(parents=True, exist_ok=True)
    files = {}
    counts = {}
    for it in flat:
        html = chapter_html(it["title"], it["key"], it["word_target"], it["index"])
        files[it["key"] + ".xhtml"] = html
        counts[it["key"]] = html_word_count(html)

    nav = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" '
        'xml:lang="zh-CN" lang="zh-CN">\n<head><title>目录</title></head>\n<body>\n'
        '<nav epub:type="toc" id="toc">\n' + nav_ol(OUTLINE) + "\n</nav>\n</body>\n</html>\n"
    )
    files["nav.xhtml"] = nav
    files["style.css"] = STYLE_CSS

    manifest = ['<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
                '<item id="css" href="style.css" media-type="text/css"/>']
    spine = []
    for it in flat:
        manifest.append('<item id="%s" href="%s.xhtml" media-type="application/xhtml+xml"/>' % (it["key"], it["key"]))
        spine.append('<itemref idref="%s"/>' % it["key"])
    opf = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">\n'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\n'
        '<dc:identifier id="book-id">urn:uuid:novelia-toc-ui-regression-0001</dc:identifier>\n'
        "<dc:title>" + esc(BOOK_TITLE) + "</dc:title>\n"
        "<dc:creator>Novelia 目录抽屉视觉回归夹具</dc:creator>\n"
        "<dc:language>zh-CN</dc:language>\n"
        '<meta property="dcterms:modified">2026-12-20T00:00:00Z</meta>\n'
        "</metadata>\n<manifest>\n" + "\n".join(manifest) + "\n</manifest>\n<spine>\n"
        + "\n".join(spine) + "\n</spine>\n</package>\n"
    )
    files["content.opf"] = opf
    files["META-INF/container.xml"] = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\n'
        "<rootfiles>\n"
        '<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>\n'
        "</rootfiles>\n</container>\n"
    )

    with zipfile.ZipFile(path, "w") as z:
        # mimetype 必须是第一项且不压缩。
        zi = zipfile.ZipInfo("mimetype", date_time=(2026, 12, 20, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_STORED
        z.writestr(zi, "application/epub+zip")
        for name, data in files.items():
            if name.startswith("META-INF/"):
                zi = zipfile.ZipInfo(name, date_time=(2026, 12, 20, 0, 0, 0))
                zi.compress_type = zipfile.ZIP_DEFLATED
                z.writestr(zi, data)
            else:
                zi = zipfile.ZipInfo("OEBPS/" + name, date_time=(2026, 12, 20, 0, 0, 0))
                zi.compress_type = zipfile.ZIP_DEFLATED
                z.writestr(zi, data)

    sha = hashlib.sha256(path.read_bytes()).hexdigest()
    return {"path": str(path), "sha256": sha, "bytes": path.stat().st_size,
            "entries": flat, "word_counts": counts}


# ---------------------------------------------------------------------------
# 临时 XCUITest 工程（不写入 repo）
# ---------------------------------------------------------------------------

SWIFT_TEST = r'''import XCTest

final class TapTests: XCTestCase {
    let bundleID = "cc.novelia.ios.architecture-validation"
    let targetFragment = "第五章 十一月十七日"

    func fdict(_ f: CGRect) -> [String: Double] {
        return ["x": Double(f.minX), "y": Double(f.minY), "w": Double(f.width), "h": Double(f.height)]
    }

    func snapshot(_ app: XCUIApplication, _ state: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = state
        shot.lifetime = .keepAlways
        add(shot)

        // 全屏抽屉可能不在根快照中，按类型选取元素，每个元素只请求一次快照。
        var fields: [[String: Any]] = []
        var buttons: [[String: Any]] = []
        var texts: [[String: Any]] = []
        func collect(_ e: XCUIElementSnapshot) {
            let info: [String: Any] = ["label": e.label, "identifier": e.identifier,
                "selected": e.isSelected, "enabled": e.isEnabled, "frame": fdict(e.frame),
                "value": e.value as? String ?? "", "placeholder": e.placeholderValue ?? ""]
            switch e.elementType {
            case .button: buttons.append(info)
            case .textField: fields.append(info)
            case .staticText: texts.append(info)
            default: break
            }
        }
        do {
            for element in app.textFields.allElementsBoundByIndex + app.buttons.allElementsBoundByIndex {
                collect(try element.snapshot())
            }
        } catch { XCTFail("无法读取目录快照：\(error)") }
        let payload: [String: Any] = ["state": state, "screen": fdict(app.frame),
                                      "textFields": fields, "buttons": buttons, "staticTexts": texts]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) {
            print("TOC_METRIC " + line)
        }
        let hier = XCTAttachment(string: app.debugDescription)
        hier.name = "hierarchy_" + state
        hier.lifetime = .keepAlways
        add(hier)
    }

    func waitReaderReady(_ app: XCUIApplication) {
        let toc = app.buttons["目录"].firstMatch
        if !toc.waitForExistence(timeout: 90) {
            XCTFail("Reader did not become ready")
            return
        }
        sleep(2)
    }

    func quickShot(_ app: XCUIApplication, _ state: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = state
        shot.lifetime = .keepAlways
        add(shot)
        print("TOC_QUICK state=\(state) locate=\(app.buttons["定位当前章"].exists)")
    }

    func tocTabButton(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        let all = app.buttons.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex
        if let tab = all.first(where: { $0.exists && $0.frame.minY > 100 && $0.frame.minY < 200 }) { return tab }
        return app.buttons[title].firstMatch
    }

    func waitDisappear(_ element: XCUIElement, timeout: TimeInterval = 5) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: timeout), .completed, "Expected element to disappear: \(element)")
    }

    func openTOC(_ app: XCUIApplication) {
        var toc = app.buttons["目录"].firstMatch
        if !toc.exists || !toc.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            sleep(1)
            toc = app.buttons["目录"].firstMatch
        }
        XCTAssertTrue(toc.waitForExistence(timeout: 15), "Missing 目录 button")
        toc.tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 20), "TOC drawer did not open")
        sleep(2)
    }

    func testTOCDrawerBaseline() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleID)
        app.launchArguments = ["-openEPUBPrototype", "-appThemeColor", "novelia", "-appPaperStyle", "gray"]
        app.launch()
        waitReaderReady(app)
        openTOC(app)

        // 首次运行：当前章节是卷首（spine 0）。用“全部展开 + 搜索”跳到三级嵌套的第五章，
        // 让阅读位置落在该子章节上；随后重启 App 即得到“默认当前章在分卷子章节”的初态。
        let target = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", targetFragment)).firstMatch
        if !target.exists {
            let expand = app.buttons["全部展开"].firstMatch
            if expand.waitForExistence(timeout: 6) { expand.tap(); sleep(1) }
            let field = app.textFields.firstMatch
            field.tap()
            field.typeText("第五章 十一月十七日")
            sleep(2)
            let hit = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", targetFragment)).firstMatch
            XCTAssertTrue(hit.waitForExistence(timeout: 15), "Target chapter missing from search results")
            hit.tap()
            sleep(4)
            app.terminate()
            app.launchArguments = ["-openEPUBPrototype", "-appThemeColor", "novelia", "-appPaperStyle", "gray"]
            app.launch()
            waitReaderReady(app)
            openTOC(app)
        }
        XCTAssertTrue(target.waitForExistence(timeout: 15), "Nested current chapter not visible in default TOC")
        sleep(1)
        waitDisappear(app.buttons["定位当前章"])
        snapshot(app, "01_light_default")

        // 多分卷全部展开（含二、三级嵌套）的完整目录。
        let expandAll = app.buttons["全部展开"].firstMatch
        XCTAssertTrue(expandAll.waitForExistence(timeout: 10), "全部展开 button missing")
        expandAll.tap()
        sleep(2)
        waitDisappear(app.buttons["定位当前章"])
        snapshot(app, "02_light_all_expanded")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.86))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.33))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(app.buttons["定位当前章"].waitForExistence(timeout: 5))
        app.buttons["定位当前章"].tap()
        waitDisappear(app.buttons["定位当前章"])
        XCTAssertTrue(app.buttons["全部折叠"].exists)

        // 折叠：只剩三个顶层分卷，当前章隐藏，定位按钮应重新出现。
        let collapseAll = app.buttons["全部折叠"].firstMatch
        XCTAssertTrue(collapseAll.waitForExistence(timeout: 10), "全部折叠 button missing")
        collapseAll.tap()
        sleep(1)
        XCTAssertTrue(app.buttons["定位当前章"].waitForExistence(timeout: 5), "折叠隐藏当前章后定位按钮应出现")
        snapshot(app, "03_light_collapsed")
        app.buttons["定位当前章"].tap()
        sleep(2)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", targetFragment)).firstMatch.exists)
        waitDisappear(app.buttons["定位当前章"])
        quickShot(app, "03b_light_located_from_collapsed")

        // 倒序：先全部展开再切换倒序，观察卷与子章节的树形倒序；当前章滚出屏幕时按钮应出现。
        let expandAgain = app.buttons["全部展开"].firstMatch
        XCTAssertTrue(expandAgain.waitForExistence(timeout: 5))
        expandAgain.tap()
        sleep(1)
        let reverse = app.buttons["切换为倒序"].firstMatch
        XCTAssertTrue(reverse.waitForExistence(timeout: 5), "倒序 button missing")
        reverse.tap()
        sleep(2)
        XCTAssertTrue(app.buttons["定位当前章"].waitForExistence(timeout: 5), "倒序后当前章离开屏幕时定位按钮应出现")
        snapshot(app, "04_light_reversed")
        app.buttons["定位当前章"].tap()
        sleep(2)
        waitDisappear(app.buttons["定位当前章"])
        XCTAssertTrue(app.buttons["全部折叠"].exists, "定位不应收起其他卷")
        quickShot(app, "04b_light_located_after_reverse")

        // 搜索：输入关键词，观察命中、祖先与分组展开。
        let forward = app.buttons["切换为正序"].firstMatch
        if forward.exists { forward.tap(); sleep(1) }
        let field = app.textFields.firstMatch
        field.tap()
        field.typeText("灯塔")
        sleep(2)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "折叠")).firstMatch.exists)
        snapshot(app, "05_light_search")

        let clear = app.buttons["清除筛选"].firstMatch
        if clear.exists { clear.tap(); sleep(1) }
        app.textFields.firstMatch.tap()
        app.textFields.firstMatch.typeText("第二十四章")
        sleep(2)
        XCTAssertTrue(app.buttons["定位当前章"].waitForExistence(timeout: 5), "搜索隐藏当前章后应能定位回当前章")
        quickShot(app, "05b_light_search_hides_current")
        app.buttons["定位当前章"].tap()
        sleep(2)
        XCTAssertEqual(app.textFields.firstMatch.value as? String, "筛选章节或卷名…", "定位当前章应清空筛选")
        waitDisappear(app.buttons["定位当前章"])
        XCTAssertTrue(app.buttons["全部折叠"].exists)
        quickShot(app, "05c_light_search_relocated")

        // 四个分类共用抽屉顶栏；切换后回目录仍应展开并定位当前章。
        for (title, expectedNavTitle) in [("书签", "书签"), ("摘录", "摘录与笔记"), ("插图", "插图")] {
            let tab = tocTabButton(app, title)
            XCTAssertTrue(tab.waitForExistence(timeout: 5), "Missing tab \(title)")
            tab.tap()
            XCTAssertTrue(app.navigationBars[expectedNavTitle].waitForExistence(timeout: 8), "Missing \(expectedNavTitle) category")
            let contents = tocTabButton(app, "目录")
            XCTAssertTrue(contents.waitForExistence(timeout: 5)); contents.tap()
            XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 8), "目录 should return after \(title)")
            sleep(1)
        }
        waitDisappear(app.buttons["定位当前章"])
        quickShot(app, "05d_light_returned_from_tabs")
        app.terminate()

        // 深色：通过 UserDefaults 启动参数覆盖阅读外观（readerAppearance=dark）。
        app.launchArguments = ["-openEPUBPrototype", "-readerAppearance", "dark", "-appThemeColor", "novelia", "-appPaperStyle", "gray"]
        app.launch()
        waitReaderReady(app)
        openTOC(app)
        sleep(1)
        waitDisappear(app.buttons["定位当前章"])
        snapshot(app, "06_dark_default")
        let darkExpand = app.buttons["全部展开"].firstMatch
        if darkExpand.waitForExistence(timeout: 8) { darkExpand.tap(); sleep(2) }
        waitDisappear(app.buttons["定位当前章"])
        snapshot(app, "07_dark_all_expanded")
        app.terminate()

        for (name, theme, hex, size) in [
            ("08_rose", "rose", "B0465C", "UICTContentSizeCategoryL"),
            ("09_custom_large", "custom", "F8D4EF", "UICTContentSizeCategoryXXXL")
        ] {
            app.launchArguments = ["-openEPUBPrototype", "-readerAppearance", "light", "-appThemeColor", theme,
                                   "-appThemeCustomHex", hex, "-UIPreferredContentSizeCategoryName", size]
            app.launch()
            waitReaderReady(app)
            openTOC(app)
            waitDisappear(app.buttons["定位当前章"])
            snapshot(app, name)
            app.terminate()
        }
    }
}
'''

TAP_REGRESSION_SWIFT = "import SwiftUI\n@main struct TapRegressionApp: App { var body: some Scene { WindowGroup { Text(\"Novelia TOC UI harness\") } } }\n"

PBX_HEADER = "// !$*UTF8*$!\n{archiveVersion=1; classes={}; objectVersion=56; objects={"
PBX_TAIL = "}; rootObject={root}; }"


def pid(n: int) -> str:
    return "A%023X" % n


def make_xcode_project(root: Path):
    root.mkdir(parents=True, exist_ok=True)
    (root / "TapRegression.swift").write_text(TAP_REGRESSION_SWIFT)
    (root / "TapTests.swift").write_text(SWIFT_TEST)
    objs = []

    def obj(n, text):
        objs.append(pid(n) + " = {" + text + "};")

    obj(1, "isa=PBXProject; buildConfigurationList=" + pid(20) + '; compatibilityVersion="Xcode 14.0"; mainGroup=' + pid(2) + "; productRefGroup=" + pid(3) + '; projectDirPath=""; projectRoot=""; targets=(' + pid(10) + "," + pid(11) + ");")
    obj(2, "isa=PBXGroup; children=(" + pid(4) + "," + pid(5) + "," + pid(3) + '); sourceTree="<group>";')
    obj(3, 'isa=PBXGroup; name=Products; children=(' + pid(6) + "," + pid(7) + '); sourceTree="<group>";')
    obj(4, 'isa=PBXFileReference; lastKnownFileType=sourcecode.swift; path=TapRegression.swift; sourceTree="<group>";')
    obj(5, 'isa=PBXFileReference; lastKnownFileType=sourcecode.swift; path=TapTests.swift; sourceTree="<group>";')
    obj(6, 'isa=PBXFileReference; explicitFileType=wrapper.application; path=TapRegression.app; sourceTree=BUILT_PRODUCTS_DIR;')
    obj(7, 'isa=PBXFileReference; explicitFileType=wrapper.cfbundle; path=TapTests.xctest; sourceTree=BUILT_PRODUCTS_DIR;')
    obj(8, "isa=PBXBuildFile; fileRef=" + pid(4) + ";")
    obj(9, "isa=PBXBuildFile; fileRef=" + pid(5) + ";")
    obj(10, 'isa=PBXNativeTarget; name=TapRegression; productName=TapRegression; productReference=' + pid(6) + '; productType="com.apple.product-type.application"; buildConfigurationList=' + pid(21) + "; buildPhases=(" + pid(12) + "); dependencies=();")
    obj(11, 'isa=PBXNativeTarget; name=TapTests; productName=TapTests; productReference=' + pid(7) + '; productType="com.apple.product-type.bundle.ui-testing"; buildConfigurationList=' + pid(22) + "; buildPhases=(" + pid(13) + "); dependencies=(" + pid(15) + ");")
    obj(12, "isa=PBXSourcesBuildPhase; buildActionMask=2147483647; files=(" + pid(8) + "); runOnlyForDeploymentPostprocessing=0;")
    obj(13, "isa=PBXSourcesBuildPhase; buildActionMask=2147483647; files=(" + pid(9) + "); runOnlyForDeploymentPostprocessing=0;")
    obj(14, "isa=PBXContainerItemProxy; containerPortal=" + pid(1) + "; proxyType=1; remoteGlobalIDString=" + pid(10) + "; remoteInfo=TapRegression;")
    obj(15, "isa=PBXTargetDependency; target=" + pid(10) + "; targetProxy=" + pid(14) + ";")
    settings = ('SWIFT_VERSION=5.0; SDKROOT=iphonesimulator; IPHONEOS_DEPLOYMENT_TARGET=17.0; CODE_SIGNING_ALLOWED=NO; '
                'GENERATE_INFOPLIST_FILE=YES; TARGETED_DEVICE_FAMILY="1,2"; PRODUCT_NAME="$(TARGET_NAME)"; ')
    obj(30, "isa=XCBuildConfiguration; name=Debug; buildSettings={" + settings + "};")
    obj(31, "isa=XCBuildConfiguration; name=Debug; buildSettings={" + settings + 'PRODUCT_BUNDLE_IDENTIFIER="cc.novelia.toc-ui-regression"; INFOPLIST_KEY_UILaunchScreen_Generation=YES;' + "};")
    obj(32, "isa=XCBuildConfiguration; name=Debug; buildSettings={" + settings + 'PRODUCT_BUNDLE_IDENTIFIER="cc.novelia.toc-ui-regression.tests"; TEST_TARGET_NAME=TapRegression;' + "};")
    for n, c in [(20, 30), (21, 31), (22, 32)]:
        obj(n, "isa=XCConfigurationList; buildConfigurations=(" + pid(c) + "); defaultConfigurationIsVisible=0; defaultConfigurationName=Debug;")

    proj = root / "TapRegression.xcodeproj"
    proj.mkdir(exist_ok=True)
    (proj / "project.pbxproj").write_text(PBX_HEADER + "".join(objs) + "}; rootObject=" + pid(1) + "; }")
    xcs = proj / "xcshareddata/xcschemes"
    xcs.mkdir(parents=True, exist_ok=True)

    def ref(n, name):
        return ('<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="' + pid(n)
                + '" BuildableName="' + name + '" BlueprintName="' + name.split(".")[0]
                + '" ReferencedContainer="container:TapRegression.xcodeproj"/>')

    scheme = (
        '<?xml version="1.0" encoding="UTF-8"?><Scheme version="1.3">'
        '<BuildAction parallelizeBuildables="YES"><BuildActionEntries>'
        '<BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES">' + ref(10, "TapRegression.app") + "</BuildActionEntry>"
        '<BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">' + ref(11, "TapTests.xctest") + "</BuildActionEntry>"
        '</BuildActionEntries></BuildAction><TestAction buildConfiguration="Debug" shouldUseLaunchSchemeArgsEnv="YES"><Testables>'
        '<TestableReference skipped="NO">' + ref(11, "TapTests.xctest") + "</TestableReference></Testables></TestAction></Scheme>"
    )
    (xcs / "TapTests.xcscheme").write_text(scheme)
    return proj


# ---------------------------------------------------------------------------
# Orchestration
# ---------------------------------------------------------------------------

def run(cmd, **kw):
    print("$", " ".join(str(c) for c in cmd), flush=True)
    kw.setdefault("text", True)
    return subprocess.run(cmd, **kw)


def export_attachments(result_bundle: Path, out: Path):
    dest = out / "attachments_raw"
    if dest.exists():
        shutil.rmtree(dest)
    dest.mkdir(parents=True, exist_ok=True)
    r = run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(result_bundle),
             "--output-path", str(dest)], capture_output=True)
    print(r.stdout[-2000:], r.stderr[-2000:], flush=True)
    if r.returncode != 0:
        print("xcresulttool export attachments failed", r.returncode)
        return []
    manifest_path = dest / "manifest.json"
    manifest = json.loads(manifest_path.read_text()) if manifest_path.exists() else []
    return manifest


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--device", default=DEFAULT_DEVICE)
    ap.add_argument("--app", default=DEFAULT_APP)
    ap.add_argument("--out", default=DEFAULT_OUT)
    ap.add_argument("--skip-run", action="store_true", help="Only regenerate fixture and XCUITest project")
    ap.add_argument("--restore-sample", action="store_true", help="Restore prototype-sample.epub backup after the run (default: keep fixture)")
    args = ap.parse_args()

    out = Path(args.out)
    if not str(out.resolve()).startswith("/private/tmp/"):
        raise SystemExit("--out must be under /private/tmp to avoid touching repo files")
    out.mkdir(parents=True, exist_ok=True)

    app = Path(args.app)
    info = plistlib.loads((app / "Info.plist").read_bytes())
    if info.get("CFBundleIdentifier") != BUNDLE:
        raise SystemExit("Requires the dedicated architecture-validation Novelia.app bundle")
    exe_hash = hashlib.sha256((app / info["CFBundleExecutable"]).read_bytes()).hexdigest()

    # 1) 合成 EPUB
    fixture_dir = out / "fixture"
    fixture = fixture_dir / "novelia-toc-regression.epub"
    fixture_info = build_epub(fixture)
    (fixture_dir / "fixture.json").write_text(json.dumps(fixture_info, ensure_ascii=False, indent=2))

    # 2) 启动模拟器并安装 App（保留数据，以便重复运行时保留阅读位置；首次运行会自行 seed）
    run(["xcrun", "simctl", "boot", args.device], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    run(["xcrun", "simctl", "bootstatus", args.device, "-b"], check=True)
    run(["xcrun", "simctl", "install", args.device, str(app)], check=True)
    run(["xcrun", "simctl", "terminate", args.device, BUNDLE], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # 强制浅色系统外观；深色通过 readerAppearance 启动参数覆盖，不改系统状态。
    run(["xcrun", "simctl", "ui", args.device, "appearance", "light"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    run(["xcrun", "simctl", "ui", args.device, "increase_contrast", "disabled"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    data_root = Path(subprocess.check_output(
        ["xcrun", "simctl", "get_app_container", args.device, BUNDLE, "data"], text=True).strip())
    sample = data_root / "Documents" / "prototype-sample.epub"
    sample.parent.mkdir(parents=True, exist_ok=True)
    previous = sample.read_bytes() if sample.exists() else None
    (fixture_dir / "previous-prototype-sample.epub").write_bytes(previous) if previous is not None else None
    shutil.copyfile(fixture, sample)

    # 3) 临时 XCUITest 工程
    xcode_dir = out / "xcode"
    existing = xcode_dir.exists()
    if existing:
        shutil.rmtree(xcode_dir)
    proj = make_xcode_project(xcode_dir)

    result = {
        "generatedAt": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "device": args.device, "app": str(app), "appExecutableSHA256": exe_hash,
        "bundleIdentifier": BUNDLE, "out": str(out),
        "fixture": {"path": str(fixture), "sha256": fixture_info["sha256"], "bytes": fixture_info["bytes"]},
        "sourceState": {},
    }
    for rel in ["iOSApp/Features/Reader/ReaderChromeSupport.swift"]:
        p = Path(__file__).resolve().parents[1] / rel
        if p.exists():
            result["sourceState"][rel] = {"mtime": int(p.stat().st_mtime), "sha256": hashlib.sha256(p.read_bytes()).hexdigest()}

    if args.skip_run:
        print("Prepared fixture + XCUITest project:", out)
        return

    # 4) 运行测试
    result_bundle = out / "result.xcresult"
    if result_bundle.exists():
        shutil.rmtree(result_bundle)
    derived = out / "DerivedData"
    log_path = out / "test.log"
    cmd = ["xcodebuild", "-project", str(proj), "-scheme", "TapTests",
           "-destination", "platform=iOS Simulator,id=" + args.device,
           "-derivedDataPath", str(derived), "-resultBundlePath", str(result_bundle),
           "-parallel-testing-enabled", "NO", "test"]
    with log_path.open("w") as log:
        rc = subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT).returncode
    print("xcodebuild exit:", rc, "log:", log_path, flush=True)

    # 5) 导出 attachments
    manifest = export_attachments(result_bundle, out)
    shots_dir = out / "screenshots"
    hier_dir = out / "hierarchies"
    for d in (shots_dir, hier_dir):
        if d.exists():
            shutil.rmtree(d)
        d.mkdir(parents=True, exist_ok=True)

    shot_map = {}
    hier_map = {}
    rows = []
    for group in manifest if isinstance(manifest, list) else manifest.get("attachments", []):
        if isinstance(group, dict) and isinstance(group.get("attachments"), list):
            rows.extend(group["attachments"])
        elif isinstance(group, dict):
            rows.append(group)
    import re
    for row in rows:
        exported = row.get("exportedFileName")
        name = row.get("suggestedHumanReadableName") or exported or ""
        base = Path(name).stem if name else ""
        src = out / "attachments_raw" / str(exported)
        if not src.exists():
            continue
        key = base[len("hierarchy_"):] if base.startswith("hierarchy_") else base
        key = re.sub(r"_\d+_[0-9A-Fa-f-]{36}$", "", key)
        if not re.match(r"^\d{2}[a-z]?_[a-z0-9_]+$", key):
            continue
        if src.suffix.lower() == ".png":
            dest = shots_dir / (key + ".png")
            shutil.copyfile(src, dest)
            shot_map[key] = str(dest)
        elif base.startswith("hierarchy_"):
            dest = hier_dir / (key + ".txt")
            shutil.copyfile(src, dest)
            hier_map[key] = str(dest)

    # 6) 解析 TOC_METRIC
    metrics = {}
    for line in log_path.read_text(errors="replace").splitlines():
        i = line.find("TOC_METRIC ")
        if i >= 0:
            try:
                payload = json.loads(line[i + len("TOC_METRIC "):])
                metrics[payload["state"]] = payload
            except Exception as exc:
                print("bad TOC_METRIC:", exc)

    result["screenshots"] = shot_map
    result["hierarchies"] = hier_map
    result["metrics"] = metrics
    result["xcodebuildExit"] = rc
    result["log"] = str(log_path)
    (out / "metrics.json").write_text(json.dumps(metrics, ensure_ascii=False, indent=2))

    # 摘要：关键元素 frame 与空白。
    summary = {}
    titles_by_compact = {}
    for e in fixture_info["entries"]:
        titles_by_compact["".join(e["title"].split())] = e
    for state, m in metrics.items():
        buttons = m.get("buttons", [])
        fields = m.get("textFields", [])
        screen = m.get("screen", {})
        search = next((f for f in fields if "筛选" in f.get("placeholder", "") or "筛选" in f.get("label", "")), None)
        if search is None and fields:
            search = fields[0]
        rows = []
        for b in buttons:
            lbl = "".join(b.get("label", "").split())
            if b.get("label", "").startswith("折叠") or b.get("label", "").startswith("展开"):
                continue
            hits = [e for k, e in titles_by_compact.items() if k and (k in lbl or lbl.startswith(k))]
            if hits:
                rows.append({"label": b["label"], "frame": b["frame"], "selected": b["selected"], "index": hits[0]["index"], "level": hits[0]["level"]})
        rows.sort(key=lambda x: x["frame"]["y"])
        if search:
            sf = search["frame"]
            below = [r for r in rows if r["frame"]["y"] + r["frame"]["h"] > sf["y"] + sf["h"] - 1]
            first = min(below, key=lambda r: r["frame"]["y"]) if below else None
            gap = round(first["frame"]["y"] - (sf["y"] + sf["h"]), 2) if first else None
        else:
            first = None; gap = None
        cur = [r for r in rows if r["selected"]]
        loc = next((b for b in buttons if b.get("label") == "定位当前章"), None)
        summary[state] = {
            "screen": screen,
            "searchFrame": search["frame"] if search else None,
            "searchPlaceholder": search.get("placeholder") if search else None,
            "firstRow": first,
            "gapSearchFieldBottomToFirstRowTop": gap,
            "currentRows": cur,
            "locateButtonFrame": loc["frame"] if loc else None,
            "rowCount": len(rows),
        }
    result["summary"] = summary
    (out / "report.json").write_text(json.dumps(result, ensure_ascii=False, indent=2))

    # Markdown 速览
    md = ["# Novelia 目录抽屉视觉基线（合成 EPUB）", "",
          "- device: %s" % args.device,
          "- app: %s" % args.app,
          "- app executable sha256: %s" % exe_hash,
          "- fixture: %s (%s bytes, sha256 %s)" % (fixture, fixture_info["bytes"], fixture_info["sha256"]),
          "- xcodebuild exit: %s" % rc, "",
          "## 截图", ""]
    for k in sorted(shot_map):
        md.append("- %s: %s" % (k, shot_map[k]))
    md += ["", "## 关键 frame（pt，来自 XCUITest）", ""]
    md.append("| state | search field (x,y,w,h) | first row | gap | current | locate |")
    md.append("|---|---|---|---|---|---|")
    for st in sorted(summary):
        s = summary[st]
        sf = s["searchFrame"]
        fr = s["firstRow"]
        md.append("| %s | %s | %s | %s | %s | %s |" % (
            st, sf,
            (fr["label"][:40] + " " + str(fr["frame"])) if fr else None,
            s["gapSearchFieldBottomToFirstRowTop"],
            [c["label"][:30] for c in s["currentRows"]],
            s["locateButtonFrame"]))
    (out / "report.md").write_text("\n".join(md) + "\n")

    # 7) restore / cleanup
    run(["xcrun", "simctl", "terminate", args.device, BUNDLE], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if args.restore_sample:
        if previous is None:
            sample.unlink(missing_ok=True)
        else:
            sample.write_bytes(previous)

    print("report:", out / "report.json")
    print("screenshots:", len(shot_map), "metrics:", len(metrics), "xcodebuild exit:", rc)
    if rc != 0:
        sys.exit(rc)


if __name__ == "__main__":
    main()
