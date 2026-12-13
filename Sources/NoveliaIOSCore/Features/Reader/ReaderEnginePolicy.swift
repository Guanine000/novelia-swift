/// 只计算阅读方式，不持有阅读器、存储或网络依赖。系统限制不能反写用户的分页偏好。
struct ReaderEnginePolicy {
    enum Content { case epub, txt, online }
    enum Engine: String { case native, readium, scroll }

    static var current: Self {
        #if NOVELIA_READIUM_ONLY
        return Self(nativeLinked: false, supportsNativeUI: false)
        #else
        if #available(iOS 17, *) {
            return Self(nativeLinked: true, supportsNativeUI: true)
        }
        return Self(nativeLinked: true, supportsNativeUI: false)
        #endif
    }

    let nativeLinked: Bool
    let supportsNativeUI: Bool
    var showsEnginePicker: Bool { nativeLinked && supportsNativeUI }

    func engine(for content: Content, paged: Bool, prefersReadium: Bool) -> Engine {
        // EPUB 固定分页，文字书的滚动模式不受分页引擎偏好影响。
        if content != .epub && !paged { return .scroll }
        return showsEnginePicker && !prefersReadium ? .native : .readium
    }

    /// 设置和日志描述分页配置，不能推断用户当前正在阅读哪一本书。
    func paginationDiagnostic(prefersReadium: Bool) -> String {
        if !nativeLinked { return "readium (legacy)" }
        if !supportsNativeUI { return "readium (iOS < 17)" }
        return engine(for: .epub, paged: true, prefersReadium: prefersReadium).rawValue
    }
}
