#!/usr/bin/env python3
"""在独立的 App 包中，让真实 RootView 与各功能运行在完整的替代后台上。"""
from pathlib import Path
import argparse
import subprocess
import tempfile
import json
import hashlib
import plistlib
import shutil
import time
import uuid
import zipfile
import struct
import zlib
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--device', required=True)
parser.add_argument('--app', required=True, help='Built dedicated architecture-validation Novelia.app')
parser.add_argument('--epub-background-book', type=Path, help='Inspect a user-supplied EPUB background in the dedicated App only')
parser.add_argument('--speech-regressions', action='store_true', help='Run targeted speech UI scenarios')
parser.add_argument('--only-testing', action='append', help='Run one UI regression after a targeted change')
parser.add_argument('--performance', action='store_true', help='Record simulator Debug baseline metrics instead of functional UI regressions')
parser.add_argument('--library-count', type=int, choices=[0, 300, 3000], default=300)
parser.add_argument('--iterations', type=int, choices=range(2, 11), default=3)
parser.add_argument('--result-json', type=Path)
parser.add_argument('--epub-failure', choices=['archive', 'chapter', 'spine'], help='Exercise a synthetic broken EPUB in the dedicated App only')
parser.add_argument('--library-delete', action='store_true', help='Verify deletion of collapsed duplicates and nonblocking cloud failure')
parser.add_argument('--keyboard-actions', action='store_true', help='Validate real App keyboard action routing through dedicated Debug hooks; does not validate physical keyboard event delivery')
parser.add_argument('--epub-pagination', action='store_true', help='Check actual visible paragraph continuity with Readium in a synthetic EPUB')
parser.add_argument('--library-archive', action='store_true', help='Exercise library/series multi-select archive sharing in the dedicated App only')
parser.add_argument('--native-annotation', action='store_true', help='Verify text selection persists a highlight annotation (native or Readium test)')
args = parser.parse_args()
if args.library_delete and (args.library_archive or args.epub_pagination or args.epub_failure or args.performance):
    parser.error('--library-delete must run independently')
if args.epub_pagination and (args.epub_failure or args.performance or args.library_archive):
    parser.error('--epub-pagination must run independently')
if args.epub_failure and args.performance:
    parser.error('--epub-failure cannot be combined with --performance')
if args.library_archive and (args.epub_failure or args.performance):
    parser.error('--library-archive cannot be combined with --epub-failure or --performance')
if plistlib.loads((Path(args.app)/'Info.plist').read_bytes()).get('CFBundleIdentifier') != 'cc.novelia.ios.architecture-validation':
    parser.error('Requires the dedicated architecture-validation App bundle')
