#!/usr/bin/env python3
"""书签丝带与下拉增删的端到端 UI 回归（Readium 平移／卷页）。

复用 test_api_architecture_ui.py 的 --epub-pagination 夹具（分页连续性，PAGE_001…PAGE_060，
每页 5 段、每章 20 段）。覆盖用户报告的完整闭环：空白页无丝带 → 下拉添加 → 丝带出现 →
翻页丝带消失（不误显）→ 翻回丝带跟随 → 下拉删除 → 再拉可重新添加／删除。
并验证竖直下拉不会被误判为翻页（swipeBegan 方向守卫），以及文字选区拖动不触发下拉书签。
运行结束后读取 App 容器的 bookmarks.json 作为地面真值：所有写入都应落在稳定的首页进度，
且每次闭环以删除收尾（无残留活书签）。模拟器通过不代表真机通过。
"""
from pathlib import Path
import sys
base = Path(__file__).with_name('test_api_architecture_ui.py')
source = base.read_text()
methods = r'''
     func openBookmarkBook(curl: Bool) -> XCUIApplication {
      continueAfterFailure = false
      XCUIDevice.shared.orientation = .portrait
      let app = XCUIApplication(bundleIdentifier:"cc.novelia.ios.architecture-validation")
      app.launchArguments = ["-architectureValidation","-architectureReadium","-architecturePagination","-reader.readiumPageCurl.v1", curl ? "YES":"NO"]
      app.launch()
      let book = app.staticTexts["分页连续性"].firstMatch
      XCTAssertTrue(book.waitForExistence(timeout:20)); book.tap()
      if app.buttons["library-detail-read"].waitForExistence(timeout:2) { app.buttons["library-detail-read"].tap() }
      XCTAssertTrue(app.webViews.staticTexts["PAGE_001"].firstMatch.waitForExistence(timeout:30))
      sleep(3)
      let probe = app.staticTexts["readium-validation-visible-paragraphs"]
      XCTAssertTrue(probe.waitForExistence(timeout:20))
      let ready = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in !self.visibleParagraphs(app).isEmpty }, object:nil)
      XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:20),.completed)
      if curl { waitForBookmarkCurl(app) }
      // 隐藏工具栏，让正文占满全屏后再做手势（与真实阅读下拉一致，避免顶/底栏拦截拖动）。
      if app.buttons["阅读菜单"].firstMatch.exists {
       app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
       let hidden = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in !app.buttons["阅读菜单"].firstMatch.exists }, object:nil)
       _ = XCTWaiter.wait(for:[hidden],timeout:5)
      }
      sleep(1)
      return app
     }
     func waitForBookmarkCurl(_ app: XCUIApplication) {
      let state = app.staticTexts["readium-validation-curl-state"]
      XCTAssertTrue(state.waitForExistence(timeout:20))
      let ready = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in state.label == "ready" }, object:nil)
      XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:30),.completed, "Curl must settle: \(state.label)")
     }
     func visibleParagraphs(_ app: XCUIApplication) -> [Int] {
      let probe = app.staticTexts["readium-validation-visible-paragraphs"]
      guard let data = probe.label.data(using:.utf8), let values = try? JSONSerialization.jsonObject(with:data) as? [Int] else { return [] }
      return values.sorted()
     }
     func bookmarkRibbonExists(_ app: XCUIApplication) -> Bool {
      app.descendants(matching:.any)["reader-bookmark-indicator"].exists
     }
     /// 下拉一次，返回 (added, deleted)；轮询捕获先出现的胶囊（胶囊仅存活 1.5s，不能先等另一种）。
     func pullBookmark(_ app: XCUIApplication, _ name: String) -> (added: Bool, deleted: Bool) {
      let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.30))
      let end = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.85))
      start.press(forDuration:0.05, thenDragTo:end, withVelocity:.slow, thenHoldForDuration:0.7)
      var added = false, deleted = false
      let deadline = Date().addingTimeInterval(3)
      while Date() < deadline {
       if app.staticTexts["已添加书签"].exists { added = true; break }
       if app.staticTexts["已删除书签"].exists { deleted = true; break }
       usleep(100000)
      }
      print("BOOKMARK_PULL \(name): added=\(added) deleted=\(deleted) ribbon=\(bookmarkRibbonExists(app)) visible=\(visibleParagraphs(app))")
      let shot = XCTAttachment(screenshot:XCUIScreen.main.screenshot()); shot.name = "bookmark-\(name)"; shot.lifetime = .keepAlways; add(shot)
      sleep(2)
      return (added, deleted)
     }
     func turnBookmarkPage(_ app: XCUIApplication, forward: Bool, curl: Bool) {
      let probe = app.staticTexts["readium-validation-visible-paragraphs"]
      let before = probe.label
      app.coordinate(withNormalizedOffset:CGVector(dx:forward ? 0.85:0.15, dy:0.5)).tap()
      let changed = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in probe.label != before && !self.visibleParagraphs(app).isEmpty }, object:nil)
      XCTAssertEqual(XCTWaiter.wait(for:[changed],timeout:15),.completed, "Page turn did not settle")
      if curl { waitForBookmarkCurl(app) } else { sleep(1) }
     }
     // 平移引擎：丝带由 SwiftUI 浮层绘制，可直接断言显隐。
     func testReadiumPanBookmarkFullLoop() {
      let app = openBookmarkBook(curl:false); defer { app.terminate() }
      XCTAssertFalse(bookmarkRibbonExists(app), "Blank first page must not show a ribbon")
      var r = pullBookmark(app, "pan-add"); XCTAssertTrue(r.added); XCTAssertFalse(r.deleted)
      XCTAssertTrue(bookmarkRibbonExists(app), "Ribbon must appear after adding")
      let page1 = visibleParagraphs(app)
      turnBookmarkPage(app, forward:true, curl:false)
      XCTAssertFalse(bookmarkRibbonExists(app), "Next page has no bookmark; ribbon must not false-display")
      turnBookmarkPage(app, forward:false, curl:false)
      XCTAssertEqual(visibleParagraphs(app), page1, "Must return to the first page")
      XCTAssertTrue(bookmarkRibbonExists(app), "Ribbon must follow back to the bookmarked page")
      r = pullBookmark(app, "pan-delete"); XCTAssertTrue(r.deleted); XCTAssertFalse(r.added)
      XCTAssertFalse(bookmarkRibbonExists(app), "Ribbon must disappear after deleting")
      r = pullBookmark(app, "pan-readd"); XCTAssertTrue(r.added, "Re-add after delete must work")
      XCTAssertTrue(bookmarkRibbonExists(app))
      r = pullBookmark(app, "pan-redelete"); XCTAssertTrue(r.deleted, "Re-delete must work (no stuck add-only state)")
      XCTAssertFalse(bookmarkRibbonExists(app))
     }
     // 卷页引擎：丝带画在纸面快照上，断言胶囊与翻页闭环；下拉本身不得翻页。
     func testReadiumCurlBookmarkFullLoop() {
      let app = openBookmarkBook(curl:true); defer { app.terminate() }
      var r = pullBookmark(app, "curl-add"); XCTAssertTrue(r.added); XCTAssertFalse(r.deleted)
      let page1 = visibleParagraphs(app)
      turnBookmarkPage(app, forward:true, curl:true)
      XCTAssertNotEqual(visibleParagraphs(app), page1)
      turnBookmarkPage(app, forward:false, curl:true)
      XCTAssertEqual(visibleParagraphs(app), page1, "Must return to the first page")
      r = pullBookmark(app, "curl-delete"); XCTAssertTrue(r.deleted); XCTAssertFalse(r.added)
      r = pullBookmark(app, "curl-readd"); XCTAssertTrue(r.added)
      XCTAssertEqual(visibleParagraphs(app), page1, "Pull must not turn the page")
      r = pullBookmark(app, "curl-redelete"); XCTAssertTrue(r.deleted)
      XCTAssertEqual(visibleParagraphs(app), page1)
     }
     // 翻页停稳后立刻下拉（不等待 Readium locator 的延迟位置回报）也必须命中当前显示页：
     // 先添加、再下拉删除，写入进度落在当前页，且丝带显隐一致。
     func testReadiumPullRightAfterTurnDeletesBookmark() {
      let app = openBookmarkBook(curl:false); defer { app.terminate() }
      let probe = app.staticTexts["readium-validation-visible-paragraphs"]
      let before = probe.label
      app.coordinate(withNormalizedOffset:CGVector(dx:0.85,dy:0.5)).tap()
      let turned = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in probe.label != before && !self.visibleParagraphs(app).isEmpty }, object:nil)
      XCTAssertEqual(XCTWaiter.wait(for:[turned],timeout:15),.completed, "Page turn did not settle")
      let page2 = visibleParagraphs(app)
      XCTAssertNotEqual(page2, [1, 2, 3, 4, 5], "Must be on the next page")
      // 翻页动画停稳后立即下拉，不等 locator 位置回调。
      var r = pullBookmark(app, "after-turn-add"); XCTAssertTrue(r.added); XCTAssertFalse(r.deleted)
      XCTAssertTrue(bookmarkRibbonExists(app), "Ribbon must appear on the live page after adding")
      r = pullBookmark(app, "after-turn-delete"); XCTAssertTrue(r.deleted, "Immediate pull after page turn must delete the bookmark on the live page"); XCTAssertFalse(r.added)
      XCTAssertFalse(bookmarkRibbonExists(app))
      XCTAssertEqual(visibleParagraphs(app), page2, "Pull must not move the page")
     }
     // 方向守卫回归：竖直下拉（含轻微水平分量）只增删书签，绝不能偷偷翻到相邻页。
     func testReadiumVerticalPullDoesNotTurnPage() {
      let app = openBookmarkBook(curl:false); defer { app.terminate() }
      let page1 = visibleParagraphs(app)
      for (name, dx) in [("vertical", 0.0), ("drift-right", 0.06), ("drift-left", -0.06)] {
       let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.25))
       let end = app.coordinate(withNormalizedOffset:CGVector(dx:0.5+dx,dy:0.85))
       start.press(forDuration:0.05, thenDragTo:end, withVelocity:.slow, thenHoldForDuration:0.7)
       _ = app.staticTexts["已添加书签"].waitForExistence(timeout:3)
       sleep(1)
       XCTAssertEqual(visibleParagraphs(app), page1, "Vertical pull \(name) must not turn the page")
       // 删回，保持首页空白，便于下一轮。
       let s2 = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.25))
       let e2 = app.coordinate(withNormalizedOffset:CGVector(dx:0.5+dx,dy:0.85))
       s2.press(forDuration:0.05, thenDragTo:e2, withVelocity:.slow, thenHoldForDuration:0.7)
       _ = app.staticTexts["已删除书签"].waitForExistence(timeout:3)
       sleep(1)
       XCTAssertEqual(visibleParagraphs(app), page1, "Delete pull \(name) must not turn the page")
      }
     }
     // 选区保护：存在文字选区时向下拖动不应触发下拉书签。
     func testReadiumSelectionDragDoesNotBookmark() {
      let app = openBookmarkBook(curl:false); defer { app.terminate() }
      app.coordinate(withNormalizedOffset:CGVector(dx:0.3,dy:0.4)).press(forDuration:0.8)
      let menu = app.buttons["拷贝"].firstMatch
      let highlight = app.menuItems["高亮"].firstMatch
      XCTAssertTrue(menu.waitForExistence(timeout:5) || highlight.exists || app.buttons["高亮"].firstMatch.exists || app.menuItems["拷贝"].firstMatch.exists, "Selection menu must appear")
      let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.3,dy:0.4))
      let end = app.coordinate(withNormalizedOffset:CGVector(dx:0.3,dy:0.85))
      start.press(forDuration:0.05, thenDragTo:end, withVelocity:.slow, thenHoldForDuration:0.5)
      sleep(1)
      XCTAssertFalse(app.staticTexts["已添加书签"].exists, "Selection drag must not add a bookmark")
      XCTAssertFalse(app.staticTexts["已删除书签"].exists, "Selection drag must not delete a bookmark")
      let shot = XCTAttachment(screenshot:app.screenshot()); shot.name = "bookmark-selection-protected"; shot.lifetime = .keepAlways; add(shot)
     }
'''
marker = '     func testReadiumMidChapterSwipesStayInChapter() {'
if source.count(marker) != 1:
    raise SystemExit('Pagination UI harness changed; update the bookmark adapter')
