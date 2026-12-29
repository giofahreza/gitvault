// Capture helpers shared by the popup and service worker. The function passed
// to chrome.scripting.executeScript must be self-contained because Chrome
// serializes it into the target page without this file's surrounding scope.
(function registerGitVaultCapture(global) {
  function readPageCapture(captureKind) {
    function normalizeText(value) {
      return String(value || '')
        .replace(/\r\n?/g, '\n')
        .replace(/[ \t]+\n/g, '\n')
        .replace(/\n{3,}/g, '\n\n')
        .trim();
    }

    function safeHttpUrl(value) {
      try {
        const url = new URL(String(value || ''), window.location.href);
        if (url.protocol !== 'http:' && url.protocol !== 'https:') return null;
        return url.href.replace(/\(/g, '%28').replace(/\)/g, '%29');
      } catch (_) {
        return null;
      }
    }

    function escapeMarkdownLabel(value) {
      return normalizeText(value).replace(/[\[\]]/g, ' ');
    }

    function webpageContent() {
      // Prefer the page's semantic main content, then fall back to the body.
      // Work on a clone so capture never changes the open page. Removing form
      // controls also avoids collecting typed values from a logged-in page.
      const root = document.querySelector?.('article, main, [role="main"]') ||
        document.body;
      const copy = root?.cloneNode?.(true);
      if (!copy) return '';

      const excluded = copy.querySelectorAll?.(
        'script, style, noscript, template, iframe, object, embed, ' +
        'form, input, textarea, select, option, button, [contenteditable="true"]',
      ) || [];
      for (const element of excluded) element.remove?.();

      const text = normalizeText(copy.innerText || copy.textContent || '');
      const links = [];
      const seen = new Set();
      const anchors = copy.querySelectorAll?.('a[href]') || [];
      for (const anchor of anchors) {
        if (links.length >= 50) break;
        const href = safeHttpUrl(anchor.href || anchor.getAttribute?.('href'));
        const label = escapeMarkdownLabel(anchor.innerText || anchor.textContent);
        if (!href || !label || seen.has(href)) continue;
        seen.add(href);
        links.push(`- [${label}](${href})`);
      }

      const descriptionElement = document.querySelector?.(
        'meta[name="description"], meta[property="og:description"]',
      );
      const description = normalizeText(
        descriptionElement?.getAttribute?.('content'),
      );
      return [
        ifNonEmpty(description, 'Description: '),
        text,
        links.length ? `Links:\n${links.join('\n')}` : '',
      ].filter(Boolean).join('\n\n');
    }

    function ifNonEmpty(value, prefix) {
      return value ? `${prefix}${value}` : '';
    }

    const selected = normalizeText(window.getSelection?.()?.toString());
    const content = captureKind === 'selection' ? selected : webpageContent();
    return {
      title: document.title || 'Saved from Chrome',
      sourceUrl: window.location.href,
      content: content.slice(0, 250000),
    };
  }

  global.GitVaultCapture = { readPageCapture };
})(globalThis);
