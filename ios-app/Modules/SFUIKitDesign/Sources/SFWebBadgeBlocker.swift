import Foundation
import WebKit

/// Blocks Netlify edge-injected "Powered by Netlify" HUD badges across all WKWebViews:
/// 1. Native WKContentRuleList blocks `/.netlify/scripts/hud` at network level (zero flash).
/// 2. WKUserScript removes `iframe[title="Powered by Netlify"]` / `srcdoc` (`#nl-badge`) as immediate fallback.
public enum SFWebBadgeBlocker {
    private static let ruleListIdentifier = "sf.netlify.hud.blocker.v1"

    /// Blocks Netlify HUD script requests before download/execution.
    public static let contentRuleJSON = """
    [
      {
        "trigger": {
          "url-filter": ".*/\\\\.netlify/scripts/hud.*"
        },
        "action": {
          "type": "block"
        }
      }
    ]
    """

    public static let hideNetlifyScriptSource: String = """
    (function() {
      if (window.__sfNetlifyBlockerInstalled) return;
      window.__sfNetlifyBlockerInstalled = true;
      if (/(^|\\.)netlify\\.com$/i.test(location.hostname)) return;

      var styleId = '__sf-hide-netlify-style';
      function ensureStyle() {
        if (document.getElementById(styleId)) return;
        var root = document.head || document.documentElement;
        if (!root) return;
        var css = document.createElement('style');
        css.id = styleId;
        css.textContent = [
          'iframe[title="Powered by Netlify"]',
          'iframe[title="Netlify"]',
          'iframe[title*="netlify" i]',
          'iframe[src*="netlify" i]',
          'iframe[srcdoc*="nl-badge"]',
          'iframe[srcdoc*="netlify" i]',
          'a[href*="netlify.com"]',
          '.netlify-badge',
          '[class*="netlify-badge" i]',
          '#netlify-identity-widget'
        ].join(', ') + ' { display: none !important; visibility: hidden !important; pointer-events: none !important; width: 0 !important; height: 0 !important; }';
        root.appendChild(css);
      }

      function isNetlifyIframe(el) {
        if (!el || el.tagName !== 'IFRAME') return false;
        var title = (el.getAttribute('title') || '').toLowerCase();
        var src = (el.getAttribute('src') || '').toLowerCase();
        var srcdoc = (el.getAttribute('srcdoc') || '').toLowerCase();
        return title === 'powered by netlify' ||
               title === 'netlify' ||
               title.indexOf('netlify') !== -1 ||
               src.indexOf('netlify') !== -1 ||
               srcdoc.indexOf('nl-badge') !== -1 ||
               srcdoc.indexOf('powered by netlify') !== -1;
      }

      function purge() {
        ensureStyle();
        document.querySelectorAll('script[src*="/.netlify/scripts/hud"]').forEach(function(s) {
          s.remove();
        });
        document.querySelectorAll(
          'a[href*="netlify.com"], .netlify-badge, [class*="netlify-badge" i], #netlify-identity-widget'
        ).forEach(function(el) {
          el.remove();
        });
        document.querySelectorAll('iframe').forEach(function(f) {
          if (isNetlifyIframe(f)) {
            f.remove();
          }
        });
      }

      purge();
      setTimeout(purge, 300);
      setTimeout(purge, 1000);

      if (document.documentElement) {
        var obs = new MutationObserver(purge);
        obs.observe(document.documentElement, { childList: true, subtree: true });
      }
    })();
    """

    /// Installs both the immediate DOM fallback script (idempotently) and the native network-level content rule list.
    @MainActor
    public static func install(on controller: WKUserContentController) {
        if !controller.userScripts.contains(where: { $0.source == hideNetlifyScriptSource }) {
            let script = WKUserScript(
                source: hideNetlifyScriptSource,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: false
            )
            controller.addUserScript(script)
        }

        WKContentRuleListStore.default()?.compileContentRuleList(
            forIdentifier: ruleListIdentifier,
            encodedContentRuleList: contentRuleJSON
        ) { [weak controller] ruleList, _ in
            guard let ruleList else { return }
            Task { @MainActor [weak controller] in
                guard let controller else { return }
                controller.add(ruleList)
            }
        }
    }
}