r = Path(tempfile.mkdtemp(prefix='NoveliaArchitectureUI-'))
# 只启动所选模拟器；安装的 App 使用独立的包标识与数据。
subprocess.run(['xcrun','simctl','boot',args.device], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
subprocess.run(['xcrun','simctl','bootstatus',args.device,'-b'], check=True)
subprocess.run(['xcrun','simctl','install',args.device,args.app], check=True)
(r/'TapRegression.swift').write_text('import SwiftUI\n@main struct TapRegressionApp: App { var body: some Scene { WindowGroup { Text("Architecture UI runner") } } }\n')
(r/'TapTests.swift').write_text(r'''import XCTest
import UIKit
final class TapTests: XCTestCase {
 let usesKeyboardActions = false
 let bundle = "cc.novelia.ios.architecture-validation"
 func start(readium: Bool = false, failSearch: Bool = false, txt: Bool = false, webUpdate: Bool = false, ambiguous: Bool = false, large: Bool = false, speechAudio: Bool = false, nativeCurl: Bool = false, paragraphMark: Bool = false) -> XCUIApplication {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation"]
  if usesKeyboardActions { app.launchArguments.append("-architectureKeyboardUIHooks") }
  if speechAudio { app.launchArguments.append("-architectureSpeechAudio") }
  if txt { app.launchArguments.append("-architectureTXT") }
  if webUpdate { app.launchArguments.append("-architectureWebEPUBUpdate") }
  if paragraphMark { app.launchArguments.append("-architectureParagraphMark") }
  if ambiguous { app.launchArguments.append("-architectureWebEPUBAmbiguous") }
  if large { app.launchArguments.append("-architectureLargeWebEPUB") }
  if failSearch { app.launchArguments.append("-architectureFailFirstSearch") }
  if readium { app.launchArguments.append("-architectureReadium") }
  if nativeCurl { app.launchArguments.append(contentsOf: ["-reader.nativePageCurl.v1", "YES"]) }
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 15))
  return app
 }
 func reveal(_ element: XCUIElement, app: XCUIApplication, up: Bool = true) {
  for _ in 0..<8 {
   if element.exists && element.isHittable { return }
   if up { app.swipeUp() } else { app.swipeDown() }
  }
  XCTAssertTrue(element.exists && element.isHittable, "Control is not reachable: \(element)")
 }
 func zeroExternalRequests(_ app: XCUIApplication) {
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].label.contains("\u{5916}\u{90e8}\u{8bf7}\u{6c42} 0"))
 }
 func openNovel(_ app: XCUIApplication) {
  app.buttons["\u{53d1}\u{73b0}"].firstMatch.tap()
  // “继续阅读”可能显示同名书，点击那里会直接进入阅读器。
  let book = app.buttons["discover-card-remote/fixture/one"].firstMatch
  XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  XCTAssertTrue(app.navigationBars["\u{4f5c}\u{54c1}\u{8be6}\u{60c5}"].waitForExistence(timeout: 10))
 }

 func revealInfo(_ element: XCUIElement, app: XCUIApplication, up: Bool = true) {
  for _ in 0..<10 {
   if element.exists { return }
   if up { app.swipeUp() } else { app.swipeDown() }
  }
  XCTAssertTrue(element.exists, "Information is not reachable: \(element)")
 }
 func readerAction(_ app: XCUIApplication, _ title: String) -> XCUIElement {
  let element = app.buttons[title].firstMatch
  if !element.exists || !element.isHittable {
   let menu = app.buttons["阅读菜单"].firstMatch
   XCTAssertTrue(menu.waitForExistence(timeout: 30)); menu.tap()
  }
  XCTAssertTrue(element.waitForExistence(timeout: 5)); return element
 }
 func finishEPUBDownload(_ app: XCUIApplication, completion: XCUIElement) {
  let issue = app.alerts["检测到 EPUB 结构问题"]
  let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in issue.exists || completion.exists }, object: nil)
  XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
  if issue.exists { issue.buttons["按原样直接入库"].tap() }
  XCTAssertTrue(completion.waitForExistence(timeout: 30))
 }
 func testLoginSheetOffersWebsiteAndNativeMethods() {
  let app = start(); defer { app.terminate() }
  app.buttons["我的"].firstMatch.tap()
  // 账号卡片的辅助功能标签还包含副标题，确认框与底层页面有同名退出按钮。
  let openLogin = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "登录 / 注册")).firstMatch
  let logout = app.buttons["退出登录"].firstMatch
  if logout.exists {
   logout.tap()
   let confirm = app.sheets.buttons["退出登录"].firstMatch
   XCTAssertTrue(confirm.waitForExistence(timeout: 5))
   confirm.tap()
  }
  XCTAssertTrue(openLogin.waitForExistence(timeout: 10))
  openLogin.tap()
  let username = app.textFields["用户名或邮箱"]
  let password = app.secureTextFields["密码"]
  XCTAssertTrue(username.waitForExistence(timeout: 10))
  XCTAssertTrue(password.exists)
  let submit = app.buttons["登录"].firstMatch
  XCTAssertFalse(submit.isEnabled)
  username.tap(); username.typeText("fixture@example.invalid")
  password.tap(); password.typeText("fixture-password")
  XCTAssertTrue(submit.isEnabled)
  let website = app.buttons["使用官网网页登录"]
  reveal(website, app: app); website.tap()
  let complete = app.buttons["完成登录"]
  XCTAssertTrue(complete.waitForExistence(timeout: 10))
  complete.tap()
  XCTAssertTrue(app.staticTexts["认证站点没有可用会话，请重新登录。"].waitForExistence(timeout: 10))
  app.buttons["返回原生登录"].tap()
  XCTAssertTrue(username.waitForExistence(timeout: 10))
  XCTAssertFalse(app.buttons["登录"].firstMatch.isEnabled)
  app.buttons["关闭"].tap()
  XCTAssertTrue(openLogin.waitForExistence(timeout: 10))
 }
 func openDownloadQueue(_ app: XCUIApplication) {
   app.buttons["书库"].firstMatch.tap()
   app.buttons["书库菜单"].firstMatch.tap()
   app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "下载队列")).firstMatch.tap()
 }
 func testDownloadQueueRelaunch() {
  let app = start(); defer { app.terminate() }
  openDownloadQueue(app)
  app.buttons["暂停调度"].firstMatch.tap()
  XCTAssertTrue(app.buttons["恢复调度"].firstMatch.waitForExistence(timeout: 5))
  app.navigationBars.buttons.element(boundBy: 0).tap()
  openNovel(app)
  app.buttons["下载"].firstMatch.tap()
  app.buttons["离线章节"].firstMatch.tap()
  app.buttons["下载所选章节"].firstMatch.tap()
  let status = app.staticTexts["architecture-validation-status"]
  XCTAssertTrue(status.label.contains("正文请求 0"), status.label)
  app.terminate()
  app.launchArguments = ["-architectureValidation"]
  app.launch()
  XCTAssertTrue(status.waitForExistence(timeout: 15))
  openDownloadQueue(app)
  let resume = app.buttons["恢复调度"].firstMatch
  XCTAssertTrue(resume.waitForExistence(timeout: 8))
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "等待 1")).firstMatch.exists)
  XCTAssertTrue(status.label.contains("正文请求 0"), status.label)
  resume.tap()
  let done = NSPredicate(format: "label CONTAINS %@", "正文请求 2")
  XCTAssertTrue(app.staticTexts.matching(done).firstMatch.waitForExistence(timeout: 15))
  zeroExternalRequests(app)
 }
 func testDownloadQueueControls() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  defer { app.terminate() }
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-architectureDownloads"]
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 15))
  app.buttons["书库"].firstMatch.tap()
  app.buttons["书库菜单"].firstMatch.tap()
  app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "下载队列")).firstMatch.tap()
  let pause = app.buttons["暂停调度"].firstMatch
  XCTAssertTrue(pause.waitForExistence(timeout: 8))
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = "download-queue"; shot.lifetime = .keepAlways; add(shot)
  pause.tap()
  app.buttons["等待"].firstMatch.tap()
  for (name, position) in [("白昼旅行者", "first"), ("星河列车 · 第二卷", "middle")] {
   app.buttons["任务详情：" + name].firstMatch.tap()
   let down = app.buttons["下移一位"].firstMatch
   XCTAssertTrue(down.waitForExistence(timeout: 5))
   XCTAssertEqual(app.buttons["排到最前"].firstMatch.exists, position == "middle")
   let preview = XCTAttachment(screenshot: app.screenshot())
   preview.name = "queue-" + position; preview.lifetime = .keepAlways; add(preview)
   app.buttons["关闭"].firstMatch.tap()
  }
  app.buttons["任务详情：风从海上来"].firstMatch.tap()
  let move = app.buttons["排到最前"].firstMatch
  XCTAssertTrue(move.waitForExistence(timeout: 5))
  let panel = XCTAttachment(screenshot: app.screenshot())
  panel.name = "queue-move"; panel.lifetime = .keepAlways; add(panel)
  move.tap()
  let first = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "风从海上来", "第 1 位")).firstMatch
  XCTAssertTrue(first.waitForExistence(timeout: 6))
  app.buttons["选择"].firstMatch.tap()
  first.tap()
  app.buttons["取消任务 1"].firstMatch.tap()
  app.alerts.buttons["取消任务"].firstMatch.tap()
  app.buttons["记录"].firstMatch.tap()
  app.buttons["选择"].firstMatch.tap()
  app.buttons["全选"].firstMatch.tap()
  app.buttons["重试 1"].firstMatch.tap()
  app.buttons["等待"].firstMatch.tap()
  XCTAssertTrue(app.buttons["任务详情：风从海上来"].firstMatch.waitForExistence(timeout: 6))
  app.buttons["恢复调度"].firstMatch.tap()
  XCTAssertTrue(pause.waitForExistence(timeout: 5))
  app.buttons["筛选任务类型"].firstMatch.tap()
  app.buttons["网络整本"].firstMatch.tap()
  app.buttons["选择"].firstMatch.tap()
  app.buttons["全选"].firstMatch.tap()
  // 文件等待队列还有 1 项文库分卷，按类型全选不得误取消。
  let cancel = app.buttons["取消任务 2"].firstMatch
  XCTAssertTrue(cancel.waitForExistence(timeout: 5))
  let selection = XCTAttachment(screenshot: app.screenshot())
  selection.name = "queue-selection"; selection.lifetime = .keepAlways; add(selection)
  cancel.tap()
  app.alerts.buttons["取消任务"].firstMatch.tap()
  app.buttons["网络整本"].firstMatch.tap()
  XCTAssertTrue(app.buttons["任务详情：星河列车 · 第二卷"].firstMatch.waitForExistence(timeout: 5))
  zeroExternalRequests(app)
 }
 func testDownloadEPUBIntakeSkipAndOriginal() {
  // 网络小说夹具使用非标准 OPF 路径，轻量体检会提供三个可选动作。
  let app = start(webUpdate: true); defer { app.terminate() }
  openNovel(app)
  app.buttons["下载"].firstMatch.tap()
  let download = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "下载全书 EPUB")).firstMatch
  reveal(download, app: app); download.tap()
  let begin = app.buttons["开始下载"]; reveal(begin, app: app); begin.tap()
  let issue = app.alerts["检测到 EPUB 结构问题"]
  let completed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "EPUB 下载完成")).firstMatch
  XCTAssertTrue(issue.waitForExistence(timeout: 30))
  XCTAssertTrue(issue.buttons["修复并标准化后入库"].exists)
  XCTAssertFalse(completed.exists)
  issue.buttons["跳过问题文件"].tap()
  XCTAssertTrue(begin.waitForExistence(timeout: 10))
  XCTAssertFalse(completed.exists)
  begin.tap()
  XCTAssertTrue(issue.waitForExistence(timeout: 30))
  issue.buttons["按原样直接入库"].tap()
  XCTAssertTrue(completed.waitForExistence(timeout: 30))
 }
 func openDownloadedNetworkBook(readium: Bool, ambiguous: Bool = false, large: Bool = false, speechAudio: Bool = false, nativeCurl: Bool = false, paragraphMark: Bool = false) -> XCUIApplication {
  let app = start(readium: readium, webUpdate: true, ambiguous: ambiguous, large: large, speechAudio: speechAudio, nativeCurl: nativeCurl, paragraphMark: paragraphMark)
  openNovel(app)
  app.buttons["下载"].firstMatch.tap()
  let download = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "下载全书 EPUB")).firstMatch
  reveal(download, app: app); download.tap()
  let begin = app.buttons["开始下载"]; reveal(begin, app: app); begin.tap()
  finishEPUBDownload(app, completion: app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "EPUB 下载完成")).firstMatch)
  app.buttons["关闭"].tap(); app.buttons["书库"].firstMatch.tap()
  let more = app.buttons["更多操作：架构验证小说"]
  XCTAssertTrue(more.waitForExistence(timeout: 15)); more.tap()
  app.buttons.matching(NSPredicate(format: "label IN %@", ["开始阅读", "继续阅读"])).firstMatch.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 30))
  return app
 }
 func openChapterUpdates(_ app: XCUIApplication) {
  app.buttons["返回"].firstMatch.tap()
  openBookManagement(app)
 }
 func openBookManagement(_ app: XCUIApplication) {
  let more = app.buttons["更多操作：架构验证小说"]; XCTAssertTrue(more.waitForExistence(timeout: 15)); more.tap()
  app.buttons["同步与更新"].tap()
  let updates = app.buttons["章节同步与更新"]; XCTAssertTrue(updates.waitForExistence(timeout: 10)); updates.tap()
  XCTAssertTrue(app.buttons["按目录核对章节"].waitForExistence(timeout: 15))
 }
 // 双向切换主题后，正文中央点按必须仍能隐藏并恢复控件。
 func testNoAutomaticRecapWhenConfiguredAPIHasNoSavedKey() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-architectureTXT", "-architectureRecapMissingKey"]
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 20))
  app.buttons["书库"].firstMatch.tap()
  let more = app.buttons["更多操作：架构验证TXT"]
  XCTAssertTrue(more.waitForExistence(timeout: 20)); more.tap()
  app.buttons.matching(NSPredicate(format: "label IN %@", ["开始阅读", "继续阅读"])).firstMatch.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 30))
  XCTAssertFalse(app.alerts["要生成前情回顾吗？"].waitForExistence(timeout: 4))
  zeroExternalRequests(app)
 }
 func testCharacterPortraitDisplayRemovalAndPersistence() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-architectureTXT", "-architectureCharacterPortrait"]
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 20))
  func openCard() {
   app.buttons["书库"].firstMatch.tap()
   let segment = app.segmentedControls.buttons.matching(NSPredicate(format: "label CONTAINS %@", "系列")).firstMatch
   XCTAssertTrue(segment.waitForExistence(timeout: 20)); segment.tap()
   let series = app.staticTexts["雾港来信"].firstMatch
   XCTAssertTrue(series.waitForExistence(timeout: 20)); series.tap()
   app.buttons["系列操作"].tap(); app.buttons["AI 人物词条"].tap()
   let person = app.staticTexts["林舟"].firstMatch
   reveal(person, app: app); person.tap()
   XCTAssertTrue(app.buttons["编辑角色形象"].waitForExistence(timeout: 20))
   XCTAssertTrue(app.staticTexts["人物档案"].exists)
   XCTAssertTrue(app.staticTexts["人物关系"].exists)
   XCTAssertTrue(app.staticTexts["重要经历"].exists)
  }
  openCard()
  let card = XCTAttachment(screenshot: app.screenshot()); card.name = "人物卡分栏布局-有图"; card.lifetime = .keepAlways; add(card)
  app.buttons["编辑角色形象"].tap()
  XCTAssertTrue(app.buttons["从文件选择角色图片"].waitForExistence(timeout: 10))
  let remove = app.buttons["移除角色形象"]
  XCTAssertTrue(remove.waitForExistence(timeout: 20))
  let image = XCTAttachment(screenshot: app.screenshot()); image.name = "合成角色形象"; image.lifetime = .keepAlways; add(image)
  remove.tap()
  XCTAssertTrue(app.buttons["从相册添加角色形象"].waitForExistence(timeout: 10))
  XCTAssertFalse(remove.exists)
  app.navigationBars["角色形象"].buttons["完成"].tap()
  let layout = XCTAttachment(screenshot: app.screenshot()); layout.name = "人物卡分栏布局-无图"; layout.lifetime = .keepAlways; add(layout)
  zeroExternalRequests(app)
  app.terminate(); app.launchArguments = ["-architectureValidation"]; app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 20))
  openCard()
  app.buttons["编辑角色形象"].tap()
  XCTAssertTrue(app.buttons["从相册添加角色形象"].waitForExistence(timeout: 10))
  XCTAssertFalse(app.buttons["移除角色形象"].exists)
  zeroExternalRequests(app)
 }
 func testReaderCharacterCardsAllowEditing() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-architectureTXT",
                         "-architectureCharacterPortrait", "-architectureCharacterStandalone"]
  app.launch(); defer { app.terminate() }
  app.buttons["书库"].firstMatch.tap()
  let more = app.buttons["更多操作：架构验证TXT"]
  XCTAssertTrue(more.waitForExistence(timeout: 20)); more.tap()
  app.buttons.matching(NSPredicate(format: "label IN %@", ["开始阅读", "继续阅读"])).firstMatch.tap()
  let menu = app.buttons["阅读菜单"]
  XCTAssertTrue(menu.waitForExistence(timeout: 30)); menu.tap()
  app.buttons["AI 阅读辅助"].tap()
  let cards = app.buttons["查看人物卡"]
  XCTAssertTrue(cards.waitForExistence(timeout: 10)); cards.tap()
  let person = app.staticTexts["林舟"].firstMatch
  XCTAssertTrue(person.waitForExistence(timeout: 20))
  XCTAssertFalse(app.buttons["确认以上卷序"].exists)
  person.tap()
  XCTAssertTrue(app.staticTexts["人物档案"].waitForExistence(timeout: 20))
  XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "9,223,372")).firstMatch.exists)
  XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "9223372036854775807")).firstMatch.exists)
  XCTAssertTrue(app.buttons["编辑角色形象"].exists)
  app.buttons["编辑角色形象"].tap()
  XCTAssertTrue(app.buttons["从文件选择角色图片"].waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testCharacterAgentConversation() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-architectureTXT",
                         "-architectureCharacterPortrait", "-architectureCharacterStandalone", "-architectureCharacterConversation"]
  app.launch(); defer { app.terminate() }
  XCTAssertTrue(app.tabBars.buttons["书库"].waitForExistence(timeout: 30)); app.tabBars.buttons["书库"].tap()
  let more = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "更多操作：架构验证TXT")).firstMatch
  XCTAssertTrue(more.waitForExistence(timeout: 20)); more.tap()
  app.buttons["整理书籍"].tap(); let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "AI 人物词条")).firstMatch
  XCTAssertTrue(entry.waitForExistence(timeout: 20)); entry.tap()
  let conversation = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "查看本轮对话")).firstMatch
  XCTAssertTrue(conversation.waitForExistence(timeout: 20)); conversation.tap()
  XCTAssertTrue(app.navigationBars["阅读助手"].waitForExistence(timeout: 15))
  // 对话按时间排列，结果位于底部；初始定位到底部后可向上查看请求。
  XCTAssertTrue(app.staticTexts["本轮完成2章，人物卡已保存。"].waitForExistence(timeout: 10))
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "正在寻找失踪的妹妹林澈")).firstMatch.waitForExistence(timeout: 10))
  XCTAssertTrue(app.buttons["查看人物卡"].exists)
  XCTAssertTrue(app.switches["跟随最新消息"].exists)
  XCTAssertTrue(app.buttons["继续更新"].exists)
  XCTAssertFalse(app.buttons["继续更新"].isEnabled, "未配置AI时继续入口应禁用")
  let details = app.buttons["运行详情"]
  XCTAssertTrue(details.exists); details.tap()
  XCTAssertTrue(app.staticTexts["当前没有运行中的请求"].waitForExistence(timeout: 10))
  let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "阅读助手对话"; shot.lifetime = .keepAlways; add(shot)
  app.buttons["查看人物卡"].tap()
  XCTAssertTrue(app.navigationBars["跨卷人物词条"].waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testCharacterScopeChoiceAndUnreadSafety() {
  let app = start(txt: true)
  app.buttons["书库"].firstMatch.tap()
  let book = app.staticTexts["架构验证TXT"].firstMatch
  XCTAssertTrue(book.waitForExistence(timeout: 20)); book.press(forDuration: 0.8)
  app.buttons["整理书籍"].tap(); let move = app.buttons["移入系列"].firstMatch
  XCTAssertTrue(move.waitForExistence(timeout: 10)); move.tap()
  let create = app.buttons["新建系列…"].firstMatch
  XCTAssertTrue(create.waitForExistence(timeout: 10)); create.tap()
  let field = app.textFields.firstMatch
  XCTAssertTrue(field.waitForExistence(timeout: 10)); field.typeText("人物范围验证")
  app.buttons["创建并移入"].tap()
  let done = app.buttons["完成"].firstMatch
  if done.exists { done.tap() }
  let seriesTab = app.segmentedControls.buttons.matching(NSPredicate(format: "label CONTAINS %@", "系列")).firstMatch
  XCTAssertTrue(seriesTab.waitForExistence(timeout: 15)); seriesTab.tap()
  let series = app.staticTexts["人物范围验证"].firstMatch
  XCTAssertTrue(series.waitForExistence(timeout: 15)); series.tap()
  app.buttons["系列操作"].tap()
  app.buttons["AI 人物词条"].tap()
  let confirm = app.buttons["确认以上卷序"]
  XCTAssertTrue(confirm.waitForExistence(timeout: 15)); confirm.tap()
  let only = app.segmentedControls.buttons["仅本书"]
  let all = app.segmentedControls.buttons["系列所有书籍"]
  XCTAssertTrue(only.waitForExistence(timeout: 15)); XCTAssertTrue(only.isSelected)
  XCTAssertTrue(all.exists); all.tap(); XCTAssertTrue(all.isSelected)
  let unavailable = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "没有可扫描的已读完整章节")).firstMatch
  XCTAssertTrue(unavailable.waitForExistence(timeout: 20))
  let generate = app.buttons["生成人物卡"]
  reveal(generate, app: app)
  XCTAssertFalse(generate.isEnabled, "无已读章节或AI关闭时不允许发送正文")
  let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "人物范围选择与未读保护"; shot.lifetime = .keepAlways; add(shot)
  zeroExternalRequests(app)
 }
 func testReadiumThemeSwitchPreservesCenterTap() {
  let app = openDownloadedNetworkBook(readium: true); defer { app.terminate() }
  for color in ["浅色", "深色", "浅色"] {
   let style = app.buttons["阅读菜单"]
   readerAction(app, "设置").tap()
   let theme = app.buttons[color].firstMatch
   reveal(theme, app: app); theme.tap()
   app.navigationBars["阅读设置"].buttons["关闭"].tap()
   XCTAssertTrue(style.waitForExistence(timeout: 10))
   app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).tap()
   expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: style)
   waitForExpectations(timeout: 5)
   app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).tap()
   XCTAssertTrue(style.waitForExistence(timeout: 5))
  }
 }
 func checkNetworkEnd(readium: Bool) {
  let app = openDownloadedNetworkBook(readium: readium); defer { app.terminate() }
  let slider = app.sliders.firstMatch
  XCTAssertTrue(slider.waitForExistence(timeout: 15)); slider.adjust(toNormalizedSliderPosition: 1)
  let end = app.staticTexts["已读完本机已下载章节"]
  for _ in 0..<15 {
   if end.exists { break }
   app.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.5)).tap()
  }
  XCTAssertTrue(end.waitForExistence(timeout: 15))
  XCTAssertTrue(app.buttons["更新至最新章节"].exists)
  XCTAssertTrue(app.staticTexts["暂无法确认未下载数量，请核对本机章节。"].exists)
  let confirm = app.buttons["确认这两个章节对应"]
  reveal(confirm, app: app); confirm.tap()
  let confirmed = app.staticTexts["已保存该章节对应，原进度和书签已尝试迁移。"]
  revealInfo(confirmed, app: app)
  XCTAssertTrue(confirmed.waitForExistence(timeout: 15))
  let remaining = app.staticTexts["还有 1 章未下载"]; revealInfo(remaining, app: app, up: false)
  XCTAssertTrue(remaining.waitForExistence(timeout: 15))
  let update = app.buttons["更新至最新章节"]
  reveal(update, app: app, up: false); update.tap()
  let updated = app.staticTexts["EPUB 已更新，阅读位置按已确认章节恢复。可核对新版章节后继续阅读。"]
  revealInfo(updated, app: app)
  XCTAssertTrue(updated.waitForExistence(timeout: 30))
  let verify = app.buttons["按目录核对章节"]
  let verified = app.staticTexts["章节核对完成。"]
  for _ in 0..<3 {
   if verified.exists { break }
   for _ in 0..<3 { app.swipeDown() }
   reveal(verify, app: app); verify.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
   for _ in 0..<4 { if verified.exists { break }; app.swipeUp() }
  }
  XCTAssertTrue(verified.waitForExistence(timeout: 30))
  let continuation = app.buttons["继续阅读新章节"]; reveal(continuation, app: app, up: false); continuation.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 15))
  openChapterUpdates(app)
  XCTAssertTrue(app.staticTexts["本机已包含网站当前全部章节"].waitForExistence(timeout: 15))
  app.buttons["关闭"].tap()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].label.contains("正文请求 0"))
  zeroExternalRequests(app)
 }

 func testNetworkEPUBManualCandidatesAndNext() {
  let app = openDownloadedNetworkBook(readium: false, ambiguous: true); defer { app.terminate() }
  openChapterUpdates(app)
  let verify = app.buttons["按目录核对章节"]; reveal(verify, app: app); verify.tap()
  let pending = app.staticTexts["web-epub-pending-count"]; revealInfo(pending, app: app)
  XCTAssertEqual(pending.label, "待确认 2 章")
  func choose(_ label: String) {
   let picker = app.buttons["web-epub-remote-selection"]; reveal(picker, app: app); picker.tap()
   let option = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch; XCTAssertTrue(option.waitForExistence(timeout: 10), app.debugDescription); option.tap()
   if !app.buttons["关闭"].waitForExistence(timeout: 3) { app.navigationBars.buttons.element(boundBy: 0).tap() }
  }
  choose("第 1 章 · 幕间")
  let confirm = app.buttons["确认这两个章节对应"]; reveal(confirm, app: app); confirm.tap()
  revealInfo(pending, app: app, up: false); XCTAssertEqual(pending.label, "待确认 1 章")
  let local = app.buttons["web-epub-local-selection"]; reveal(local, app: app)
  XCTAssertTrue(local.label.contains("第 2 项"))
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].label.contains("正文请求 0"))
  choose("第 2 章 · 幕间")
  let preview = app.buttons["查看所选章节正文"]; reveal(preview, app: app); preview.tap()
  XCTAssertTrue(app.staticTexts["本机正文"].waitForExistence(timeout: 15))
  XCTAssertTrue(app.staticTexts["网站正文"].exists)
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].label.contains("正文请求 1"))
  reveal(confirm, app: app); confirm.tap()
  revealInfo(pending, app: app, up: false); XCTAssertEqual(pending.label, "待确认 0 章")
  XCTAssertFalse(app.buttons["确认这两个章节对应"].exists)
  zeroExternalRequests(app)
 }

 func testMovedWenkuEPUBKeepsOriginalReader() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  app.buttons["返回"].firstMatch.tap()
  let more = app.buttons["更多操作：架构验证小说"]
  XCTAssertTrue(more.waitForExistence(timeout: 15)); more.tap()
  app.buttons["整理书籍"].tap(); app.buttons["移至文库"].tap()
  let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-book-wenku:")).firstMatch
  XCTAssertTrue(row.waitForExistence(timeout: 15)); row.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 20))
  readerAction(app, "目录").tap()
  XCTAssertFalse(app.buttons["章节更新"].exists)
  app.buttons["关闭"].tap()
  // ReaderScrubber 是自绘进度条。确认确实到达书末，避免未跳转时“不显示网络更新”也通过。
  let progress = app.descendants(matching: .any).matching(identifier: "reader-progress").firstMatch
  XCTAssertTrue(progress.waitForExistence(timeout: 10))
  let start = progress.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
  start.press(forDuration: 0.1, thenDragTo: progress.coordinate(withNormalizedOffset: CGVector(dx: 1.02, dy: 0.5)))
  expectation(for: NSPredicate(format: "value == %@", "100%"), evaluatedWith: progress)
  waitForExpectations(timeout: 15)
  app.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.5)).tap()
  XCTAssertFalse(app.staticTexts["已读完本机已下载章节"].exists)
  zeroExternalRequests(app)
 }
 // 只核对朗读状态与顶栏生命周期，不据此声称模拟器真实发声或后台验收通过。
 func openSpeechOptions(_ app: XCUIApplication) {
  let settings = app.buttons["朗读设置"].firstMatch
  XCTAssertTrue(settings.waitForExistence(timeout: 10)); settings.tap()
  XCTAssertTrue(app.navigationBars["朗读设置"].waitForExistence(timeout: 10))
 }
 func visibleSpeechButton(_ app: XCUIApplication, _ label: String) -> XCUIElement {
  let result = app.buttons.matching(identifier: label).allElementsBoundByIndex.reversed().first { $0.isHittable && $0.isEnabled }
  XCTAssertNotNil(result, label)
  return result ?? app.buttons[label].firstMatch
 }
 func speechShot(_ app: XCUIApplication, _ title: String) {
  let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = title; shot.lifetime = .keepAlways; add(shot)
 }
 func testSpeechPlayerHierarchyAndCompactMini() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  readerAction(app, "朗读").tap()
  XCTAssertTrue(app.navigationBars["听书"].waitForExistence(timeout: 10))
  XCTAssertTrue(app.staticTexts["tts-current-chapter"].exists)
  XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "切换引擎")).firstMatch.exists)
  let rate = app.staticTexts["tts-rate-value"]
  XCTAssertTrue(rate.waitForExistence(timeout: 5)); XCTAssertEqual(rate.label, "标准语速")
  reveal(app.buttons["提高朗读语速"], app: app); app.buttons["提高朗读语速"].tap(); XCTAssertTrue(rate.label.contains("较快"))
  app.buttons["标准"].tap(); reveal(app.buttons["播放朗读"], app: app, up: false); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 15)); app.buttons["暂停朗读"].tap()
  XCTAssertFalse(app.staticTexts["tts-current-sentence"].label.isEmpty)
  app.swipeDown(); speechShot(app, "听书主面板与当前句")
  app.buttons["关闭"].firstMatch.tap(); app.buttons["返回"].firstMatch.tap()
  XCTAssertTrue(app.buttons["回到书内朗读处"].waitForExistence(timeout: 10))
  XCTAssertFalse(app.buttons["上一章"].exists); XCTAssertFalse(app.buttons["停止朗读"].exists)
  speechShot(app, "精简跨页迷你条")
  app.buttons["打开听书面板"].firstMatch.tap()
  XCTAssertTrue(app.navigationBars["听书"].waitForExistence(timeout: 10))
  app.buttons["关闭"].firstMatch.tap(); app.buttons["回到书内朗读处"].tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 30))
  XCTAssertTrue(app.buttons["快捷继续朗读"].waitForExistence(timeout: 15))
  zeroExternalRequests(app)
 }
 func testOnlyLocalAndEdgeSpeechRemain() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  readerAction(app, "朗读").tap(); openSpeechOptions(app)
  let engine = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "切换引擎")).firstMatch
  engine.tap()
  XCTAssertTrue(app.buttons["本地朗读"].exists)
  XCTAssertTrue(app.buttons["Edge 在线朗读"].exists)
  XCTAssertFalse(app.buttons["第三方 API"].exists)
  app.buttons["本地朗读"].tap(); app.buttons["完成"].firstMatch.tap(); app.buttons["关闭"].firstMatch.tap()
  app.buttons["返回"].firstMatch.tap(); app.tabBars.buttons["我的"].firstMatch.tap()
  let settings = app.buttons["朗读"].firstMatch; reveal(settings, app: app); settings.tap()
  XCTAssertTrue(app.navigationBars["朗读"].waitForExistence(timeout: 10))
  XCTAssertFalse(app.textFields["服务地址（https://…/v1）"].exists)
  let global = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "朗读引擎")).firstMatch
  reveal(global, app: app, up: false); global.tap()
  XCTAssertTrue(app.buttons["本地朗读（自动）"].exists)
  XCTAssertTrue(app.buttons["Edge 在线朗读"].exists)
  XCTAssertFalse(app.buttons["第三方 API"].exists)
  zeroExternalRequests(app)
 }
 func testSpeechEngineSwitchKeepsPausedPosition() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  readerAction(app, "朗读").tap(); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 15))
  visibleSpeechButton(app, "下一句").tap(); app.buttons["暂停朗读"].tap()
  let sentence = app.staticTexts["tts-current-sentence"].label
  openSpeechOptions(app)
  let engine = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "切换引擎")).firstMatch
  engine.tap(); app.buttons["Edge 在线朗读"].tap()
  XCTAssertTrue(app.alerts["启用 Edge 在线朗读？"].waitForExistence(timeout: 5)); app.alerts.buttons["同意并启用"].tap()
  XCTAssertTrue(app.staticTexts["当前引擎：Edge 在线朗读"].waitForExistence(timeout: 5))
  speechShot(app, "独立朗读设置层")
  app.buttons["完成"].firstMatch.tap()
  XCTAssertTrue(app.buttons["播放朗读"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["暂停朗读"].exists)
  XCTAssertEqual(app.staticTexts["tts-current-sentence"].label, sentence)
  app.buttons["播放朗读"].tap()
  let retry = app.buttons["重试本段"]; XCTAssertTrue(retry.waitForExistence(timeout: 10))
  XCTAssertTrue(app.staticTexts["当前环境不提供 Edge 在线朗读。"].exists)
  speechShot(app, "失败保留位置与明确恢复操作")
  let local = app.buttons["切回本地继续"]; reveal(local, app: app); local.tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 15))
  XCTAssertEqual(app.staticTexts["tts-current-sentence"].label, sentence)
  zeroExternalRequests(app)
 }
 func testSpeechPreviewRestoresAndCancelsBookPlayback() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  readerAction(app, "朗读").tap(); reveal(app.buttons["慢速"], app: app); app.buttons["慢速"].tap(); reveal(app.buttons["播放朗读"], app: app, up: false); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 15))
  openSpeechOptions(app)
  let preview = app.buttons["试听当前音色"]; reveal(preview, app: app); preview.tap()
  let end = app.buttons["结束试听并返回"]
  if end.waitForExistence(timeout: 5) { end.tap() }
  app.buttons["完成"].firstMatch.tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 10))
  openSpeechOptions(app); reveal(preview, app: app); preview.tap()
  let wasPreviewing = end.waitForExistence(timeout: 2)
  app.buttons["完成"].firstMatch.tap()
  if wasPreviewing {
   XCTAssertTrue(app.buttons["播放朗读"].waitForExistence(timeout: 10))
   XCTAssertFalse(app.buttons["暂停朗读"].exists)
  } else {
   // 模拟器可能立即结束短句；此时已经自然恢复，不能当成退出中断的分支。
   XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 10))
  }
  zeroExternalRequests(app)
 }
 func testSpeechFollowSuspensionHasExplicitResume() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  readerAction(app, "朗读").tap(); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 15)); app.buttons["关闭"].firstMatch.tap()
  readerAction(app, "目录").tap()
  let chapter = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "第一章")).firstMatch
  XCTAssertTrue(chapter.waitForExistence(timeout: 10)); chapter.tap()
  let open = app.buttons["打开听书面板"]; XCTAssertTrue(open.waitForExistence(timeout: 5)); open.tap()
  let suspended = app.staticTexts["正在朗读 · 跟读已暂停"]
  XCTAssertTrue(suspended.waitForExistence(timeout: 10), app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | "))
  app.buttons["回到正在朗读的段落"].firstMatch.tap()
  XCTAssertTrue(suspended.exists)
  speechShot(app, "跟读挂起与显式恢复")
  app.buttons["恢复跟读"].tap()
  XCTAssertTrue(app.staticTexts["跟读中"].waitForExistence(timeout: 10))
  XCTAssertFalse(suspended.exists)
  zeroExternalRequests(app)
 }
 func testSpeechReadiumPausedSwitchUsesListeningAnchor() {
  let app = openDownloadedNetworkBook(readium: true, ambiguous: true); defer { app.terminate() }
  readerAction(app, "朗读").tap(); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 20)); app.buttons["暂停朗读"].tap()
  let sentence = app.staticTexts["tts-current-sentence"].label
  openSpeechOptions(app)
  let engine = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "切换引擎")).firstMatch
  engine.tap(); app.buttons["Edge 在线朗读"].tap(); app.alerts.buttons["同意并启用"].tap()
  engine.tap(); app.buttons["本地朗读"].tap()
  app.buttons["完成"].firstMatch.tap()
  XCTAssertTrue(app.buttons["播放朗读"].waitForExistence(timeout: 5))
  XCTAssertEqual(app.staticTexts["tts-current-sentence"].label, sentence)
  app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 20))
  zeroExternalRequests(app)
 }
 func testSpeechDynamicCatalogFallbackAndSearch() {
  let app = start(txt: true); defer { app.terminate() }
  let book = app.staticTexts["架构验证TXT"].firstMatch; XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  readerAction(app, "朗读").tap(); openSpeechOptions(app)
  let engine = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "切换引擎")).firstMatch
  reveal(engine, app: app); engine.tap(); app.buttons["Edge 在线朗读"].tap(); app.alerts.buttons["同意并启用"].tap()
  let more = app.buttons["更多 Edge 音色"]; reveal(more, app: app); more.tap()
  let update = app.buttons["从 Edge 更新音色"]; XCTAssertTrue(update.waitForExistence(timeout: 5)); update.tap()
  XCTAssertTrue(app.staticTexts["音色更新失败，仍可使用已有列表。"].waitForExistence(timeout: 5))
  let search = app.searchFields.firstMatch; reveal(search, app: app, up: false); search.tap(); search.typeText("Yunxi")
  let voice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "zh-CN-YunxiNeural")).firstMatch
  XCTAssertTrue(voice.waitForExistence(timeout: 5)); voice.tap()
  zeroExternalRequests(app)
 }
 func testSpeechIndependentVolumeAndPitch() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  readerAction(app, "朗读").tap(); openSpeechOptions(app)
  let volume = app.sliders["朗读音量"], pitch = app.sliders["朗读音高"]
  reveal(volume, app: app); volume.adjust(toNormalizedSliderPosition: 0.25)
  reveal(pitch, app: app); pitch.adjust(toNormalizedSliderPosition: 0.75)
  let reset = app.buttons["恢复声音默认值"]; reveal(reset, app: app); reset.tap()
  XCTAssertTrue(app.staticTexts["朗读音量 100%"].waitForExistence(timeout: 5))
  XCTAssertTrue(app.staticTexts["音高：默认"].exists)
  zeroExternalRequests(app)
 }
 func testSpeechNativeSelectionAndHighlightTap() {
  let app = openDownloadedNetworkBook(readium: false, nativeCurl: true); defer { app.terminate() }
  let point = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.27))
  point.press(forDuration: 1)
  let from = app.descendants(matching: .any).matching(identifier: "从此句朗读").firstMatch
  XCTAssertTrue(from.waitForExistence(timeout: 5)); from.tap()
  XCTAssertTrue(app.buttons["快捷暂停朗读"].waitForExistence(timeout: 10)); app.buttons["快捷暂停朗读"].tap()
  point.tap()
  XCTAssertTrue(app.buttons["快捷暂停朗读"].waitForExistence(timeout: 5), "Tapping the highlighted sentence must resume")
  zeroExternalRequests(app)
 }
 func testNativeFreeNotes() { checkFreeNotes(readium: false) }
 func testReadiumFreeNotes() { checkFreeNotes(readium: true) }
 func checkFreeNotes(readium: Bool) {
  let app = openDownloadedNetworkBook(readium: readium, nativeCurl: !readium)
  defer { app.terminate() }
  app.buttons["阅读菜单"].firstMatch.tap()
  app.buttons["摘录与笔记"].firstMatch.tap()
  let write = app.buttons["写笔记"].firstMatch
  let field = app.textViews["笔记内容"].firstMatch
  for (scope, body) in [("章节笔记", "chapter-note"), ("整书笔记", "book-note")] {
   if scope == "整书笔记" {
    let search = app.textFields["搜索摘录或笔记"].firstMatch
    search.tap(); search.typeText("chapter\n")
   }
   XCTAssertTrue(write.waitForExistence(timeout: 8)); write.tap()
   app.buttons[scope].firstMatch.tap()
   XCTAssertTrue(field.waitForExistence(timeout: 8))
   XCTAssertFalse(app.buttons["展开原文"].exists)
   field.tap(); field.typeText(body)
   app.buttons["保存"].firstMatch.tap()
   let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", body)).firstMatch
   XCTAssertTrue(row.waitForExistence(timeout: 8))
  }
  app.buttons["收藏笔记"].firstMatch.tap()
  XCTAssertTrue(app.buttons["取消收藏笔记"].firstMatch.waitForExistence(timeout: 5))
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = readium ? "readium-free" : "native-free"; shot.lifetime = .keepAlways; add(shot)
  app.buttons["筛选摘录"].firstMatch.tap()
  app.buttons["记录类型"].firstMatch.tap()
  app.buttons["章节笔记"].firstMatch.tap()
  XCTAssertTrue(app.buttons["移除筛选 章节笔记"].firstMatch.waitForExistence(timeout: 5))
  XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "book-note")).firstMatch.exists)
  app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "chapter-note")).firstMatch.tap()
  XCTAssertTrue(field.waitForExistence(timeout: 5))
  XCTAssertEqual(field.value as? String, "chapter-note")
  zeroExternalRequests(app)
 }
 func testNoteDraftRelaunch() {
  let app = openDownloadedNetworkBook(readium: false, nativeCurl: true)
  defer { app.terminate() }
  app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.27)).press(forDuration: 1.2)
  let add = app.descendants(matching: .any).matching(identifier: "添加笔记").firstMatch
  XCTAssertTrue(add.waitForExistence(timeout: 8)); add.tap()
  let field = app.textViews["笔记内容"].firstMatch
  XCTAssertTrue(field.waitForExistence(timeout: 8))
  app.buttons["展开原文"].firstMatch.tap()
  app.buttons["折叠原文"].firstMatch.tap()
  app.buttons["全屏编辑"].firstMatch.tap()
  XCTAssertTrue(app.navigationBars["笔记"].waitForExistence(timeout: 8))
  field.tap(); field.typeText("**draft**")
  XCTAssertTrue(app.staticTexts["草稿已存本机"].firstMatch.waitForExistence(timeout: 8))
  app.buttons["预览"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["draft"].firstMatch.waitForExistence(timeout: 5))
  app.buttons["编辑"].firstMatch.tap()
  XCTAssertEqual(field.value as? String, "**draft**")
  app.buttons["完成"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["草稿已存本机"].firstMatch.waitForExistence(timeout: 8))
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = "note-draft"; shot.lifetime = .keepAlways; self.add(shot)
  app.terminate()
  app.launchArguments.removeAll { $0 == "-resetArchitectureValidation" }
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 15))
  reopenDownloadedSpeechBook(app)
  app.buttons["阅读菜单"].firstMatch.tap()
  app.buttons["摘录与笔记"].firstMatch.tap()
  let resume = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "继续编辑")).firstMatch
  XCTAssertTrue(resume.waitForExistence(timeout: 10)); resume.tap()
  XCTAssertTrue(field.waitForExistence(timeout: 8))
  XCTAssertEqual(field.value as? String, "**draft**")
  app.buttons["保存"].firstMatch.tap()
  XCTAssertTrue(app.buttons["导出 Markdown"].firstMatch.waitForExistence(timeout: 8))
  XCTAssertFalse(resume.exists)
  zeroExternalRequests(app)
 }
 func testNativeMarkPalette() { checkMarkPalette(readium: false) }
 func testReadiumMarkPalette() { checkMarkPalette(readium: true) }
 func testReadiumParagraphMark() { checkMarkPalette(readium: true, paragraphMark: true) }
 func checkMarkPalette(readium: Bool, paragraphMark: Bool = false) {
  let app = openDownloadedNetworkBook(readium: readium, nativeCurl: !readium, paragraphMark: paragraphMark)
  defer { app.terminate() }
  let surface: XCUIElement = readium ? app.webViews.firstMatch : app
  XCTAssertTrue(surface.waitForExistence(timeout: 20))
  // 合成 EPUB 整章重复同一句，选择首行以便点按重定位后的同一处装饰。
  let point = surface.coordinate(withNormalizedOffset: readium ? CGVector(dx: 0.75, dy: 0.18) : CGVector(dx: 0.3, dy: 0.27))
  // WebView 外壳先于电子书正文出现，等页面内容就绪后再执行选区手势。
  if readium {
   XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 15))
   sleep(2)
  }
  let action = app.descendants(matching: .any).matching(identifier: "标注样式").firstMatch
  point.press(forDuration: 1.2)
  if readium && !action.waitForExistence(timeout: 4) { point.press(forDuration: 1.2) }
  XCTAssertTrue(action.waitForExistence(timeout: 6), app.menuItems.allElementsBoundByIndex.map(\.label).joined(separator: ","))
  action.tap()
  let wave = app.buttons["波浪线"].firstMatch
  XCTAssertTrue(wave.waitForExistence(timeout: 8))
  app.buttons["蓝色"].firstMatch.tap()
  wave.tap()
  if paragraphMark || !readium {
   app.buttons["自定义标记颜色"].firstMatch.tap()
   let favorite = app.buttons["收藏此颜色"].firstMatch
   XCTAssertTrue(favorite.waitForExistence(timeout: 8)); favorite.tap()
   let chip = app.buttons["收藏颜色 #559775"].firstMatch
   XCTAssertTrue(chip.waitForExistence(timeout: 6))
   app.buttons["粉色"].firstMatch.tap(); chip.tap()
   XCTAssertTrue(chip.isSelected)
   Thread.sleep(forTimeInterval: 0.6)
  }
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = paragraphMark ? "paragraph-palette" : (readium ? "readium-palette" : "native-palette"); shot.lifetime = .keepAlways; add(shot)
  app.buttons["应用"].firstMatch.tap()
  let count = readium ? "readium-annotation-count" : "native-annotation-count"
  let active = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label != %@", count, "0")).firstMatch
  XCTAssertTrue(active.waitForExistence(timeout: 12))
  sleep(1)
  let page = XCTAttachment(screenshot: app.screenshot())
  page.name = paragraphMark ? "paragraph-wave" : (readium ? "readium-wave" : "native-wave"); page.lifetime = .keepAlways; add(page)
  if paragraphMark {
   XCTAssertEqual(active.label, "4")
   surface.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.32)).tap()
  } else { point.tap() }
  XCTAssertTrue(wave.waitForExistence(timeout: 8))
  XCTAssertTrue(wave.isSelected)
  if paragraphMark || !readium {
   XCTAssertTrue(app.buttons["收藏颜色 #559775"].firstMatch.isSelected)
   app.buttons["取消收藏此颜色"].firstMatch.tap()
   XCTAssertFalse(app.buttons["收藏颜色 #559775"].firstMatch.exists)
  } else { XCTAssertTrue(app.buttons["蓝色"].firstMatch.isSelected) }
  app.buttons["无高亮"].firstMatch.tap()
  let field = app.textViews["笔记内容"].firstMatch
  XCTAssertTrue(field.waitForExistence(timeout: 8))
  field.tap(); field.typeText("hidden-note")
  app.buttons["保存"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@", count, "0")).firstMatch.waitForExistence(timeout: 10))
  app.buttons["阅读菜单"].firstMatch.tap()
  app.buttons["摘录与笔记"].firstMatch.tap()
  let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "hidden-note")).firstMatch
  XCTAssertTrue(row.waitForExistence(timeout: 8))
  if paragraphMark {
   app.buttons["收藏摘录"].firstMatch.tap()
   XCTAssertTrue(app.buttons["取消收藏摘录"].firstMatch.waitForExistence(timeout: 5))
   app.buttons["筛选摘录"].firstMatch.tap()
   app.buttons["只看收藏"].firstMatch.tap()
   XCTAssertTrue(app.buttons["移除筛选 已收藏"].firstMatch.waitForExistence(timeout: 5))
   let search = app.textFields["搜索摘录或笔记"].firstMatch
   search.tap(); search.typeText("hidden\n")
   XCTAssertTrue(row.waitForExistence(timeout: 5))
   XCTAssertTrue(app.buttons["导出结果"].firstMatch.exists)
   let result = XCTAttachment(screenshot: app.screenshot())
   result.name = "note-search"; result.lifetime = .keepAlways; add(result)
   app.buttons["取消收藏摘录"].firstMatch.tap()
   let reset = app.buttons["显示全部"].firstMatch
   XCTAssertTrue(reset.waitForExistence(timeout: 5)); reset.tap()
   XCTAssertTrue(row.waitForExistence(timeout: 5))
   app.buttons["摘录操作"].firstMatch.tap()
   XCTAssertTrue(app.buttons["复制笔记"].firstMatch.waitForExistence(timeout: 5))
   XCTAssertTrue(app.buttons["复制摘录"].firstMatch.exists)
  } else { row.swipeLeft() }
  app.buttons["编辑"].firstMatch.tap()
  XCTAssertTrue(field.waitForExistence(timeout: 8))
  XCTAssertEqual(field.value as? String, "hidden-note")
  zeroExternalRequests(app)
 }
 func testNativeNoteSafety() { checkNoteSafety(readium: false) }
 func testReadiumNoteSafety() { checkNoteSafety(readium: true) }
 func checkNoteSafety(readium: Bool) {
  let app = openDownloadedNetworkBook(readium: readium, nativeCurl: !readium)
  defer { app.terminate() }
  let surface: XCUIElement = readium ? app.webViews.firstMatch : app
  XCTAssertTrue(surface.waitForExistence(timeout: 20))
  let point = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.27))
  let count = app.staticTexts[readium ? "readium-annotation-count" : "native-annotation-count"].firstMatch
  func select(_ title: String) {
   point.press(forDuration: 1.2)
   let action = app.descendants(matching: .any).matching(identifier: title).firstMatch
   // Readium 首次显示 WebView 时正文可能还未完成布局，菜单没出现时再选一次。
   if readium && !action.waitForExistence(timeout: 4) { point.press(forDuration: 1.2) }
   XCTAssertTrue(action.waitForExistence(timeout: 6)); action.tap()
  }
  select("添加笔记")
  let field = app.textViews["笔记内容"].firstMatch
  XCTAssertTrue(field.waitForExistence(timeout: 8))
  field.tap(); field.typeText("discard")
  app.buttons["取消"].firstMatch.tap()
  app.alerts.buttons["放弃修改"].firstMatch.tap()
  XCTAssertTrue(count.waitForExistence(timeout: 8))
  XCTAssertEqual(count.label, "0")
  select("添加笔记")
  XCTAssertTrue(field.waitForExistence(timeout: 8))
  field.tap(); field.typeText("keep-note")
  app.buttons["保存"].firstMatch.tap()
  XCTAssertTrue(count.waitForExistence(timeout: 8))
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label != %@", count.identifier, "0")).firstMatch.waitForExistence(timeout: 8))
  select("高亮")
  select("添加笔记")
  XCTAssertTrue(app.navigationBars["编辑标注"].waitForExistence(timeout: 8))
  XCTAssertEqual(field.value as? String, "keep-note")
  app.buttons["取消"].firstMatch.tap()
  zeroExternalRequests(app)
 }
 func testNativeAnnotationHighlight() {
  let app = openDownloadedNetworkBook(readium: false, nativeCurl: true); defer { app.terminate() }
  let point = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.27))
  point.press(forDuration: 1)
  let highlight = app.descendants(matching: .any).matching(identifier: "高亮").firstMatch
  XCTAssertTrue(highlight.waitForExistence(timeout: 5), "Selection menu must offer highlight")
  highlight.tap()
  sleep(2)
  let created = XCTAttachment(screenshot: app.screenshot())
  created.name = "原生新建标注"; created.lifetime = .keepAlways; add(created)
  let menu = app.buttons["阅读菜单"].firstMatch
  XCTAssertTrue(menu.waitForExistence(timeout: 10)); menu.tap()
  let list = app.buttons["摘录与笔记"].firstMatch
  XCTAssertTrue(list.waitForExistence(timeout: 5)); list.tap()
  XCTAssertTrue(app.navigationBars["摘录与笔记"].waitForExistence(timeout: 10))
  app.buttons["关闭"].firstMatch.tap()
  let count = app.staticTexts["native-annotation-count"].firstMatch
  XCTAssertTrue(count.waitForExistence(timeout: 5))
  XCTAssertNotEqual(count.label, "0", "Highlight must render after returning from the list")
  app.buttons["返回"].firstMatch.tap()
  let book = app.staticTexts["架构验证小说"].firstMatch
  XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 30))
  XCTAssertTrue(count.waitForExistence(timeout: 10))
  XCTAssertNotEqual(count.label, "0", "Highlight must render again after reopening the book")
  sleep(2)
  let reopened = XCTAttachment(screenshot: app.screenshot())
  reopened.name = "原生重开标注"; reopened.lifetime = .keepAlways; add(reopened)
 }
 func testReadiumAnnotationHighlight() {
  let app = openDownloadedNetworkBook(readium: true); defer { app.terminate() }
  let web = app.webViews.firstMatch
  XCTAssertTrue(web.waitForExistence(timeout: 30))
  let point = web.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.27))
  point.press(forDuration: 1.2)
  let highlight = app.descendants(matching: .any).matching(identifier: "高亮").firstMatch
  XCTAssertTrue(highlight.waitForExistence(timeout: 5), "Readium selection menu must offer highlight")
  highlight.tap()
  sleep(2)
  let created = XCTAttachment(screenshot: app.screenshot())
  created.name = "Readium新建标注"; created.lifetime = .keepAlways; add(created)
  let menu = app.buttons["阅读菜单"].firstMatch
  XCTAssertTrue(menu.waitForExistence(timeout: 10)); menu.tap()
  let list = app.buttons["摘录与笔记"].firstMatch
  XCTAssertTrue(list.waitForExistence(timeout: 5)); list.tap()
  XCTAssertTrue(app.navigationBars["摘录与笔记"].waitForExistence(timeout: 10))
  app.buttons["关闭"].firstMatch.tap()
  let count = app.staticTexts["readium-annotation-count"].firstMatch
  XCTAssertTrue(count.waitForExistence(timeout: 10))
  XCTAssertNotEqual(count.label, "0", "Decoration must be applied after returning from the list")
  app.buttons["返回"].firstMatch.tap()
  let book = app.staticTexts["架构验证小说"].firstMatch
  XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 30))
  XCTAssertTrue(count.waitForExistence(timeout: 10))
  XCTAssertNotEqual(count.label, "0", "Decoration must be reapplied after reopening the book")
  sleep(6)
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = "Readium重开标注"; shot.lifetime = .keepAlways; add(shot)
  app.swipeLeft()
  sleep(1)
  app.swipeRight()
  sleep(2)
  let turned = XCTAttachment(screenshot: app.screenshot())
  turned.name = "Readium翻页返回标注"; turned.lifetime = .keepAlways; add(turned)
 }
 func testSpeechReadiumSelectionStart() {
  let app = start(readium: true, txt: true); defer { app.terminate() }
  let book = app.staticTexts["架构验证TXT"].firstMatch; XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30))
  let body = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "本地TXT验证正文")).firstMatch
  XCTAssertTrue(body.waitForExistence(timeout: 15)); body.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.2)).press(forDuration: 1.5)
  let from = app.descendants(matching: .any).matching(identifier: "从此句朗读").firstMatch
  XCTAssertTrue(from.waitForExistence(timeout: 5)); from.tap()
  XCTAssertTrue(app.buttons["快捷暂停朗读"].waitForExistence(timeout: 10))
  let highlight = app.webViews.buttons["当前朗读句"].firstMatch
  XCTAssertTrue(highlight.waitForExistence(timeout: 5)); highlight.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
  XCTAssertTrue(app.buttons["快捷继续朗读"].waitForExistence(timeout: 5))
  highlight.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
  XCTAssertTrue(app.buttons["快捷暂停朗读"].waitForExistence(timeout: 5))
  zeroExternalRequests(app)
 }
 func testSpeechSentenceStartFromTXTScrollText() {
  let app = start(txt: true); defer { app.terminate() }
  let book = app.staticTexts["架构验证TXT"].firstMatch; XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  let body = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "本地TXT验证正文")).firstMatch
  XCTAssertTrue(body.waitForExistence(timeout: 15)); body.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).press(forDuration: 1)
  let from = app.descendants(matching: .any).matching(identifier: "从此句朗读").firstMatch
  XCTAssertTrue(from.waitForExistence(timeout: 5)); from.tap()
  let sentence = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "本地TXT验证正文")).firstMatch
  XCTAssertTrue(sentence.waitForExistence(timeout: 5)); sentence.tap()
  XCTAssertTrue(app.buttons["快捷暂停朗读"].waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testSpeechSentenceStartFromScrollText() {
  let app = start(); defer { app.terminate() }; openNovel(app)
  let read = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "继续阅读")).firstMatch
  reveal(read, app: app); read.tap()
  let body = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "这是替代服务提供的阅读正文")).firstMatch
  XCTAssertTrue(body.waitForExistence(timeout: 15)); body.press(forDuration: 1)
  let from = app.descendants(matching: .any).matching(identifier: "从此句朗读").firstMatch
  XCTAssertTrue(from.waitForExistence(timeout: 5)); from.tap()
  let sentence = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "这是替代服务提供的阅读正文")).firstMatch
  XCTAssertTrue(sentence.waitForExistence(timeout: 5)); sentence.tap()
  XCTAssertTrue(app.buttons["快捷暂停朗读"].waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func readiumStartCount(_ app: XCUIApplication) -> Int {
  let label = app.staticTexts["architecture-validation-status"].label
  return Int(label.components(separatedBy: "Readium起播 ").last ?? "") ?? -1
 }
 func checkMiniBarReturn(_ app: XCUIApplication) {
  readerAction(app, "朗读").tap(); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 15))
  app.buttons["关闭"].firstMatch.tap()
  sleep(2)
  let initialStarts = readiumStartCount(app)
  XCTAssertGreaterThanOrEqual(initialStarts, 0)
  for _ in 0..<2 {
   let back = app.buttons["返回"].firstMatch
   if app.buttons["BackButton"].exists { app.buttons["BackButton"].tap() }
   else if back.exists { back.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
   let jump = app.buttons["回到书内朗读处"]
   XCTAssertTrue(jump.waitForExistence(timeout: 10))
   let discover = app.tabBars.buttons["发现"].firstMatch
   XCTAssertTrue(discover.isHittable)
   XCTAssertLessThanOrEqual(jump.frame.maxY, app.tabBars.firstMatch.frame.minY + 1)
   discover.tap()
   visibleSpeechButton(app, "回到书内朗读处").tap()
   XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 30))
   XCTAssertTrue(app.buttons["快捷暂停朗读"].waitForExistence(timeout: 15))
   sleep(2)
   XCTAssertEqual(readiumStartCount(app), initialStarts, "返回书内不得重新启动Readium合成器")
  }
  zeroExternalRequests(app)
 }
 func testReadiumPausedMiniReturnKeepsPaused() {
  let app = openDownloadedNetworkBook(readium: true); defer { app.terminate() }
  readerAction(app, "朗读").tap(); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 15)); app.buttons["暂停朗读"].tap()
  let sentence = app.staticTexts["tts-current-sentence"].label
  sleep(2)
  let initialStarts = readiumStartCount(app)
  app.buttons["关闭"].firstMatch.tap()
  let back = app.buttons["返回"].firstMatch
  if app.buttons["BackButton"].exists { app.buttons["BackButton"].tap() } else { back.tap() }
  XCTAssertTrue(app.buttons["回到书内朗读处"].waitForExistence(timeout: 10))
  visibleSpeechButton(app, "回到书内朗读处").tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 30))
  XCTAssertTrue(app.buttons["快捷继续朗读"].waitForExistence(timeout: 10))
  XCTAssertFalse(app.buttons["快捷暂停朗读"].exists)
  readerAction(app, "朗读").tap()
  XCTAssertEqual(app.staticTexts["tts-current-sentence"].label, sentence)
  XCTAssertTrue(app.buttons["播放朗读"].exists)
  XCTAssertEqual(readiumStartCount(app), initialStarts, "暂停返回不得重新起播")
  zeroExternalRequests(app)
 }
 func checkEdgeReturn(readium: Bool) {
  let app = openDownloadedNetworkBook(readium: readium, speechAudio: true); defer { app.terminate() }
  readerAction(app, "朗读").tap(); openSpeechOptions(app)
  let engine = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "切换引擎")).firstMatch
  engine.tap(); app.buttons["Edge 在线朗读"].tap()
  XCTAssertTrue(app.alerts["启用 Edge 在线朗读？"].waitForExistence(timeout: 5)); app.alerts.buttons["同意并启用"].tap()
  app.buttons["完成"].firstMatch.tap(); app.buttons["关闭"].firstMatch.tap()
  checkMiniBarReturn(app)
 }
 func testLiveEdgeReturnsToNativeBookTwice() { checkEdgeReturn(readium: false) }
 func testLiveEdgeReturnsToReadiumBookTwice() { checkEdgeReturn(readium: true) }
 func checkRestartResume(_ app: XCUIApplication, reopen: () -> Void) {
  readerAction(app, "朗读").tap(); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 15))
  let nextChapter = app.buttons.matching(identifier: "下一章").allElementsBoundByIndex.reversed().first { $0.isHittable && $0.isEnabled }
  XCTAssertNotNil(nextChapter); nextChapter?.tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 15))
  app.buttons["暂停朗读"].tap()
  let saved = app.buttons["继续上次收听（第 2 章）"]
  XCTAssertTrue(saved.waitForExistence(timeout: 15), app.buttons.allElementsBoundByIndex.map { $0.label }.joined(separator: " | "))
  let nextSentence = app.buttons.matching(identifier: "下一句").allElementsBoundByIndex.reversed().first { $0.isHittable && $0.isEnabled }
  XCTAssertNotNil(nextSentence); nextSentence?.tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 15))
  app.buttons["暂停朗读"].tap()
  app.terminate()
  app.launchArguments.removeAll { $0 == "-resetArchitectureValidation" }
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 15))
  reopen()
  readerAction(app, "朗读").tap()
  let resume = app.buttons["继续上次收听（第 2 章）"]
  XCTAssertTrue(resume.waitForExistence(timeout: 15)); XCTAssertTrue(resume.isEnabled); resume.tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 20))
  app.buttons["暂停朗读"].tap()
  zeroExternalRequests(app)
 }
 func reopenDownloadedSpeechBook(_ app: XCUIApplication) {
  app.buttons["书库"].firstMatch.tap()
  let more = app.buttons["更多操作：架构验证小说"]
  XCTAssertTrue(more.waitForExistence(timeout: 15)); more.tap(); app.buttons.matching(NSPredicate(format: "label IN %@", ["开始阅读", "继续阅读"])).firstMatch.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 30))
 }
 func testPersistentSpeechResumeNative() {
  let app = openDownloadedNetworkBook(readium: false, ambiguous: true); defer { app.terminate() }
  checkRestartResume(app) { reopenDownloadedSpeechBook(app) }
 }
 func testPersistentSpeechResumeReadium() {
  let app = openDownloadedNetworkBook(readium: true, ambiguous: true); defer { app.terminate() }
  checkRestartResume(app) { reopenDownloadedSpeechBook(app) }
 }
 func testPersistentSpeechResumeTXT() {
  let app = start(txt: true); defer { app.terminate() }
  func openTXT() {
   app.buttons["书库"].firstMatch.tap()
   let book = app.staticTexts["架构验证TXT"].firstMatch
   XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  }
  openTXT(); checkRestartResume(app) { openTXT() }
 }
 func testPersistentSpeechResumeOnline() {
  let app = start(); defer { app.terminate() }
  func openOnline() {
   openNovel(app)
   let read = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "继续阅读")).firstMatch
   reveal(read, app: app); read.tap()
  }
  openOnline(); checkRestartResume(app) { openOnline() }
 }
 func testMiniBarReturnsToNativeBookTwice() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  checkMiniBarReturn(app)
 }
 func testMiniBarReturnsToReadiumBookTwice() {
  let app = openDownloadedNetworkBook(readium: true); defer { app.terminate() }
  checkMiniBarReturn(app)
 }
 func testMiniBarReturnsToTXTBookTwice() {
  let app = start(txt: true); defer { app.terminate() }
  let book = app.staticTexts["架构验证TXT"].firstMatch
  XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  checkMiniBarReturn(app)
 }
 func testMiniBarReturnsToOnlineBookTwice() {
  let app = start(); defer { app.terminate() }; openNovel(app)
  let read = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "继续阅读")).firstMatch
  reveal(read, app: app); read.tap()
  checkMiniBarReturn(app)
 }
 func testNativeSpeechPanelSurvivesChromeAndShowsCapabilities() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  readerAction(app, "朗读").tap()
  openSpeechOptions(app); reveal(app.switches["高亮当前朗读句"], app: app); app.buttons["完成"].firstMatch.tap()
  reveal(app.buttons["播放朗读"], app: app, up: false); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 10)); app.buttons["暂停朗读"].tap()
  app.buttons["关闭"].firstMatch.tap()
  let quickPlay = app.buttons["快捷继续朗读"]
  XCTAssertTrue(quickPlay.waitForExistence(timeout: 5)); quickPlay.tap()
  XCTAssertTrue(app.buttons["快捷暂停朗读"].waitForExistence(timeout: 5)); app.buttons["快捷暂停朗读"].tap()
  let highlight = XCTAttachment(screenshot: app.screenshot()); highlight.name = "原生分页系统TTS句子高亮"; highlight.lifetime = .keepAlways; add(highlight)
  let menu = app.buttons["阅读菜单"]; XCTAssertTrue(menu.waitForExistence(timeout: 5))
  XCTAssertFalse(app.buttons["朗读"].exists)
  app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).tap()
  expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: menu); waitForExpectations(timeout: 5)
  app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).tap()
  readerAction(app, "朗读").tap()
  XCTAssertTrue(app.staticTexts["已暂停"].waitForExistence(timeout: 5))
  app.buttons["停止朗读"].tap()
  readerAction(app, "朗读").tap()
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "点按播放，从当前页开始朗读")).firstMatch.waitForExistence(timeout: 5))
  app.buttons["关闭"].firstMatch.tap(); zeroExternalRequests(app)
 }
 func testSpeechNativeFollowTurnsPagesAndManualTurnPauses() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  readerAction(app, "朗读").tap(); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 10)); app.buttons["暂停朗读"].tap()
  // 每次跳句都经过真实系统引擎与跟读回调，避免依赖模拟器语音播放速度。
  for _ in 0..<20 { app.buttons["下一句"].tap() }
  app.buttons["关闭"].firstMatch.tap()
  let laterPage = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", ".*第 [2-9]/.*页.*")).firstMatch
  XCTAssertTrue(laterPage.waitForExistence(timeout: 10), "Speech callbacks must move the native pager")
  let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "系统跟读自动翻页"; shot.lifetime = .keepAlways; add(shot)
  // 底栏已无翻页按钮：点按右缘翻页区执行一次手动翻页。
  app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
  readerAction(app, "朗读").tap()
  XCTAssertTrue(app.staticTexts["正在朗读 · 跟读已暂停"].waitForExistence(timeout: 10), "Manual turning must suspend follow while speech continues")
  app.buttons["关闭"].firstMatch.tap()
  let before = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "第 [0-9]+/[0-9]+ 页.*")).firstMatch.label
  app.buttons["返回"].firstMatch.tap()
  let more = app.buttons["更多操作：架构验证小说"]; XCTAssertTrue(more.waitForExistence(timeout: 10)); more.tap()
  app.buttons.matching(NSPredicate(format: "label IN %@", ["开始阅读", "继续阅读"])).firstMatch.tap()
  let restored = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "第 [0-9]+/[0-9]+ 页.*")).firstMatch
  XCTAssertTrue(restored.waitForExistence(timeout: 20))
  // 进度比较只取「第 X/Y 页」描述；TXT 包装的章描述按 · 分段后同口径。
  XCTAssertEqual(restored.label.components(separatedBy: "·").prefix(2).joined(), before.components(separatedBy: "·").prefix(2).joined())
  zeroExternalRequests(app)
 }
 func assertSpeechAvailable(_ app: XCUIApplication) {
  readerAction(app, "朗读").tap()
  XCTAssertTrue(app.buttons["播放朗读"].waitForExistence(timeout: 5))
  XCTAssertTrue(app.buttons["播放朗读"].isEnabled)
  openSpeechOptions(app); reveal(app.switches["高亮当前朗读句"], app: app)
  XCTAssertTrue(app.switches["自动翻到朗读位置"].exists)
  app.buttons["完成"].firstMatch.tap(); app.buttons["关闭"].firstMatch.tap()
  zeroExternalRequests(app)
 }
 func testEdgeSpeechConsentAndCapabilityFallback() {
  let app = start(txt: true); defer { app.terminate() }
  let book = app.staticTexts["架构验证TXT"].firstMatch; XCTAssertTrue(book.waitForExistence(timeout: 10)); book.tap()
  readerAction(app, "朗读").tap(); openSpeechOptions(app)
  let engine = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "切换引擎")).firstMatch
  reveal(engine, app: app); engine.tap(); app.buttons["Edge 在线朗读"].tap()
  XCTAssertTrue(app.alerts["启用 Edge 在线朗读？"].waitForExistence(timeout: 5))
  app.alerts.buttons["取消"].tap()
  XCTAssertTrue(app.staticTexts["当前引擎：本地 · 系统朗读"].waitForExistence(timeout: 5))
  engine.tap(); app.buttons["Edge 在线朗读"].tap(); app.alerts.buttons["同意并启用"].tap()
  XCTAssertTrue(app.staticTexts["当前引擎：Edge 在线朗读"].waitForExistence(timeout: 5))
  app.buttons["完成"].firstMatch.tap()
  XCTAssertTrue(app.buttons["上一段"].exists)
  app.buttons["播放朗读"].tap()
  // 独立替代组装没有云端服务，不上传夹具正文。
  XCTAssertTrue(app.staticTexts["当前环境不提供 Edge 在线朗读。"].waitForExistence(timeout: 5))
  openSpeechOptions(app); reveal(app.switches["自动翻到朗读位置"], app: app)
  reveal(engine, app: app, up: false); engine.tap(); app.buttons["本地朗读"].tap()
  XCTAssertTrue(app.staticTexts["当前引擎：本地 · 系统朗读"].waitForExistence(timeout: 5))
  engine.tap(); app.buttons["Edge 在线朗读"].tap()
  XCTAssertFalse(app.alerts["启用 Edge 在线朗读？"].exists)
  XCTAssertTrue(app.staticTexts["当前引擎：Edge 在线朗读"].waitForExistence(timeout: 5))
  let edgeVoice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Edge 音色")).firstMatch
  reveal(edgeVoice, app: app); edgeVoice.tap()
  XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "云希")).firstMatch.waitForExistence(timeout: 5))
  XCTAssertFalse(app.buttons["系统默认"].exists)
  app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "云希")).firstMatch.tap()
  let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "书内切换Edge与独立音色"; shot.lifetime = .keepAlways; add(shot)
  let preview = app.buttons["试听当前音色"]; reveal(preview, app: app); preview.tap()
  XCTAssertTrue(app.staticTexts["当前环境不提供在线音色试听。"].waitForExistence(timeout: 5))
  let prefetch = app.switches["提前准备下一段"]; reveal(prefetch, app: app, up: false); prefetch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
  expectation(for: NSPredicate(format: "value == %@", "1"), evaluatedWith: prefetch); waitForExpectations(timeout: 5)
  app.buttons["完成"].firstMatch.tap(); app.buttons["关闭"].firstMatch.tap()
  let back = app.buttons["返回"].firstMatch
  if app.buttons["BackButton"].exists { app.buttons["BackButton"].tap() }
  else if back.exists { back.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
  app.buttons["我的"].firstMatch.tap()
  let globalSpeech = app.buttons["朗读"].firstMatch; reveal(globalSpeech, app: app); globalSpeech.tap()
  reveal(app.switches["高亮当前朗读句"], app: app)
  reveal(app.switches["自动翻到朗读位置"], app: app)
  let globalPrefetch = app.switches["提前准备下一段"]; reveal(globalPrefetch, app: app)
  XCTAssertEqual(globalPrefetch.value as? String, "1")
  zeroExternalRequests(app)
 }
 func testSpeechReadiumOnlineAvailable() {
  let app = start(readium: true); defer { app.terminate() }; openNovel(app)
  let read = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "继续阅读")).firstMatch
  reveal(read, app: app); read.tap()
  XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30))
  assertSpeechAvailable(app)
 }
 func testSpeechReadiumTXTAvailable() {
  let app = start(readium: true, txt: true); defer { app.terminate() }
  let book = app.staticTexts["架构验证TXT"].firstMatch; XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30))
  assertSpeechAvailable(app)
 }
 func testSpeechReadiumNormalStartShowsQuickControls() {
  let app = start(readium: true, txt: true); defer { app.terminate() }
  let book = app.staticTexts["架构验证TXT"].firstMatch; XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30))
  readerAction(app, "朗读").tap(); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 15))
  app.buttons["关闭"].firstMatch.tap()
  XCTAssertTrue(app.buttons["快捷暂停朗读"].waitForExistence(timeout: 5))
  app.buttons["快捷暂停朗读"].tap()
  XCTAssertTrue(app.buttons["快捷继续朗读"].waitForExistence(timeout: 5))
  app.buttons["快捷继续朗读"].tap()
  XCTAssertTrue(app.buttons["快捷暂停朗读"].waitForExistence(timeout: 5))
 }
 func checkScrollSpeechPausesOnDrag(_ app: XCUIApplication) {
  assertSpeechAvailable(app)
  readerAction(app, "朗读").tap(); app.buttons["播放朗读"].tap()
  XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 10))
  app.buttons["关闭"].firstMatch.tap()
  app.swipeUp()
  readerAction(app, "朗读").tap()
  XCTAssertTrue(app.staticTexts["正在朗读 · 跟读已暂停"].waitForExistence(timeout: 10))
  app.buttons["停止朗读"].tap()
 }
 func testSpeechScrollTXTFollowAndManualDrag() {
  let app = start(txt: true); defer { app.terminate() }
  let book = app.staticTexts["架构验证TXT"].firstMatch; XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  checkScrollSpeechPausesOnDrag(app)
 }
 func testSpeechScrollOnlineFollowAndManualDrag() {
  let app = start(); defer { app.terminate() }; openNovel(app)
  let read = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "继续阅读")).firstMatch
  reveal(read, app: app); read.tap()
  checkScrollSpeechPausesOnDrag(app)
 }
 func testNativeNetworkEPUBEndAndUpdate() { checkNetworkEnd(readium: false) }
 func testReadiumNetworkEPUBEndAndUpdate() { checkNetworkEnd(readium: true) }
 func testBookMenuManagementAvoidsBodyRescan() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  openChapterUpdates(app)
  let status = app.staticTexts["architecture-validation-status"]
  XCTAssertTrue(status.label.contains("本机正文 0"))
  let verify = app.buttons["按目录核对章节"]; reveal(verify, app: app); verify.tap()
  let complete = app.staticTexts["章节核对完成。"]; revealInfo(complete, app: app)
  XCTAssertTrue(complete.waitForExistence(timeout: 20))
  XCTAssertTrue(status.label.contains("本机正文 1"))
  app.buttons["关闭"].tap(); openBookManagement(app)
  XCTAssertTrue(app.staticTexts["还有 1 章未下载"].waitForExistence(timeout: 15))
  XCTAssertTrue(status.label.contains("本机正文 1"))
  let check = app.buttons["重新检查更新"]; reveal(check, app: app); check.tap()
  XCTAssertTrue(app.staticTexts["还有 1 章未下载"].waitForExistence(timeout: 15))
  XCTAssertTrue(status.label.contains("本机正文 1"))
  XCTAssertTrue(status.label.contains("正文请求 0"))
  app.buttons["关闭"].tap()
  let more = app.buttons["更多操作：架构验证小说"]; more.tap(); app.buttons.matching(NSPredicate(format: "label IN %@", ["开始阅读", "继续阅读"])).firstMatch.tap()
  readerAction(app, "目录").tap()
  XCTAssertFalse(app.buttons["章节更新"].exists)
  zeroExternalRequests(app)
 }
 func testLargeBookMenuBatchVerification() {
  let app = openDownloadedNetworkBook(readium: false, large: true); defer { app.terminate() }
  openChapterUpdates(app)
  let status = app.staticTexts["architecture-validation-status"]
  XCTAssertTrue(status.label.contains("本机正文 0"))
  let verify = app.buttons["按目录核对章节"]; reveal(verify, app: app); verify.tap()
  let complete = app.staticTexts["章节核对完成。"]; revealInfo(complete, app: app)
  XCTAssertTrue(complete.waitForExistence(timeout: 40))
  XCTAssertTrue(status.label.contains("本机正文 130"))
  XCTAssertTrue(status.label.contains("批次 3"))
  app.buttons["关闭"].tap(); openBookManagement(app)
  XCTAssertTrue(app.staticTexts["还有 1 章未下载"].waitForExistence(timeout: 15))
  XCTAssertTrue(status.label.contains("本机正文 130"))
  XCTAssertTrue(status.label.contains("批次 3"))
  XCTAssertTrue(status.label.contains("正文请求 0"))
  zeroExternalRequests(app)
 }
 func testLegacyUpdateRequiresExplicitOptions() {
  let app = openDownloadedNetworkBook(readium: false); app.terminate()
  app.launchArguments = ["-architectureValidation", "-architectureWebEPUBUpdate", "-architectureLegacyWebEPUB"]
  app.launch(); defer { app.terminate() }
  app.buttons["书库"].firstMatch.tap()
  let more = app.buttons["更多操作：架构验证小说"]; XCTAssertTrue(more.waitForExistence(timeout: 15)); more.tap()
  app.buttons["同步与更新"].tap()
  app.buttons["更新到最新章节"].tap()
  let select = app.buttons["选择语言和译源"]; XCTAssertTrue(select.waitForExistence(timeout: 10)); select.tap()
  let confirm = app.buttons["确认并更新 EPUB"]; XCTAssertTrue(confirm.waitForExistence(timeout: 15)); XCTAssertFalse(confirm.isEnabled)
  app.buttons["译文"].tap(); XCTAssertFalse(confirm.isEnabled)
  app.buttons["取消"].tap()
  let status = app.staticTexts["architecture-validation-status"]
  XCTAssertTrue(status.label.contains("EPUB请求 0"))
  openBookManagement(app)
  let update = app.buttons["更新至最新章节"]; reveal(update, app: app); update.tap()
  XCTAssertTrue(confirm.waitForExistence(timeout: 15)); XCTAssertFalse(confirm.isEnabled)
  app.buttons["双语"].tap(); app.buttons["GPT"].tap(); XCTAssertTrue(confirm.isEnabled); confirm.tap()
  let success = app.staticTexts.matching(NSPredicate(format: "label == %@ OR label == %@", "文件内容没有变化，原阅读位置保留。", "EPUB 已更新，阅读位置按已确认章节恢复。可核对新版章节后继续阅读。")).firstMatch
  revealInfo(success, app: app); XCTAssertTrue(success.waitForExistence(timeout: 30))
  reveal(update, app: app, up: false); update.tap()
  expectation(for: NSPredicate(format: "label CONTAINS %@", "EPUB请求 2"), evaluatedWith: status)
  waitForExpectations(timeout: 15)
  revealInfo(success, app: app); XCTAssertTrue(success.waitForExistence(timeout: 30))
  XCTAssertFalse(app.navigationBars["选择更新设置"].exists)
  app.buttons["关闭"].tap(); more.tap(); app.buttons["同步与更新"].tap(); app.buttons["更新到最新章节"].tap()
  XCTAssertTrue(app.buttons["重新获取并更新 EPUB"].waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func dismissSuccessfulBookUpdate(_ app: XCUIApplication) {
  XCTAssertTrue(app.alerts["书籍更新"].waitForExistence(timeout: 30))
  XCTAssertFalse(app.alerts["操作失败"].exists)
  app.buttons["好"].tap()
 }
 func testMenuUpdateInheritsConfirmedChapterLocally() {
  let app = openDownloadedNetworkBook(readium: false); defer { app.terminate() }
  openChapterUpdates(app)
  let confirm = app.buttons["确认这两个章节对应"]; reveal(confirm, app: app); confirm.tap()
  let pending = app.staticTexts["web-epub-pending-count"]; revealInfo(pending, app: app, up: false)
  XCTAssertEqual(pending.label, "待确认 0 章")
  XCTAssertTrue(app.buttons["关闭"].waitForExistence(timeout: 15)); app.buttons["关闭"].tap()
  let more = app.buttons["更多操作：架构验证小说"]; XCTAssertTrue(more.waitForExistence(timeout: 15)); more.tap()
  app.buttons["同步与更新"].tap()
  app.buttons["更新到最新章节"].tap()
  let update = app.buttons["重新获取并更新 EPUB"]; XCTAssertTrue(update.waitForExistence(timeout: 10)); update.tap()
  dismissSuccessfulBookUpdate(app)
  more.tap(); app.buttons.matching(NSPredicate(format: "label IN %@", ["开始阅读", "继续阅读"])).firstMatch.tap()
  openChapterUpdates(app)
  revealInfo(pending, app: app); XCTAssertEqual(pending.label, "待确认 1 章")
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].label.contains("正文请求 0"))
  zeroExternalRequests(app)
 }
 func testManualWebNovelTXTUpdate() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  defer { app.terminate() }
  let args = ["-architectureValidation", "-architectureWebTXTUpdate"]
  app.launchArguments = args + ["-resetArchitectureValidation"]
  app.launch()
  let shelf = app.buttons["书库"].firstMatch
  XCTAssertTrue(shelf.waitForExistence(timeout: 15)); shelf.tap()
  let more = app.buttons["更多操作：连载验证"].firstMatch
  XCTAssertTrue(more.waitForExistence(timeout: 12)); more.tap()
  app.buttons["同步与更新"].tap()
  app.buttons["更新到最新章节"].tap()
  app.buttons["重新获取并更新 TXT"].tap()
  dismissSuccessfulBookUpdate(app)
  zeroExternalRequests(app)
  app.terminate()
  app.launchArguments = args
  app.launch()
  XCTAssertTrue(shelf.waitForExistence(timeout: 15)); shelf.tap()
  XCTAssertTrue(more.waitForExistence(timeout: 12)); more.tap()
  app.buttons.matching(NSPredicate(format: "label IN %@", ["开始阅读", "继续阅读"])).firstMatch.tap()
  // 只有旧书第二章且启用了单书文字替换，才显示这段文字。
  let body = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "灯塔下的蓝色信笺")).firstMatch
  XCTAssertTrue(body.waitForExistence(timeout: 15))
  readerAction(app, "目录").tap()
  let chapter = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第二章 重逢")).firstMatch
  XCTAssertTrue(chapter.waitForExistence(timeout: 10)); XCTAssertTrue(chapter.isSelected)
  XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第四章 新章")).firstMatch.exists)
  app.buttons["关闭"].firstMatch.tap()
  readerAction(app, "书签").tap()
  let marks = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "第一章 出发"))
  XCTAssertTrue(marks.firstMatch.waitForExistence(timeout: 10)); XCTAssertEqual(marks.count, 1)
  zeroExternalRequests(app)
 }
 func testManualWebNovelEPUBUpdate() {
  let app = start(); defer { app.terminate() }
  openNovel(app)
  app.buttons["下载"].firstMatch.tap()
  let download = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "下载全书 EPUB")).firstMatch
  reveal(download, app: app); download.tap()
  let begin = app.buttons["开始下载"]; reveal(begin, app: app); begin.tap()
  let completed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "EPUB 下载完成")).firstMatch
  finishEPUBDownload(app, completion: completed)
  app.buttons["关闭"].tap()
  app.buttons["书库"].firstMatch.tap()
  let more = app.buttons["更多操作：架构验证小说"]
  XCTAssertTrue(more.waitForExistence(timeout: 10)); more.tap()
  app.buttons["同步与更新"].tap()
  let update = app.buttons["更新到最新章节"]
  XCTAssertTrue(update.waitForExistence(timeout: 10)); update.tap()
  let confirm = app.buttons["重新获取并更新 EPUB"]
  XCTAssertTrue(confirm.waitForExistence(timeout: 10)); confirm.tap()
  dismissSuccessfulBookUpdate(app)
  XCTAssertTrue(more.waitForExistence(timeout: 10))
  more.tap()
  app.buttons["同步与更新"].tap()
  let cloud = app.buttons["从 WebDAV 获取新版 EPUB"]
  XCTAssertTrue(cloud.waitForExistence(timeout: 10)); cloud.tap()
  let fetch = app.buttons["取回云端 EPUB 并合并进度、书签"]
  XCTAssertTrue(fetch.waitForExistence(timeout: 10)); fetch.tap()
  XCTAssertTrue(app.alerts["操作失败"].waitForExistence(timeout: 15))
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "请先开启 WebDAV")).firstMatch.exists)
  app.buttons["好"].tap()
  XCTAssertTrue(more.waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func checkBookStyleAndText(readium: Bool) {
  let app = openDownloadedNetworkBook(readium: readium); defer { app.terminate() }
  readerAction(app, "设置").tap()
  let scope = app.switches["本书使用独立样式"].firstMatch
  XCTAssertTrue(scope.waitForExistence(timeout: 10))
  if scope.value as? String != "1" { scope.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
  let increase = app.buttons["放大字号"]; reveal(increase, app: app); increase.tap()
  app.buttons["应用"].firstMatch.tap()
  readerAction(app, "设置").tap()
  reveal(app.buttons["本书文字处理"].firstMatch, app: app); app.buttons["本书文字处理"].firstMatch.tap()
  XCTAssertTrue(app.navigationBars["本书文字处理"].waitForExistence(timeout: 10))
  // SwiftUI 弹层背后的阅读设置仍可能出现在无障碍树中，需验证开关不能被操作。
  XCTAssertFalse(scope.isHittable, "Underlying book style switch must not be actionable")
  let original = app.textFields["原词，例如人名"]; reveal(original, app: app); original.tap(); original.typeText("替代服务\n")
  app.textFields["替换为（可留空）"].typeText("本书替换\n")
  app.buttons["添加或更新"].tap(); app.buttons["应用"].firstMatch.tap()
  reveal(scope, app: app, up: false)
  XCTAssertTrue(scope.waitForExistence(timeout: 10)); XCTAssertEqual(scope.value as? String, "1")
  scope.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
  app.buttons["应用"].firstMatch.tap()
  readerAction(app, "设置").tap()
  reveal(app.buttons["本书文字处理"].firstMatch, app: app); app.buttons["本书文字处理"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["本书替换"].waitForExistence(timeout: 10))
  app.buttons["关闭"].firstMatch.tap()
  zeroExternalRequests(app)
 }
 func testSingleBookPreferencesAndReplacement() { checkBookStyleAndText(readium: false) }
 func testReadiumBookStyleAndText() { checkBookStyleAndText(readium: true) }
 func checkManualWenkuAssociation(groupWithWork: Bool) {
  let app = start(txt: true); defer { app.terminate() }
  app.buttons["书库"].firstMatch.tap()
  let more = app.buttons["更多操作：架构验证TXT"]
  XCTAssertTrue(more.waitForExistence(timeout: 15)); more.tap()
  XCTAssertTrue(app.buttons["阅读状态"].waitForExistence(timeout: 5))
  app.buttons["整理书籍"].tap(); app.buttons["关联文库作品／分卷"].tap()
  let search = app.buttons["搜索作品"]; XCTAssertTrue(search.waitForExistence(timeout: 10)); search.tap()
  let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "架构验证文库", "wenku-one")).firstMatch
  XCTAssertTrue(result.waitForExistence(timeout: 15)); result.tap()
  let volume = app.buttons["volume-one.epub"].firstMatch
  for _ in 0..<6 {
   if volume.exists && volume.frame.midY < app.frame.height * 0.70 && volume.frame.minY > 100 { break }
   app.collectionViews.allElementsBoundByIndex.last?.swipeUp()
  }
  XCTAssertTrue(volume.exists && volume.isHittable); volume.tap()
  if !groupWithWork {
   let group = app.switches["同时归入作品系列"].firstMatch
   for _ in 0..<6 {
    if group.exists && group.frame.midY < app.frame.height * 0.70 && group.frame.minY > 100 { break }
    app.collectionViews.allElementsBoundByIndex.last?.swipeUp()
   }
   group.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
   XCTAssertEqual(group.value as? String, "0")
  }
  let save = app.buttons["保存关联"]
  XCTAssertTrue(save.isEnabled, "Selecting a volume must enable saving")
  save.tap()
  expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.navigationBars["关联文库作品／分卷"])
  waitForExpectations(timeout: 15)
  if groupWithWork {
  let seriesSegment = app.segmentedControls.buttons.matching(NSPredicate(format: "label CONTAINS %@", "系列")).firstMatch
  XCTAssertTrue(seriesSegment.waitForExistence(timeout: 15)); seriesSegment.tap()
  let series = app.staticTexts["架构验证文库"].firstMatch
  XCTAssertTrue(series.waitForExistence(timeout: 15)); series.tap()
  }
  XCTAssertTrue(more.waitForExistence(timeout: 15)); more.tap(); app.buttons["整理书籍"].tap(); app.buttons["关联文库作品／分卷"].tap()
  XCTAssertTrue(app.staticTexts["volume-one.epub"].waitForExistence(timeout: 10))
  let unlink = app.buttons["解除关联"]; reveal(unlink, app: app); unlink.tap()
  let confirm = app.buttons["确认解除关联"].firstMatch
  XCTAssertTrue(confirm.waitForExistence(timeout: 10)); confirm.tap()
  expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.navigationBars["关联文库作品／分卷"])
  waitForExpectations(timeout: 15)
  zeroExternalRequests(app)
 }
 func testManualWenkuAssociation() { checkManualWenkuAssociation(groupWithWork: true) }
 func testManualWenkuAssociationKeepsSeries() { checkManualWenkuAssociation(groupWithWork: false) }
 func checkExactSearchAndReturn(readium: Bool) {
  let app = openDownloadedNetworkBook(readium: readium); defer { app.terminate() }
  readerAction(app, "书内搜索").tap()
  let query = app.textFields.firstMatch; XCTAssertTrue(query.waitForExistence(timeout: 10)); query.tap(); query.typeText("替代服务")
  app.buttons["查找"].tap()
  let found = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "找到 ")).firstMatch
  XCTAssertTrue(found.waitForExistence(timeout: 20))
  let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "第一章", "替代服务")).firstMatch
  XCTAssertTrue(result.waitForExistence(timeout: 10)); result.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 20))
  let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = readium ? "Readium精准搜索命中" : "原生精准搜索命中"; screenshot.lifetime = .keepAlways; add(screenshot)
  let back = readerAction(app, "回到刚才阅读处"); back.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 10))
 }
 func testNativeExactSearchAndReturn() { checkExactSearchAndReturn(readium: false) }
 func testReadiumExactSearchAndReturn() { checkExactSearchAndReturn(readium: true) }
 func testWenkuDiscoverLevel() {
  let app = start(); defer { app.terminate() }
  app.buttons["发现"].firstMatch.tap()
  app.buttons["文库小说"].firstMatch.tap()
  let menu = app.buttons["wenku-level"].firstMatch
  XCTAssertTrue(menu.waitForExistence(timeout: 10))
  menu.tap()
  let choice = app.buttons["轻文学"].firstMatch
  XCTAssertTrue(choice.waitForExistence(timeout: 5))
  for name in ["全部小说", "轻小说", "文学", "非小说"] { XCTAssertTrue(app.buttons[name].exists) }
  XCTAssertFalse(app.buttons["R18男性向"].exists)
  XCTAssertFalse(app.buttons["R18女性向"].exists)
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = "wenku-filter"; shot.lifetime = .keepAlways; add(shot)
  choice.tap()
  let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "文库分级样本 2")).firstMatch
  XCTAssertTrue(result.waitForExistence(timeout: 8))
  app.buttons["网络小说"].firstMatch.tap()
  app.buttons["文库小说"].firstMatch.tap()
  XCTAssertTrue(result.waitForExistence(timeout: 5))
  menu.tap()
  app.buttons["全部小说"].firstMatch.tap()
  XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "独立出版目录样本")).firstMatch.waitForExistence(timeout: 8))
  zeroExternalRequests(app)
 }
 func testWenkuPublicationGalleryIndependence() {
  let app = start(); defer { app.terminate() }
  app.buttons["发现"].firstMatch.tap()
  let tab = app.buttons["文库小说"].firstMatch
  XCTAssertTrue(tab.waitForExistence(timeout: 10)); tab.tap()
  let work = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "独立出版目录样本")).firstMatch
  XCTAssertTrue(work.waitForExistence(timeout: 10)); work.tap()
  let one = app.staticTexts["volume-one.epub"].firstMatch
  let two = app.staticTexts["volume-two.epub"].firstMatch
  XCTAssertTrue(two.waitForExistence(timeout: 10))
  XCTAssertLessThan(one.frame.minY, two.frame.minY)
  XCTAssertFalse(app.staticTexts["出版物乙"].exists)
  app.buttons["正序 ↑"].firstMatch.tap()
  XCTAssertTrue(app.buttons["倒序 ↓"].waitForExistence(timeout: 8))
  XCTAssertLessThan(two.frame.minY, one.frame.minY)
  app.buttons["卷封面"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["出版物乙"].waitForExistence(timeout: 8))
  XCTAssertTrue(app.staticTexts["1 / 3"].exists)
  app.swipeLeft()
  XCTAssertTrue(app.staticTexts["出版物甲"].waitForExistence(timeout: 8))
  app.swipeLeft()
  XCTAssertTrue(app.staticTexts["独立画集"].waitForExistence(timeout: 8))
  XCTAssertTrue(app.staticTexts["封面加载失败"].firstMatch.waitForExistence(timeout: 8))
  app.buttons["完成"].firstMatch.tap()
  XCTAssertTrue(two.waitForExistence(timeout: 8))
  XCTAssertLessThan(two.frame.minY, one.frame.minY)
  let actions = app.buttons.matching(NSPredicate(format: "label == %@", "下载 EPUB")).allElementsBoundByIndex
  XCTAssertEqual(actions.count, 2)
  let top = actions.min { $0.frame.minY < $1.frame.minY }!
  top.tap()
  XCTAssertTrue(app.navigationBars["下载 EPUB"].waitForExistence(timeout: 10))
  // 面板后方列表也可能留在辅助功能树中，单独核对面板里的实际下载标识。
  let requested = app.staticTexts["wenku-download-volume-id"]
  XCTAssertTrue(requested.waitForExistence(timeout: 8))
  XCTAssertEqual(requested.label, "volume-two.epub")
  zeroExternalRequests(app)
 }
 func openWenkuDownload(_ app: XCUIApplication) {
  app.buttons["发现"].firstMatch.tap()
  let tab = app.buttons["文库小说"].firstMatch
  XCTAssertTrue(tab.waitForExistence(timeout: 10)); tab.tap()
  let work = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "架构验证文库")).firstMatch
  XCTAssertTrue(work.waitForExistence(timeout: 10)); work.tap()
  let volume = app.staticTexts["volume-one.epub"].firstMatch
  XCTAssertTrue(volume.waitForExistence(timeout: 10))
  XCTAssertFalse(app.buttons["卷封面"].firstMatch.exists)
  let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
  screenshot.name = "文库主页"; screenshot.lifetime = .keepAlways; add(screenshot)
  app.buttons["选择分卷"].firstMatch.tap()
  app.buttons["下载 EPUB"].firstMatch.tap()
  XCTAssertTrue(app.navigationBars["下载 EPUB"].waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testWenkuWorkPage() {
  let app = start(); defer { app.terminate() }
  openWenkuDownload(app)
 }
 func testWenkuIntakeExpandsInPlace() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle); defer { app.terminate() }
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-architectureWebEPUBUpdate", "-architectureBatchIntake", "-architectureAppendIntake"]
  app.launch()
  let title = app.navigationBars["待确认入库"].firstMatch
  XCTAssertTrue(title.waitForExistence(timeout: 15))
  XCTAssertTrue(app.buttons["跳过此卷"].exists)
  XCTAssertFalse(app.buttons["全选"].exists)
  let singleY = title.frame.minY
  XCTAssertTrue(app.staticTexts["已选 1 / 3 卷"].waitForExistence(timeout: 16))
  Thread.sleep(forTimeInterval: 0.8)
  XCTAssertLessThan(title.frame.minY, singleY)
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = "expanded-intake"; shot.lifetime = .keepAlways; add(shot)
  app.buttons["全选"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["已选 3 / 3 卷"].waitForExistence(timeout: 6))
  app.buttons["跳过所选"].firstMatch.tap()
  app.buttons["跳过并删除暂存文件"].firstMatch.tap()
  XCTAssertTrue(title.waitForNonExistence(timeout: 6))
  openDownloadQueue(app)
  XCTAssertTrue(app.staticTexts["已取消"].firstMatch.waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testWenkuBatchIntakeRelaunch() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle); defer { app.terminate() }
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-architectureWebEPUBUpdate", "-architectureBatchIntake"]
  app.launch()
  let batch = app.navigationBars["待确认入库"]
  XCTAssertTrue(batch.waitForExistence(timeout: 25))
  let all = app.staticTexts["已选 3 / 3 卷"]
  if !all.waitForExistence(timeout: 3) { app.buttons["全选"].firstMatch.tap() }
  XCTAssertTrue(all.waitForExistence(timeout: 8))
  // 在用户尚未做任何选择时中止进程。第二次启动禁止文件传输，缺少任意暂存件都会失败。
  app.terminate()
  app.launchArguments = ["-architectureValidation", "-architectureRejectTransfer"]
  app.launch()
  XCTAssertTrue(batch.waitForExistence(timeout: 20))
  XCTAssertTrue(all.waitForExistence(timeout: 8))
  Thread.sleep(forTimeInterval: 0.7)
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = "batch-restored"; shot.lifetime = .keepAlways; add(shot)
  app.buttons["稍后处理"].firstMatch.tap()
  XCTAssertTrue(batch.waitForNonExistence(timeout: 6))
  app.terminate(); app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 15))
  openDownloadQueue(app)
  let process = app.buttons["批量处理"].firstMatch
  XCTAssertTrue(process.waitForExistence(timeout: 10))
  let queueShot = XCTAttachment(screenshot: app.screenshot())
  queueShot.name = "pending-queue"; queueShot.lifetime = .keepAlways; add(queueShot)
  process.tap()
  XCTAssertTrue(all.waitForExistence(timeout: 8))
  app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "第 1 卷.epub")).firstMatch.tap()
  XCTAssertTrue(app.staticTexts["已选 2 / 3 卷"].waitForExistence(timeout: 5))
  app.buttons["修复并标准化后入库"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["已完成"].firstMatch.waitForExistence(timeout: 15))
  let last = app.buttons["处理"].firstMatch
  XCTAssertTrue(last.waitForExistence(timeout: 10)); last.tap()
  let issue = app.navigationBars["待确认入库"].firstMatch
  XCTAssertTrue(issue.waitForExistence(timeout: 8))
  app.buttons["按原样直接入库"].tap()
  app.buttons["记录"].firstMatch.tap()
  for i in 1...3 {
   XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "第 \(i) 卷.epub")).firstMatch.waitForExistence(timeout: 12))
  }
  XCTAssertFalse(app.staticTexts["已取消"].exists)
  let done = XCTAttachment(screenshot: app.screenshot())
  done.name = "batch-done"; done.lifetime = .keepAlways; add(done)
  zeroExternalRequests(app)
 }
 func testWenkuIntakeAfterClosing() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle); defer { app.terminate() }
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-architectureWebEPUBUpdate", "-architectureSlowWenku"]
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 15))
  openWenkuDownload(app)
  let download = app.buttons["下载到本地"].firstMatch
  reveal(download, app: app); download.tap()
  app.navigationBars["下载 EPUB"].buttons["关闭"].firstMatch.tap()
  app.buttons["书库"].firstMatch.tap()
  let issue = app.navigationBars["待确认入库"].firstMatch
  XCTAssertTrue(issue.waitForExistence(timeout: 15))
  XCTAssertFalse(app.buttons["全选"].exists)
  XCTAssertTrue(app.buttons["跳过此卷"].exists)
  Thread.sleep(forTimeInterval: 0.7)
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = "wenku-intake"; shot.lifetime = .keepAlways; add(shot)
  app.terminate()
  app.launchArguments = ["-architectureValidation", "-architectureRejectTransfer"]
  app.launch()
  XCTAssertTrue(issue.waitForExistence(timeout: 15))
  app.buttons["修复并标准化后入库"].tap()
  openDownloadQueue(app)
  XCTAssertTrue(app.staticTexts["已完成"].firstMatch.waitForExistence(timeout: 15))
  zeroExternalRequests(app)
 }
 func testWenkuQueueRelaunch() {
  let app = start(webUpdate: true); defer { app.terminate() }
  openDownloadQueue(app)
  app.buttons["暂停调度"].firstMatch.tap()
  app.navigationBars.buttons.element(boundBy: 0).tap()
  openWenkuDownload(app)
  let add = app.buttons["下载到本地"].firstMatch
  reveal(add, app: app); add.tap()
  XCTAssertTrue(app.buttons["取消下载"].firstMatch.waitForExistence(timeout: 8))
  app.terminate()
  app.launchArguments = ["-architectureValidation", "-architectureWebEPUBUpdate"]
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 15))
  openDownloadQueue(app)
  let volume = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "volume-one.epub")).firstMatch
  XCTAssertTrue(volume.waitForExistence(timeout: 8))
  app.buttons["恢复调度"].firstMatch.tap()
  let issue = app.navigationBars["待确认入库"].firstMatch
  XCTAssertTrue(issue.waitForExistence(timeout: 15))
  app.buttons["按原样直接入库"].tap()
  XCTAssertTrue(app.staticTexts["已完成"].firstMatch.waitForExistence(timeout: 15))
  XCTAssertTrue(volume.exists)
  zeroExternalRequests(app)
 }
 func testWorkNavigationAndShelfPreferences() {
  let app = start(); defer { app.terminate() }
  openNovel(app)
  let sources = app.buttons["译源进度"].firstMatch
  XCTAssertTrue(sources.waitForExistence(timeout: 12)); sources.tap()
  XCTAssertTrue(app.navigationBars["译源进度"].waitForExistence(timeout: 8))
  app.buttons["完成"].firstMatch.tap()
  app.buttons["正序 ↑"].firstMatch.tap()
  XCTAssertTrue(app.buttons["倒序 ↓"].firstMatch.waitForExistence(timeout: 5))
  app.buttons["自定义封面"].firstMatch.tap()
  let color = app.buttons["配色 2"].firstMatch
  XCTAssertTrue(color.waitForExistence(timeout: 8)); color.tap()
  app.buttons["保存"].firstMatch.tap()
  XCTAssertTrue(sources.waitForExistence(timeout: 8))
  app.buttons["书库"].firstMatch.tap()
  let switcher = app.buttons["library-shelf-switcher"].firstMatch
  XCTAssertTrue(switcher.waitForExistence(timeout: 10))
  switcher.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
  let web = app.buttons["网络小说"].firstMatch
  XCTAssertTrue(web.waitForExistence(timeout: 8)); web.tap()
  let more = app.buttons["网络小说书架菜单"].firstMatch
  XCTAssertTrue(more.waitForExistence(timeout: 10)); more.tap()
  app.buttons["管理本机分组"].firstMatch.tap()
  let field = app.textFields["分组名称"]
  XCTAssertTrue(field.waitForExistence(timeout: 10)); field.tap(); field.typeText("Test Group")
  app.buttons["新建"].tap()
  XCTAssertTrue(app.staticTexts["Test Group"].firstMatch.waitForExistence(timeout: 8))
  app.buttons["关闭"].firstMatch.tap()
  let group = app.buttons["Test Group"].firstMatch
  XCTAssertTrue(group.waitForExistence(timeout: 8)); group.tap()
  XCTAssertTrue(app.buttons["清除筛选"].firstMatch.waitForExistence(timeout: 8))
  app.buttons["清除筛选"].firstMatch.tap()
  // 打开详情可得到目录快照，批量置顶后应能在已缓存分区筛回同一本书。
  app.segmentedControls.buttons["已缓存"].firstMatch.tap()
  let book = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "架构验证小说")).firstMatch
  XCTAssertTrue(book.waitForExistence(timeout: 10))
  more.tap(); app.buttons["批量管理"].firstMatch.tap()
  let all = app.buttons["全选当前结果"].firstMatch
  XCTAssertTrue(all.waitForExistence(timeout: 10)); all.tap()
  app.buttons["置顶"].firstMatch.tap()
  XCTAssertTrue(more.waitForExistence(timeout: 10)); more.tap()
  app.buttons["筛选与排序"].firstMatch.tap()
  let pinned = app.switches["仅置顶"].firstMatch
  XCTAssertTrue(pinned.waitForExistence(timeout: 10))
  // Form 将整行上报为开关，触点需落在右侧的实际控件上。
  pinned.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
  XCTAssertEqual(pinned.value as? String, "1")
  app.buttons["应用"].firstMatch.tap()
  XCTAssertTrue(app.buttons["清除筛选"].firstMatch.waitForExistence(timeout: 8))
  XCTAssertTrue(book.waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 // 用真实详情视图检查宽屏编排和旋转后返回，保持替代后台与生产数据隔离。
 func testAdaptiveNovelDetailRotation() {
  XCUIDevice.shared.orientation = .portrait
  defer { XCUIDevice.shared.orientation = .portrait }
  let app = start(); defer { app.terminate() }
  openNovel(app)
  for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .portrait] {
   XCUIDevice.shared.orientation = orientation
   let title = app.staticTexts["novel-detail-title"]
   let introduction = app.staticTexts["novel-detail-introduction"]
   XCTAssertTrue(title.waitForExistence(timeout: 10))
   XCTAssertTrue(introduction.waitForExistence(timeout: 10))
   let wide = app.frame.width >= 800
   let predicate = wide
    ? NSPredicate { _, _ in introduction.frame.minX > title.frame.maxX }
    : NSPredicate { _, _ in introduction.frame.minY > title.frame.maxY }
   expectation(for: predicate, evaluatedWith: app)
   waitForExpectations(timeout: 10)
   XCTAssertGreaterThanOrEqual(title.frame.minX, app.frame.minX)
   XCTAssertLessThanOrEqual(introduction.frame.maxX, app.frame.maxX)
   let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
   screenshot.name = "详情自适应-\(orientation.rawValue)"; screenshot.lifetime = .keepAlways; add(screenshot)
  }
  zeroExternalRequests(app)
 }
 func checkReaderPanelRotation(readium: Bool) {
  XCUIDevice.shared.orientation = .portrait
  defer { XCUIDevice.shared.orientation = .portrait }
  let app = openDownloadedNetworkBook(readium: readium); defer { app.terminate() }
  for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
   XCUIDevice.shared.orientation = orientation
   XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 20))
   readerAction(app, "设置").tap()
   let bar = app.navigationBars["阅读设置"]
   XCTAssertTrue(bar.waitForExistence(timeout: 10))
   let slider = app.sliders.firstMatch
   for _ in 0..<8 {
    if slider.exists && slider.isHittable { break }
    app.collectionViews.allElementsBoundByIndex.last?.swipeUp()
   }
   XCTAssertTrue(slider.exists && slider.isHittable)
   XCTAssertLessThanOrEqual(slider.frame.width, 680)
   XCTAssertTrue(bar.buttons["应用"].exists)
   XCTAssertTrue(bar.buttons["关闭"].isHittable)
   let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
   screenshot.name = "阅读设置-\(readium ? "Readium" : "原生")-\(orientation.rawValue)"
   screenshot.lifetime = .keepAlways; add(screenshot)
   bar.buttons["关闭"].tap()
   XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 10))
  }
  zeroExternalRequests(app)
 }
 func testNativeReaderPanelRotation() { checkReaderPanelRotation(readium: false) }
 func testReadiumReaderPanelRotation() { checkReaderPanelRotation(readium: true) }
 func testAdaptiveDiscoveryAndLibrarySelection() {
  XCUIDevice.shared.orientation = .portrait
  defer { XCUIDevice.shared.orientation = .portrait }
  let app = start(txt: true); defer { app.terminate() }
  app.buttons["发现"].firstMatch.tap()
  let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "discover-card-")).firstMatch
  XCTAssertTrue(card.waitForExistence(timeout: 20))
  for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .portrait] {
   XCUIDevice.shared.orientation = orientation
   XCTAssertTrue(card.waitForExistence(timeout: 10))
   let width = min(1120.0, max(0.0, app.frame.width - 40))
   let columns = max(1, Int((width + 20) / 360))
   expectation(for: NSPredicate { _, _ in card.frame.width <= width / Double(columns) + 2 }, evaluatedWith: app)
   waitForExpectations(timeout: 10)
   for _ in 0..<8 {
    if card.isHittable { break }
    // 从右侧空白区域滚动，避免横屏时手势落在横向筛选条或底栏上。
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.8))
     .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.25)))
   }
   XCTAssertTrue(card.isHittable)
   XCTAssertGreaterThanOrEqual(card.frame.minX, app.frame.minX)
   XCTAssertLessThanOrEqual(card.frame.maxX, app.frame.maxX)
   let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
   screenshot.name = "发现自适应-\(orientation.rawValue)"; screenshot.lifetime = .keepAlways; add(screenshot)
  }
  card.tap()
  XCTAssertTrue(app.navigationBars["作品详情"].waitForExistence(timeout: 10))
  app.buttons["书库"].firstMatch.tap()
  app.buttons["书库菜单"].tap(); app.buttons["选择书籍"].tap()
  app.buttons["全选"].tap()
  let count = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "已选 ")).firstMatch
  XCTAssertTrue(count.waitForExistence(timeout: 10))
  let selected = count.label
  for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .portrait] {
   XCUIDevice.shared.orientation = orientation
   var rowMidYs: [CGFloat] = []
   for label in ["移入系列", "移出系列", "删除", "压缩分享"] {
    let button = app.buttons[label].firstMatch
    XCTAssertTrue(button.waitForExistence(timeout: 10))
    XCTAssertTrue(button.isHittable)
    XCTAssertGreaterThanOrEqual(button.frame.minX, app.frame.minX)
    XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX)
    rowMidYs.append(button.frame.midY)
   }
   if let firstMidY = rowMidYs.first {
    for midY in rowMidYs {
     XCTAssertLessThanOrEqual(abs(midY - firstMidY), 4)
    }
   }
   XCTAssertEqual(count.label, selected)
   let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
   screenshot.name = "书库批量操作-\(orientation.rawValue)"; screenshot.lifetime = .keepAlways; add(screenshot)
  }
  app.buttons["移入系列"].firstMatch.tap()
  XCTAssertTrue(app.buttons["新建系列…"].waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testIPadBrowseColumnsAndFullWindowReading() {
  XCUIDevice.shared.orientation = .landscapeLeft
  defer { XCUIDevice.shared.orientation = .portrait }
  let app = start(txt: true); defer { app.terminate() }
  app.buttons["书库"].firstMatch.tap()
  app.buttons["搜索书库"].tap()
  let query = app.textFields["搜索书名或作者"]
  XCTAssertTrue(query.waitForExistence(timeout: 10)); query.tap(); query.typeText("架构\n")
  let book = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-book-")).firstMatch
  XCTAssertTrue(book.waitForExistence(timeout: 20)); book.tap()
  let read = app.buttons["library-detail-read"]
  XCTAssertTrue(read.waitForExistence(timeout: 15))
  XCTAssertTrue(book.isHittable); XCTAssertTrue(read.isHittable)
  XCTAssertLessThan(book.frame.maxX, read.frame.minX)
  for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
   XCUIDevice.shared.orientation = orientation
   XCTAssertTrue(read.waitForExistence(timeout: 10))
  }
  read.tap()
  let menu = app.buttons["阅读菜单"].firstMatch
  XCTAssertTrue(menu.waitForExistence(timeout: 30))
  XCTAssertFalse(book.isHittable)
  let back = app.buttons["返回"].firstMatch
  XCTAssertTrue(back.waitForExistence(timeout: 10))
  XCTAssertLessThan(back.frame.midX, app.frame.width * 0.2)
  back.tap()
  XCTAssertTrue(read.waitForExistence(timeout: 10)); XCTAssertTrue(read.isHittable)
  XCTAssertTrue(book.isHittable)
  XCTAssertEqual(query.value as? String, "架构")
  let libraryShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
  libraryShot.name = "iPad书库双栏与阅读返回"; libraryShot.lifetime = .keepAlways; add(libraryShot)
  app.buttons["发现"].firstMatch.tap()
  let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "discover-card-")).firstMatch
  XCTAssertTrue(card.waitForExistence(timeout: 20)); card.tap()
  let title = app.staticTexts["novel-detail-title"]
  XCTAssertTrue(title.waitForExistence(timeout: 15))
  XCTAssertTrue(card.isHittable)
  XCTAssertLessThan(card.frame.maxX, title.frame.minX)
  let continueReading = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "继续阅读")).firstMatch
  for _ in 0..<8 {
   if continueReading.exists && continueReading.isHittable { break }
   app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.8))
    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.25)))
  }
  XCTAssertTrue(continueReading.isHittable); continueReading.tap()
  XCTAssertTrue(menu.waitForExistence(timeout: 30))
  let onlineBack = app.buttons["返回"].firstMatch
  XCTAssertTrue(onlineBack.waitForExistence(timeout: 10)); onlineBack.tap()
  XCTAssertTrue(title.waitForExistence(timeout: 15)); XCTAssertTrue(card.isHittable)
  app.buttons["书库"].firstMatch.tap()
  XCTAssertTrue(read.waitForExistence(timeout: 10)); XCTAssertTrue(book.isHittable)
  XCTAssertEqual(query.value as? String, "架构")
  zeroExternalRequests(app)
 }
 func testIPadBrowseCollapsePreservesState() {
  XCUIDevice.shared.orientation = .landscapeLeft
  defer { XCUIDevice.shared.orientation = .portrait }
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-architectureTXT", "-architectureBrowseResize"]
  app.launch(); defer { app.terminate() }
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 20))
  app.buttons["书库"].firstMatch.tap(); app.buttons["搜索书库"].tap()
  let query = app.textFields["搜索书名或作者"]
  XCTAssertTrue(query.waitForExistence(timeout: 10)); query.tap(); query.typeText("架构\n")
  let book = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-book-")).firstMatch
  XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  let read = app.buttons["library-detail-read"]
  XCTAssertTrue(read.waitForExistence(timeout: 10)); XCTAssertTrue(book.isHittable)
  let resize = app.buttons["architecture-browse-resize"]
  XCTAssertTrue(resize.waitForExistence(timeout: 10)); resize.tap()
  XCTAssertTrue(read.waitForExistence(timeout: 10))
  expectation(for: NSPredicate { _, _ in !book.isHittable && read.isHittable }, evaluatedWith: app)
  waitForExpectations(timeout: 10)
  let narrow = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
  narrow.name = "验证内容区480点-单列详情"; narrow.lifetime = .keepAlways; add(narrow)
  let compactBack = app.navigationBars["书籍详情"].buttons.element(boundBy: 0)
  XCTAssertTrue(compactBack.exists); compactBack.tap()
  expectation(for: NSPredicate { _, _ in book.isHittable && !read.isHittable }, evaluatedWith: app)
  waitForExpectations(timeout: 10)
  XCTAssertEqual(query.value as? String, "架构")
  book.tap()
  expectation(for: NSPredicate { _, _ in read.isHittable && !book.isHittable }, evaluatedWith: app)
  waitForExpectations(timeout: 10)
  resize.tap()
  expectation(for: NSPredicate { _, _ in book.isHittable && read.isHittable }, evaluatedWith: app)
  waitForExpectations(timeout: 10)
  XCTAssertEqual(query.value as? String, "架构")
  app.buttons["发现"].firstMatch.tap()
  let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "discover-card-")).firstMatch
  XCTAssertTrue(card.waitForExistence(timeout: 15)); card.tap()
  let title = app.staticTexts["novel-detail-title"]
  XCTAssertTrue(title.waitForExistence(timeout: 10))
  resize.tap()
  expectation(for: NSPredicate { _, _ in !card.isHittable && title.isHittable }, evaluatedWith: app)
  waitForExpectations(timeout: 10)
  resize.tap()
  expectation(for: NSPredicate { _, _ in card.isHittable && title.isHittable }, evaluatedWith: app)
  waitForExpectations(timeout: 10)
  let wide = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
  wide.name = "恢复宽内容区-保留发现选择"; wide.lifetime = .keepAlways; add(wide)
  zeroExternalRequests(app)
 }
 func testIPadLibraryReturnsToSelectedBookAfterReading() {
  XCUIDevice.shared.orientation = .landscapeLeft
  defer { XCUIDevice.shared.orientation = .portrait }
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-seedPerformanceLibrary", "-performanceLibraryCount", "300"]
  app.launch(); defer { app.terminate() }
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 20))
  let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-book-"))
  XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30))
  for _ in 0..<6 {
   app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.8))
    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.3)))
  }
  let visible = rows.allElementsBoundByIndex.filter { $0.isHittable }
  XCTAssertFalse(visible.isEmpty)
  let book = visible[visible.count / 2]
  let identifier = book.identifier
  book.tap()
  let read = app.buttons["library-detail-read"]
  XCTAssertTrue(read.waitForExistence(timeout: 15)); read.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 30))
  app.buttons["返回"].firstMatch.tap()
  let returned = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  expectation(for: NSPredicate { _, _ in returned.exists && returned.isHittable }, evaluatedWith: app)
  waitForExpectations(timeout: 15)
  XCTAssertTrue(read.exists)
  let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
  shot.name = "300本书库阅读返回定位"; shot.lifetime = .keepAlways; add(shot)
  zeroExternalRequests(app)
 }
 func testIPadBrowseSeriesRankingAndWenku() {
  XCUIDevice.shared.orientation = .landscapeLeft
  defer { XCUIDevice.shared.orientation = .portrait }
  let app = start(txt: true); defer { app.terminate() }
  app.buttons["书库"].firstMatch.tap()
  let more = app.buttons["更多操作：架构验证TXT"]
  XCTAssertTrue(more.waitForExistence(timeout: 15)); more.tap()
  app.buttons["整理书籍"].tap(); app.buttons["移入系列"].firstMatch.tap(); app.buttons["新建系列…"].firstMatch.tap()
  let field = app.textFields.firstMatch
  XCTAssertTrue(field.waitForExistence(timeout: 10)); field.typeText("双栏系列")
  app.buttons["创建并移入"].tap()
  let seriesTab = app.segmentedControls.buttons.matching(NSPredicate(format: "label CONTAINS %@", "系列")).firstMatch
  XCTAssertTrue(seriesTab.waitForExistence(timeout: 10)); seriesTab.tap()
  let series = app.staticTexts["双栏系列"].firstMatch
  XCTAssertTrue(series.waitForExistence(timeout: 10)); series.tap()
  let book = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-book-")).firstMatch
  XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  let read = app.buttons["library-detail-read"]
  XCTAssertTrue(read.waitForExistence(timeout: 10))
  XCTAssertTrue(book.isHittable)
  XCTAssertLessThan(book.frame.maxX, read.frame.minX)
  app.buttons["发现"].firstMatch.tap()
  let ranking = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "排行榜")).firstMatch
  XCTAssertTrue(ranking.waitForExistence(timeout: 15)); ranking.tap()
  let rankedBook = app.scrollViews.firstMatch.staticTexts["架构验证小说"].firstMatch
  XCTAssertTrue(rankedBook.waitForExistence(timeout: 15)); rankedBook.tap()
  let title = app.staticTexts["novel-detail-title"]
  XCTAssertTrue(title.waitForExistence(timeout: 15))
  XCTAssertTrue(rankedBook.isHittable)
  XCTAssertLessThan(rankedBook.frame.maxX, title.frame.minX)
  let rankingBar = app.navigationBars["小说排行榜"]
  XCTAssertTrue(rankingBar.waitForExistence(timeout: 10)); rankingBar.buttons.element(boundBy: 0).tap()
  let wenkuTab = app.buttons["文库小说"].firstMatch
  XCTAssertTrue(wenkuTab.waitForExistence(timeout: 10)); wenkuTab.tap()
  let wenku = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "架构验证文库")).firstMatch
  XCTAssertTrue(wenku.waitForExistence(timeout: 15)); wenku.tap()
  XCTAssertTrue(app.staticTexts["volume-one.epub"].firstMatch.waitForExistence(timeout: 15))
  XCTAssertTrue(wenku.isHittable)
  let wenkuShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
  wenkuShot.name = "iPad文库双栏"; wenkuShot.lifetime = .keepAlways; add(wenkuShot)
  app.buttons["书库"].firstMatch.tap()
  XCTAssertTrue(read.waitForExistence(timeout: 10)); XCTAssertTrue(book.isHittable)
  zeroExternalRequests(app)
 }
 func checkIPadPagedReaderFullWindowReturn(readium: Bool) {
  XCUIDevice.shared.orientation = .landscapeLeft
  defer { XCUIDevice.shared.orientation = .portrait }
  let app = openDownloadedNetworkBook(readium: readium); defer { app.terminate() }
  let back = app.buttons["返回"].firstMatch
  XCTAssertTrue(back.waitForExistence(timeout: 15))
  XCTAssertLessThan(back.frame.midX, app.frame.width * 0.2)
  back.tap()
  let more = app.buttons["更多操作：架构验证小说"].firstMatch
  XCTAssertTrue(more.waitForExistence(timeout: 15)); XCTAssertTrue(more.isHittable)
  XCTAssertFalse(app.buttons["阅读菜单"].exists)
  zeroExternalRequests(app)
 }
 func testIPadNativePagedReaderFullWindowReturn() { checkIPadPagedReaderFullWindowReturn(readium: false) }
 func testIPadReadiumPagedReaderFullWindowReturn() { checkIPadPagedReaderFullWindowReturn(readium: true) }
 func testIPadGridSelectsDetailAndReturnsFromReading() {
  XCUIDevice.shared.orientation = .landscapeLeft
  defer { XCUIDevice.shared.orientation = .portrait }
  let app = start(txt: true); defer { app.terminate() }
  app.buttons["书库菜单"].tap()
  let grid = app.buttons["封面网格"].firstMatch
  XCTAssertTrue(grid.waitForExistence(timeout: 10)); grid.tap()
  let book = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-book-")).firstMatch
  XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  let read = app.buttons["library-detail-read"]
  XCTAssertTrue(read.waitForExistence(timeout: 10)); XCTAssertTrue(book.isHittable)
  read.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 30))
  app.buttons["返回"].firstMatch.tap()
  XCTAssertTrue(read.waitForExistence(timeout: 10)); XCTAssertTrue(book.isHittable)
  zeroExternalRequests(app)
 }

 func pageKey(_ app: XCUIApplication, _ key: String, modifiers: XCUIElement.KeyModifierFlags = []) {
  if usesKeyboardActions {
   let input: String
   switch key {
   case XCUIKeyboardKey.downArrow.rawValue: input = UIKeyCommand.inputDownArrow
   case XCUIKeyboardKey.upArrow.rawValue: input = UIKeyCommand.inputUpArrow
   case XCUIKeyboardKey.leftArrow.rawValue: input = UIKeyCommand.inputLeftArrow
   case XCUIKeyboardKey.rightArrow.rawValue: input = UIKeyCommand.inputRightArrow
   case XCUIKeyboardKey.escape.rawValue: input = UIKeyCommand.inputEscape
   default: input = key
   }
   var flags: UIKeyModifierFlags = []
   if modifiers.contains(.command) { flags.insert(.command) }
   if modifiers.contains(.shift) { flags.insert(.shift) }
   let button = app.buttons["keyboard-action-" + input + ":" + String(flags.rawValue)]
   XCTAssertTrue(button.waitForExistence(timeout: 10))
   for _ in 0..<5 {
    if button.isHittable { break }
    app.scrollViews["keyboard-validation-actions"].firstMatch.swipeLeft()
   }
   button.tap()
  } else {
   let target = app.descendants(matching: .any).matching(identifier: "keyboard-input-target").firstMatch
   XCTAssertTrue(target.waitForExistence(timeout: 10))
   target.typeKey(key, modifierFlags: modifiers)
  }
 }
 func testIPadHardwareKeyDeliveryProbe() {
  let app = start(txt: true); defer { app.terminate() }
  app.buttons["书库"].firstMatch.tap()
  app.buttons["搜索书库"].tap()
  let field = app.textFields["搜索书名或作者"]
  XCTAssertTrue(field.waitForExistence(timeout: 10)); field.tap()
  app.typeKey("x", modifierFlags: [])
  XCTAssertEqual(field.value as? String, "x", "确认 XCTest 是否向模拟器交付物理按键")
  app.typeKey("a", modifierFlags: .command)
  field.typeText("y")
  XCTAssertEqual(field.value as? String, "y", "确认 Command 修饰键能触发系统全选")
 }
 func testIPadKeyboardLibrarySearchSelectionAndReturn() {
  XCUIDevice.shared.orientation = .landscapeLeft
  defer { XCUIDevice.shared.orientation = .portrait }
  let app = start(txt: true); defer { app.terminate() }
  app.buttons["书库"].firstMatch.tap()
  app.buttons["搜索书库"].tap()
  let warmup = app.textFields["搜索书名或作者"]
  XCTAssertTrue(warmup.waitForExistence(timeout: 10)); warmup.tap(); warmup.typeText("\n")
  app.buttons["取消"].firstMatch.tap()
  pageKey(app, "f", modifiers: .command)
  let query = app.textFields["搜索书名或作者"]
  let found = query.waitForExistence(timeout: 10)
  if !found {
   print("KEY STATE " + app.staticTexts.matching(identifier: "keyboard-validation-scope").allElementsBoundByIndex.map { $0.label }.joined(separator: " / "))
   print("KEY FOCUSED " + app.staticTexts["keyboard-validation-focused"].label)
  }
  XCTAssertTrue(found)
  query.typeText("架构")
  query.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
  XCTAssertFalse(app.buttons["library-detail-read"].exists, "输入框方向键不能选择书籍")
  query.typeText("\n")
  pageKey(app, XCUIKeyboardKey.downArrow.rawValue, modifiers: [])
  let read = app.buttons["library-detail-read"]
  XCTAssertTrue(read.waitForExistence(timeout: 10))
  pageKey(app, "\r", modifiers: .command)
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 20))
  pageKey(app, "w", modifiers: .command)
  XCTAssertTrue(read.waitForExistence(timeout: 10))
  XCTAssertEqual(query.value as? String, "架构")
  pageKey(app, "f", modifiers: .command)
  query.typeText("TXT")
  XCTAssertEqual(query.value as? String, "架构TXT")
  zeroExternalRequests(app)
 }
 func checkIPadKeyboardPagedReader(readium: Bool) {
  XCUIDevice.shared.orientation = .landscapeLeft
  defer { XCUIDevice.shared.orientation = .portrait }
  let app = openDownloadedNetworkBook(readium: readium); defer { app.terminate() }
  let position = app.buttons["reader-position-label"]
  XCTAssertTrue(position.waitForExistence(timeout: 20))
  let progress = app.descendants(matching: .any).matching(identifier: "reader-progress").firstMatch
  let before = progress.value as? String ?? position.label
  pageKey(app, XCUIKeyboardKey.rightArrow.rawValue, modifiers: [])
  expectation(for: NSPredicate { _, _ in (progress.value as? String ?? position.label) != before }, evaluatedWith: app)
  waitForExpectations(timeout: 15)
  pageKey(app, "f", modifiers: .command)
  XCTAssertTrue(app.navigationBars["搜索"].waitForExistence(timeout: 10))
  let field = app.textFields.firstMatch
  XCTAssertTrue(field.waitForExistence(timeout: 10)); field.tap(); field.typeText("chapter ")
  field.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
  XCTAssertTrue(app.navigationBars["搜索"].exists)
  pageKey(app, "w", modifiers: .command)
  XCTAssertTrue(position.waitForExistence(timeout: 10))
  pageKey(app, "t", modifiers: .command)
  XCTAssertTrue(app.navigationBars["目录"].waitForExistence(timeout: 10))
  pageKey(app, XCUIKeyboardKey.escape.rawValue, modifiers: [])
  pageKey(app, ",", modifiers: .command)
  XCTAssertTrue(app.navigationBars["阅读设置"].waitForExistence(timeout: 10))
  pageKey(app, XCUIKeyboardKey.escape.rawValue, modifiers: [])
  XCTAssertTrue(position.waitForExistence(timeout: 10))
  pageKey(app, " ", modifiers: .shift)
  pageKey(app, "w", modifiers: .command)
  XCTAssertTrue(app.buttons["更多操作：架构验证小说"].waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testIPadKeyboardNativePagedReader() { checkIPadKeyboardPagedReader(readium: false) }
 func testIPadKeyboardReadiumPagedReader() { checkIPadKeyboardPagedReader(readium: true) }
 func testIPadKeyboardScrollReaderAndSettings() {
  XCUIDevice.shared.orientation = .landscapeLeft
  defer { XCUIDevice.shared.orientation = .portrait }
  let app = start(txt: true); defer { app.terminate() }
  app.buttons["书库"].firstMatch.tap()
  pageKey(app, XCUIKeyboardKey.downArrow.rawValue, modifiers: [])
  XCTAssertTrue(app.buttons["library-detail-read"].waitForExistence(timeout: 10))
  pageKey(app, "\r", modifiers: .command)
  XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 20))
  pageKey(app, " ", modifiers: [])
  pageKey(app, ",", modifiers: .command)
  XCTAssertTrue(app.navigationBars["阅读设置"].waitForExistence(timeout: 10))
  let size = app.staticTexts["scroll-reader-font-size"]
  let old = size.label
  app.buttons["增大字号"].tap()
  XCTAssertNotEqual(size.label, old)
  pageKey(app, "w", modifiers: .command)
  pageKey(app, "f", modifiers: .command)
  XCTAssertTrue(app.navigationBars["搜索"].waitForExistence(timeout: 10))
  pageKey(app, XCUIKeyboardKey.escape.rawValue, modifiers: [])
  pageKey(app, "w", modifiers: .command)
  XCTAssertTrue(app.buttons["library-detail-read"].waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testSmartChapterPrefetch() { checkChapterPrefetch([]) }
 func testNativeChapterPrefetch() { checkChapterPrefetch(["-architectureNativeOnline"]) }
 func testReadiumChapterPrefetch() { checkChapterPrefetch(["-architectureReadium"]) }
 func checkChapterPrefetch(_ flags: [String]) {
  let app = start(); defer { app.terminate() }
  openNovel(app)
  app.buttons["下载"].firstMatch.tap()
  app.buttons["离线章节"].firstMatch.tap()
  let enabled = app.switches["prefetch-enabled"].firstMatch
  reveal(enabled, app: app)
  XCTAssertEqual(enabled.value as? String, "0")
  enabled.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
  let wifi = app.switches["仅在 Wi-Fi 下预缓存"].firstMatch
  reveal(wifi, app: app)
  XCTAssertEqual(wifi.value as? String, "1")
  wifi.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
  app.swipeUp()
  XCTAssertTrue(app.staticTexts["预缓存章节数"].firstMatch.exists)
  XCTAssertTrue(app.staticTexts["自动缓存上限"].firstMatch.exists)
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = "prefetch-settings"; shot.lifetime = .keepAlways; add(shot)
  app.terminate()
  app.launchArguments = ["-architectureValidation", "-readerMode", "original"] + flags
  app.launch()
  openNovel(app)
  let read = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "继续阅读")).firstMatch
  XCTAssertTrue(read.waitForExistence(timeout: 10)); read.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].firstMatch.waitForExistence(timeout: 15))
  let status = app.staticTexts["architecture-validation-status"]
  let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "正文请求 2"), object: status)
  XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed, status.label)
  readerAction(app, "目录").tap()
  let next = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第二章")).firstMatch
  XCTAssertTrue(next.waitForExistence(timeout: 8)); next.tap()
  sleep(2)
  XCTAssertTrue(status.label.contains("正文请求 2"), status.label)
  zeroExternalRequests(app)
 }
 func testOfflineChapterRepair() {
  let app = start(); defer { app.terminate() }
  openNovel(app)
  app.buttons["下载"].firstMatch.tap()
  app.buttons["离线章节"].firstMatch.tap()
  let check = app.buttons["检查与补全"].firstMatch
  XCTAssertTrue(check.waitForExistence(timeout: 10)); check.tap()
  let fill = app.buttons["补全缓存（2 章）"].firstMatch
  XCTAssertTrue(fill.waitForExistence(timeout: 12))
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = "offline-repair"; shot.lifetime = .keepAlways; add(shot)
  let status = app.staticTexts["architecture-validation-status"]
  XCTAssertTrue(status.label.contains("正文请求 0"), status.label)
  fill.tap()
  app.alerts.buttons["加入队列"].firstMatch.tap()
  let done = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已处理2/2章，失败0章")).firstMatch
  XCTAssertTrue(done.waitForExistence(timeout: 15))
  check.tap()
  let complete = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "本地可读 2 章")).firstMatch
  XCTAssertTrue(complete.waitForExistence(timeout: 10))
  XCTAssertFalse(fill.exists)
  XCTAssertTrue(status.label.contains("正文请求 2"), status.label)
  zeroExternalRequests(app)
 }
 func testOfflineChapterManagement() {
  let app = start(); defer { app.terminate() }
  openNovel(app)
  app.buttons["下载"].firstMatch.tap()
  let offline = app.buttons["离线章节"].firstMatch; XCTAssertTrue(offline.waitForExistence(timeout: 15)); offline.tap()
  let last = app.textFields["末章"]; XCTAssertTrue(last.waitForExistence(timeout: 10)); last.tap(); last.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue + "1")
  app.buttons["下载所选章节"].tap()
  let done = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已处理1/1章，失败0章")).firstMatch
  XCTAssertTrue(done.waitForExistence(timeout: 20))
  app.buttons["清理本书缓存"].tap()
  app.buttons["清理缓存"].tap()
  XCTAssertTrue(app.staticTexts["当前账号还没有离线章节。可在网络小说详情或阅读器顶部的书籍信息中缓存章节。"].waitForExistence(timeout: 10))
 }
 func testDiscoveryCommentsDownloadAndLibrary() {
  let app = start(); defer { app.terminate() }
  openNovel(app)
  let comments = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "\u{8bc4}\u{8bba}\u{533a}")).firstMatch
  reveal(comments, app: app); comments.tap()
  XCTAssertTrue(app.navigationBars["\u{8bc4}\u{8bba}\u{533a}"].waitForExistence(timeout: 10))
  let editor = app.textViews.firstMatch
  XCTAssertTrue(editor.waitForExistence(timeout: 10)); reveal(editor, app: app); editor.tap()
  editor.typeText("architecture-validation-comment")
  app.buttons["\u{53d1}\u{9001}"].tap()
  XCTAssertTrue(app.staticTexts["architecture-validation-comment"].firstMatch.waitForExistence(timeout: 10))
  app.navigationBars.buttons.element(boundBy: 0).tap()
  app.buttons["下载"].firstMatch.tap()
  let download = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "\u{4e0b}\u{8f7d}\u{5168}\u{4e66} EPUB")).firstMatch
  reveal(download, app: app, up: false); download.tap()
  XCTAssertTrue(app.navigationBars["\u{4e0b}\u{8f7d}\u{5168}\u{4e66}"].waitForExistence(timeout: 10))
  let begin = app.buttons["\u{5f00}\u{59cb}\u{4e0b}\u{8f7d}"]; reveal(begin, app: app); begin.tap()
  let completed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "EPUB \u{4e0b}\u{8f7d}\u{5b8c}\u{6210}")).firstMatch
  finishEPUBDownload(app, completion: completed)
  app.buttons["\u{5173}\u{95ed}"].tap()
  app.navigationBars.buttons.element(boundBy: 0).tap()
  app.tabBars.buttons["\u{4e66}\u{5e93}"].tap()
  XCTAssertTrue(app.staticTexts["\u{67b6}\u{6784}\u{9a8c}\u{8bc1}\u{5c0f}\u{8bf4}"].firstMatch.waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testCommunityUsesReplacementPostAndReplies() {
  let app = start(); defer { app.terminate() }
  app.tabBars.buttons["\u{793e}\u{533a}"].tap()
  let post = app.staticTexts["\u{67b6}\u{6784}\u{9a8c}\u{8bc1}\u{5e16}\u{5b50}"].firstMatch
  XCTAssertTrue(post.waitForExistence(timeout: 15)); post.tap()
  XCTAssertTrue(app.staticTexts["\u{8fd9}\u{662f}\u{66ff}\u{4ee3}\u{670d}\u{52a1}\u{63d0}\u{4f9b}\u{7684}\u{5e16}\u{5b50}\u{6b63}\u{6587}\u{3002}"].firstMatch.waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testCommunitySearchAndClear() {
  let app = start(); defer { app.terminate() }
  app.tabBars.buttons["\u{793e}\u{533a}"].tap()
  XCTAssertTrue(app.staticTexts["\u{67b6}\u{6784}\u{9a8c}\u{8bc1}\u{5e16}\u{5b50}"].firstMatch.waitForExistence(timeout: 15))
  let searchButton = app.buttons["\u{641c}\u{7d22}\u{5e16}\u{5b50}"].firstMatch
  XCTAssertTrue(searchButton.waitForExistence(timeout: 5))
  let bar = app.navigationBars["社区"].firstMatch
  let title = bar.staticTexts["社区"].firstMatch
  let sort = bar.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "排序")).firstMatch
  XCTAssertTrue(title.exists && sort.exists && bar.buttons["发布新帖"].exists)
  // 检查标题到两侧实际按钮热区的空隙，避免窄屏再次挤在一起。
  XCTAssertGreaterThanOrEqual(title.frame.minX - searchButton.frame.maxX, 16)
  XCTAssertGreaterThanOrEqual(sort.frame.minX - title.frame.maxX, 16)
  searchButton.tap()
  let field = app.textFields["\u{641c}\u{7d22}\u{8bba}\u{575b}\u{5e16}\u{5b50}"].firstMatch
  XCTAssertTrue(field.waitForExistence(timeout: 5))
  field.typeText("\u{4e0d}\u{5b58}\u{5728}\u{7684}\u{5173}\u{952e}\u{8bcd}\n")
  XCTAssertTrue(app.staticTexts["\u{6ca1}\u{6709}\u{627e}\u{5230}\u{5339}\u{914d}\u{7684}\u{5e16}\u{5b50}"].firstMatch.waitForExistence(timeout: 10))
  let clear = app.buttons["\u{6e05}\u{9664}\u{641c}\u{7d22}"].firstMatch
  XCTAssertTrue(clear.waitForExistence(timeout: 5))
  XCTAssertTrue(clear.isHittable)
  clear.tap()
  XCTAssertTrue(app.staticTexts["\u{67b6}\u{6784}\u{9a8c}\u{8bc1}\u{5e16}\u{5b50}"].firstMatch.waitForExistence(timeout: 10))
  field.tap()
  field.typeText("\u{9a8c}\u{8bc1}\n")
  XCTAssertTrue(app.staticTexts["\u{67b6}\u{6784}\u{9a8c}\u{8bc1}\u{5e16}\u{5b50}"].firstMatch.waitForExistence(timeout: 10))
  app.buttons["\u{53d6}\u{6d88}"].firstMatch.tap()
  XCTAssertFalse(field.exists)
  XCTAssertTrue(app.staticTexts["\u{67b6}\u{6784}\u{9a8c}\u{8bc1}\u{5e16}\u{5b50}"].firstMatch.waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testRecentOnlineBooks() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-architectureRecentBooks"]
  app.launch()
  defer { app.terminate() }
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 15))
  app.buttons["书库"].firstMatch.tap()
  let switcher = app.buttons["library-shelf-switcher"].firstMatch
  XCTAssertTrue(switcher.waitForExistence(timeout: 10))
  switcher.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
  app.buttons["网络小说"].firstMatch.tap()
  let strip = app.scrollViews["web-novel-continue-strip"].firstMatch
  XCTAssertTrue(strip.waitForExistence(timeout: 12))
  let cards = strip.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "继续阅读《"))
  XCTAssertEqual(cards.count, 5)
  XCTAssertTrue(strip.staticTexts["需联网"].firstMatch.exists)
  let firstX = cards.element(boundBy: 0).frame.minX
  strip.swipeLeft()
  // 惯性滚动可能越过第二本，验证横向位移和后续卡片可点。
  XCTAssertLessThan(cards.element(boundBy: 0).frame.minX, firstX)
  XCTAssertTrue(cards.allElementsBoundByIndex.dropFirst().contains { $0.isHittable })
  app.buttons["网络小说书架菜单"].firstMatch.tap()
  app.buttons["续读卡片数量"].firstMatch.tap()
  app.buttons["1 本"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["1 本"].firstMatch.waitForExistence(timeout: 8))
  XCTAssertEqual(cards.count, 1)
  strip.buttons["继续阅读《续读样本1》"].firstMatch.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].firstMatch.waitForExistence(timeout: 15))
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "段落1号")).firstMatch.waitForExistence(timeout: 10))
  app.swipeUp()
  sleep(2)
  app.terminate()
  app.launchArguments.removeAll { $0 == "-resetArchitectureValidation" }
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 15))
  app.buttons["书库"].firstMatch.tap()
  XCTAssertTrue(strip.waitForExistence(timeout: 12))
  XCTAssertEqual(cards.count, 1)
  XCTAssertTrue(strip.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "本章可离线")).firstMatch.waitForExistence(timeout: 10))
  XCTAssertTrue(strip.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "章内")).firstMatch.exists)
  zeroExternalRequests(app)
 }

 func checkOnlineResume(_ engine: String) {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  defer { app.terminate() }
  app.launchArguments = ["-architectureValidation", "-readerMode", "original", "-resetArchitectureValidation"]
  if engine == "native" { app.launchArguments.append("-architectureNativeOnline") }
  if engine == "readium" { app.launchArguments.append(contentsOf: ["-architectureReadium", "-reader.positionStyle", "chapterProgress"]) }
  func enter(_ restored: Bool) {
   app.launch()
   XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 15))
   openNovel(app)
   let read = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "继续阅读")).firstMatch
   XCTAssertTrue(read.waitForExistence(timeout: 12))
   if restored { XCTAssertTrue(read.label.contains("章内") && !read.label.contains("章内 0%"), read.label) }
   read.tap()
   XCTAssertTrue(app.buttons["阅读菜单"].firstMatch.waitForExistence(timeout: 20))
   if engine == "readium" { XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20)) }
   sleep(2)
  }
  func visible() -> [String] {
   if engine != "scroll" {
    let position = app.buttons["reader-position-label"].firstMatch
    if !position.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
    XCTAssertTrue(position.waitForExistence(timeout: 5))
    return [position.label]
   }
   let paragraphs = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '段落'")).allElementsBoundByIndex
   let viewport = app.frame.insetBy(dx: 0, dy: 110)
   return paragraphs.filter { viewport.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.map(\.label)
  }
  enter(false)
  if engine == "scroll" { app.swipeUp(); app.swipeUp() }
  else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
  sleep(2)
  let before = visible()
  XCTAssertFalse(before.isEmpty, String(app.debugDescription.prefix(2400)))
  zeroExternalRequests(app)
  app.terminate()
  app.launchArguments.removeAll { $0 == "-resetArchitectureValidation" }
  enter(true)
  let after = visible()
  XCTAssertFalse(Set(before).isDisjoint(with: after), "before=\(before) after=\(after)")
  zeroExternalRequests(app)
 }
 func testOnlineResumeScroll() { checkOnlineResume("scroll") }
 func testOnlineResumeNative() { checkOnlineResume("native") }
 func testOnlineResumeReadium() { checkOnlineResume("readium") }
 func testReadiumOnlineChapterFromReplacement() {
  let app = start(readium: true); defer { app.terminate() }
  openNovel(app)
  let read = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "\u{7ee7}\u{7eed}\u{9605}\u{8bfb}")).firstMatch
  reveal(read, app: app); read.tap()
  XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30))
  let body = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "\u{7ae0}\u{8282}\u{83b7}\u{53d6}\u{4e0d}\u{7ecf}\u{8fc7}\u{771f}\u{5b9e}\u{670d}\u{52a1}\u{5668}")).firstMatch
  XCTAssertTrue(body.waitForExistence(timeout: 30), "Readium must display replacement chapter text")
  zeroExternalRequests(app)
 }
 func testReplacementFailureAndRetry() {
  let app = start(failSearch: true); defer { app.terminate() }
  app.tabBars.buttons["\u{53d1}\u{73b0}"].tap()
  let retry = app.buttons["\u{91cd}\u{8bd5}"].firstMatch
  XCTAssertTrue(retry.waitForExistence(timeout: 15)); retry.tap()
  XCTAssertTrue(app.staticTexts["\u{67b6}\u{6784}\u{9a8c}\u{8bc1}\u{5c0f}\u{8bf4}"].firstMatch.waitForExistence(timeout: 15))
  zeroExternalRequests(app)
 }
 func testReadiumTXTWithIsolatedLocalLibrary() {
  let app = start(readium: true, txt: true); defer { app.terminate() }
  let book = app.staticTexts["\u{67b6}\u{6784}\u{9a8c}\u{8bc1}TXT"].firstMatch
  XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap()
  XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30))
  let body = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "\u{672c}\u{5730}TXT\u{9a8c}\u{8bc1}\u{6b63}\u{6587}")).firstMatch
  XCTAssertTrue(body.waitForExistence(timeout: 30))
  zeroExternalRequests(app)
 }
 func openPassageReader(_ engine: String, question: Bool = false, curl: Bool = false, slowLookahead: Bool = false, curlFault: String? = nil, autoRead: Bool = false, keepPreferences: Bool = false, toolbarPreview: Bool = false) -> XCUIApplication {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation", "-readerMode", "original", "-resetArchitectureValidation"]
  if engine == "native" { app.launchArguments.append("-architectureNativeOnline") }
  if engine == "readium" || (engine == "txt" && curl) { app.launchArguments.append("-architectureReadium") }
  if engine == "txt" { app.launchArguments.append("-architectureTXT") }
  if question { app.launchArguments.append("-architectureBookQuestion") }
  if curl { app.launchArguments += ["-architecturePagination", "-reader.readiumPageCurl.v1", "YES"] }
  if toolbarPreview { app.launchArguments.append("-architectureToolbarPreview") }
  if keepPreferences { app.launchArguments.removeAll { $0 == "-resetArchitectureValidation" } }
  if autoRead { app.launchArguments += ["-architectureAutoRead","-reader.autoRead.interval","3","-reader.autoRead.speed","100"] }
  if let curlFault { app.launchArguments.append(curlFault) }
  if slowLookahead { app.launchArguments.append("-architectureCurlSlowLookahead") }
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 15))
  if engine == "txt" {
   app.buttons["书库"].firstMatch.tap()
   let more = app.buttons["更多操作：架构验证TXT"].firstMatch
   XCTAssertTrue(more.waitForExistence(timeout: 10)); more.tap()
   app.buttons["开始阅读"].firstMatch.tap()
  } else {
   openNovel(app)
   let read = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "继续阅读")).firstMatch
   XCTAssertTrue(read.waitForExistence(timeout: 12)); read.tap()
  }
  XCTAssertTrue(app.buttons["阅读菜单"].firstMatch.waitForExistence(timeout: 20))
  return app
 }
 func toolbarShot(_ app: XCUIApplication, _ name: String) {
  usleep(550000)
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = name; shot.lifetime = .keepAlways; add(shot)
 }
 func testNoteCenterChapter() { checkFreeNoteFromCenter(chapter: true) }
 func testNoteCenterBook() { checkFreeNoteFromCenter(chapter: false) }
 func checkFreeNoteFromCenter(chapter: Bool) {
  let app = centerApp("txt")
  defer { app.terminate() }
  app.buttons["筛选笔记"].tap()
  let type = app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "类型")).firstMatch
  XCTAssertTrue(type.waitForExistence(timeout:5)); type.tap()
  app.buttons[chapter ? "章节笔记" : "整书笔记"].firstMatch.tap()
  app.buttons["完成"].firstMatch.tap()
  let rows = app.buttons.matching(identifier:"note-center-row")
  XCTAssertEqual(rows.count,1)
  rows.firstMatch.tap()
  let open = app.buttons["note-center-read"].firstMatch
  XCTAssertTrue(open.waitForExistence(timeout:5)); open.tap()
  let info = app.buttons["reader-book-info"].firstMatch
  XCTAssertTrue(info.waitForExistence(timeout:12))
  let expected = chapter ? "第三章" : "第一章"
  let hit = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
   (info.value as? String ?? "").contains(expected)
  },object:nil)
  XCTAssertEqual(XCTWaiter.wait(for:[hit],timeout:10),.completed)
  XCTAssertFalse(app.alerts.firstMatch.exists)
 }
 func testNoteCenterOnline() {
  let app = centerApp("online")
  defer { app.terminate() }
  let field = app.textFields.firstMatch
  field.tap(); field.typeText("段落28号")
  let row = app.buttons["note-center-row"].firstMatch
  XCTAssertTrue(row.waitForExistence(timeout:6)); row.tap()
  let open = app.buttons["note-center-read"].firstMatch
  XCTAssertTrue(open.waitForExistence(timeout:6)); open.tap()
  let info = app.buttons["reader-book-info"].firstMatch
  XCTAssertTrue(info.waitForExistence(timeout:12))
  XCTAssertTrue((info.value as? String ?? "").contains("第二章"))
  sleep(3)
  toolbarShot(app, "notes-online")
  let hit = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "段落28号")).firstMatch
  XCTAssertTrue(hit.waitForExistence(timeout:8))
  XCTAssertTrue(hit.frame.intersects(app.frame))
  zeroExternalRequests(app)
 }
 func testNoteCenterTXT() { checkCenterReader("txt") }
 func testNoteCenterNative() { checkCenterReader("native") }
 func testNoteCenterReadium() { checkCenterReader("readium") }
 func centerApp(_ engine: String, library: Bool = false, recycle: Bool = false) -> XCUIApplication {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation","-resetArchitectureValidation","-architectureTXT","-architectureNotesCenter","-architectureToolbarPreview"]
  if recycle { app.launchArguments.append("-architectureRecoveryBatch") }
  if engine == "native" { app.launchArguments.append("-architectureNativeOnline") }
  if engine == "readium" { app.launchArguments.append("-architectureReadium") }
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout:20))
  if library {
   app.buttons["书库"].firstMatch.tap()
   app.buttons["书库菜单"].firstMatch.tap()
  } else {
   app.buttons["我的"].firstMatch.tap()
   reveal(app.buttons["笔记中心"].firstMatch,app:app)
  }
  app.buttons["笔记中心"].firstMatch.tap()
  XCTAssertTrue(app.navigationBars["笔记中心"].waitForExistence(timeout:8))
  return app
 }
 func checkCenterReader(_ engine: String) {
  let app = centerApp(engine, library: engine == "txt")
  defer { app.terminate() }
  let tabs = app.segmentedControls.firstMatch
  XCTAssertTrue(tabs.waitForExistence(timeout:5))
  toolbarShot(app,"notes-list-" + engine)
  tabs.buttons["收藏"].tap()
  let row = app.buttons["note-center-row"].firstMatch
  XCTAssertTrue(row.waitForExistence(timeout:6)); row.tap()
  toolbarShot(app,"notes-detail-" + engine)
  let read = app.buttons["note-center-read"].firstMatch
  XCTAssertTrue(read.waitForExistence(timeout:6)); read.tap()
  let info = app.buttons["reader-book-info"].firstMatch
  XCTAssertTrue(info.waitForExistence(timeout:20))
  let hit = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
   (info.value as? String ?? "").contains("第二章")
  },object:nil)
  XCTAssertEqual(XCTWaiter.wait(for:[hit],timeout:12),.completed)
  XCTAssertFalse(app.alerts.firstMatch.exists)
  toolbarShot(app,"notes-target-" + engine)
  if engine == "txt" { app.navigationBars.firstMatch.buttons.element(boundBy:0).tap() }
  else { app.buttons["返回"].firstMatch.tap() }
  XCTAssertTrue(app.navigationBars["笔记详情"].waitForExistence(timeout:8))
  app.navigationBars["笔记详情"].buttons.element(boundBy:0).tap()
  XCTAssertTrue(tabs.buttons["收藏"].isSelected)
 }
 func addCenterTag(_ app: XCUIApplication, _ name: String) {
  let input = app.textFields["新标签"].firstMatch
  XCTAssertTrue(input.waitForExistence(timeout:6))
  input.tap(); input.typeText(name)
  app.buttons["添加"].firstMatch.tap()
 }
 func moveFromCenter(_ app: XCUIApplication, keyword: String) {
  let search = app.textFields.firstMatch
  XCTAssertTrue(search.waitForExistence(timeout:6)); search.tap(); search.typeText(keyword)
  let rows = app.buttons.matching(identifier:"note-center-row")
  let one = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in rows.count == 1 },object:nil)
  XCTAssertEqual(XCTWaiter.wait(for:[one],timeout:6),.completed)
  rows.firstMatch.tap()
  let remove = app.buttons["note-center-remove"].firstMatch
  XCTAssertTrue(remove.waitForExistence(timeout:6)); remove.tap()
  let confirm = app.alerts.buttons["移到回收站"].firstMatch
  XCTAssertTrue(confirm.waitForExistence(timeout:5)); confirm.tap()
 }
 func openRecovery(_ app: XCUIApplication) {
  let menu = app.buttons["笔记中心菜单"].firstMatch
  XCTAssertTrue(menu.waitForExistence(timeout:6)); menu.tap()
  let recovery = app.buttons["note-recovery-open"].firstMatch
  XCTAssertTrue(recovery.waitForExistence(timeout:6)); recovery.tap()
  XCTAssertTrue(app.navigationBars["回收站"].waitForExistence(timeout:6))
 }
 func testExternalBackupSelection() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation", "-architectureToolbarPreview", "-resetArchitectureValidation", "-architectureTXT"]
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 20))
  defer { app.terminate() }
  app.buttons["我的"].firstMatch.tap()
  let link = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "本地备份与恢复")).firstMatch
  reveal(link, app: app); link.tap()
  let external = app.buttons["external-backup"].firstMatch
  XCTAssertTrue(external.waitForExistence(timeout: 6)); external.tap()
  let content = app.buttons["backup-content"].firstMatch
  XCTAssertTrue(content.waitForExistence(timeout: 6))
  toolbarShot(app, "backup-home")
  content.tap()
  let presets = app.segmentedControls.firstMatch
  XCTAssertTrue(presets.waitForExistence(timeout: 6))
  presets.buttons["仅配置"].tap()
  XCTAssertTrue(app.staticTexts["已选择 4 / 17 项"].waitForExistence(timeout: 4))
  presets.buttons["轻量"].tap()
  toolbarShot(app, "backup-light")
  app.buttons["backup-category-1"].firstMatch.tap()
  toolbarShot(app, "backup-notes")
  app.buttons["摘录、笔记与标签"].firstMatch.tap()
  XCTAssertEqual(app.buttons["笔记回收站"].firstMatch.value as? String,"未选")
  app.buttons["笔记回收站"].firstMatch.tap()
  XCTAssertEqual(app.buttons["摘录、笔记与标签"].firstMatch.value as? String,"已选")
  app.navigationBars.firstMatch.buttons.firstMatch.tap()
  app.buttons["完成"].firstMatch.tap()
  XCTAssertTrue(content.waitForExistence(timeout:5))
  XCTAssertTrue(content.label.contains("轻量"))
  app.buttons["backup-write"].firstMatch.tap()
  XCTAssertTrue(app.buttons["DOCPicker.actionButton"].firstMatch.waitForExistence(timeout: 15))
  toolbarShot(app,"backup-folder")
 }
 func testNoteRecoveryDrawer() {
  let app = centerApp("txt")
  defer { app.terminate() }
  app.segmentedControls.firstMatch.buttons["收藏"].tap()
  let row = app.buttons["note-center-row"].firstMatch
  XCTAssertTrue(row.waitForExistence(timeout:6)); row.tap()
  let open = app.buttons["note-center-read"].firstMatch
  XCTAssertTrue(open.waitForExistence(timeout:6)); open.tap()
  XCTAssertTrue(app.buttons["阅读菜单"].firstMatch.waitForExistence(timeout:15))
  readerAction(app, "摘录与笔记").tap()
  let menu = app.buttons["摘录操作"].firstMatch
  XCTAssertTrue(menu.waitForExistence(timeout:8)); menu.tap()
  app.buttons["删除"].firstMatch.tap()
  let move = app.buttons["移到回收站"].firstMatch
  XCTAssertTrue(move.waitForExistence(timeout:6)); move.tap()
  let undo = app.buttons["撤销删除"].firstMatch
  XCTAssertTrue(undo.waitForExistence(timeout:3))
  toolbarShot(app,"recovery-drawer")
  undo.tap()
  XCTAssertTrue(menu.waitForExistence(timeout:6))
 }
 func testRecycleFilteredPurge() {
  let app = centerApp("txt", recycle: true)
  defer { app.terminate() }
  openRecovery(app)
  let rows = app.buttons.matching(identifier:"recovery-row")
  app.buttons["筛选回收站"].tap()
  app.buttons["即将到期"].firstMatch.tap()
  XCTAssertEqual(rows.count,1)
  app.buttons["选择"].firstMatch.tap()
  app.buttons["全选"].firstMatch.tap()
  app.buttons["彻底删除"].firstMatch.tap()
  let confirm = app.buttons["确认彻底删除"].firstMatch
  XCTAssertTrue(confirm.waitForExistence(timeout:6))
  app.buttons["取消清理"].firstMatch.tap()
  XCTAssertEqual(rows.count,1)
  app.buttons["彻底删除"].firstMatch.tap()
  confirm.tap()
  let reset = app.buttons["清除筛选"].firstMatch
  XCTAssertTrue(reset.waitForExistence(timeout:6)); reset.tap()
  XCTAssertEqual(rows.count,2)
 }
 func testRecoveryZipRoundTrip() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  defer { app.terminate() }
  // 每次启动都使用同一个隔离容器。清空验证库后从归档重建，不读取生产书库或真实 WebDAV。
  func launch(_ operation: String, _ flags: [String] = []) {
   app.launchArguments = ["-architectureValidation","-architectureToolbarPreview","-recoveryFixture",operation] + flags
   app.launch()
   XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout:20))
   XCTAssertTrue(app.staticTexts["recovery-finished"].waitForExistence(timeout:30))
   XCTAssertEqual(app.staticTexts["recovery-finished"].label,operation)
  }
  launch("serviceExport",["-resetArchitectureValidation"])
  launch("serviceImport",["-resetArchitectureValidation"])
  launch("seed",["-resetArchitectureValidation","-architectureTXT"])
  launch("delete")
  launch("backupParts")
  launch("export")
  launch("import",["-resetArchitectureValidation"])
  app.buttons["书库"].firstMatch.tap()
  app.buttons["书库菜单"].firstMatch.tap()
  app.buttons["笔记中心"].firstMatch.tap()
  openRecovery(app)
  let entry = app.buttons["recovery-row"].firstMatch
  XCTAssertTrue(entry.waitForExistence(timeout:8))
  toolbarShot(app,"backup-recovery-list")
  entry.tap()
  toolbarShot(app,"backup-recovery-detail")
  app.buttons["恢复笔记"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["回收站是空的"].waitForExistence(timeout:8))
  app.navigationBars["回收站"].buttons.element(boundBy:0).tap()
  app.segmentedControls.firstMatch.buttons["收藏"].tap()
  let row = app.buttons["note-center-row"].firstMatch
  XCTAssertTrue(row.waitForExistence(timeout:8))
  XCTAssertTrue(row.label.contains("灯塔来信"))
  XCTAssertTrue(row.label.contains("伏笔"))
  toolbarShot(app,"backup-recovered")
  zeroExternalRequests(app)
 }
 func testRecycleBatchUndo() {
  let app = centerApp("txt")
  defer { app.terminate() }
  let rows = app.buttons.matching(identifier:"note-center-row")
  let select = app.buttons["note-center-select"].firstMatch
  XCTAssertTrue(select.waitForExistence(timeout:8)); select.tap()
  rows.element(boundBy:0).tap()
  rows.element(boundBy:1).tap()
  app.buttons["批量更多"].tap()
  app.buttons["移到回收站"].firstMatch.tap()
  XCTAssertTrue(app.alerts.buttons["移到回收站"].waitForExistence(timeout:5))
  toolbarShot(app,"recycle-batch-delete")
  app.alerts.buttons["移到回收站"].tap()
  let undo = app.buttons["撤销删除"].firstMatch
  XCTAssertTrue(undo.waitForExistence(timeout:3))
  toolbarShot(app,"recycle-undo")
  undo.tap()
  let all = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in rows.count == 5 },object:nil)
  XCTAssertEqual(XCTWaiter.wait(for:[all],timeout:6),.completed)
  openRecovery(app)
  XCTAssertTrue(app.staticTexts["回收站是空的"].waitForExistence(timeout:5))
 }
 func testRecycleMixed() {
  let app = centerApp("txt", recycle: true)
  defer { app.terminate() }
  openRecovery(app)
  let rows = app.buttons.matching(identifier:"recovery-row")
  XCTAssertEqual(rows.count,3)
  toolbarShot(app,"recycle-list")
  app.buttons["选择"].firstMatch.tap()
  app.buttons["全选"].firstMatch.tap()
  toolbarShot(app,"recycle-selected")
  app.buttons["恢复所选"].tap()
  let apply = app.buttons["恢复 2 条"].firstMatch
  XCTAssertTrue(apply.waitForExistence(timeout:6))
  toolbarShot(app,"recycle-preview")
  apply.tap()
  let compare = app.buttons["比较并恢复"].firstMatch
  XCTAssertTrue(compare.waitForExistence(timeout:6))
  XCTAssertEqual(rows.count,1)
  compare.tap()
  let convert = app.buttons["另存为章节笔记"].firstMatch
  XCTAssertTrue(convert.waitForExistence(timeout:6))
  toolbarShot(app,"recycle-conflict")
  convert.tap()
  XCTAssertTrue(app.staticTexts["回收站是空的"].waitForExistence(timeout:6))
  app.navigationBars["回收站"].buttons.element(boundBy:0).tap()
  let search = app.textFields.firstMatch
  search.tap(); search.typeText("从第二章继续阅读")
  let centerRows = app.buttons.matching(identifier:"note-center-row")
  let one = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in centerRows.count == 1 },object:nil)
  XCTAssertEqual(XCTWaiter.wait(for:[one],timeout:8),.completed)
  centerRows.firstMatch.tap()
  XCTAssertTrue(app.buttons["打开章节"].waitForExistence(timeout:6))
  toolbarShot(app,"recycle-converted")
 }
 func testRecycleRetention() {
  let app = centerApp("txt", recycle: true)
  defer { app.terminate() }
  openRecovery(app)
  let menu = app.buttons["回收站菜单"].firstMatch
  menu.tap(); app.buttons["保留时间"].firstMatch.tap()
  let short = app.buttons["recovery-days-7"].firstMatch
  XCTAssertTrue(short.waitForExistence(timeout:6))
  toolbarShot(app,"recycle-settings")
  short.tap()
  XCTAssertTrue(app.alerts.buttons["确认更改并清理"].waitForExistence(timeout:6))
  toolbarShot(app,"recycle-retention")
  app.alerts.buttons["取消"].tap()
  app.buttons["完成"].firstMatch.tap()
  let rows = app.buttons.matching(identifier:"recovery-row")
  XCTAssertEqual(rows.count,3)
  menu.tap(); app.buttons["保留时间"].firstMatch.tap()
  short.tap()
  app.alerts.buttons["确认更改并清理"].tap()
  app.buttons["完成"].firstMatch.tap()
  XCTAssertEqual(rows.count,2)
  menu.tap(); app.buttons["清空本机回收站"].firstMatch.tap()
  let clear = app.buttons["确认彻底删除"].firstMatch
  XCTAssertTrue(clear.waitForExistence(timeout:6))
  toolbarShot(app,"recycle-clear")
  clear.tap()
  XCTAssertTrue(app.staticTexts["回收站是空的"].waitForExistence(timeout:6))
  app.navigationBars["回收站"].buttons.element(boundBy:0).tap()
  XCTAssertEqual(app.buttons.matching(identifier:"note-center-row").count,4)
 }
 func testNoteRecoveryUndo() {
  let app = centerApp("txt")
  defer { app.terminate() }
  moveFromCenter(app,keyword:"重读时")
  let undo = app.buttons["撤销删除"].firstMatch
  XCTAssertTrue(undo.waitForExistence(timeout:3))
  toolbarShot(app,"recovery-undo")
  undo.tap()
  XCTAssertTrue(app.buttons["note-center-row"].firstMatch.waitForExistence(timeout:6))
  openRecovery(app)
  XCTAssertTrue(app.staticTexts["回收站是空的"].waitForExistence(timeout:5))
 }
 func testNoteRecoveryRelaunch() {
  let app = centerApp("txt")
  defer { app.terminate() }
  moveFromCenter(app,keyword:"船靠岸")
  XCTAssertTrue(app.buttons["撤销删除"].firstMatch.waitForExistence(timeout:3))
  app.terminate()
  app.launchArguments = ["-architectureValidation","-architectureToolbarPreview"]
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout:20))
  app.buttons["书库"].firstMatch.tap()
  app.buttons["书库菜单"].firstMatch.tap()
  app.buttons["笔记中心"].firstMatch.tap()
  XCTAssertFalse(app.buttons["撤销删除"].firstMatch.exists)
  moveFromCenter(app,keyword:"旧城")
  sleep(6)
  XCTAssertFalse(app.buttons["撤销删除"].firstMatch.exists)
  openRecovery(app)
  let rows = app.buttons.matching(identifier:"recovery-row")
  XCTAssertEqual(rows.count,2)
  toolbarShot(app,"recovery-list")
  let filter = app.textFields["搜索书名、原文或笔记"].firstMatch
  filter.tap(); filter.typeText("灯塔")
  XCTAssertEqual(rows.count,1)
  app.buttons["清空搜索"].firstMatch.tap()
  XCTAssertEqual(rows.count,2)
  rows.element(boundBy:1).tap()
  toolbarShot(app,"recovery-detail")
  app.buttons["恢复笔记"].firstMatch.tap()
  XCTAssertTrue(app.navigationBars["回收站"].waitForExistence(timeout:6))
  XCTAssertEqual(rows.count,1)
  app.buttons["恢复"].firstMatch.tap()
  XCTAssertTrue(app.alerts.buttons["恢复到笔记中心"].waitForExistence(timeout:5))
  toolbarShot(app,"recovery-missing")
  app.alerts.buttons["恢复到笔记中心"].tap()
  XCTAssertTrue(app.staticTexts["回收站是空的"].waitForExistence(timeout:6))
  app.navigationBars["回收站"].buttons.element(boundBy:0).tap()
  XCTAssertTrue(app.buttons["note-center-row"].firstMatch.waitForExistence(timeout:5))
  app.buttons["清空搜索"].firstMatch.tap()
  app.segmentedControls.firstMatch.buttons["收藏"].tap()
  XCTAssertTrue(app.buttons["note-center-row"].firstMatch.waitForExistence(timeout:6))
  toolbarShot(app,"recovery-return")
 }
 func testNoteCenterReview() {
  let app = centerApp("txt")
  defer { app.terminate() }
  let random = app.buttons["随机回顾"].firstMatch
  XCTAssertTrue(random.waitForExistence(timeout:8))
  toolbarShot(app,"review-list")
  random.tap()
  let next = app.buttons["换一条"].firstMatch
  XCTAssertTrue(next.waitForExistence(timeout:6))
  let phrases = ["段落28号", "重读时", "终点和出发", "沿着旧路", "船靠岸时"]
  var seen = Set<String>()
  for i in 0..<5 {
   let current = phrases.filter { phrase in
    app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@",phrase)).firstMatch.exists
   }
   XCTAssertEqual(current.count,1)
   XCTAssertTrue(seen.insert(current[0]).inserted)
   if current[0] == "船靠岸时" { toolbarShot(app,"review-card") }
   if i < 4 { next.tap() }
  }
  app.navigationBars["随机回顾"].buttons.element(boundBy:0).tap()
  app.segmentedControls.firstMatch.buttons["收藏"].tap()
  XCTAssertTrue(random.waitForExistence(timeout:6)); random.tap()
  XCTAssertTrue(app.buttons["没有其他匹配的笔记"].waitForExistence(timeout:6))
  XCTAssertTrue(app.buttons["取消收藏"].firstMatch.exists)
  app.buttons["note-center-read"].firstMatch.tap()
  XCTAssertTrue(app.buttons["reader-book-info"].firstMatch.waitForExistence(timeout:12))
  zeroExternalRequests(app)
 }
 func testNoteCenterExport() {
  let app = centerApp("txt")
  defer { app.terminate() }
  let select = app.buttons["note-center-select"].firstMatch
  XCTAssertTrue(select.waitForExistence(timeout:8)); select.tap()
  app.buttons["全选"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["已选 5 条"].waitForExistence(timeout:5))
  toolbarShot(app,"review-batch")
  app.buttons["批量更多"].firstMatch.tap()
  app.buttons["导出 Markdown"].firstMatch.tap()
  let share = app.buttons["分享或存储文件"].firstMatch
  XCTAssertTrue(share.waitForExistence(timeout:8))
  XCTAssertTrue(app.staticTexts["3 本书 · 5 条记录"].firstMatch.exists)
  toolbarShot(app,"review-md")
  app.buttons["复制"].firstMatch.tap()
  XCTAssertTrue(app.buttons["已复制"].firstMatch.waitForExistence(timeout:5))
  app.segmentedControls.buttons["分书打包 ZIP"].firstMatch.tap()
  XCTAssertTrue(share.waitForExistence(timeout:8))
  toolbarShot(app,"review-zip")
  share.tap()
  sleep(2)
  toolbarShot(app,"review-share")
 }
 func testNoteTagsBatch() {
  let app = centerApp("txt")
  defer { app.terminate() }
  let tabs = app.segmentedControls.firstMatch
  let select = app.buttons["note-center-select"].firstMatch
  select.tap()
  let rows = app.buttons.matching(identifier:"note-center-row")
  rows.element(boundBy:0).tap()
  rows.element(boundBy:1).tap()
  XCTAssertTrue(app.staticTexts["已选 2 条"].waitForExistence(timeout:4))
  toolbarShot(app,"tags-selection")
  app.buttons["加标签"].firstMatch.tap()
  addCenterTag(app,"伏笔")
  addCenterTag(app,"人物")
  toolbarShot(app,"tags-editor")
  app.buttons["保存"].firstMatch.tap()
  toolbarShot(app,"tags-list")
  tabs.buttons["标签"].tap()
  XCTAssertTrue(app.buttons["伏笔"].firstMatch.waitForExistence(timeout:6))
  toolbarShot(app,"tags-groups")
  app.buttons["伏笔"].firstMatch.tap()
  XCTAssertEqual(rows.count,2)
  select.tap()
  app.buttons["全选"].firstMatch.tap()
  app.buttons["移除标签"].firstMatch.tap()
  app.buttons["伏笔"].firstMatch.tap()
  app.buttons["保存"].firstMatch.tap()
  XCTAssertTrue(app.buttons["人物"].firstMatch.waitForExistence(timeout:6))
  XCTAssertFalse(app.buttons["伏笔"].firstMatch.exists)
  tabs.buttons["全部"].tap()
  select.tap()
  app.buttons["全选"].firstMatch.tap()
  app.buttons["批量收藏菜单"].tap()
  app.buttons["批量收藏"].firstMatch.tap()
  tabs.buttons["收藏"].tap()
  XCTAssertEqual(rows.count,5)
 }
 func testNoteTagsFilter() {
  let app = centerApp("txt")
  defer { app.terminate() }
  let rows = app.buttons.matching(identifier:"note-center-row")
  rows.firstMatch.tap()
  app.buttons["编辑标签"].firstMatch.tap()
  addCenterTag(app,"伏笔")
  app.buttons["保存"].firstMatch.tap()
  app.navigationBars["笔记详情"].buttons.element(boundBy:0).tap()
  app.buttons["筛选笔记"].firstMatch.tap()
  let picker = app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "标签")).firstMatch
  XCTAssertTrue(picker.waitForExistence(timeout:6)); picker.tap()
  app.buttons["伏笔"].firstMatch.tap()
  toolbarShot(app,"tags-filter")
  app.buttons["完成"].firstMatch.tap()
  XCTAssertEqual(rows.count,1)
  app.buttons["note-center-select"].firstMatch.tap()
  app.buttons["全选"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["已选 1 条"].waitForExistence(timeout:4))
  app.navigationBars["笔记中心"].buttons["取消"].tap()
  XCTAssertEqual(rows.count,1)
 }
 func testNoteTagsManage() {
  let app = centerApp("txt")
  defer { app.terminate() }
  app.buttons["note-center-row"].firstMatch.tap()
  app.buttons["编辑标签"].firstMatch.tap()
  addCenterTag(app,"线索")
  addCenterTag(app,"回顾")
  app.buttons["保存"].firstMatch.tap()
  toolbarShot(app,"tags-detail")
  app.navigationBars["笔记详情"].buttons.element(boundBy:0).tap()
  let tabs = app.segmentedControls.firstMatch
  tabs.buttons["标签"].tap()
  app.buttons["管理标签，线索"].tap()
  let input = app.textFields["新名称"].firstMatch
  input.tap(); input.typeText("伏笔")
  app.buttons["保存名称"].tap()
  XCTAssertTrue(app.buttons["管理标签，伏笔"].waitForExistence(timeout:6))
  app.buttons["管理标签，伏笔"].tap()
  toolbarShot(app,"tags-manage")
  app.buttons["合并到其他标签"].firstMatch.tap()
  let target = app.buttons["tag-target-回顾"].firstMatch
  XCTAssertTrue(target.waitForExistence(timeout:5)); target.tap()
  let confirm = app.buttons["确认合并"].firstMatch
  XCTAssertTrue(confirm.waitForExistence(timeout:5))
  toolbarShot(app,"tags-merge")
  app.alerts.buttons["取消"].firstMatch.tap()
  target.tap()
  confirm.tap()
  XCTAssertFalse(app.buttons["管理标签，伏笔"].exists)
  // 合并后行位置变化，等旧面板退出再定位新的管理按钮。
  let manager = app.navigationBars["管理标签"]
  expectation(for: NSPredicate(format:"exists == false"), evaluatedWith:manager)
  waitForExpectations(timeout:6)
  let manage = app.buttons["管理标签，回顾"].firstMatch
  XCTAssertTrue(manage.waitForExistence(timeout:5)); manage.tap()
  XCTAssertTrue(manager.waitForExistence(timeout:5))
  app.buttons["删除标签"].firstMatch.tap()
  XCTAssertTrue(app.buttons["确认删除"].firstMatch.waitForExistence(timeout:5))
  toolbarShot(app,"tags-delete")
  app.alerts.buttons["确认删除"].tap()
  XCTAssertTrue(tabs.waitForExistence(timeout:5))
  XCTAssertFalse(app.buttons["管理标签，回顾"].exists)
  tabs.buttons["全部"].tap()
  XCTAssertEqual(app.buttons.matching(identifier:"note-center-row").count,5)
 }
 func testNoteCenterBrowse() {
  let app = centerApp("txt")
  defer { app.terminate() }
  let tabs = app.segmentedControls.firstMatch
  tabs.buttons["书籍"].tap()
  toolbarShot(app,"notes-books")
  app.buttons["note-center-book"].firstMatch.tap()
  XCTAssertTrue(app.buttons["note-center-row"].firstMatch.waitForExistence(timeout:4))
  tabs.buttons["全部"].tap()
  app.buttons["筛选笔记"].tap()
  toolbarShot(app,"notes-filters")
  app.buttons["完成"].firstMatch.tap()
  let field = app.textFields.firstMatch
  field.tap(); field.typeText("旧城")
  XCTAssertEqual(app.buttons.matching(identifier:"note-center-row").count,1)
  app.buttons["note-center-row"].firstMatch.tap()
  XCTAssertTrue(app.navigationBars["笔记详情"].waitForExistence(timeout:6))
  XCTAssertFalse(app.buttons["note-center-read"].exists)
  app.buttons["收藏"].firstMatch.tap()
  XCTAssertTrue(app.buttons["取消收藏"].firstMatch.waitForExistence(timeout:5))
  toolbarShot(app,"notes-missing")
  app.navigationBars["笔记详情"].buttons.element(boundBy:0).tap()
  XCTAssertEqual(field.value as? String, "旧城")
 }
 func testCompactOnline() { checkCompactSearch("scroll") }
 func testCompactTXT() { checkCompactSearch("txt") }
 func testCompactReadium() { checkCompactSearch("readium") }
 func checkCompactSearch(_ engine: String) {
  let app = openPassageReader(engine, toolbarPreview: true)
  defer { app.terminate() }
  let search = app.buttons["书内搜索"].firstMatch
  XCTAssertTrue(search.waitForExistence(timeout: 8))
  toolbarShot(app,"compact-header-" + engine)
  search.tap()
  let field = app.textFields.firstMatch
  XCTAssertTrue(field.waitForExistence(timeout: 6))
  toolbarShot(app,"compact-input-" + engine)
  XCTAssertGreaterThan(field.frame.midY, app.frame.height * 0.65)
  XCTAssertTrue(app.buttons["查找"].firstMatch.exists)
  app.navigationBars["搜索"].buttons["关闭"].firstMatch.tap()
  XCTAssertTrue(search.waitForExistence(timeout: 5))
 }
 func checkReaderHeader(_ app: XCUIApplication, _ mode: String) {
  let info = app.buttons["reader-book-info"].firstMatch
  let search = app.buttons["书内搜索"].firstMatch
  XCTAssertTrue(info.waitForExistence(timeout: 8))
  XCTAssertTrue(search.waitForExistence(timeout: 8))
  XCTAssertGreaterThan(search.frame.midX, info.frame.maxX)
  XCTAssertEqual(app.buttons.matching(identifier: "书内搜索").count, 1)
  toolbarShot(app,"toolbar-header-" + mode)
  info.tap()
  XCTAssertTrue(app.navigationBars["书籍信息"].waitForExistence(timeout: 8))
  if mode == "txt" {
   XCTAssertTrue(app.staticTexts["来源"].firstMatch.waitForExistence(timeout: 5))
  } else {
   XCTAssertTrue(app.buttons["书籍主页"].firstMatch.waitForExistence(timeout: 5))
   XCTAssertTrue(app.buttons["离线章节"].firstMatch.exists)
  }
  toolbarShot(app,"toolbar-info-" + mode)
  if mode == "online" {
   app.buttons["离线章节"].firstMatch.tap()
   let offline = app.navigationBars["离线章节"].firstMatch
   XCTAssertTrue(offline.waitForExistence(timeout: 8))
   offline.buttons.element(boundBy: 0).tap()
   XCTAssertTrue(app.navigationBars["书籍信息"].waitForExistence(timeout: 8))
  }
  app.navigationBars["书籍信息"].buttons["完成"].firstMatch.tap()
  search.tap()
  XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 6))
  toolbarShot(app,"toolbar-search-" + mode)
  app.navigationBars["搜索"].buttons["关闭"].firstMatch.tap()
  XCTAssertTrue(info.waitForExistence(timeout: 6))
 }
 func testReaderToolbarLayout() {
  let app = openPassageReader("scroll", toolbarPreview: true)
  defer { app.terminate() }
  let more = app.buttons["阅读菜单"].firstMatch
  checkReaderHeader(app, "online")
  toolbarShot(app, "toolbar-default")
  readerAction(app,"自定义工具栏").tap()
  let auto = app.buttons["reader-add-autoRead"].firstMatch
  XCTAssertTrue(auto.waitForExistence(timeout: 5))
  toolbarShot(app, "toolbar-editor")
  auto.tap()
  app.buttons["右移"].firstMatch.tap()
  app.buttons["完成"].firstMatch.tap()
  let direct = app.buttons["自动阅读"].firstMatch
  XCTAssertTrue(direct.waitForExistence(timeout: 5))
  XCTAssertGreaterThan(direct.frame.midX, app.buttons["朗读"].firstMatch.frame.midX)
  toolbarShot(app, "toolbar-custom")
  more.tap()
  XCTAssertTrue(app.buttons["书签"].firstMatch.waitForExistence(timeout: 5))
  toolbarShot(app, "toolbar-more")
  app.buttons["书签"].firstMatch.tap()
  XCTAssertTrue(app.buttons["关闭"].firstMatch.waitForExistence(timeout: 5))
  app.buttons["关闭"].firstMatch.tap()
  direct.tap()
  XCTAssertTrue(app.buttons["开始自动阅读"].firstMatch.waitForExistence(timeout: 5))
  app.terminate()
  // 不重置偏好，切换到分页引擎核对上次保存的顺序。
  let paged = openPassageReader("native", keepPreferences: true, toolbarPreview: true)
  defer { paged.terminate() }
  XCTAssertTrue(paged.buttons["自动阅读"].firstMatch.waitForExistence(timeout: 10))
  toolbarShot(paged, "toolbar-native")
  checkReaderHeader(paged, "native")
  readerAction(paged,"自定义工具栏").tap()
  paged.buttons["恢复默认"].firstMatch.tap()
  paged.buttons["取消"].firstMatch.tap()
  XCTAssertTrue(paged.buttons["自动阅读"].firstMatch.waitForExistence(timeout: 5))
 }
 func testReaderToolbarThreeSlots() {
  let app = openPassageReader("txt", toolbarPreview: true)
  defer { app.terminate() }
  checkReaderHeader(app, "txt")
  readerAction(app,"自定义工具栏").tap()
  app.buttons["移除"].firstMatch.tap()
  XCTAssertFalse(app.buttons["移除"].firstMatch.isEnabled)
  app.buttons["完成"].firstMatch.tap()
  toolbarShot(app, "toolbar-three")
  XCTAssertFalse(app.buttons["书签"].firstMatch.exists)
  readerAction(app,"自定义工具栏").tap()
  app.buttons["reader-slot-3"].tap()
  app.buttons["reader-add-images"].tap()
  app.buttons["完成"].firstMatch.tap()
  app.buttons["插图画廊"].firstMatch.tap()
  app.buttons["知道了"].firstMatch.tap()
  readerAction(app,"自定义工具栏").tap()
  app.buttons["恢复默认"].firstMatch.tap()
  app.buttons["完成"].firstMatch.tap()
  XCTAssertTrue(app.buttons["书签"].firstMatch.waitForExistence(timeout: 5))
 }
 func testReaderToolbarGraph() {
  let app = openPassageReader("txt", question: true, toolbarPreview: true)
  defer { app.terminate() }
  readerAction(app,"自定义工具栏").tap()
  app.buttons["reader-add-characters"].tap()
  app.buttons["完成"].firstMatch.tap()
  app.buttons["人物关系图谱"].firstMatch.tap()
  XCTAssertTrue(app.navigationBars["人物关系图谱"].waitForExistence(timeout: 12))
 }
 func testReaderToolbarReadium() {
  let app = openPassageReader("readium", curl: true, toolbarPreview: true)
  defer { app.terminate() }
  checkReaderHeader(app, "readium")
  readerAction(app,"自定义工具栏").tap()
  app.buttons["reader-slot-3"].tap()
  XCTAssertFalse(app.buttons["reader-add-search"].exists)
  app.buttons["reader-add-notes"].tap()
  app.buttons["完成"].firstMatch.tap()
  XCTAssertTrue(app.buttons["书内搜索"].firstMatch.waitForExistence(timeout: 5))
  toolbarShot(app, "toolbar-readium")
  readerAction(app,"设置").tap()
  XCTAssertTrue(app.navigationBars["阅读设置"].waitForExistence(timeout: 6))
  let customize = app.buttons["自定义工具栏"].firstMatch
  reveal(customize, app: app); customize.tap()
  XCTAssertTrue(app.buttons["reader-slot-0"].waitForExistence(timeout: 5))
 }
 func testAutoReadOnline() { checkAutoRead("scroll") }
 func testAutoReadTXT() { checkAutoRead("txt") }
 func testAutoReadNative() { checkAutoRead("native") }
 func testAutoReadReadium() { checkAutoRead("readium") }
 func checkAutoRead(_ engine: String) {
  let app = openPassageReader(engine, curl: engine == "readium", autoRead: true)
  defer { app.terminate() }
  let paged = engine == "native" || engine == "readium"
  let position = app.buttons["reader-position-label"].firstMatch
  let text = app.scrollViews.staticTexts.firstMatch
  sleep(2)
  let before = paged ? position.label : String(describing: text.frame)
  readerAction(app, "自动阅读").tap()
  let start = app.buttons["开始自动阅读"].firstMatch
  XCTAssertTrue(start.waitForExistence(timeout: 5))
  let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
  start.tap()
  XCTAssertTrue(app.buttons["暂停自动阅读"].waitForExistence(timeout: 5))
  let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in
   if engine == "readium" {
    let turns = app.staticTexts["readium-validation-curl-counts"].label.split(separator:",").dropFirst().first
    return (turns.flatMap { Int($0) } ?? 0) > 0
   }
   return (paged ? position.label : String(describing: text.frame)) != before
  }, object:nil)
  XCTAssertEqual(XCTWaiter.wait(for:[changed], timeout:10),.completed, before)
  if engine == "txt" {
   let second = app.scrollViews.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "第二章")).firstMatch
   XCTAssertTrue(second.waitForExistence(timeout:25))
  }
  if engine == "scroll" {
   XCUIDevice.shared.press(.home)
   sleep(1)
   app.activate()
  } else {
   app.coordinate(withNormalizedOffset: CGVector(dx:0.5,dy:0.5)).tap()
  }
  let resume = app.buttons["继续自动阅读"].firstMatch
  XCTAssertTrue(resume.waitForExistence(timeout:5)); resume.tap()
  let pause = app.buttons["暂停自动阅读"].firstMatch
  XCTAssertTrue(pause.waitForExistence(timeout:5)); pause.tap()
  app.buttons["结束自动阅读"].firstMatch.tap()
  XCTAssertFalse(resume.exists)
 }
 func testOnlineReadiumCurlChapterReverse() {
  let app = openPassageReader("readium", curl: true, curlFault: "-architectureCurlCompare")
  defer { app.terminate() }
  let chapter = app.staticTexts["readium-validation-curl-chapter"]
  let difference = app.staticTexts["readium-validation-curl-difference"]
  let state = app.staticTexts["readium-validation-curl-state"]
  let directions = app.staticTexts["readium-validation-curl-directions"]
  func wait(_ condition: @escaping () -> Bool) {
   let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in condition() }, object:nil)
   XCTAssertEqual(XCTWaiter.wait(for:[expectation], timeout:20),.completed, app.staticTexts["readium-validation-curl-input"].label)
  }
  wait { state.exists && state.label == "ready" }
  readerAction(app, "目录").tap()
  let second = app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "第二章")).firstMatch
  XCTAssertTrue(second.waitForExistence(timeout:10)); second.tap()
  // 目录跳转使旧纸面失效，回翻必须重新提取上一章末页。
  wait { chapter.label.hasPrefix("chapter-1.xhtml,") && state.label == "ready" && directions.label == "3" }
  XCTAssertGreaterThan(Int(chapter.label.split(separator:",")[1]) ?? 0, 0, chapter.label)
  app.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:0.5)).tap()
  wait { chapter.label.hasPrefix("chapter-0.xhtml,") && (Int(difference.label) ?? -1) >= 0 }
  print("CROSS_CURL reverse difference=\(difference.label) chapter=\(chapter.label)")
  XCTAssertLessThan(Int(difference.label) ?? 1000, 250)
  app.coordinate(withNormalizedOffset:CGVector(dx:0.85,dy:0.5)).tap()
  wait { chapter.label.hasPrefix("chapter-1.xhtml,") }
  zeroExternalRequests(app)
 }
 func testOnlineReadiumCurlChapter() {
  let app = openPassageReader("readium", curl: true, curlFault: "-architectureCurlChapter")
  defer { app.terminate() }
  let chapter = app.staticTexts["readium-validation-curl-chapter"]
  let counts = app.staticTexts["readium-validation-curl-counts"]
  let opening = app.staticTexts["readium-validation-curl-opening"]
  let difference = app.staticTexts["readium-validation-curl-difference"]
  let ready = app.staticTexts["readium-validation-curl-state"]
  func wait(_ condition: @escaping () -> Bool) {
   let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in condition() }, object:nil)
   XCTAssertEqual(XCTWaiter.wait(for:[expectation], timeout:15),.completed, app.staticTexts["readium-validation-curl-input"].label)
  }
  wait { ready.exists && ready.label == "ready" }
  let prepared = counts.label.split(separator:",").first
  var turns = 0
  func turn(_ forward: Bool) {
   turns += 1
   app.coordinate(withNormalizedOffset: CGVector(dx:forward ? 0.85 : 0.15,dy:0.5)).tap()
   wait { counts.label.split(separator:",").dropFirst().first.map(String.init) == String(turns) }
   print("CROSS_CURL turns=\(turns) chapter=\(chapter.label) opening=\(opening.label)")
  }
  while turns < 12 && chapter.label.hasPrefix("chapter-0.xhtml,") { turn(true) }
  XCTAssertTrue(chapter.label.hasPrefix("chapter-1.xhtml,"), chapter.label)
  XCTAssertGreaterThan(Int(chapter.label.split(separator:",")[1]) ?? 0, 0, "跨章应命中已加载的下一章")
  wait { (Int(difference.label) ?? -1) >= 0 }
  print("CROSS_CURL difference=\(difference.label) chapter=\(chapter.label)")
  XCTAssertLessThan(Int(difference.label) ?? 1000, 250)
  XCTAssertEqual(chapter.label.split(separator:",").last, "0")
  XCTAssertEqual(opening.label.split(separator:",").dropFirst().first, "-1")
  turn(false)
  wait { chapter.label.hasPrefix("chapter-0.xhtml,") }
  turn(true)
  wait { chapter.label.hasPrefix("chapter-1.xhtml,") }
  XCTAssertEqual(counts.label.split(separator:",").first, prepared, "无标注跨章往返不应重建纸面")
  XCTAssertEqual(chapter.label.split(separator:",").last, "0")
  zeroExternalRequests(app)
 }
 func testOnlineReadiumCurlDocumentPaper() { checkDocumentPaper("readium") }
 func testReadiumCurlTXTDocumentPaper() { checkDocumentPaper("txt") }
 func checkDocumentPaper(_ engine: String) {
  let app = openPassageReader(engine, curl: true, curlFault: "-architectureCurlCompare")
  defer { app.terminate() }
  let direct = app.staticTexts["readium-validation-curl-document"]
  let difference = app.staticTexts["readium-validation-curl-difference"]
  let warmed = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in direct.exists && (Int(direct.label) ?? 0) >= 3 }, object:nil)
  XCTAssertEqual(XCTWaiter.wait(for:[warmed], timeout:20),.completed)
  app.coordinate(withNormalizedOffset: CGVector(dx:0.85, dy:0.5)).tap()
  let compared = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in difference.exists && (Int(difference.label) ?? -1) >= 0 }, object:nil)
  XCTAssertEqual(XCTWaiter.wait(for:[compared], timeout:15),.completed)
  print("DOCUMENT_CURL difference=\(difference.label)")
  XCTAssertLessThan(Int(difference.label) ?? 1000, 250)
  zeroExternalRequests(app)
 }
 func testOnlineReadiumCurlRetry() { checkOnlineCurl(slow: false, retry: true) }
 func testOnlineReadiumCurlIdleReuse() {
  let app = openPassageReader("readium", curl: true, curlFault: "-architectureCurlShortIdle")
  defer { app.terminate() }
  let trace = app.staticTexts["readium-validation-curl-input"]
  let counts = app.staticTexts["readium-validation-curl-counts"]
  let idle = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in trace.exists && trace.label.contains("reclaimed") }, object:nil)
  XCTAssertEqual(XCTWaiter.wait(for:[idle],timeout:25),.completed)
  let prepared = counts.label.split(separator:",").first
  for n in 1...2 {
   app.coordinate(withNormalizedOffset: CGVector(dx:0.85,dy:0.5)).tap()
   let landed = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in
    counts.label.split(separator:",").dropFirst().first.map(String.init) == String(n)
   }, object:nil)
   XCTAssertEqual(XCTWaiter.wait(for:[landed],timeout:15),.completed)
   XCTAssertEqual(counts.label.split(separator:",").first,prepared)
  }
  zeroExternalRequests(app)
 }
 func testOnlineReadiumCurlRejectOnce() {
  let app = openPassageReader("readium", curl: true, curlFault: "-architectureCurlReject")
  defer { app.terminate() }
  let counts = app.staticTexts["readium-validation-curl-counts"]
  let ready = app.staticTexts["readium-validation-curl-state"]
  func waitReady(_ n: Int) {
   let wait = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in
    ready.exists && ready.label == "ready" && counts.label.split(separator: ",").dropFirst().first.map(String.init) == String(n)
   }, object: nil)
   XCTAssertEqual(XCTWaiter.wait(for:[wait],timeout:25),.completed)
  }
  waitReady(0)
  let edge = app.coordinate(withNormalizedOffset: CGVector(dx:0.85,dy:0.5))
  edge.tap()
  let message = app.alerts["仿真翻页暂时不可用"]
  XCTAssertTrue(message.waitForExistence(timeout:10))
  message.buttons["好"].tap()
  waitReady(0)
  edge.tap()
  waitReady(1)
  app.swipeRight(velocity:.fast)
  waitReady(2)
  zeroExternalRequests(app)
 }
 func testOnlineReadiumCurlWarmTurns() { checkOnlineCurl(slow: false) }
 func testOnlineReadiumCurlSlowLookahead() { checkOnlineCurl(slow: true) }
 func checkOnlineCurl(slow: Bool, retry: Bool = false) {
  let app = openPassageReader("readium", curl: true, slowLookahead: slow, curlFault: retry ? "-architectureCurlRetry" : nil)
  defer { app.terminate() }
  let state = app.staticTexts["readium-validation-curl-state"]
  let counts = app.staticTexts["readium-validation-curl-counts"]
  let metric = app.staticTexts["readium-validation-curl-performance"]
  let trace = app.staticTexts["readium-validation-curl-input"]
  XCTAssertTrue(state.waitForExistence(timeout: 20))
  func waitReady(_ turns: Int) {
   let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in
    state.label == "ready" && counts.label.split(separator: ",").dropFirst().first.map(String.init) == String(turns)
   }, object: nil)
   XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed, trace.label)
  }
  waitReady(0)
  let window = app.staticTexts["readium-validation-curl-window"]
  if retry {
   let warmed = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in window.label.hasSuffix(",3") }, object:nil)
   XCTAssertEqual(XCTWaiter.wait(for:[warmed],timeout:15),.completed,window.label)
  }
  sleep(2)
  let initial = counts.label.split(separator: ",").first
  let direct = app.staticTexts["readium-validation-curl-document"]
  let opening = app.staticTexts["readium-validation-curl-opening"]
  print("DOCUMENT_CURL direct=\(direct.label) opening=\(opening.label) window=\(window.label)")
  if retry {
   XCTAssertGreaterThanOrEqual(Int(direct.label) ?? 0, 3)
   XCTAssertEqual(opening.label.split(separator:",").dropFirst().first, "-1", "同章预热不应启动第二个导航器")
  }
  var snapshots: Substring?
  for i in 1...4 {
   app.coordinate(withNormalizedOffset: CGVector(dx: i <= 2 ? 0.85 : 0.15, dy: 0.5)).tap()
   waitReady(i)
   if slow && i == 3 {
    // 反向隔页被故意延迟 2 秒，已在手的目标页仍须先落页。
    XCTAssertLessThan(Int(metric.label.split(separator: ",").first ?? "") ?? Int.max, 1500)
   } else { sleep(1) }
   if retry && i == 2 { snapshots = metric.label.split(separator: ",").last }
   if retry && i == 4 { XCTAssertEqual(metric.label.split(separator: ",").last, snapshots, "连续返回两页应直接复用原纸面") }
   print("ONLINE_CURL window=\(window.label) slow=\(slow) turn=\(i) counts=\(counts.label) metric=\(metric.label)")
  }
  if !slow {
   app.swipeLeft(velocity: .fast)
   waitReady(5)
   app.swipeRight(velocity: .fast)
   waitReady(6)
  }
  if retry {
   let fields = window.label.split(separator: ",").compactMap { Int($0) }
   XCTAssertEqual(fields.first, 2)
   XCTAssertGreaterThan(fields.dropFirst().first ?? 0, 0)
  }
  XCTAssertEqual(counts.label.split(separator: ",").first, initial, "同章预热命中时不应反复进行前台准备")
  zeroExternalRequests(app)
 }
 func checkBookQuestion(_ engine: String) {
  let app = openPassageReader(engine, question: true)
  defer { app.terminate() }
  sleep(2)
  readerAction(app, "目录").tap()
  let second = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第二章")).firstMatch
  XCTAssertTrue(second.waitForExistence(timeout: 10)); second.tap()
  sleep(3)
  readerAction(app, "书内问答").tap()
  let field = app.textFields["book-question-input"].firstMatch
  XCTAssertTrue(field.waitForExistence(timeout: 10)); field.tap(); field.typeText("正文\n")
  let send = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "发送问题和所选")).firstMatch
  XCTAssertTrue(send.waitForExistence(timeout: 15))
  XCTAssertFalse(app.staticTexts["验证回答"].exists)
  let preview = XCTAttachment(screenshot: app.screenshot())
  preview.name = "question-preview-" + engine; preview.lifetime = .keepAlways; add(preview)
  send.tap()
  let reference = app.buttons["book-question-citation-0"].firstMatch
  XCTAssertTrue(reference.waitForExistence(timeout: 10))
  let answer = XCTAttachment(screenshot: app.screenshot())
  answer.name = "question-answer-" + engine; answer.lifetime = .keepAlways; add(answer)
  reference.tap()
  sleep(3)
  readerAction(app, "目录").tap()
  let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第一章")).firstMatch
  XCTAssertTrue(first.waitForExistence(timeout: 10)); XCTAssertTrue(first.isSelected)
  // 从引文后退应回到提问前的第二章，不应留下新的问答历史条目。
  app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
  sleep(1)
  readerAction(app, "后退").tap()
  sleep(2)
  readerAction(app, "目录").tap()
  XCTAssertTrue(second.waitForExistence(timeout: 10)); XCTAssertTrue(second.isSelected)
  zeroExternalRequests(app)
 }
 func testChapterTimeline() {
  let app = openPassageReader("txt", question: true)
  defer { app.terminate() }
  sleep(2)
  readerAction(app, "目录").tap()
  let second = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第二章")).firstMatch
  XCTAssertTrue(second.waitForExistence(timeout: 10)); second.tap()
  sleep(3)
  func openTimeline() {
   readerAction(app, "AI 阅读辅助").tap()
   let button = app.buttons["章节摘要与时间线"].firstMatch
   XCTAssertTrue(button.waitForExistence(timeout: 8)); button.tap()
  }
  openTimeline()
  let generate = app.buttons["timeline-generate"].firstMatch
  XCTAssertTrue(generate.waitForExistence(timeout: 12))
  let fact = app.buttons["timeline-fact"].firstMatch
  let inference = app.buttons["timeline-inference"].firstMatch
  XCTAssertFalse(fact.exists)
  generate.tap()
  XCTAssertTrue(fact.waitForExistence(timeout: 10))
  XCTAssertTrue(inference.exists)
  XCTAssertTrue(fact.label.contains("林舟"))
  let before = XCTAttachment(screenshot: app.screenshot())
  before.name = "timeline-chapters"; before.lifetime = .keepAlways; add(before)
  app.segmentedControls.buttons["故事时间"].firstMatch.tap()
  let toggle = app.switches["隐藏推测"].firstMatch
  XCTAssertTrue(toggle.waitForExistence(timeout: 5))
  toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
  sleep(1)
  XCTAssertFalse(inference.exists)
  XCTAssertTrue(fact.label.contains("白岚独自"))
  let after = XCTAttachment(screenshot: app.screenshot())
  after.name = "timeline-story"; after.lifetime = .keepAlways; add(after)
  fact.tap()
  XCTAssertTrue(app.navigationBars.buttons.element(boundBy: 0).waitForExistence(timeout: 5))
  sleep(1)
  app.navigationBars.buttons.element(boundBy: 0).tap()
  XCTAssertTrue(app.buttons["关闭"].firstMatch.waitForExistence(timeout: 5))
  app.buttons["关闭"].firstMatch.tap()
  sleep(1)
  openTimeline()
  XCTAssertTrue(fact.waitForExistence(timeout: 10))
  XCTAssertFalse(generate.exists)
  zeroExternalRequests(app)
 }
 func testBookQuestionOnline() { checkBookQuestion("scroll") }
 func testBookQuestionTXT() { checkBookQuestion("txt") }
 func testBookQuestionNative() { checkBookQuestion("native") }
 func testBookQuestionReadium() { checkBookQuestion("readium") }
 func checkScrollPassage(_ engine: String) {
  let app = openPassageReader(engine)
  defer { app.terminate() }
  sleep(2)
  if engine == "scroll" { app.swipeUp(); sleep(2) }
  readerAction(app, "选段标注").tap()
  let selection = app.textViews["reader-passage-text"].firstMatch
  XCTAssertTrue(selection.waitForExistence(timeout: 8))
  if engine == "scroll" {
   let mark = app.buttons["书签"].firstMatch
   XCTAssertTrue(mark.isEnabled); mark.tap()
   sleep(1)
   readerAction(app, "书签").tap()
   let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "%", "段落")).firstMatch
   XCTAssertTrue(row.waitForExistence(timeout: 8))
   XCTAssertFalse(row.label.contains("段落1号"), row.label)
   row.tap()
   sleep(2)
   readerAction(app, "选段标注").tap()
   XCTAssertTrue(selection.waitForExistence(timeout: 8))
  }
  app.buttons["标注与笔记"].firstMatch.tap()
  let field = app.textViews["笔记内容"].firstMatch
  XCTAssertTrue(field.waitForExistence(timeout: 10)); field.tap(); field.typeText("passage-note")
  app.buttons["保存"].firstMatch.tap()
  sleep(2)
  readerAction(app, "摘录与笔记").tap()
  let note = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "passage-note")).firstMatch
  XCTAssertTrue(note.waitForExistence(timeout: 10)); note.tap()
  sleep(2)
  XCTAssertTrue(app.buttons["阅读菜单"].firstMatch.waitForExistence(timeout: 10))
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = "passage-" + engine; shot.lifetime = .keepAlways; add(shot)
  zeroExternalRequests(app)
 }
 func checkOnlinePagedPassage(_ engine: String) {
  let app = openPassageReader(engine)
  defer { app.terminate() }
  let surface: XCUIElement = engine == "readium" ? app.webViews.firstMatch : app
  XCTAssertTrue(surface.waitForExistence(timeout: 15))
  sleep(3)
  let point = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.32))
  func select(_ title: String) {
   let action = app.descendants(matching: .any).matching(identifier: title).firstMatch
   point.press(forDuration: 1.2)
   if !action.waitForExistence(timeout: 3) {
    let more = app.buttons["更多"].firstMatch
    if more.exists { more.tap() } else { point.press(forDuration: 1.2) }
   }
   XCTAssertTrue(action.waitForExistence(timeout: 5), app.menuItems.allElementsBoundByIndex.map(\.label).joined(separator: ","))
   action.tap()
   sleep(2)
  }
  select("段落书签")
  readerAction(app, "书签").tap()
  let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "%", "第一章")).firstMatch
  XCTAssertTrue(row.waitForExistence(timeout: 10)); row.tap()
  sleep(2)
  select("高亮")
  readerAction(app, "摘录与笔记").tap()
  XCTAssertTrue(app.buttons["收藏摘录"].firstMatch.waitForExistence(timeout: 10))
  zeroExternalRequests(app)
 }
 func testOnlineNativePassage() { checkOnlinePagedPassage("native") }
 func testOnlineReadiumPassage() { checkOnlinePagedPassage("readium") }
 func testOnlineScrollPassage() { checkScrollPassage("scroll") }
 func testTXTScrollPassage() { checkScrollPassage("txt") }
 func checkTOCUndo(_ engine: String) {
  let app = openPassageReader(engine)
  defer { app.terminate() }
  let paged = engine == "native" || engine == "readium"
  let position = app.buttons["reader-position-label"].firstMatch
  if paged {
   XCTAssertTrue(position.waitForExistence(timeout: 15))
   sleep(2)
   app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
  } else { app.swipeUp() }
  sleep(2)
  let before = paged ? position.label : ""
  readerAction(app, "目录").tap()
  let second = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第二章")).firstMatch
  XCTAssertTrue(second.waitForExistence(timeout: 10)); second.tap()
  let undo = app.buttons["回到原位"].firstMatch
  XCTAssertTrue(undo.waitForExistence(timeout: 10))
  sleep(1)
  let shot = XCTAttachment(screenshot: app.screenshot())
  shot.name = "return-" + engine; shot.lifetime = .keepAlways; add(shot)
  undo.tap()
  sleep(2)
  XCTAssertFalse(undo.exists)
  if paged { XCTAssertEqual(position.label, before) }
  // 后退后应能继续前进。再跳一次，验证一步回到首次离开的页和中间位置。
  readerAction(app, "前进").tap()
  sleep(2)
  readerAction(app, "目录").tap()
  XCTAssertTrue(second.waitForExistence(timeout: 10)); XCTAssertTrue(second.isSelected)
  let firstEntry = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第一章")).firstMatch
  XCTAssertTrue(firstEntry.waitForExistence(timeout: 10)); firstEntry.tap()
  XCTAssertTrue(undo.waitForExistence(timeout: 10))
  sleep(2)
  readerAction(app, "回到最初阅读处").tap()
  sleep(2)
  if paged { XCTAssertEqual(position.label, before) }
  readerAction(app, "前进").tap()
  sleep(2)
  readerAction(app, "后退").tap()
  sleep(2)
  readerAction(app, "目录").tap()
  let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第一章")).firstMatch
  XCTAssertTrue(first.waitForExistence(timeout: 10)); XCTAssertTrue(first.isSelected)
  zeroExternalRequests(app)
 }
 func testTOCUndoNative() { checkTOCUndo("native") }
 func testTOCUndoReadium() { checkTOCUndo("readium") }
 func testTOCUndoOnline() { checkTOCUndo("scroll") }
 func testTOCUndoTXT() { checkTOCUndo("txt") }
 func testBookPanelAndReaderActions() {
  let app = start(txt: true); defer { app.terminate() }
  app.buttons["书库"].firstMatch.tap()
  let more = app.buttons["更多操作：架构验证TXT"].firstMatch
  XCTAssertTrue(more.waitForExistence(timeout: 12)); more.tap()
  for label in ["阅读状态", "详细信息", "整理书籍", "文件与分享", "删除"] {
   XCTAssertTrue(app.buttons[label].firstMatch.waitForExistence(timeout: 5), label)
  }
  XCTAssertFalse(app.buttons["同步与更新"].exists)
  app.buttons["详细信息"].firstMatch.tap()
  XCTAssertTrue(app.navigationBars["详细信息"].waitForExistence(timeout: 8))
  XCTAssertTrue(app.staticTexts["内容简介"].firstMatch.exists)
  app.buttons["library-detail-read"].firstMatch.tap()
  for label in ["目录", "书签", "朗读", "设置"] {
   XCTAssertTrue(app.buttons[label].firstMatch.waitForExistence(timeout: 15), label)
  }
  XCTAssertFalse(app.buttons["夜间"].exists)
  let startPull = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
  let endPull = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.67))
  // 直接核对列表里的持久记录，避免短暂提示在 XCTest 等待滚动回弹时消失。
  for _ in 0..<2 {
   startPull.press(forDuration: 0.05, thenDragTo: endPull)
   app.buttons["书签"].firstMatch.tap()
   XCTAssertTrue(app.navigationBars["书签"].waitForExistence(timeout: 5))
   let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "第一章 起点"))
   XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5), String(app.debugDescription.prefix(3200)))
   XCTAssertEqual(rows.count, 1)
   app.buttons["关闭"].firstMatch.tap()
  }
  XCTAssertFalse(app.buttons["添加书签"].exists)
  app.buttons["目录"].firstMatch.tap()
  XCTAssertTrue(app.textFields["toc-search-field"].waitForExistence(timeout: 5))
  XCTAssertFalse(app.buttons["定位当前章"].exists)
  app.buttons["关闭"].firstMatch.tap()
  app.buttons["设置"].firstMatch.tap()
  XCTAssertTrue(app.navigationBars["阅读设置"].waitForExistence(timeout: 5))
  for title in ["深色", "浅色", "跟随系统"] {
   let button = app.buttons[title].firstMatch
   reveal(button, app: app); button.tap()
  }
  zeroExternalRequests(app)
 }
 func testDiscoverFilters() {
  let app = start(); defer { app.terminate() }
  app.buttons["\u{53d1}\u{73b0}"].firstMatch.tap()
  let filter = app.buttons["筛选"].firstMatch
  XCTAssertTrue(filter.waitForExistence(timeout: 10)); filter.tap()
  func choose(_ field: String, _ value: String) {
   let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", field)).firstMatch
   XCTAssertTrue(picker.waitForExistence(timeout: 5)); picker.tap()
   let option = app.buttons[value].firstMatch
   XCTAssertTrue(option.waitForExistence(timeout: 5)); option.tap()
  }
  choose("类型", "连载中")
  choose("分级", "全部")
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "R18")).firstMatch.waitForExistence(timeout: 5))
  choose("分级", "一般向")
  choose("排序", "点击")
  app.buttons["应用"].tap()
  XCTAssertTrue(app.staticTexts["热门作品"].waitForExistence(timeout: 8))
  filter.tap(); app.buttons["重置筛选"].tap(); app.buttons["应用"].tap()
  XCTAssertTrue(app.staticTexts["最近更新"].waitForExistence(timeout: 8))
  zeroExternalRequests(app)
 }
}
''', encoding='utf-8')
if args.library_archive or args.library_delete:
    subprocess.run(['xcrun','simctl','terminate',args.device,'cc.novelia.ios.architecture-validation'],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    data_root = Path(subprocess.check_output(['xcrun','simctl','get_app_container',args.device,
                                            'cc.novelia.ios.architecture-validation','data'], text=True).strip())
    support = data_root/'Library/Application Support'
    shutil.rmtree(support, ignore_errors=True)
    library_dir = support/'WenkuEPUB'
    library_dir.mkdir(parents=True, exist_ok=True)
    if args.library_delete:
        for filename, title in [('sample-a.epub', '验收样本甲'), ('sample-b.epub', '验收样本乙')]:
            with zipfile.ZipFile(library_dir/filename, 'w') as archive:
                archive.writestr('mimetype', 'application/epub+zip')
                archive.writestr('META-INF/container.xml', '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
                archive.writestr('book.opf', f'<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">{filename}</dc:identifier><dc:title>{title}</dc:title><dc:language>zh</dc:language></metadata><manifest><item id="c" href="chapter.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c"/></spine></package>')
                archive.writestr('chapter.xhtml', f'<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title></head><body><h1>{title}</h1><p>用于删除回归的合成正文。</p></body></html>')
    else:
        samples = Path(__file__).resolve().parents[1]/'build/acceptance/1.0.0/samples'
        for filename, sample in (('sample-a.epub', '01-正常-三章-带封面.epub'), ('sample-b.epub', '03-长章节-单章约五万字.epub')):
            shutil.copyfile(samples/sample, library_dir/filename)
    reference = time.time() - 978307200.0
    records = [
        {'id': str(uuid.uuid4()).upper(), 'title': '验收样本甲', 'filename': 'sample-a.epub',
         'addedAt': reference, 'metadataLoaded': True, 'fileFormat': 'epub'},
        {'id': str(uuid.uuid4()).upper(), 'title': '验收样本乙', 'filename': 'sample-b.epub',
         'addedAt': reference - 60, 'metadataLoaded': True, 'fileFormat': 'epub'},
    ]
    (library_dir/'library.json').write_text(json.dumps(records), encoding='utf-8')
    (r/'TapTests.swift').write_text(r'''import XCTest
final class TapTests: XCTestCase {
 let bundle = "cc.novelia.ios.architecture-validation"
 func start() -> XCUIApplication {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation"]
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 20))
  return app
 }
 func waitForShareSheet(_ app: XCUIApplication, timeout: TimeInterval = 60) -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
   if app.buttons["拷贝"].exists || app.otherElements["ActivityListView"].exists { return true }
   RunLoop.current.run(until: Date().addingTimeInterval(0.5))
  }
  return false
 }
 func selectedCount(_ app: XCUIApplication, _ count: Int) {
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已选 \(count) 本")).firstMatch.waitForExistence(timeout: 20))
 }
 func beginSelection(_ app: XCUIApplication, title: String) {
  let row = app.staticTexts[title].firstMatch
  XCTAssertTrue(row.waitForExistence(timeout: 20)); row.press(forDuration: 0.8)
  selectedCount(app, 1)
 }
 func library(_ app: XCUIApplication) { app.buttons["书库"].firstMatch.tap() }
 func shot(_ name: String) {
  let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
  attachment.name = name
  attachment.lifetime = .keepAlways
  add(attachment)
 }
 func seriesSegment(_ app: XCUIApplication) {
  let segment = app.segmentedControls.buttons.matching(NSPredicate(format: "label CONTAINS %@", "系列")).firstMatch
  XCTAssertTrue(segment.waitForExistence(timeout: 20)); segment.tap()
 }
 func booksSegment(_ app: XCUIApplication) {
  let segment = app.segmentedControls.buttons.matching(NSPredicate(format: "label CONTAINS %@", "未分组")).firstMatch
  XCTAssertTrue(segment.waitForExistence(timeout: 20)); segment.tap()
 }
 func testTXTLibraryExportsEPUB() {
  let app = start()
  library(app)
  let more = app.buttons["更多操作：架构验证TXT"]
  XCTAssertTrue(more.waitForExistence(timeout: 20)); more.tap()
  app.buttons["文件与分享"].tap()
  let export = app.buttons["导出为 EPUB"]
  XCTAssertTrue(export.waitForExistence(timeout: 10), "TXT 书应提供导出为 EPUB")
  export.tap()
  XCTAssertTrue(waitForShareSheet(app), "导出后应打开系统分享面板")
  shot("txt-epub-share-sheet")
 }
 func testLibraryBatchArchiveAndSeries() {
  var app = start()
  library(app)
  XCTAssertTrue(app.staticTexts["验收样本甲"].firstMatch.waitForExistence(timeout: 20))
  XCTAssertTrue(app.staticTexts["验收样本乙"].firstMatch.waitForExistence(timeout: 20))
  // 从书库菜单进入多选，此时未选中任何书。
  app.buttons["书库菜单"].tap()
  let selectButton = app.buttons["选择书籍"]
  XCTAssertTrue(selectButton.waitForExistence(timeout: 20), "书库菜单应提供“选择书籍”")
  selectButton.tap()
  selectedCount(app, 0)
  XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 20)); app.buttons["完成"].tap()

  // 连续拖选应跨过两本，并在松手后保留选择。
  let first = app.staticTexts["验收样本甲"].firstMatch
  let second = app.staticTexts["验收样本乙"].firstMatch
  first.press(forDuration: 0.8, thenDragTo: second)
  selectedCount(app, 2)
  app.buttons["完成"].tap()
  // 书库多选：全选两本后压缩分享。
  beginSelection(app, title: "验收样本甲")
  app.buttons["全选"].tap()
  selectedCount(app, 2)
  shot("library-multiselect")
  app.buttons["压缩分享"].tap()
  XCTAssertTrue(waitForShareSheet(app), "压缩两本书后应打开系统分享面板")
  shot("library-share-sheet")
  app.terminate()
  // 新建系列并压缩分享整个系列。
  app = start()
  library(app)
  beginSelection(app, title: "验收样本甲")
  app.buttons["移入系列"].tap()
  let newSeries = app.buttons["新建系列…"]
  XCTAssertTrue(newSeries.waitForExistence(timeout: 20)); newSeries.tap()
  let field = app.textFields.firstMatch
  XCTAssertTrue(field.waitForExistence(timeout: 20))
  field.typeText("验收系列")
  app.buttons["创建并移入"].tap()
  // 全部保留系列内书籍；未分组只剩另一本，多选范围随分段变化。
  let allSegment = app.segmentedControls.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "全部 ")).firstMatch
  XCTAssertTrue(allSegment.waitForExistence(timeout: 20)); allSegment.tap()
  XCTAssertTrue(app.staticTexts["验收样本甲"].firstMatch.waitForExistence(timeout: 20))
  XCTAssertTrue(app.staticTexts["验收样本乙"].firstMatch.exists)
  booksSegment(app)
  XCTAssertFalse(app.staticTexts["验收样本甲"].exists)
  beginSelection(app, title: "验收样本乙"); app.buttons["取消全选"].tap(); selectedCount(app, 0)
  app.buttons["全选"].tap(); selectedCount(app, 1); app.buttons["完成"].tap()
  allSegment.tap()
  beginSelection(app, title: "验收样本甲"); app.buttons["全选"].tap(); selectedCount(app, 2); app.buttons["完成"].tap()
  seriesSegment(app)
  let series = app.staticTexts["验收系列"].firstMatch
  XCTAssertTrue(series.waitForExistence(timeout: 20))
  series.press(forDuration: 0.8)
  let shareSeries = app.buttons["压缩后分享"]
  XCTAssertTrue(shareSeries.waitForExistence(timeout: 20))
  shot("series-context-menu")
  shareSeries.tap()
  XCTAssertTrue(waitForShareSheet(app), "系列长按压缩分享应打开系统分享面板")
  shot("series-share-sheet")
  app.terminate()
  // 系列详情批量移出，再在书库批量删除。
  app = start()
  library(app)
  seriesSegment(app)
  let seriesAgain = app.staticTexts["验收系列"].firstMatch
  XCTAssertTrue(seriesAgain.waitForExistence(timeout: 20)); seriesAgain.tap()
  beginSelection(app, title: "验收样本甲")
  // 系列里只有一本，进入多选即为全选。
  XCTAssertTrue(app.buttons["取消全选"].waitForExistence(timeout: 20))
  selectedCount(app, 1)
  shot("series-detail-multiselect")
  app.buttons["移出系列"].tap()
  // 当前系统将导航返回控件暴露为 Other；用系统边缘返回手势，避免依赖元素类型。
  app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5)).press(forDuration: 0.05,
   thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
  booksSegment(app)
  XCTAssertTrue(app.staticTexts["验收样本甲"].firstMatch.waitForExistence(timeout: 20))
  XCTAssertTrue(app.staticTexts["验收样本乙"].firstMatch.waitForExistence(timeout: 20))
  beginSelection(app, title: "验收样本乙")
  app.buttons["全选"].tap()
  selectedCount(app, 2)
  app.buttons["删除"].tap()
  let localOnly = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "仅删除本机")).firstMatch
  XCTAssertTrue(localOnly.waitForExistence(timeout: 20)); localOnly.tap()
  XCTAssertTrue(app.staticTexts["书库还没有书"].firstMatch.waitForExistence(timeout: 20))
  app.terminate()
 }
}
''')
if args.keyboard_actions:
    generated = r/'TapTests.swift'
    generated.write_text(generated.read_text().replace('let usesKeyboardActions = false', 'let usesKeyboardActions = true'))

if args.performance:
    performance = r'''import XCTest
final class TapTests: XCTestCase {
 static var seeded = false
 let bundle = "cc.novelia.ios.architecture-validation"
 func configured() -> XCUIApplication {
  let app = XCUIApplication(bundleIdentifier: bundle)
  app.launchArguments = ["-architectureValidation"]
  return app
 }
 func seed(large: Bool = false) {
  let app = configured()
  app.launchArguments += ["-resetArchitectureValidation", "-seedPerformanceLibrary", "-performanceLibraryCount", "LIBRARY_COUNT"]
  if large { app.launchArguments.append("-performanceLargeTXT") }
  app.launch()
  XCTAssertTrue(app.staticTexts["architecture-validation-status"].waitForExistence(timeout: 60))
  app.terminate()
 }
 override func setUpWithError() throws {
  continueAfterFailure = false
  if !Self.seeded { seed(); Self.seeded = true }
 }
 func options() -> XCTMeasureOptions {
  let options = XCTMeasureOptions(); options.iterationCount = ITERATIONS; return options
 }
 func testALaunch() {
  let app = configured()
  measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options()) {
   app.launch(); app.terminate()
  }
 }
 func testBScroll() throws {
  if LIBRARY_COUNT == 0 { throw XCTSkip("Empty library has no scrolling workload") }
  let app = configured(); app.launch(); defer { app.terminate() }
  let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-book-")).firstMatch
  XCTAssertTrue(row.waitForExistence(timeout: 30))
  measure(metrics: [XCTClockMetric(), XCTCPUMetric(application: app), XCTMemoryMetric(application: app),
                    XCTOSSignpostMetric.scrollDecelerationMetric], options: options()) {
   app.swipeUp(); app.swipeDown()
  }
 }
 func testCLaunchAndOpenLargeTXT() {
  seed(large: true)
  let app = configured()
  measure(metrics: [XCTClockMetric(), XCTMemoryMetric(application: app)], options: options()) {
   app.launch()
   let book = app.staticTexts["基准长 TXT"].firstMatch
   XCTAssertTrue(book.waitForExistence(timeout: 30)); book.tap()
   let body = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "性能基准正文")).firstMatch
   XCTAssertTrue(body.waitForExistence(timeout: 60))
   app.terminate()
  }
 }
 func waitForEPUB(_ app: XCUIApplication) {
  // 底栏不再固定显示“下一页”，改用进度滑块判断分页就绪；旧构建仍优先用按钮。
  let next = app.buttons["下一页"].firstMatch
  let ready: XCUIElement = next.exists ? next : app.sliders["阅读进度"].firstMatch
  XCTAssertTrue(ready.waitForExistence(timeout: 30))
  let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: ready)
  XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 30), .completed)
 }
 func testDLaunchAndOpenSampleEPUB() {
  let app = configured(); app.launchArguments.append("-openEPUBPrototype")
  // 样例文件生成不计时；测量后续进程启动至分页可操作，默认 Yuedu 引擎。
  app.launch(); waitForEPUB(app); app.terminate()
  measure(metrics: [XCTClockMetric()], options: options()) {
   app.launch(); waitForEPUB(app); app.terminate()
  }
 }
}
'''.replace('LIBRARY_COUNT', str(args.library_count)).replace('ITERATIONS', str(args.iterations))
    (r/'TapTests.swift').write_text(performance)
def ID(n):return f'A{n:023X}'
objects=[]
def obj(n,txt):objects.append(ID(n)+' = {'+txt+'};')
obj(1,f'isa=PBXProject; buildConfigurationList={ID(20)}; compatibilityVersion="Xcode 14.0"; mainGroup={ID(2)}; productRefGroup={ID(3)}; projectDirPath=""; projectRoot=""; targets=({ID(10)},{ID(11)});')
obj(2,f'isa=PBXGroup; children=({ID(4)},{ID(5)},{ID(3)}); sourceTree="<group>";')
obj(3,f'isa=PBXGroup; name=Products; children=({ID(6)},{ID(7)}); sourceTree="<group>";')
obj(4,'isa=PBXFileReference; lastKnownFileType=sourcecode.swift; path=TapRegression.swift; sourceTree="<group>";')
obj(5,'isa=PBXFileReference; lastKnownFileType=sourcecode.swift; path=TapTests.swift; sourceTree="<group>";')
obj(6,'isa=PBXFileReference; explicitFileType=wrapper.application; path=TapRegression.app; sourceTree=BUILT_PRODUCTS_DIR;')
obj(7,'isa=PBXFileReference; explicitFileType=wrapper.cfbundle; path=TapTests.xctest; sourceTree=BUILT_PRODUCTS_DIR;')
obj(8,f'isa=PBXBuildFile; fileRef={ID(4)};');obj(9,f'isa=PBXBuildFile; fileRef={ID(5)};')
obj(10,f'isa=PBXNativeTarget; name=TapRegression; productName=TapRegression; productReference={ID(6)}; productType="com.apple.product-type.application"; buildConfigurationList={ID(21)}; buildPhases=({ID(12)}); dependencies=();')
obj(11,f'isa=PBXNativeTarget; name=TapTests; productName=TapTests; productReference={ID(7)}; productType="com.apple.product-type.bundle.ui-testing"; buildConfigurationList={ID(22)}; buildPhases=({ID(13)}); dependencies=({ID(15)});')
obj(12,f'isa=PBXSourcesBuildPhase; buildActionMask=2147483647; files=({ID(8)}); runOnlyForDeploymentPostprocessing=0;');obj(13,f'isa=PBXSourcesBuildPhase; buildActionMask=2147483647; files=({ID(9)}); runOnlyForDeploymentPostprocessing=0;')
obj(14,f'isa=PBXContainerItemProxy; containerPortal={ID(1)}; proxyType=1; remoteGlobalIDString={ID(10)}; remoteInfo=TapRegression;')
obj(15,f'isa=PBXTargetDependency; target={ID(10)}; targetProxy={ID(14)};')
settings='SWIFT_VERSION=5.0; SDKROOT=iphonesimulator; IPHONEOS_DEPLOYMENT_TARGET=17.0; CODE_SIGNING_ALLOWED=NO; GENERATE_INFOPLIST_FILE=YES; TARGETED_DEVICE_FAMILY="1,2"; PRODUCT_NAME="$(TARGET_NAME)";'
for n,extra in [(30,''),(31,'PRODUCT_BUNDLE_IDENTIFIER="cc.novelia.library-regression"; INFOPLIST_KEY_UILaunchScreen_Generation=YES;'),(32,'PRODUCT_BUNDLE_IDENTIFIER="cc.novelia.library-regression.tests"; TEST_TARGET_NAME=TapRegression;')]:obj(n,'isa=XCBuildConfiguration; name=Debug; buildSettings={'+settings+extra+'};')
for n,c in [(20,30),(21,31),(22,32)]:obj(n,f'isa=XCConfigurationList; buildConfigurations=({ID(c)}); defaultConfigurationIsVisible=0; defaultConfigurationName=Debug;')
p=r/'TapRegression.xcodeproj';p.mkdir(exist_ok=True);(p/'project.pbxproj').write_text('// !$*UTF8*$!\n{archiveVersion=1; classes={}; objectVersion=56; objects={'+''.join(objects)+'}; rootObject='+ID(1)+';}')
d=p/'xcshareddata/xcschemes';d.mkdir(parents=True,exist_ok=True)
def ref(n,name):return f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{ID(n)}" BuildableName="{name}" BlueprintName="{name.split(".")[0]}" ReferencedContainer="container:TapRegression.xcodeproj"/>'
(d/'TapTests.xcscheme').write_text('<?xml version="1.0" encoding="UTF-8"?><Scheme version="1.3"><BuildAction parallelizeBuildables="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES">'+ref(10,'TapRegression.app')+'</BuildActionEntry><BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">'+ref(11,'TapTests.xctest')+'</BuildActionEntry></BuildActionEntries></BuildAction><TestAction buildConfiguration="Debug" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO">'+ref(11,'TapTests.xctest')+'</TestableReference></Testables></TestAction></Scheme>')
sample = None
previous_sample = None
if args.epub_failure:
    subprocess.run(['xcrun','simctl','terminate',args.device,'cc.novelia.ios.architecture-validation'],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    data_root = Path(subprocess.check_output(['xcrun','simctl','get_app_container',args.device,
                                            'cc.novelia.ios.architecture-validation','data'], text=True).strip())
    sample = data_root/'Documents/prototype-sample.epub'
    sample.parent.mkdir(parents=True, exist_ok=True)
    previous_sample = sample.read_bytes() if sample.exists() else None
    if args.epub_failure == 'archive':
        sample.write_bytes(b'PK invalid synthetic EPUB')
    elif args.epub_failure == 'spine':
        with zipfile.ZipFile(sample, 'w') as archive:
            archive.writestr('META-INF/container.xml', '<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>')
            archive.writestr('book.opf', '<package><manifest><item id="a" href="c1.xhtml" media-type="application/xhtml+xml"/></manifest><spine></spine></package>')
            archive.writestr('c1.xhtml', '<html><body><p>不会被读取的章节。</p></body></html>')
    else:
        with zipfile.ZipFile(sample, 'w') as archive:
            archive.writestr('META-INF/container.xml', '<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>')
            archive.writestr('book.opf', '<package><manifest><item id="a" href="missing.xhtml" media-type="application/xhtml+xml"/><item id="b" href="readable.xhtml" media-type="application/xhtml+xml"/><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>')
            archive.writestr('nav.xhtml', '<nav><a href="missing.xhtml">缺失章节</a><a href="readable.xhtml">可读章节</a></nav>')
            archive.writestr('readable.xhtml', '<html><body>' + '<p>异常章节之后仍能阅读的合成正文。</p>' * 120 + '</body></html>')
    if args.epub_failure == 'archive':
        body = r'''
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "无法打开 EPUB 压缩包")).firstMatch.waitForExistence(timeout: 20))
  app.buttons["复制错误说明"].tap()
  app.buttons["重新打开"].tap()
  XCTAssertTrue(app.buttons["重新打开"].waitForExistence(timeout: 20))
'''
    elif args.epub_failure == 'spine':
        body = r'''
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "spine 为空")).firstMatch.waitForExistence(timeout: 30), "空 spine 必须在 Readium 下显示可读错误而不是闪退")
  XCTAssertTrue(app.buttons["复制错误说明"].exists)
  app.buttons["复制错误说明"].tap()
  XCTAssertTrue(app.buttons["重新打开"].exists, "EPUB 失败页必须有重新打开入口")
  app.buttons["关闭阅读器"].tap()
  XCTAssertTrue(app.tabBars.buttons["书库"].waitForExistence(timeout: 15))
  return
'''
    else:
        body = r'''
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "章节文件缺失：missing.xhtml")).firstMatch.waitForExistence(timeout: 20))
  app.buttons["复制错误说明"].tap()
  app.buttons["重试"].tap()
  XCTAssertTrue(app.buttons["选择其他章节"].waitForExistence(timeout: 20))
  app.buttons["选择其他章节"].tap()
  app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "可读章节")).firstMatch.tap()
  XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "无法读取或排版")).firstMatch.waitForExistence(timeout: 5), "跳到可读章节后失败页必须消失")
  XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "相邻章节加载失败")).firstMatch.exists, "永久缺失的相邻章节不应弹重试横幅")
  // 底栏翻页按钮已移除：改用进度滑块确认就绪，再滑动翻页。
  let next = app.buttons["下一页"].firstMatch
  let ready: XCUIElement = next.exists ? next : app.sliders["阅读进度"].firstMatch
  XCTAssertTrue(ready.waitForExistence(timeout: 30))
  expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: ready)
  waitForExpectations(timeout: 30)
  XCTAssertFalse(app.buttons["关闭阅读器"].exists)
  if next.exists { next.tap() } else { app.swipeLeft() }
'''
    launch_args = ('["-architectureValidation", "-resetArchitectureValidation", "-openEPUBPrototype"'
                   + (', "-architectureReadium"' if args.epub_failure == 'spine' else '') + ']')
    (r/'TapTests.swift').write_text(r'''import XCTest
final class TapTests: XCTestCase {
 func testBrokenEPUBRecovery() {
  continueAfterFailure = false
  let app = XCUIApplication(bundleIdentifier: "cc.novelia.ios.architecture-validation")
  app.launchArguments = ''' + launch_args + r'''
  app.launch(); defer { app.terminate() }
''' + body + r'''
  let back = app.buttons["关闭阅读器"].exists ? app.buttons["关闭阅读器"] : app.buttons["返回"]
  back.tap()
  XCTAssertTrue(app.tabBars.buttons["书库"].waitForExistence(timeout: 10))
 }
}
''')
if args.library_delete:
    subprocess.run(['xcrun','simctl','spawn',args.device,'defaults','write','cc.novelia.ios.architecture-validation','webdav.enabled','-bool','YES'],check=True)
    duplicate=dict(records[0]); duplicate['id']=str(uuid.uuid4()).upper(); duplicate['filename']='duplicate-a.epub'; duplicate['addedAt']-=120
    shutil.copyfile(library_dir/records[0]['filename'],library_dir/duplicate['filename'])
    records.append(duplicate)
    # 每条记录各有一张封面（含隐藏副本），删除后核对封面文件随书一并清除。
    png=b'\x89PNG\r\n\x1a\n'+b''.join(struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d)) for t,d in
        [(b'IHDR',struct.pack('>IIBBBBB',1,1,8,2,0,0,0)),(b'IDAT',zlib.compress(b'\x00\xff\xff\xff')),(b'IEND',b'')])
    for record in records:
        record['coverFilename']=f"cover-{record['id']}.png"
        (library_dir/record['coverFilename']).write_bytes(png)
    (library_dir/'library.json').write_text(json.dumps(records))
    cloud_dir=support/'WebDAVCloudBooks'
    cloud_dir.mkdir(parents=True,exist_ok=True)
    asset={'filename':records[0]['filename'],'hash':hashlib.sha256((library_dir/records[0]['filename']).read_bytes()).hexdigest()}
    cloud_record={k:v for k,v in records[0].items() if k!='coverFilename'}
    (cloud_dir/'index.json').write_text(json.dumps({'web':[],'wenku':[{'record':cloud_record,'assets':[asset]}]}))
    (r/'TapTests.swift').write_text(r"""import XCTest
final class TapTests:XCTestCase {
 func testLibraryDuplicateDeletionAndCloudFailure() {
  continueAfterFailure=false
  let app=XCUIApplication(bundleIdentifier:"cc.novelia.ios.architecture-validation")
  app.launchArguments=["-architectureValidation"]
  app.launch(); defer { app.terminate() }
  let row=app.staticTexts["验收样本甲"].firstMatch
  XCTAssertTrue(row.waitForExistence(timeout:20)); row.press(forDuration:0.8)
  let delete=app.buttons["删除"].firstMatch
  XCTAssertTrue(delete.waitForExistence(timeout:10)); delete.tap()
  let confirm=app.buttons["删除本机和云端副本"]
  XCTAssertTrue(confirm.waitForExistence(timeout:10)); confirm.tap()
  let banner=app.staticTexts["云端尚未删除"]
  XCTAssertTrue(banner.waitForExistence(timeout:15),"Cloud failure must remain visible")
  XCTAssertFalse(app.alerts["操作失败"].exists)
  XCTAssertTrue(app.buttons["重试"].firstMatch.isHittable)
  let menu=app.buttons["更多操作：验收样本甲"].firstMatch
  XCTAssertTrue(menu.waitForExistence(timeout:10)); menu.tap()
  XCTAssertTrue(app.buttons["下载"].firstMatch.waitForExistence(timeout:10), "All hidden local copies must be gone; no local reading action")
  XCTAssertFalse(app.buttons["阅读"].exists)
 }
}
""")

if args.epub_pagination:
    subprocess.run(['xcrun','simctl','terminate',args.device,'cc.novelia.ios.architecture-validation'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    data_root = Path(subprocess.check_output(['xcrun','simctl','get_app_container',args.device,'cc.novelia.ios.architecture-validation','data'], text=True).strip())
    support = data_root/'Library/Application Support'
    shutil.rmtree(support, ignore_errors=True)
    library_dir = support/'WenkuEPUB'
    library_dir.mkdir(parents=True)
    with zipfile.ZipFile(library_dir/'pagination.epub', 'w') as z:
     z.writestr('mimetype','application/epub+zip')
     z.writestr('META-INF/container.xml','<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
     z.writestr('book.opf', '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">pagination-regression</dc:identifier><dc:title>分页连续性</dc:title><dc:language>zh</dc:language><meta property="dcterms:modified">2026-10-19T00:00:00Z</meta></metadata><manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'+''.join(f'<item id="c{i}" href="c{i}.xhtml" media-type="application/xhtml+xml"/>' for i in range(3))+'</manifest><spine>'+''.join(f'<itemref idref="c{i}"/>' for i in range(3))+'</spine></package>')
     z.writestr('nav.xhtml','<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>目录</title></head><body><nav epub:type="toc"><ol>'+''.join(f'<li><a href="c{i}.xhtml">第{i+1}章</a></li>' for i in range(3))+'</ol></nav></body></html>')
     for chapter in range(3):
      pages=''.join(f'<section><p data-pagination-marker="{chapter*20+i+1}">PAGE_{chapter*20+i+1:03d}</p><p>这是连续性验证正文。每次翻页必须依次显示编号，不能跳过。</p></section>' for i in range(20))
      z.writestr(f'c{chapter}.xhtml','<html xmlns="http://www.w3.org/1999/xhtml"><head><title>分页</title><style>section { break-after: column; -webkit-column-break-after: always; page-break-after: always; }</style></head><body>'+pages+'</body></html>')
    (library_dir/'library.json').write_text(json.dumps([{'id':str(uuid.uuid4()).upper(),'title':'分页连续性','filename':'pagination.epub','addedAt':time.time()-978307200,'metadataLoaded':True,'fileFormat':'epub'}]))
    (r/'TapTests.swift').write_text(r"""import XCTest
    final class TapTests: XCTestCase {
     func testReadiumRotationKeepsVisibleParagraph() {
      continueAfterFailure = false
      XCUIDevice.shared.orientation = .portrait
      defer { XCUIDevice.shared.orientation = .portrait }
      let app = XCUIApplication(bundleIdentifier: "cc.novelia.ios.architecture-validation")
      app.launchArguments = ["-architectureValidation", "-architectureReadium", "-architecturePagination", "-reader.readiumPageCurl.v1", "NO"]
      app.launch(); defer { app.terminate() }
      let book = app.staticTexts["分页连续性"].firstMatch
      XCTAssertTrue(book.waitForExistence(timeout: 20)); book.tap()
      if app.buttons["library-detail-read"].waitForExistence(timeout: 2) { app.buttons["library-detail-read"].tap() }
      let probe = app.staticTexts["readium-validation-visible-paragraphs"]
      XCTAssertTrue(probe.waitForExistence(timeout: 30))
      func visible() -> [Int] {
       guard let data = probe.label.data(using: .utf8), let values = try? JSONSerialization.jsonObject(with: data) as? [Int] else { return [] }
       return values.sorted()
      }
      expectation(for: NSPredicate { _, _ in !visible().isEmpty }, evaluatedWith: app)
      waitForExpectations(timeout: 20)
      for _ in 0..<8 {
       let before = probe.label
       app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
       expectation(for: NSPredicate { _, _ in probe.label != before }, evaluatedWith: app)
       waitForExpectations(timeout: 15)
       if let first = visible().first, first > 1 { break }
      }
      guard let anchor = visible().first else { return XCTFail("Missing visible paragraph") }
      XCTAssertGreaterThan(anchor, 1)
      let marker = app.webViews.staticTexts[String(format: "PAGE_%03d", anchor)].firstMatch
      for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
       XCUIDevice.shared.orientation = orientation
       expectation(for: NSPredicate { _, _ in
        guard marker.exists else { return false }
        let intersection = marker.frame.intersection(app.frame)
        return visible().contains(anchor) && !intersection.isNull && intersection.width > 0 && intersection.height > 0
       }, evaluatedWith: app)
       waitForExpectations(timeout: 20)
       let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
       shot.name = "Readium旋转保留正文-\(orientation.rawValue)"; shot.lifetime = .keepAlways; add(shot)
      }
      app.terminate(); app.launch()
      XCTAssertTrue(book.waitForExistence(timeout: 20)); book.tap()
      if app.buttons["library-detail-read"].waitForExistence(timeout: 2) { app.buttons["library-detail-read"].tap() }
      expectation(for: NSPredicate { _, _ in
       guard marker.exists else { return false }
       let intersection = marker.frame.intersection(app.frame)
       return visible().contains(anchor) && !intersection.isNull && intersection.width > 0 && intersection.height > 0
      }, evaluatedWith: app)
      waitForExpectations(timeout: 30)
     }
     func testReadiumEPUBPageContinuity() {
      continueAfterFailure = false
      let app=XCUIApplication(bundleIdentifier:"cc.novelia.ios.architecture-validation")
      app.launchArguments=["-architectureValidation","-architectureReadium","-architecturePagination"]
      app.launch(); defer { app.terminate() }
      let book=app.staticTexts["分页连续性"].firstMatch
      XCTAssertTrue(book.waitForExistence(timeout:20)); book.tap()
      if app.buttons["library-detail-read"].waitForExistence(timeout: 2) { app.buttons["library-detail-read"].tap() }
      XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout:30))
      XCTAssertTrue(app.webViews.staticTexts["PAGE_001"].firstMatch.waitForExistence(timeout:30))
      sleep(3)
      let probe=app.staticTexts["readium-validation-visible-paragraphs"]
      XCTAssertTrue(probe.waitForExistence(timeout:20))
      func visible() -> [Int] {
       guard let data=probe.label.data(using:.utf8), let values=try? JSONSerialization.jsonObject(with:data) as? [Int] else { return [] }
       return values.sorted()
      }
      let ready=XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in !visible().isEmpty },object:nil)
      XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:20),.completed)
      var previous=visible()
      XCTAssertEqual(previous.first,1)
      for backwards in [false,true] {
       for turn in 0..<32 {
        if backwards ? previous.first==1 : previous.last==60 { break }
        let before=probe.label
        let right=app.coordinate(withNormalizedOffset:CGVector(dx:0.85,dy:0.5))
        let left=app.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:0.5))
        if turn % 2 == 0 { (backwards ? left : right).tap() }
        else { (backwards ? left : right).press(forDuration:0.05,thenDragTo:backwards ? right : left) }
        let changed=XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in probe.label != before && !visible().isEmpty },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[changed],timeout:15),.completed,"Page turn did not settle")
        let current=visible()
        print("CONTINUITY backwards=\(backwards) turn=\(turn) before=\(previous) after=\(current)")
        guard let first=current.first, let last=current.last, let oldFirst=previous.first, let oldLast=previous.last else { return }
        if backwards {
         XCTAssertGreaterThanOrEqual(last,oldFirst-1,"Skipped paragraphs going backward")
         XCTAssertLessThan(first,oldFirst)
        } else {
         XCTAssertLessThanOrEqual(first,oldLast+1,"Skipped paragraphs going forward")
         XCTAssertGreaterThan(last,oldLast)
        }
        previous=current
       }
       XCTAssertEqual(backwards ? previous.first : previous.last,backwards ? 1 : 60)
      }
     }
     // 章中途在不同高度（含上下页边距）滑动翻页：只能在本章内翻一页，不能被外层章节切换接管而跳章。
     func testReadiumMidChapterSwipesStayInChapter() {
      continueAfterFailure = true
      let app=XCUIApplication(bundleIdentifier:"cc.novelia.ios.architecture-validation")
      app.launchArguments=["-architectureValidation","-architectureReadium","-architecturePagination"]
      app.launch(); defer { app.terminate() }
      let book=app.staticTexts["分页连续性"].firstMatch
      XCTAssertTrue(book.waitForExistence(timeout:20)); book.tap()
      if app.buttons["library-detail-read"].waitForExistence(timeout: 2) { app.buttons["library-detail-read"].tap() }
      XCTAssertTrue(app.webViews.staticTexts["PAGE_001"].firstMatch.waitForExistence(timeout:30))
      sleep(3)
      let probe=app.staticTexts["readium-validation-visible-paragraphs"]
      XCTAssertTrue(probe.waitForExistence(timeout:20))
      func visible() -> [Int] {
       guard let data=probe.label.data(using:.utf8), let values=try? JSONSerialization.jsonObject(with:data) as? [Int] else { return [] }
       return values.sorted()
      }
      func settle(_ before: String) {
       let changed=XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in probe.label != before && !visible().isEmpty },object:nil)
       _ = XCTWaiter.wait(for:[changed],timeout:6)
       sleep(1)
      }
      // 每页显示 5 个编号、每章 20 个：点按 6 次到第二章第 3 页（31–35）。
      for _ in 0..<6 { let before=probe.label; app.coordinate(withNormalizedOffset:CGVector(dx:0.85,dy:0.5)).tap(); settle(before) }
      for dy in [0.5, 0.88, 0.94, 0.97, 0.06, 0.12] {
       for backwards in [true, false] {
        let before=probe.label
        let old=visible()
        let from=app.coordinate(withNormalizedOffset:CGVector(dx:backwards ? 0.2 : 0.8,dy:dy))
        let to=app.coordinate(withNormalizedOffset:CGVector(dx:backwards ? 0.8 : 0.2,dy:dy))
        from.press(forDuration:0.05,thenDragTo:to)
        settle(before)
        let now=visible()
        print("MARGIN_SWIPE dy=\(dy) backwards=\(backwards) before=\(old) after=\(now)")
        guard let oldFirst=old.first, let first=now.first else { continue }
        // 只检查起点在章中部的滑动；章首向前、章末向后本就应切章。
        if (backwards && (oldFirst-1)%20==0) || (!backwards && (oldFirst-1)%20>=15) { continue }
        // 起点在第二章中部，前后各一页都仍在第二章（编号 21–40）；跨章即为外层章节切换接管了滑动。
        XCTAssertEqual((first-1)/20, (oldFirst-1)/20, "Swipe at dy=\(dy) backwards=\(backwards) changed chapter: \(old) -> \(now)")
        XCTAssertLessThanOrEqual(abs(first-oldFirst), old.count, "Swipe at dy=\(dy) backwards=\(backwards) skipped pages: \(old) -> \(now)")
       }
      }
     }
    }
    """)
if args.epub_background_book:
    subprocess.run(['xcrun','simctl','terminate',args.device,'cc.novelia.ios.architecture-validation'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    data_root = Path(subprocess.check_output(['xcrun','simctl','get_app_container',args.device,'cc.novelia.ios.architecture-validation','data'], text=True).strip())
    sample = data_root/'Documents/prototype-sample.epub'
    sample.parent.mkdir(parents=True, exist_ok=True)
    previous_sample = sample.read_bytes() if sample.exists() else None
    shutil.copyfile(args.epub_background_book, sample)
    (r/'TapTests.swift').write_text(r'''import XCTest
final class TapTests: XCTestCase {
 func testBookBackground() {
  continueAfterFailure = false
  for readium in [false, true] {
   for rule in ["keepBackgroundImage", "ignoreNearWhite"] {
    let app = XCUIApplication(bundleIdentifier: "cc.novelia.ios.architecture-validation")
    app.launchArguments = ["-architectureValidation", "-resetArchitectureValidation", "-openEPUBPrototype", "-readerBookBackgroundFollow", rule]
    if readium { app.launchArguments.append("-architectureReadium") }
    app.launch()
    XCTAssertTrue(app.buttons["阅读菜单"].waitForExistence(timeout: 40))
    XCTAssertFalse(app.buttons["重新打开"].exists)
    sleep(6)
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
    sleep(4)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "背景-\(readium ? "Readium" : "原生")-\(rule)"; shot.lifetime = .keepAlways; add(shot)
    app.terminate()
   }
  }
 }
}
''')
print(f'UI test artifacts: {r}', flush=True)
with (r / 'test.log').open('w') as log:
 try:
  subprocess.run(['xcodebuild','-project',str(p),'-scheme','TapTests','-destination',f'platform=iOS Simulator,id={args.device}','-derivedDataPath',str(r/'DerivedData'),'-parallel-testing-enabled','NO','test'] + ([f'-only-testing:TapTests/TapTests/{method}' for method in ['testEdgeSpeechConsentAndCapabilityFallback', 'testNativeSpeechPanelSurvivesChromeAndShowsCapabilities', 'testSpeechNativeFollowTurnsPagesAndManualTurnPauses', 'testSpeechReadiumOnlineAvailable', 'testSpeechReadiumTXTAvailable', 'testSpeechScrollTXTFollowAndManualDrag', 'testSpeechScrollOnlineFollowAndManualDrag']] if args.speech_regressions else ([f'-only-testing:{method}' for method in args.only_testing] if args.only_testing else [])),stdout=log,stderr=subprocess.STDOUT,check=True)
 finally:
  if sample is not None:
   subprocess.run(['xcrun','simctl','terminate',args.device,'cc.novelia.ios.architecture-validation'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
   if previous_sample is None:
    sample.unlink(missing_ok=True)
   else:
    sample.write_bytes(previous_sample)
if args.library_delete:
    data_root = Path(subprocess.check_output(['xcrun','simctl','get_app_container',args.device,
                                            'cc.novelia.ios.architecture-validation','data'], text=True).strip())
    directory = data_root/'Library/Application Support/WenkuEPUB'
    remaining = json.loads((directory/'library.json').read_text())
    if len(remaining) != 1 or remaining[0]['title'] != '验收样本乙':
        raise SystemExit('Deletion left a hidden local duplicate; UI alone can hide it behind a cloud record')
    if (directory/'sample-a.epub').exists() or (directory/'duplicate-a.epub').exists():
        raise SystemExit('Deletion left a selected local file')
    covers = sorted(p.name for p in directory.glob('cover-*'))
    if covers != [remaining[0]['coverFilename']]:
        raise SystemExit(f'Deletion left or removed the wrong cover files: {covers}')
if args.library_archive:
    data_root = Path(subprocess.check_output(['xcrun','simctl','get_app_container',args.device,
                                            'cc.novelia.ios.architecture-validation','data'], text=True).strip())
    share_dir = data_root/'tmp/NoveliaShare'
    zips = sorted(share_dir.glob('*.zip')) if share_dir.exists() else []
    if not zips:
        raise SystemExit(f'No shared archive produced under {share_dir}')
    for archive_path in zips:
        with zipfile.ZipFile(archive_path) as archive:
            names = archive.namelist()
            assert names, f'Empty archive: {archive_path}'
            assert all(not name.startswith('/') and '..' not in name.split('/') for name in names), f'Unsafe entry in {archive_path}: {names}'
            assert all(archive.getinfo(name).file_size > 0 for name in names), f'Empty entry in {archive_path}: {names}'
            print(f'archive {archive_path.name}: ' + ', '.join(names), flush=True)
if args.native_annotation:
    data_root = Path(subprocess.check_output(['xcrun','simctl','get_app_container',args.device,
                                            'cc.novelia.ios.architecture-validation','data'], text=True).strip())
    path = data_root/'Library/Application Support/Annotations/annotations.json'
    if not path.exists():
        raise SystemExit(f'Native highlight did not write {path}')
    records = json.loads(path.read_text())
    live = [item for item in records.values() if not item.get('deleted')]
    if not live:
        raise SystemExit('Native highlight left no live annotation')
    if not all(item.get('quote') and item.get('bookKey') for item in live):
        raise SystemExit('Native annotation is missing its text anchor')
    print(f'annotations: {len(live)}', flush=True)
if args.performance:
    metrics = subprocess.run(['xcrun','xcresulttool','get','test-results','metrics','--path',
                              str(next((r/'DerivedData/Logs/Test').glob('*.xcresult'))), '--compact'],
                             capture_output=True, text=True)
    root = Path(__file__).resolve().parents[1]
    digest = hashlib.sha256()
    for source in sorted([* (root/'Sources').rglob('*.swift'), * (root/'iOSApp').rglob('*.swift')]):
        digest.update(str(source.relative_to(root)).encode()); digest.update(source.read_bytes())
    info = plistlib.loads((Path(args.app)/'Info.plist').read_bytes())
    report = {'scope':'simulator_debug_ui_baseline', 'library_count':args.library_count,
              'iterations':args.iterations, 'source_sha256':digest.hexdigest(),
              'version':info.get('CFBundleShortVersionString'), 'build':info.get('CFBundleVersion'),
              'app_executable_sha256':hashlib.sha256((Path(args.app)/info['CFBundleExecutable']).read_bytes()).hexdigest(),
              'artifacts':str(r), 'device_id':args.device,
              'xcode_version':subprocess.check_output(['xcodebuild','-version'],text=True).strip(),
              'sdk':info.get('DTSDKName'),
              'limitations':['synthetic data and replacement backend','Debug build','not physical device or battery qualification',
                             'large TXT metric includes app launch and UI automation; no pass/fail performance thresholds']}
    if metrics.returncode == 0:
        report['metrics'] = json.loads(metrics.stdout)
    else:
        report['metrics_export_error'] = metrics.stderr[:1000]
    if args.result_json:
        args.result_json.parent.mkdir(parents=True, exist_ok=True)
        args.result_json.write_text(json.dumps(report, ensure_ascii=False, indent=2))
    print(json.dumps(report, ensure_ascii=False, indent=2))
else:
    print('Actual App replacement-service UI flows passed')
