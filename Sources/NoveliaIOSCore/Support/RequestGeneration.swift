// SPDX-License-Identifier: GPL-3.0-only

/// 每组只接收最新结果的请求由所属 Store 独立持有，在同一隔离域内操作。
/// 只判断代次，账号、查询条件、取消和加载状态仍由业务决定。
struct RequestGeneration {
    // 按对象身份比较，避免不同请求组的第一个请求被误认为同一代。
    final class Token: Sendable {
        fileprivate init() {}
    }

    private var current: Token?

    mutating func begin() -> Token {
        let token = Token()
        current = token
        return token
    }

    /// 没有后续请求接管时，调用方还需主动复位加载状态。
    mutating func invalidate() {
        current = nil
    }

    func isCurrent(_ token: Token) -> Bool {
        current === token
    }
}
