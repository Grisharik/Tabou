// Page agent of the in-app browser. The file is one function expression; the app
// appends the JSON-encoded command in parentheses and evaluates the result.
// The page is untrusted: it can lie about itself, but gains nothing from this.
(function tabouAgent(cmd) {
  'use strict';

  const PAGE = 20000;
  const HARD = 200000;
  const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'HEAD', 'META', 'LINK']);
  const ROLES = new Set(['button', 'link', 'tab', 'menuitem', 'menuitemcheckbox',
    'menuitemradio', 'option', 'checkbox', 'radio', 'switch', 'combobox',
    'textbox', 'searchbox', 'slider', 'treeitem']);
  const NESTED = 'a[href],button,input,select,textarea,[role=button],[role=link]';

  // The store survives between calls under a name the page cannot guess.
  let store = window[cmd.key];
  if (!store) {
    store = { refs: new Map(), text: null, url: '', secret: new WeakSet(), passwords: new WeakSet() };
    Object.defineProperty(window, cmd.key, { value: store });
  }

  const winOf = (el) => el.ownerDocument.defaultView || window;
  const styleOf = (el) => winOf(el).getComputedStyle(el);
  const squash = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
  // Page text must not be able to pass for a ref of ours.
  const safe = (s) => String(s).replace(/\[(?=e\d)/g, '(');
  const clip = (s, n) => {
    s = safe(squash(s));
    return s.length > n ? s.slice(0, n) + '…' : s;
  };
  const quote = (s, n = 100) => '"' + clip(s, n).replace(/"/g, "'") + '"';
  const parentOf = (n) => n.parentNode && n.parentNode.nodeType === 11
    ? n.parentNode.host
    : n.parentNode;
  const inside = (node, root) => {
    for (let n = node; n; n = parentOf(n)) if (n === root) return true;
    return false;
  };

  function childrenOf(el) {
    if (el.shadowRoot) return el.shadowRoot.childNodes;
    if (el.tagName === 'SLOT') {
      const assigned = el.assignedNodes({ flatten: true });
      if (assigned.length) return assigned;
    }
    if (el.tagName === 'DETAILS' && !el.open) {
      return [...el.children].filter((c) => c.tagName === 'SUMMARY');
    }
    return el.childNodes;
  }

  function isHidden(el, style) {
    if (style.display === 'none') return true;
    if (style.opacity === '0') {
      // Custom checkboxes and file inputs are often transparent but usable.
      return !(el.tagName === 'INPUT' && /^(checkbox|radio|file)$/.test(el.type));
    }
    return false;
  }

  function visible(el) {
    const style = styleOf(el);
    return !isHidden(el, style) && style.visibility === 'visible' &&
      (style.display === 'contents' || el.getClientRects().length > 0);
  }

  /** Text as a person would read it, shadow trees included. */
  function textIn(node, depth = 0) {
    if (node.nodeType === 3) return node.nodeValue;
    if (node.nodeType !== 1 || SKIP.has(node.tagName) || depth > 40) return '';
    if (isHidden(node, styleOf(node))) return '';
    if (node.tagName === 'IMG') return ' ' + (node.alt || '') + ' ';
    if (node.tagName.toLowerCase() === 'svg') return '';
    let out = '';
    for (const c of childrenOf(node)) {
      out += textIn(c, depth + 1);
      if (out.length > 1000) break;
    }
    return styleOf(node).display.startsWith('inline') ? out : ' ' + out + ' ';
  }

  function nameOf(el) {
    const doc = el.getRootNode();
    let s = el.getAttribute('aria-label');
    if (!squash(s) && el.getAttribute('aria-labelledby')) {
      s = el.getAttribute('aria-labelledby').split(/\s+/)
        .map((id) => {
          const n = doc.getElementById && doc.getElementById(id);
          return n ? textIn(n) : '';
        }).join(' ');
    }
    const tag = el.tagName;
    const field = tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT';
    if (!squash(s) && field && el.labels && el.labels.length) {
      s = [...el.labels].map((l) => labelText(l)).join(' ');
    }
    if (!squash(s) && tag === 'INPUT' && /^(button|submit|reset)$/.test(el.type)) {
      s = el.value || (el.type === 'submit' ? 'Submit' : el.type);
    }
    const editable = el.isContentEditable || el.getAttribute('role') === 'textbox';
    if (!squash(s) && !field && !editable) s = textIn(el);
    if (!squash(s)) {
      s = el.getAttribute('placeholder') || el.getAttribute('title') ||
        el.getAttribute('alt') || el.getAttribute('data-placeholder') || '';
    }
    if (!squash(s)) {
      const t = el.querySelector('svg title, img[alt]');
      if (t) s = t.getAttribute('alt') || t.textContent;
    }
    if (!squash(s) && field) s = el.getAttribute('name') || el.id || '';
    return squash(s);
  }

  // A label's text without the options or value of the control it wraps.
  function labelText(node) {
    if (node.nodeType === 3) return node.nodeValue;
    if (node.nodeType !== 1 || /^(INPUT|SELECT|TEXTAREA)$/.test(node.tagName)) return '';
    if (isHidden(node, styleOf(node))) return '';
    return [...childrenOf(node)].map(labelText).join('');
  }

  function isSecret(el) {
    if (store.secret.has(el)) return true;
    const auto = (el.getAttribute('autocomplete') || '').toLowerCase();
    const secret = isPassword(el) ||
      /one-time-code|cc-(number|csc|exp)/.test(auto) ||
      /cvv|cvc/i.test((el.name || '') + ' ' + (el.id || ''));
    // Remembered, so that "show password" later reveals nothing.
    if (secret) store.secret.add(el);
    return secret;
  }

  // Once a password field, always one: pages can switch its type to text.
  function isPassword(el) {
    const auto = (el.getAttribute('autocomplete') || '').toLowerCase();
    if (el.type === 'password' || /(current|new)-password/.test(auto) ||
        /passw|passwd|pwd/i.test((el.name || '') + ' ' + (el.id || ''))) {
      store.passwords.add(el);
    }
    return store.passwords.has(el);
  }

  function kindOf(el, style) {
    const tag = el.tagName;
    if (tag === 'A' && el.hasAttribute('href')) return 'link';
    if (tag === 'BUTTON' || tag === 'SUMMARY') return 'button';
    if (tag === 'SELECT') return 'select';
    if (tag === 'TEXTAREA') return 'textarea';
    if (tag === 'INPUT') {
      if (el.type === 'hidden') return null;
      if (/^(button|submit|reset|image)$/.test(el.type)) return 'button';
      if (el.type === 'checkbox' || el.type === 'radio') return el.type;
      return 'input:' + el.type;
    }
    if (el.isContentEditable) {
      const p = parentOf(el);
      return p && p.isContentEditable ? null : 'editable';
    }
    const role = el.getAttribute('role');
    if (ROLES.has(role)) return el.querySelector(NESTED) ? null : role;
    if (tag === 'BODY' || tag === 'HTML' || tag === 'LABEL') return null;
    const parent = parentOf(el);
    const pointer = style.cursor === 'pointer' &&
      !(parent && parent.nodeType === 1 && styleOf(parent).cursor === 'pointer');
    const tab = el.getAttribute('tabindex');
    if (!pointer && !el.hasAttribute('onclick') && !(tab !== null && +tab >= 0)) return null;
    if (el.querySelector(NESTED) || el.closest('a[href],button,label')) return null;
    if (!el.hasAttribute('onclick') && !pointer && squash(textIn(el)).length > 80) return null;
    return squash(textIn(el)).length > 200 ? null : 'clickable';
  }

  function describe(el, kind) {
    let name = nameOf(el);
    if (!name && kind === 'clickable') {
      name = '(no text' + (el.id || el.classList[0]
        ? ': ' + (el.id || el.classList[0]) : '') + ')';
    }
    let out = kind + ' ' + quote(name);
    const state = [];
    if (kind === 'link') {
      const href = el.getAttribute('href') || '';
      if (href && !href.startsWith('javascript:') && href !== '#') out += ' -> ' + clip(href, 80);
    } else if (kind === 'select') {
      const chosen = [...el.selectedOptions].map((o) => squash(o.label)).join(', ');
      const all = [...el.options].map((o) => clip(o.label, 40));
      out += ' value=' + quote(chosen, 60) + ' options: ' + all.slice(0, 40).join(' | ') +
        (all.length > 40 ? ' | … ' + (all.length - 40) + ' more' : '');
    } else if (kind.startsWith('input:') || kind === 'textarea') {
      if (el.type === 'file') {
        if (el.files && el.files.length) state.push('file chosen');
      } else if (isSecret(el)) {
        state.push(el.value ? 'filled, value hidden' : 'empty');
      } else if (el.value) {
        out += ' value=' + quote(el.value, 200);
      }
      const hint = el.getAttribute('placeholder');
      if (hint && squash(hint) !== name) out += ' placeholder=' + quote(hint, 60);
    } else if (kind === 'editable' || kind === 'textbox') {
      const v = squash(el.innerText);
      if (v) out += ' value=' + quote(v, 200);
    }
    if (/checkbox|radio|switch/.test(kind)) {
      const on = el.tagName === 'INPUT' ? el.checked : el.getAttribute('aria-checked') === 'true';
      state.push(on ? 'checked' : 'unchecked');
    }
    if (el.getAttribute('aria-selected') === 'true') state.push('selected');
    if (el.getAttribute('aria-expanded')) {
      state.push(el.getAttribute('aria-expanded') === 'true' ? 'expanded' : 'collapsed');
    }
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') state.push('disabled');
    if (el.readOnly) state.push('readonly');
    if (el.required) state.push('required');
    return out + (state.length ? ' (' + state.join(', ') + ')' : '');
  }

  function build() {
    const lines = [];
    const names = {};
    let buf = '';
    let size = 0;
    let next = cmd.nextRef || 1;
    store.refs = new Map();

    const flush = () => {
      const line = squash(buf);
      buf = '';
      if (!line || line === '-' || line === '|' || /^#+$/.test(line)) return;
      lines.push(line);
      size += line.length + 1;
    };
    const ref = (el, kind) => {
      const id = 'e' + next++;
      store.refs.set(id, el);
      names[id] = clip(nameOf(el), 40);
      buf += ' [' + id + ' ' + describe(el, kind) + '] ';
    };

    function walk(node, shown, mute, depth) {
      if (size > HARD || depth > 200) return;
      if (node.nodeType === 3) {
        if (shown && !mute) buf += safe(node.nodeValue);
        return;
      }
      if (node.nodeType !== 1 || SKIP.has(node.tagName)) return;
      const tag = node.tagName;
      const style = styleOf(node);
      if (isHidden(node, style) || style.contentVisibility === 'hidden') return;
      const seen = style.visibility === 'visible';
      if (tag === 'BR') return flush();
      if (tag.toLowerCase() === 'svg') {
        const label = node.getAttribute('aria-label');
        if (label && seen && !mute) buf += ' ' + safe(label) + ' ';
        return;
      }
      const block = !/^(inline|contents)/.test(style.display) && style.display !== 'table-cell';
      if (block) flush();
      const boxed = style.display === 'contents' || node.getClientRects().length > 0;
      const heading = /^H[1-6]$/.test(tag);
      if (heading) buf += '#'.repeat(+tag[1]) + ' ';
      else if (tag === 'LI') buf += '- ';
      else if (style.display === 'table-cell' && node.previousElementSibling) buf += ' | ';

      if (seen && boxed) {
        const kind = kindOf(node, style);
        if (kind) {
          ref(node, kind);
          if (block) flush();
          return;
        }
        // Anything worth a look gets a ref for browser_screenshot.
        if (/^(IMG|CANVAS|VIDEO)$/.test(tag)) {
          const r = node.getBoundingClientRect();
          if (r.width >= 64 && r.height >= 64) {
            ref(node, tag === 'IMG' ? 'image' : tag.toLowerCase());
            return;
          }
        }
        if (tag === 'IMG') {
          if (node.alt && !mute) buf += ' [image: ' + clip(node.alt, 80) + '] ';
          return;
        }
        if (tag === 'LABEL' && node.control) {
          if (visible(node.control)) {
            mute = true; // The control carries the label as its name.
          } else {
            // A styled label stands in for its hidden control.
            const c = node.control;
            const id = 'e' + next++;
            store.refs.set(id, node);
            names[id] = clip(textIn(node), 40);
            const kind2 = c.type === 'checkbox' || c.type === 'radio'
              ? c.type + ' ' + quote(textIn(node)) + (c.checked ? ' (checked)' : ' (unchecked)')
              : 'button ' + quote(textIn(node));
            buf += ' [' + id + ' ' + kind2 + '] ';
            if (block) flush();
            return;
          }
        }
      }
      if (tag === 'IFRAME' || tag === 'FRAME') {
        if (!seen || !boxed) return;
        flush();
        let doc = null;
        try { doc = node.contentDocument; } catch (_) { /* cross-origin */ }
        if (doc && doc.body) {
          lines.push('--- frame ---');
          walk(doc.body, true, false, depth + 1);
          flush();
          lines.push('--- end of frame ---');
        } else if (node.clientWidth > 40 && node.clientHeight > 40) {
          lines.push('[frame from another site, not readable: ' +
            clip(node.getAttribute('src') || '', 80) + ']');
        }
        return;
      }
      for (const c of childrenOf(node)) walk(c, seen, mute, depth + 1);
      if (block) flush();
    }

    if (document.body) walk(document.body, true, false, 0);
    flush();
    store.text = lines.join('\n') || '(the page shows no text)';
    store.url = location.href;
    return { names, nextRef: next };
  }

  const header = () => {
    const h = Math.max(document.documentElement.scrollHeight, 1);
    const at = Math.min(100, Math.round((window.scrollY + window.innerHeight) * 100 / h));
    return 'Page: ' + clip(document.title || '(no title)', 200) + '\nURL: ' +
      clip(location.href, 500) + '\nScrolled: ' + at + '% of the height\n\n';
  };

  function page(offset, limit) {
    const all = store.text;
    offset = Math.max(0, Math.min(offset || 0, all.length));
    let end = Math.min(all.length, offset + Math.min(limit || PAGE, PAGE));
    if (end < all.length) {
      const nl = all.lastIndexOf('\n', end);
      if (nl > offset) end = nl + 1;
    }
    let out = header() + (offset ? '(from offset ' + offset + ')\n' : '') + all.slice(offset, end);
    if (end < all.length) {
      out += '\n[cut at ' + end + ' of ' + all.length +
        ' characters; call browser_snapshot with offset ' + end + ' for more]';
    }
    return out;
  }

  class Refusal extends Error {}

  function target(ref) {
    const el = store.refs.get(ref);
    if (!el || !el.isConnected) {
      throw new Refusal('Ref ' + ref + ' is stale: the page changed or a newer snapshot ' +
        'replaced it. Use browser_snapshot and take a ref from it.');
    }
    // The user allowed the action under the name the element had.
    if (cmd.name !== undefined && el.tagName !== 'LABEL' && clip(nameOf(el), 40) !== cmd.name) {
      throw new Refusal('Element ' + ref + ' changed since the snapshot and is now ' +
        quote(nameOf(el), 40) + '. Take a new snapshot.');
    }
    return el;
  }

  const label = (el) => (kindOf(el, styleOf(el)) || el.tagName.toLowerCase()) +
    ' ' + quote(nameOf(el), 60);

  function pointOf(el) {
    el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
    const r = el.getClientRects()[0] || el.getBoundingClientRect();
    return { x: r.left + r.width / 2, y: r.top + r.height / 2, rect: r };
  }

  /** Where the visible part of [el] is, as fractions of the screen. */
  function look(el) {
    el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
    // The box of an inline link does not cover the picture inside it.
    const boxes = [el, ...el.querySelectorAll('img,canvas,video')]
      .map((e) => e.getBoundingClientRect()).filter((b) => b.width && b.height);
    if (!boxes.length) throw new Refusal('The element is not visible.');
    let x = Math.min(...boxes.map((b) => b.left));
    let y = Math.min(...boxes.map((b) => b.top));
    const width = Math.max(...boxes.map((b) => b.right)) - x;
    const height = Math.max(...boxes.map((b) => b.bottom)) - y;
    for (let w = winOf(el); w !== window && w.frameElement; w = w.parent) {
      const f = w.frameElement.getBoundingClientRect();
      x += f.left;
      y += f.top;
    }
    // Differs from the window when the page is zoomed in.
    const v = window.visualViewport ||
      { offsetLeft: 0, offsetTop: 0, width: window.innerWidth, height: window.innerHeight };
    const part = (from, length, start, full) => {
      const a = Math.max(0, Math.min(1, (from - start) / full));
      const b = Math.max(0, Math.min(1, (from + length - start) / full));
      return [a, b];
    };
    const [left, right] = part(x, width, v.offsetLeft, v.width);
    const [top, bottom] = part(y, height, v.offsetTop, v.height);
    if (right - left <= 0 || bottom - top <= 0) {
      throw new Refusal('The element is not visible.');
    }
    return { rect: [left, top, right, bottom] };
  }

  /** The element on top of [el] at its centre, or null when [el] can be hit. */
  function cover(el, at) {
    if (!at.rect.width || !at.rect.height) return null;
    let x = at.x;
    let y = at.y;
    let node = el;
    // Inside the own frame first, then whatever lies over the frame itself.
    for (;;) {
      const doc = node.ownerDocument;
      let hit = doc.elementFromPoint(x, y);
      while (hit && hit.shadowRoot) {
        const inner = hit.shadowRoot.elementFromPoint(x, y);
        if (!inner || inner === hit) break;
        hit = inner;
      }
      if (hit && !inside(hit, node) && !inside(node, hit)) {
        const lab = hit.closest('label');
        if (!(lab && lab.control === node)) return hit;
      }
      const frame = doc.defaultView.frameElement;
      if (!frame) return null;
      const r = frame.getBoundingClientRect();
      x += r.left;
      y += r.top;
      node = frame;
    }
  }

  function fire(el, type, at, Kind) {
    const w = winOf(el);
    const C = w[Kind] || w.MouseEvent;
    return el.dispatchEvent(new C(type, {
      bubbles: true, cancelable: true, composed: true, view: w,
      clientX: at.x, clientY: at.y, button: 0,
      buttons: /down$/.test(type) ? 1 : 0, pointerType: 'touch', isPrimary: true,
    }));
  }

  function click(el) {
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') {
      throw new Refusal('Not clicked: the element is disabled.');
    }
    if (el.tagName === 'INPUT' && el.type === 'file') {
      throw new Refusal('Choosing files is up to the user: use browser_ask_user.');
    }
    const at = pointOf(el);
    const toggle = el.tagName === 'INPUT' && /^(checkbox|radio)$/.test(el.type);
    const top = toggle && styleOf(el).opacity === '0' ? null : cover(el, at);
    if (top) {
      let box = top;
      while (parentOf(box) && parentOf(box).nodeType === 1 &&
             !/^(BODY|HTML)$/.test(parentOf(box).tagName) && !inside(el, parentOf(box))) {
        box = parentOf(box);
      }
      const what = box.tagName.toLowerCase() + (box.id ? '#' + box.id : '') +
        (box.classList[0] ? '.' + box.classList[0] : '');
      throw new Refusal('Not clicked: the element is covered by ' + clip(what, 60) + ' ' +
        quote(textIn(box), 120) + '. Close or accept that first (see browser_snapshot).');
    }
    const name = label(el);
    // The browser shows one page per tab to the model: stay in this one.
    const link = el.closest('a[href], area[href]');
    const form = el.form || el.closest('form');
    const base = el.ownerDocument.querySelector('base[target]');
    const restore = [];
    for (const n of [link, form, base, el]) {
      if (!n) continue;
      for (const attr of ['target', 'formtarget']) {
        const t = n.getAttribute(attr);
        if (t && !/^_(self|top|parent)$/.test(t)) {
          n.setAttribute(attr, '_self');
          restore.push([n, attr, t]);
        }
      }
    }
    fire(el, 'pointerover', at, 'PointerEvent');
    fire(el, 'mouseover', at, 'MouseEvent');
    fire(el, 'pointerdown', at, 'PointerEvent');
    if (fire(el, 'mousedown', at, 'MouseEvent') && el.focus) el.focus({ preventScroll: true });
    fire(el, 'pointerup', at, 'PointerEvent');
    fire(el, 'mouseup', at, 'MouseEvent');
    if (typeof el.click === 'function') el.click();
    else fire(el, 'click', at, 'MouseEvent');
    setTimeout(() => restore.forEach(([n, a, t]) => n.setAttribute(a, t)), 0);
    return 'Clicked ' + name + '.';
  }

  const emit = (el, type, data) => {
    const w = winOf(el);
    const C = data === undefined ? w.Event : w.InputEvent;
    el.dispatchEvent(new C(type, {
      bubbles: true, composed: true,
      ...(data === undefined ? {} : { data, inputType: 'insertText' }),
    }));
  };

  // Bypasses the setter frameworks such as React put on the element itself.
  function setValue(el, value) {
    const w = winOf(el);
    const proto = el.tagName === 'TEXTAREA' ? w.HTMLTextAreaElement.prototype
      : el.tagName === 'SELECT' ? w.HTMLSelectElement.prototype
        : w.HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, value);
  }

  const KEYS = {
    Enter: 13, Tab: 9, Escape: 27, Backspace: 8, Delete: 46, ' ': 32,
    ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40,
    PageUp: 33, PageDown: 34, Home: 36, End: 35,
  };

  function keyEvent(el, type, key) {
    const code = KEYS[key] || key.toUpperCase().charCodeAt(0);
    const e = new (winOf(el).KeyboardEvent)(type, {
      key, code: key === ' ' ? 'Space' : key.length === 1 ? 'Key' + key.toUpperCase() : key,
      bubbles: true, cancelable: true, composed: true,
    });
    Object.defineProperty(e, 'keyCode', { get: () => code });
    Object.defineProperty(e, 'which', { get: () => code });
    return el.dispatchEvent(e);
  }

  /** What Enter does in a form field, which synthetic key events do not. */
  function submitForm(el) {
    const form = el.form || el.closest('form');
    if (!form) return '';
    const button = [...form.elements].find((b) =>
      (b.tagName === 'BUTTON' && b.type === 'submit') ||
      (b.tagName === 'INPUT' && (b.type === 'submit' || b.type === 'image')));
    if (form.checkValidity && !form.noValidate && !form.checkValidity()) {
      const bad = [...form.elements].find((f) => f.willValidate && !f.validity.valid);
      return ' The form was not sent: ' + (bad
        ? quote(nameOf(bad), 60) + ' says ' + quote(bad.validationMessage) : 'it is invalid') + '.';
    }
    if (button) button.click();
    else if (form.requestSubmit) form.requestSubmit();
    else form.submit();
    return '';
  }

  function pressEnter(el) {
    const go = keyEvent(el, 'keydown', 'Enter');
    const go2 = go && keyEvent(el, 'keypress', 'Enter');
    let note = '';
    if (go2) {
      if (el.tagName === 'INPUT' || el.tagName === 'SELECT') note = submitForm(el);
      else if (/^(A|BUTTON|SUMMARY)$/.test(el.tagName)) el.click();
    }
    keyEvent(el, 'keyup', 'Enter');
    return note;
  }

  function type(el, text, submit, clear) {
    const editable = (n) => n.isContentEditable || /^(INPUT|TEXTAREA)$/.test(n.tagName);
    if (el.tagName === 'LABEL' && el.control) el = el.control;
    if (!editable(el)) el = el.querySelector('input,textarea,[contenteditable]') || el;
    if (!editable(el) || /^(button|submit|reset|checkbox|radio|file|image|hidden)$/.test(el.type)) {
      throw new Refusal('This element does not take text.');
    }
    if (isPassword(el)) {
      throw new Refusal('This is a password field. You cannot type passwords: ' +
        'ask the user to take over and sign in with browser_ask_user.');
    }
    if (el.disabled || el.readOnly) throw new Refusal('The field is disabled or read-only.');
    el.scrollIntoView({ block: 'center', behavior: 'instant' });
    el.focus({ preventScroll: true });
    let note = '';
    if (el.isContentEditable) {
      const doc = el.ownerDocument;
      const sel = winOf(el).getSelection();
      const range = doc.createRange();
      range.selectNodeContents(el);
      if (!clear) range.collapse(false);
      sel.removeAllRanges();
      sel.addRange(range);
      const before = el.textContent;
      const done = doc.execCommand(text ? 'insertText' : 'delete', false, text);
      if (!done || (text && el.textContent === before && before !== text)) {
        el.textContent = clear ? text : before + text;
        emit(el, 'input', text);
      }
    } else {
      const value = clear ? text : el.value + text;
      setValue(el, value);
      emit(el, 'input', text);
      emit(el, 'change');
      if (el.value !== value && el.value.replace(/\r/g, '') !== value.replace(/\r/g, '')) {
        note = ' The field now holds ' + quote(el.value) + ': check the format it expects.';
      }
    }
    if (submit) {
      if (el.tagName === 'TEXTAREA' || el.isContentEditable) {
        const go = keyEvent(el, 'keydown', 'Enter');
        if (go && el.tagName === 'TEXTAREA') note += submitForm(el);
        keyEvent(el, 'keyup', 'Enter');
      } else {
        note += pressEnter(el);
      }
    }
    return 'Typed into ' + quote(nameOf(el), 60) + (submit ? ' and pressed Enter.' : '.') + note;
  }

  function select(el, value) {
    if (el.tagName === 'LABEL' && el.control) el = el.control;
    if (el.tagName !== 'SELECT') {
      throw new Refusal('This is not a select element; click it and then click the choice.');
    }
    if (el.disabled) throw new Refusal('The list is disabled.');
    const want = squash(value).toLowerCase();
    const options = [...el.options];
    const found = options.find((o) => o.value === value) ||
      options.find((o) => squash(o.label).toLowerCase() === want) ||
      options.find((o) => squash(o.label).toLowerCase().includes(want) && want);
    if (!found) {
      throw new Refusal('No such option. Options: ' +
        options.slice(0, 60).map((o) => clip(o.label, 40)).join(' | '));
    }
    if (found.disabled) throw new Refusal('That option is disabled.');
    if (el.multiple) found.selected = true;
    else setValue(el, found.value);
    emit(el, 'input');
    emit(el, 'change');
    return 'Selected ' + quote(found.label) + ' in ' + quote(nameOf(el), 60) + '.';
  }

  function focused() {
    let el = document.activeElement || document.body;
    for (;;) {
      let inner = el.shadowRoot && el.shadowRoot.activeElement;
      if (!inner && el.tagName === 'IFRAME') {
        try { inner = el.contentDocument.activeElement; } catch (_) { /* cross-origin */ }
      }
      if (!inner) return el;
      el = inner;
    }
  }

  function press(key) {
    if (key === 'Space') key = ' ';
    if (!(key in KEYS) && key.length !== 1) {
      throw new Refusal('Unknown key. Use Enter, Tab, Escape, Backspace, Delete, Space, ' +
        'arrows, PageUp, PageDown, Home, End or one character.');
    }
    const el = focused();
    const field = /^(INPUT|TEXTAREA)$/.test(el.tagName);
    const edits = key.length === 1 || key === 'Backspace' || key === 'Delete';
    if (edits && field && isPassword(el)) {
      throw new Refusal('You cannot type into a password field: use browser_ask_user.');
    }
    const shown = key === ' ' ? 'Space' : key;
    if (key === 'Enter') return 'Pressed Enter.' + pressEnter(el);
    const go = keyEvent(el, 'keydown', key);
    if (go && key === 'Tab') {
      const all = [...el.ownerDocument.querySelectorAll(
        'a[href],button,input,select,textarea,summary,[tabindex]')]
        .filter((n) => !n.disabled && n.tabIndex >= 0 && visible(n));
      const n = all[(all.indexOf(el) + 1) % all.length];
      if (n) n.focus();
    } else if (go && field && edits && key !== 'Delete') {
      const value = key === 'Backspace' ? el.value.slice(0, -1) : el.value + key;
      setValue(el, value);
      emit(el, 'input', key);
    } else if (go && key === ' ' && el.click && el !== document.body) {
      el.click();
    } else if (go && !field) {
      const h = window.innerHeight * 0.8;
      if (key === 'ArrowDown') window.scrollBy(0, 60);
      if (key === 'ArrowUp') window.scrollBy(0, -60);
      if (key === 'PageDown' || key === ' ') window.scrollBy(0, h);
      if (key === 'PageUp') window.scrollBy(0, -h);
      if (key === 'Home') window.scrollTo(0, 0);
      if (key === 'End') window.scrollTo(0, document.documentElement.scrollHeight);
    }
    keyEvent(el, 'keyup', key);
    return 'Pressed ' + shown + '.';
  }

  function scrollable(el, horizontal) {
    const s = styleOf(el);
    const overflow = horizontal ? s.overflowX : s.overflowY;
    const more = horizontal ? el.scrollWidth - el.clientWidth : el.scrollHeight - el.clientHeight;
    return more > 4 && /(auto|scroll|overlay)/.test(overflow);
  }

  function scroll(direction, ref) {
    const el = ref ? target(ref) : null;
    if (el && !direction) {
      el.scrollIntoView({ block: 'center', behavior: 'instant' });
      return 'Scrolled to the element.';
    }
    const horizontal = direction === 'left' || direction === 'right';
    if (!['up', 'down', 'left', 'right', 'top', 'bottom'].includes(direction)) {
      throw new Refusal('direction must be up, down, left, right, top or bottom.');
    }
    const root = document.scrollingElement || document.documentElement;
    const rootStyle = styleOf(document.body || root);
    const rootScrolls = (horizontal ? root.scrollWidth - window.innerWidth
      : root.scrollHeight - window.innerHeight) > 4 && rootStyle.overflow !== 'hidden';
    let box = null;
    for (let n = el; n && n.nodeType === 1; n = parentOf(n)) {
      if (n !== root && n !== document.body && scrollable(n, horizontal)) { box = n; break; }
    }
    if (!box && !rootScrolls) {
      // Application-like pages scroll an inner panel: take the largest one.
      let best = 0;
      for (const n of document.querySelectorAll('body *')) {
        const area = n.clientWidth * n.clientHeight;
        if (area > best && scrollable(n, horizontal)) { best = area; box = n; }
      }
    }
    const t = box || root;
    const w = box ? box.clientWidth : window.innerWidth;
    const h = box ? box.clientHeight : window.innerHeight;
    const before = horizontal ? t.scrollLeft : t.scrollTop;
    const to = { behavior: 'instant' };
    if (direction === 'up') to.top = before - h * 0.8;
    if (direction === 'down') to.top = before + h * 0.8;
    if (direction === 'left') to.left = before - w * 0.8;
    if (direction === 'right') to.left = before + w * 0.8;
    if (direction === 'top') to.top = 0;
    if (direction === 'bottom') to.top = t.scrollHeight;
    t.scrollTo(to);
    const after = horizontal ? t.scrollLeft : t.scrollTop;
    return Math.abs(after - before) < 1
      ? 'Cannot scroll further ' + direction + '.'
      : 'Scrolled ' + direction + '.';
  }

  function find(text) {
    const info = build();
    const want = squash(text).toLowerCase();
    if (!want) throw new Refusal('text must not be empty.');
    const hits = [];
    let offset = 0;
    let count = 0;
    for (const line of store.text.split('\n')) {
      if (line.toLowerCase().includes(want)) {
        count++;
        if (hits.length < 30) hits.push('at offset ' + offset + ': ' + line.slice(0, 300));
      }
      offset += line.length + 1;
    }
    const out = count
      ? count + ' matching lines. Refs below are new; earlier ones are no longer valid.\n' +
        hits.join('\n')
      : 'Not found on the page: ' + quote(text) + '. Earlier refs are no longer valid.';
    return { ...info, text: out };
  }

  function run() {
    switch (cmd.op) {
      case 'snapshot': {
        // A later part comes from the same snapshot, so its refs stay valid.
        const cached = cmd.offset > 0 && store.text !== null && store.url === location.href;
        const info = cached ? {} : build();
        return { ...info, text: page(cmd.offset, cmd.limit) };
      }
      case 'click': return { text: click(target(cmd.ref)) };
      case 'type': return { text: type(target(cmd.ref), cmd.text, cmd.submit, cmd.clear !== false) };
      case 'select': return { text: select(target(cmd.ref), cmd.value) };
      case 'press': return { text: press(cmd.keyName) };
      case 'scroll': return { text: scroll(cmd.direction, cmd.ref) };
      case 'look': return look(target(cmd.ref));
      case 'find': return find(cmd.text);
      case 'hasText': {
        const all = squash(document.body ? textIn2(document.body) : '').toLowerCase();
        return { found: all.includes(squash(cmd.text).toLowerCase()) };
      }
      default: throw new Refusal('Unknown operation.');
    }
  }

  // Like textIn, for a whole page: no length limit and frames included.
  function textIn2(node) {
    if (node.nodeType === 3) return node.nodeValue;
    if (node.nodeType !== 1 || SKIP.has(node.tagName)) return '';
    const style = styleOf(node);
    if (style.display === 'none') return '';
    let out = '';
    if (node.tagName === 'IFRAME') {
      try { out = textIn2(node.contentDocument.body); } catch (_) { /* cross-origin */ }
    } else {
      for (const c of childrenOf(node)) {
        if (c.nodeType === 3 && style.visibility !== 'visible') continue;
        out += textIn2(c);
      }
    }
    return style.display.startsWith('inline') ? out : ' ' + out + ' ';
  }

  try {
    return JSON.stringify({ ok: true, ...run() });
  } catch (e) {
    return JSON.stringify({
      ok: false,
      error: e instanceof Refusal ? e.message : 'The page script failed: ' + String(e && e.message),
    });
  }
})
