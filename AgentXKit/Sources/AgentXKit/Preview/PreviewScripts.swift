/// What AgentX runs inside a previewed page.
enum PreviewScripts {
    /// Passes the page's console on. It's the page's own world, so a page could fake or flood it: only shown, and only so much.
    static let console = """
    (() => {
      const port = webkit.messageHandlers.agentxConsole;
      let count = 0;
      const show = (v) => {
        if (typeof v === 'string') return v;
        if (v instanceof Error) return v.stack && !v.stack.includes(v.message) ? `${v.name}: ${v.message}\\n${v.stack}` : (v.stack || String(v));
        if (v instanceof Element) return v.outerHTML.slice(0, 200);
        try { return JSON.stringify(v) ?? String(v); } catch { return String(v); }
      };
      const send = (level, values) => {
        if (++count > 1000) return;
        try { port.postMessage({ level, text: values.map(show).join(' ').slice(0, 2000) }); } catch {}
      };
      for (const level of ['log', 'info', 'warn', 'error', 'debug']) {
        const original = console[level];
        console[level] = function (...values) { send(level, values); return original.apply(this, values); };
      }
      addEventListener('error', (e) => {
        if (e.message) send('error', [`${e.message} (${(e.filename || '').split('/').pop()}:${e.lineno})`]);
        else if (e.target && e.target !== window) send('error', [`Couldn't load ${e.target.src || e.target.href || e.target.tagName}`]);
      }, true);
      addEventListener('unhandledrejection', (e) => send('error', ['Unhandled promise rejection:', e.reason]));
    })();
    """

    /// Finding things on the page by the words on them. Runs apart from the page's scripts.
    static let shared = #"""
    const controlled = 'a[href],button,input:not([type=hidden]),select,textarea,summary,[role=button],[role=link],[role=tab],[role=checkbox],[role=radio],[role=switch],[role=menuitem],[role=option],[onclick],[contenteditable=""],[contenteditable=true]';
    const isShown = (e) => {
      const box = e.getBoundingClientRect(), style = getComputedStyle(e);
      return box.width > 0 && box.height > 0 && style.visibility !== 'hidden' && style.display !== 'none';
    };
    const tidy = (text) => (text || '').replace(/\s+/g, ' ').trim();
    const nameOf = (e) => tidy(e.getAttribute('aria-label') || e.labels?.[0]?.innerText || e.placeholder || e.innerText
      || (['button', 'submit', 'reset'].includes(e.type) ? e.value : '') || e.title || e.alt || e.querySelector?.('img[alt]')?.alt || e.name || e.id).slice(0, 80);
    const kindOf = (e) => {
      const role = e.getAttribute('role'), tag = e.tagName.toLowerCase();
      if (role) return role;
      if (tag === 'a') return 'link';
      if (tag === 'input') return ['checkbox', 'radio', 'button', 'submit', 'range', 'file'].includes(e.type) ? e.type : `${e.type} field`;
      return { textarea: 'text field', select: 'menu', summary: 'button' }[tag] || (tag === 'button' ? 'button' : 'item');
    };
    const describe = (e) => `${kindOf(e)} “${nameOf(e)}”`;
    const controls = () => [...document.querySelectorAll(controlled)].filter(isShown);
    const find = (target) => {
      const wanted = tidy(target).toLowerCase();
      if (/^[#.\[]|[>\[]/.test(target)) {
        try { const e = document.querySelector(target); if (e) return e; } catch {}
      }
      const all = controls();
      const exact = all.find((e) => nameOf(e).toLowerCase() === wanted) || all.find((e) => nameOf(e).toLowerCase().includes(wanted));
      if (exact) return exact;
      try { const e = document.querySelector(target); if (e) return e; } catch {}
      return [...document.querySelectorAll('body *')].filter((e) => isShown(e) && tidy(e.innerText).toLowerCase() === wanted).pop();
    };
    const missing = (target) => ({ problem: `There's no “${target}” on the page. What can be used there: ${controls().slice(0, 40).map(describe).join(', ') || 'nothing'}.` });
    """#

    static let read = #"""
    const shown = document.body ? document.body.innerText.replace(/\n{3,}/g, '\n\n').trim() : '';
    return {
      text: shown.slice(0, 8000), more: Math.max(0, shown.length - 8000),
      controls: controls().slice(0, 80).map((e) => {
        let line = describe(e);
        if (e.disabled) line += ' (disabled)';
        if (e.type === 'checkbox' || e.type === 'radio') line += e.checked ? ' (on)' : ' (off)';
        else if (e.tagName === 'SELECT') line += ` = ${tidy(e.selectedOptions[0]?.innerText)}`;
        else if (['INPUT', 'TEXTAREA'].includes(e.tagName) && e.value && !['password', 'button', 'submit', 'reset'].includes(e.type)) line += ` = ${tidy(e.value).slice(0, 80)}`;
        return line;
      }),
    };
    """#

    static let show = """
    const e = find(target);
    if (!e) return missing(target);
    e.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
    return { found: describe(e) };
    """

    static let click = """
    const e = find(target);
    if (!e) return missing(target);
    if (e.disabled) return { problem: `${describe(e)} is disabled.` };
    const found = describe(e);
    e.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
    const box = e.getBoundingClientRect(), at = { bubbles: true, cancelable: true, composed: true, view: window, clientX: box.x + box.width / 2, clientY: box.y + box.height / 2 };
    for (const type of ['pointerover', 'pointerdown']) e.dispatchEvent(new PointerEvent(type, at));
    e.dispatchEvent(new MouseEvent('mousedown', at));
    e.focus?.();
    e.dispatchEvent(new PointerEvent('pointerup', at));
    e.dispatchEvent(new MouseEvent('mouseup', at));
    e.click ? e.click() : e.dispatchEvent(new MouseEvent('click', at));
    return { found };
    """

    static let type = """
    let e = find(target);
    if (!e) return missing(target);
    if (!e.matches('input,textarea,select,[contenteditable]')) e = e.control || e.querySelector('input,textarea,select,[contenteditable]') || e;
    const found = describe(e);
    if (e.disabled || e.readOnly) return { problem: `${found} can't be changed.` };
    e.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
    e.focus();
    if (e.tagName === 'SELECT') {
      const option = [...e.options].find((o) => tidy(o.innerText).toLowerCase() === tidy(text).toLowerCase() || o.value === text);
      if (!option) return { problem: `${found} has no “${text}”. It has: ${[...e.options].map((o) => tidy(o.innerText)).join(', ')}.` };
      e.value = option.value;
    } else if (['INPUT', 'TEXTAREA'].includes(e.tagName)) {
      if (['checkbox', 'radio', 'file', 'button', 'submit'].includes(e.type)) return { problem: `${found} doesn't take text.` };
      e.value = text;
    } else if (e.isContentEditable) {
      e.textContent = text;
    } else {
      return { problem: `${found} doesn't take text.` };
    }
    e.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText', data: text }));
    e.dispatchEvent(new Event('change', { bubbles: true }));
    if (enter) {
      const key = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true, composed: true };
      const goOn = e.dispatchEvent(new KeyboardEvent('keydown', key));
      e.dispatchEvent(new KeyboardEvent('keyup', key));
      if (goOn && e.form && e.tagName !== 'TEXTAREA') e.form.requestSubmit();
    }
    return { found };
    """
}