source = source.replace(marker, methods + marker)
if '--epub-pagination' not in sys.argv:
    sys.argv.append('--epub-pagination')
if '--only-testing' not in sys.argv:
    sys.argv += ['--only-testing','TapTests/TapTests/testReadiumPanBookmarkFullLoop',
                 '--only-testing','TapTests/TapTests/testReadiumCurlBookmarkFullLoop',
                 '--only-testing','TapTests/TapTests/testReadiumPullRightAfterTurnDeletesBookmark',
                 '--only-testing','TapTests/TapTests/testReadiumVerticalPullDoesNotTurnPage',
                 '--only-testing','TapTests/TapTests/testReadiumSelectionDragDoesNotBookmark']
namespace={'__name__':'__main__','__file__':str(base)}
exec(compile(source,str(base),'exec'),namespace)
# 地面真值：书签写入必须落在页首（ch0 分页夹具每页 0.25，只用到第 1、2 页：0 与 0.25），
# 不能落在翻页动画中途的页内偏移或上一页旧进度上；所有闭环以删除收尾，无残留活书签。
import json
root=namespace['data_root']
bm=root/'Library/Application Support/Bookmarks/bookmarks.json'
if not bm.exists():
    raise SystemExit('No bookmarks.json produced; the bookmark loop never wrote')
records=json.loads(bm.read_text())
live=[v for v in records.values() if not v.get('deleted', False)]
ch0=[v for v in records.values() if v.get('chapterIndex')==0]
progs={round(v.get('chapterProgression', -1), 4) for v in ch0}
print(f'BOOKMARK_STORE total={len(records)} live={len(live)} ch0={len(ch0)} distinct_progressions={sorted(progs)}')
assert not live, f'Bookmark loop left live bookmarks (delete failed): {live}'
assert progs <= {0.0, 0.25}, f'Bookmark writes drifted off page starts (write/query mismatch): {sorted(progs)}'
print('Bookmark store ground truth OK: page-start writes, all loops ended deleted')