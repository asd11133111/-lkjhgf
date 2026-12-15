//
//  RespringHelper.swift
//  UnlockedIPCC
//
//  Respring 辅助类，对应原 App 中的 RespringHelper。
//  原 App 采用 "NeoSpring" 方案：在 WKWebView 里运行一段经过混淆的 JS，
//  通过创建大量重型 DOM 元素 + crypto + navigator.share 制造内存压力，
//  触发 SpringBoard 崩溃重启，从而在无需特权的情况下完成 respring。
//

import Foundation
import UIKit

enum RespringHelper {

    /// NeoSpring 使用的 HTML/JS 载荷。
    /// 这段 JS 通过沙盒 iframe 制造巨量内存压力使 SpringBoard 重启。
    /// 来源见原项目致谢：@neonmodder123 & @skadz108 (neospring)。
    static let neospringHTML: String = """
    <!DOCTYPE html>
    <html>
    <body>
    <iframe id="frame" srcdoc="" sandbox="allow-forms allow-modals allow-orientation-lock allow-pointer-lock allow-popups allow-presentation allow-scripts"></iframe>
    <script>
    const frame = document.getElementById('frame');
    const payload = `
      const container = document.createElement('div');
      container.style.cssText = 'perspective: 1px; perspective-origin: 9999999% 9999999%;';
      document.body.appendChild(container);
      for (let i = 0; i < 500; i++) {
        const d = document.createElement('div');
        const x = new Uint8Array(1024 * 1024 * 10);
        crypto.getRandomValues(x);
        d.style.cssText = 'position: absolute; width: 100vw; height: 100vh; ' +
          'backdrop-filter: blur(100px); -webkit-backdrop-filter: blur(100px); ' +
          'transform: translate3d(100000px, 100000px, ' + i + 'px) rotateY(90deg);';
        container.appendChild(d);
      }
      setInterval(() => {
        navigator.share({ title: 'R', text: 'R'.repeat(100000) }).catch(() => {});
      }, 0);
    `;
    frame.srcdoc = payload;
    </script>
    <!-- big credit to @neonmodder123 & @skadz108 (neospring) -->
    </body>
    </html>
    """

    /// 触发 NeoSpring respring
    static func triggerNeoSpring() {
        DispatchQueue.main.async {
            let webView = NeospringWebView(frame: UIScreen.main.bounds)
            webView.loadHTMLString(neospringHTML, baseURL: nil)
            guard let window = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene })
                    .flatMap({ $0.windows })
                    .first(where: { $0.isKeyWindow }) else { return }
            window.addSubview(webView)
            // 保持引用一小段时间，让 JS 执行
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                webView.removeFromSuperview()
            }
        }
    }

    /// 打开系统壁纸设置（原 App 中 openWallpaperSettings）
    static func openWallpaperSettings() {
        guard let url = URL(string: "App-prefs:root=WALLPAPER") else { return }
        DispatchQueue.main.async {
            UIApplication.shared.open(url, options: [:]) { _ in }
        }
    }
}
