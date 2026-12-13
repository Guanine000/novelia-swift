#!/usr/bin/env python3
"""用模拟认证存储测试实际的统一登录编排流程。"""
from pathlib import Path
import subprocess
import tempfile
s = Path('iOSApp/Features/Account/AccountAuth.swift').read_text()
def method(part, signature):
    start = part.index(signature)
    brace = part.index('{', start)
    depth = 1
    end = brace + 1
    while depth:
        depth += (part[end] == '{') - (part[end] == '}')
        end += 1
    return part[start:end] + "\n"
a = s.split('final class AccountAuthStore',1)[1].split('final class ForumAuthStore',1)[0]
f = s.split('final class ForumAuthStore',1)[1].split('enum NoveliaForumSessionTokenVault',1)[0]
gate = Path('Sources/NoveliaIOSCore/Support/SerialAsyncGate.swift').read_text()
services = Path('Sources/NoveliaIOSCore/Domain/APIServices.swift').read_text()
identity = services[services.index('struct AccountSessionIdentity:'):services.index('extension AccountSessionProviding')]
code = gate + identity + '''import Foundation
@MainActor final class StubCookieStore {
 var clears = 0
 func clear() async { clears += 1 }
}
@MainActor final class AccountAuthStore {
 var isRefreshing = false; var errorMessage: String?
 var sessionGeneration = 0
 var sessionIdentity: AccountSessionIdentity?
 var username: String? {
  get { sessionIdentity?.account }
  set { if newValue != username { sessionIdentity = newValue.map(AccountSessionIdentity.init(account:)) } }
 }
 func matchesSession(_ identity: AccountSessionIdentity) -> Bool { sessionIdentity == identity }
 weak var forumAuth: ForumAuthStore?
 let cookieStore = StubCookieStore()
 let refreshQueue = SerialAsyncGate()
 var nextUser = "alice"; var succeeds = true; var refreshes = 0; var clears = 0
 var websiteMode = false
 func refreshSession(usingWebsiteCookies: Bool = false) async -> Bool { websiteMode = usingWebsiteCookies; refreshes += 1; if succeeds { username = nextUser }; return succeeds }
 func clearSession() { sessionGeneration += 1; clears += 1; username = nil }
''' + method(a,'func establishUnifiedSession(usingWebsiteCookies:') + method(a,'private func completeForumSession(') + method(a,'func logout()') + '''
}
@MainActor final class ForumAuthStore {
 var isRefreshing = false; var username: String?; var errorMessage: String?
 weak var accountAuth: AccountAuthStore?
 let cookieStore = StubCookieStore()
 let refreshQueue = SerialAsyncGate()
 var nextUser = "alice"; var succeeds = true; var refreshes = 0; var clears = 0
 var onRefresh: (() -> Void)?
 func refreshSession() async -> Bool { refreshes += 1; onRefresh?(); if succeeds && nextUser == accountAuth?.username { username = nextUser; return true }; return false }
 func clearSession() { clears += 1; username = nil }
''' + method(f,'func establishUnifiedSession(usingWebsiteCookies:') + method(f,'func logout()') + '''
}
@main struct Tests {
 @MainActor static func main() async {
  let account = AccountAuthStore(), forum = ForumAuthStore()
  account.forumAuth = forum; forum.accountAuth = account
  var result = await account.establishUnifiedSession()
  assert(result && account.username == "alice" && forum.username == "alice")
  forum.logout(); assert(account.username == nil && forum.username == nil)
  result = await forum.establishUnifiedSession(usingWebsiteCookies: true)
  assert(result && account.username == forum.username && account.websiteMode)
  account.logout(); assert(account.username == nil && forum.username == nil)
  account.succeeds = false; let count = forum.refreshes
  result = await account.establishUnifiedSession(); assert(!result && forum.refreshes == count)
  account.succeeds = true; forum.username = "old-account"; let clears = forum.clears
  result = await account.establishUnifiedSession(); assert(result && forum.clears == clears + 1)
  forum.nextUser = "other-account"
  result = await account.establishUnifiedSession(); assert(!result && account.errorMessage != nil)
  // 论坛返回前退出并以同一用户名重新登录，旧登录流程不能向新会话报告成功。
  forum.nextUser = "alice"
  forum.onRefresh = {
   account.logout()
   account.username = "alice"
   account.errorMessage = "new session"
   forum.username = "alice"
   forum.errorMessage = "new forum session"
  }
  result = await account.establishUnifiedSession()
  precondition(!result, "Stale unified login accepted a new session")
  precondition(account.errorMessage == "new session", "Old login replaced the current error")
  result = await forum.establishUnifiedSession()
  precondition(!result && forum.errorMessage == "new forum session", "Stale forum entry replaced the current error")
  print("Unified login passed: either entry establishes both sessions, unified logout, primary failure, stale-account clearing and mismatched identity rejection")
 }
}
'''
with tempfile.TemporaryDirectory(prefix='novelia-unified-login-') as directory:
    root = Path(directory)
    (root/'Test.swift').write_text(code)
    subprocess.run(['xcrun','swiftc','-parse-as-library','-module-cache-path',str(root/'cache'),str(root/'Test.swift'),'-o',str(root/'test')],check=True)
    subprocess.run([str(root/'test')],check=True)
