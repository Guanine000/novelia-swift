// SPDX-License-Identifier: GPL-3.0-only
// 在仓库根目录运行 swift -swift-version 6 scripts/test_readium_mouse_selection.swift。
// 用 macOS WebKit 的真实排版计算光标坐标，覆盖已横向滚动的章节及右键改选单词的情况。
import AppKit
import WebKit

@MainActor
final class Check: NSObject, WKNavigationDelegate {
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
    func run() {
        view.navigationDelegate = self
        view.loadHTMLString("""
        <!doctype html><meta charset="UTF-8"><style>body {margin:0; width:2400px; font:24px monospace}
        main {position:absolute; left:830px; top:45px; width:680px} p {margin:0 0 30px}</style>
        <main><p>第一章山谷的微风</p><p>清晨的雾还没有散</p><p>溪水流向远方</p></main>
        """, baseURL:nil)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                let file = try String(contentsOfFile:"iOSApp/Features/Reader/EPUBReader/ReadiumNavigatorDelegateSupport.swift", encoding:.utf8)
                let parts = file.components(separatedBy:"private static let selectText = \"\"\"")
                guard parts.count == 2 else { fatalError("找不到 Readium 拖选脚本") }
                let js = parts[1].components(separatedBy:"\"\"\"")[0]
                let setup = """
                window.scrollTo(800,0);
                const at=(p,i)=>{
                    const r=document.createRange();
                    r.setStart(document.querySelectorAll('p')[p].firstChild,i);
                    r.collapse(true);
                    const b=r.getBoundingClientRect();
                    return [b.left/innerWidth,(b.top+b.height*0.5)/innerHeight];
                };
                const [ax,ay]=at(fromRow,fromChar),[bx,by]=at(toRow,toChar);
                """
                let check = """
                // 模拟原生菜单在两次事件间只选中一个字。选区外右键应保留该字。
                if (context !== 0) {
                    const [x,y] = context === 1 ? at(1,2) : at(2,3);
                    document.dispatchEvent(new PointerEvent('pointerdown', {
                        button:2, clientX:x*innerWidth, clientY:y*innerHeight
                    }));
                    const node = document.querySelectorAll('p')[context === 1 ? 1 : 2].firstChild;
                    getSelection().setBaseAndExtent(node,2,node,3);
                    document.dispatchEvent(new MouseEvent('contextmenu', {button:2}));
                }
                return getSelection().toString().replace(/\\s/g,'');
                """
                let cases = [
                    (0,1,0,6,0,"一章山谷的"), (0,6,0,1,0,"一章山谷的"),
                    (0,3,1,4,0,"山谷的微风清晨的雾"), (2,2,0,5,0,"的微风清晨的雾还没有散溪水"),
                    (0,2,0,2,0,""), (0,3,1,4,1,"山谷的微风清晨的雾"),
                    (0,3,1,4,2,"流"), (2,2,0,5,1,"的微风清晨的雾还没有散溪水")
                ]
                for (ar,ac,br,bc,context,expected) in cases {
                    let value: String = try await withCheckedThrowingContinuation { continuation in
                        view.callAsyncJavaScript(setup + js + check, arguments: [
                            "fromRow": ar, "fromChar": ac, "toRow": br, "toChar": bc, "context": context
                        ], in: nil, in: .defaultClient) { result in
                            continuation.resume(with: result.map { $0 as? String ?? "bad" })
                        }
                    }
                    print("expected [\(expected)], actual [\(value)]")
                    guard value == expected else { exit(1) }
                }
                print("PASS")
                exit(0)
            } catch { print(error); exit(1) }
        }
    }
}
let application = NSApplication.shared
let test = Check()
test.run()
DispatchQueue.main.asyncAfter(deadline:.now()+15) { print("timeout"); exit(2) }
application.run()
