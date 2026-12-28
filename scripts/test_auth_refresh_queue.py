#!/usr/bin/env python3
"""用模拟认证服务器测试生产代码中小说／论坛会话续期的协调逻辑；不访问网络或 Keychain。"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'iOSApp/Features/Account/AccountAuth.swift').read_text()
gate = (root / 'Sources/NoveliaIOSCore/Support/SerialAsyncGate.swift').read_text()


def method(part, signature):
    start = part.index(signature)
    brace = part.index('{', start)
    depth, end = 1, brace + 1
    while depth:
        depth += (part[end] == '{') - (part[end] == '}')
        end += 1
    return part[start:end] + '\n'


# 编译两个完整的生产 Store，保留初始化、会话身份、登录及退出逻辑。只替换凭据与网络边界。
core = root / 'Sources/NoveliaIOSCore'
services = (core / 'Domain/APIServices.swift').read_text()
contract = services[services.index('@MainActor\nprotocol AccountSessionProviding'):services.index('public struct APIServiceCollection')]
claims = method((core / 'Infrastructure/API/NoveliaAPISessionAndDTOs.swift').read_text(), 'public static func claims(')
stores = source[:source.index('@MainActor\nstruct AuthSessionRefresher')]
error = source[source.index('private enum AccountAuthError'):]
signals = (root / 'Tests/NoveliaIOSCoreTests/Fixtures/ControlledRequest.swift').read_text()
account_claims = method((core / 'Domain/Novel.swift').read_text(), 'public struct NoveliaAccountClaims:')
code = (gate + signals + account_claims + (core / 'Domain/SessionTokenStore.swift').read_text()
        + (core / 'Infrastructure/API/APIConfiguration.swift').read_text() + contract
        + 'enum NoveliaSessionRenewal {\n' + claims + '}\n' + stores + error) + r'''
struct ShareableLogger {
 init(category: String) {}
 func notice(_ message: String) {}
 func error(_ message: String) {}
}
enum AppDiagnosticMessage {
 static func authSessionRefreshed(scope: String, outcome: String, status: Int? = nil, domain: String? = nil, code: Int? = nil) -> String { "" }
 static func authSessionCleared(scope: String, reason: String) -> String { "" }
}
typealias NovelKeychainTokenStore = MemoryTokens
typealias ForumKeychainTokenStore = MemoryTokens
// 仅由主执行域的测试 Store 访问，令牌只保留在内存。
final class MemoryTokens: SessionTokenStore, @unchecked Sendable {
 func read() -> String? { token }
 var token: String?; var clears = 0
 func save(_ value: String) throws { token = value }
 func clear() { clears += 1; token = nil }
}
func jwt(_ subject: String, revision: Int = 0) -> String {
 let payload = try! JSONSerialization.data(withJSONObject: ["sub": subject, "exp": 4_000_000_000, "revision": revision, "role": revision > 2 ? "trusted" : "member", "crat": 1700000000])
 let encoded = payload.base64EncodedString().replacingOccurrences(of: "+", with: "-")
  .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
 return "e30.\(encoded).sig"
}
/// 刷新 Cookie 每次使用后轮换；带着已被轮换的旧 Cookie 续期会被拒绝（401）。
@MainActor final class FakeAuthServer {
 var cookie = 0; var active = 0; var maxActive = 0; var requests: [String] = []; var subject = "alice"; var rejectNext = false
 var pending: ControlledRequest?
 func refresh(app: String) async throws -> String {
  let used = cookie
  requests.append(app); active += 1; maxActive = max(maxActive, active)
  defer { active -= 1 }
  if let request = pending { pending = nil; try await request.hold() }
  else { await Task.yield() }
  if rejectNext { rejectNext = false; throw AccountAuthError.refreshRejected(401) }
  guard used == cookie else { throw AccountAuthError.refreshRejected(401) }
  cookie += 1
  return jwt(subject, revision: cookie)
 }
}
@MainActor protocol AuthRefreshCookieStore {
 var server: FakeAuthServer { get }
 func clear() async
}
@MainActor final class AuthRefreshCookieKeychainStore: AuthRefreshCookieStore {
 let server = FakeAuthServer()
 init(authentication: AuthenticationConfiguration) {}
 func clear() async {}
}
@MainActor struct AuthSessionRefresher {
 let configuration: APIConfiguration
 let session: URLSession
 let app: String
 let origin: URL
 let cookieStore: any AuthRefreshCookieStore
 func fetchToken(usingWebsiteCookies: Bool = false) async throws -> String {
  try await cookieStore.server.refresh(app: app)
 }
 func login(username: String, password: String) async throws -> String? { jwt(username) }
}
@main struct Checks {
 @MainActor static func main() async throws {
  let cookies = AuthRefreshCookieKeychainStore(authentication: APIConfiguration.production.authentication)
  let server = cookies.server, queue = SerialAsyncGate()
  let tokens = MemoryTokens()
  let account = AccountAuthStore(tokenStore: tokens, refreshQueue: queue, cookieStore: cookies)
  let forum = ForumAuthStore(refreshQueue: queue, cookieStore: cookies)
  forum.accountAuth = account
  account.forumAuth = forum
  precondition(account.sessionIdentity == nil && forum.sessionIdentity == nil)

  // 小说与论坛同时续期：逐个执行，后者使用前者轮换后的 Cookie，两者都成功。
  async let novel = account.refreshSession()
  async let board = forum.refreshSession()
  let (n, f) = await (novel, board)
  precondition(n && f, "both sessions renew")
  precondition(server.maxActive == 1, "refreshes sharing one cookie never overlap")
  precondition(account.username == "alice" && forum.username == "alice" && tokens.clears == 0)

  precondition(account.novelClaims?.role == "member")
  guard let original = account.sessionIdentity, let boardID = forum.sessionIdentity else { fatalError() }
  precondition(account.matchesSession(original) && forum.matchesSession(boardID))
  precondition(!account.matchesSession(boardID) && !forum.matchesSession(original))
  let restored = AccountAuthStore(tokenStore: tokens, refreshQueue: queue, cookieStore: cookies)
  precondition(restored.novelClaims == account.novelClaims)
  precondition(restored.username == "alice" && restored.sessionIdentity != original)

  // 同一会话重复调用：等待进行中的续期，只发一次请求。
  let before = server.requests.count
  let oldToken = tokens.read()
  let renewal = ControlledRequest()
  server.pending = renewal
  async let first = account.refreshSession()
  try await renewal.waitForRequest()
  // 当前主执行域直接进入第二次调用，等它挂起后才允许放行第一笔。
  Task { @MainActor in renewal.release() }
  let b = await account.refreshSession()
  let a = await first
  precondition(a && b && server.requests.count == before + 1, "a caller during renewal waits for the same result")
  precondition(!account.isRefreshing && account.matchesSession(original) && tokens.read() != oldToken)
  precondition(account.novelClaims?.role == "trusted")
  let boardRenewed = await forum.refreshSession()
  precondition(boardRenewed && forum.matchesSession(boardID))
  // 相同用户名也不能绕过凭据所属账号检查。
  try tokens.save(jwt("bob"))
  precondition(!account.matchesSession(original))
  try tokens.save(jwt("alice"))

  // 排队期间退出登录：旧续期放弃，不写入令牌；之后的新调用重新续期。
  let pause = ControlledRequest()
  server.pending = pause
  let blocker = Task { await forum.refreshSession() }
  try await pause.waitForRequest()
  Task { @MainActor in
   precondition(account.isRefreshing)
   account.clearSession()
   precondition(!account.matchesSession(original))
   pause.release()
  }
  let queuedResult = await account.refreshSession()
  precondition(!queuedResult && account.username == nil, "logout discards a queued renewal")
  _ = await blocker.value
  let renewed = await account.refreshSession()
  precondition(renewed && account.username == "alice", "a call after logout starts a new renewal")

  precondition(!account.matchesSession(original) && account.sessionIdentity != nil)
  let reentered = account.sessionIdentity
  server.subject = "bob"
  let switched = await account.refreshSession()
  precondition(switched && account.username == "bob" && account.sessionIdentity != reentered)
  precondition(account.novelClaims?.username == "bob")
  let bob = account.sessionIdentity

  // 认证服务拒绝（401）时清除会话。
  server.rejectNext = true
  let rejected = await account.refreshSession()
  precondition(!rejected && account.username == nil && account.errorMessage != nil, "401 clears the session")
  precondition(account.sessionIdentity == nil && account.novelClaims == nil)
  let retry = await account.refreshSession()
  precondition(retry && account.username == "bob" && account.sessionIdentity != bob)
  forum.logout()
  precondition(account.sessionIdentity == nil && forum.sessionIdentity == nil)
  server.subject = "alice"
  let loggedIn = await account.login(username: "alice", password: "fixture")
  precondition(loggedIn && account.username == "alice" && forum.username == "alice")
  precondition(!account.matchesSession(original) && !forum.matchesSession(boardID))
  let active = account.sessionIdentity
  server.rejectNext = true
  let forumRejected = await forum.refreshSession()
  precondition(!forumRejected && forum.sessionIdentity == nil && account.sessionIdentity == active)
  account.logout()
  precondition(account.sessionIdentity == nil && forum.sessionIdentity == nil)
  // 排队之外，已经发出的续期响应也不能恢复退出前的会话。
  let inFlight = ControlledRequest()
  server.pending = inFlight
  let delayed = Task { await account.refreshSession() }
  try await inFlight.waitForRequest()
  account.logout()
  inFlight.release()
  let accepted = await delayed.value
  precondition(!accepted && tokens.read() == nil && account.sessionIdentity == nil && account.novelClaims == nil)
  print("Auth refresh queue passed: identity across rotation, re-login, account switch and delayed response; novel/forum renewals serialize on the rotating cookie, concurrent callers share one renewal, logout discards queued renewal, 401 clears the session")
 }
}
'''

with tempfile.TemporaryDirectory(prefix='novelia-auth-refresh-') as directory:
    folder = Path(directory)
    (folder / 'Checks.swift').write_text(code)
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-module-cache-path', str(folder / 'cache'),
                    str(folder / 'Checks.swift'), '-o', str(folder / 'checks')], check=True)
    subprocess.run([str(folder / 'checks')], check=True)
