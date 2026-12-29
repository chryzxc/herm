// Herm annotate mode: hover highlights an element, click opens a comment box,
// Add pin posts the element + comment to the local review tray. Runs in an isolated world (WebKit
// content world / CDP isolated world), so page scripts can't call it or post
// through its channel. `finder` (@medv/finder) is prepended by Herm.
(() => {
  if (window.__hermAnnotate) return;
  const post = (msg) => {
    const s = JSON.stringify({ ...msg, page });
    if (window.webkit?.messageHandlers?.hermAnnotate) window.webkit.messageHandlers.hermAnnotate.postMessage(s);
    else if (typeof window.hermAnnotate === 'function') window.hermAnnotate(s);
  };
  let enabled = false, picked = null, host = null, ui = null, page = '', limit = 0;
  let pending = null, placement = null;
  const markers = new Map();
  let destination = null;
  addEventListener('click', event => {
    if (!event.isTrusted || enabled || !markers.size || event.defaultPrevented || event.button !== 0 ||
        event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    const link = event.target.closest?.('a[href]');
    if (!link || link.download || (link.target && link.target !== '_self') ||
        !['http:', 'https:'].includes(link.protocol)) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    destination = link.href;
    post({ type: 'navigation' });
  }, true);

  function mount() {
    if (host) return;
    host = document.createElement('div');
    host.style.cssText = 'all:initial;position:fixed;inset:0;pointer-events:none;z-index:2147483647';
    const root = host.attachShadow({ mode: 'closed' });
    root.innerHTML = `<style>
      *{box-sizing:border-box}
      .box{position:fixed;border:1.5px solid var(--accent);background:color-mix(in srgb,var(--accent) 10%,transparent);border-radius:4px;display:none;transition:all .08s ease-out}
      .tag{position:fixed;font:600 11px/16px -apple-system,system-ui,sans-serif;color:var(--on-accent);background:var(--accent);padding:1px 6px;border-radius:5px;display:none;white-space:nowrap;max-width:60vw;overflow:hidden;text-overflow:ellipsis}
      .note{position:fixed;width:min(320px,calc(100vw - 16px));pointer-events:auto;background:var(--surface);color:var(--text);border:1px solid var(--border);border-radius:12px;padding:10px;
        box-shadow:0 10px 30px rgba(0,0,0,.28),0 1px 3px rgba(0,0,0,.18);font:13px/1.4 -apple-system,system-ui,sans-serif;animation:in .12s ease-out}
      @keyframes in{from{opacity:0;transform:translateY(-4px)}}
      @media (prefers-reduced-motion:reduce){.note,.box{animation:none;transition:none}}
      .note[hidden]{display:none}
      .el{display:inline-block;max-width:100%;font:500 11px ui-monospace,SFMono-Regular,Menlo,monospace;color:var(--muted);background:var(--field);border:1px solid var(--border);border-radius:5px;padding:1px 6px;margin-bottom:8px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
      textarea{display:block;width:100%;min-height:38px;max-height:160px;resize:none;background:var(--field);color:inherit;border:1px solid var(--border);border-radius:8px;padding:7px 9px;font:inherit;outline:none}
      textarea:focus{border-color:var(--accent);box-shadow:0 0 0 3px color-mix(in srgb,var(--accent) 22%,transparent)}
      textarea::placeholder{color:var(--muted)}
      .row{display:flex;align-items:center;gap:6px;margin-top:8px}
      .hint{flex:1;min-width:0;font-size:11px;color:var(--muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
      kbd{font:inherit;padding:0 4px;border:1px solid var(--border);border-radius:4px}
      button{font:500 12px -apple-system,system-ui,sans-serif;border:0;border-radius:7px;padding:5px 11px;cursor:pointer;background:transparent;color:var(--muted)}
      button:hover{color:var(--text);background:var(--field)}
      button[type=submit]{background:var(--accent);color:var(--on-accent)}
      button[type=submit]:hover{filter:brightness(1.08);background:var(--accent);color:var(--on-accent)}
      .pin{position:fixed;pointer-events:auto;min-width:24px;height:24px;line-height:22px;padding:0 5px;background:var(--accent);border:1px solid var(--surface);border-radius:12px;color:var(--on-accent);box-shadow:0 1px 4px var(--border)}
      .pin:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
    </style><div class="box"></div><div class="tag"></div>
    <form class="note" hidden><div class="el"></div><textarea rows="1" maxlength="4000" placeholder="Describe the change…"></textarea>
    <div class="row"><span class="hint"><kbd>↵</kbd> pin · <kbd>⇧↵</kbd> newline · <kbd>esc</kbd></span>
    <button type="button" class="cancel">Cancel</button><button type="submit">Add pin</button></div></form>`;
    ui = { box: root.querySelector('.box'), tag: root.querySelector('.tag'), note: root.querySelector('.note'), el: root.querySelector('.el') };
    ui.text = ui.note.querySelector('textarea');
    ui.note.addEventListener('submit', (e) => { e.preventDefault(); if (e.isTrusted) submit(ui.text.value); });
    ui.note.querySelector('.cancel').addEventListener('click', (e) => { if (e.isTrusted) reset(); });
    ui.text.addEventListener('input', grow);
    ui.text.addEventListener('keydown', (e) => {
      if (!e.isTrusted) return;
      if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); submit(ui.text.value); }
      if (e.key === 'Escape') { e.preventDefault(); reset(); }
      e.stopPropagation();
    });
    document.documentElement.appendChild(host);
  }

  function label(el) {
    const cls = [el.classList[0], el.classList[1]].filter(Boolean).map((c) => '.' + c.slice(0,64)).join('');
    return el.tagName.toLowerCase() + (el.id ? '#' + el.id.slice(0,64) : '') + cls;
  }

  function highlight(el) {
    const r = el.getBoundingClientRect();
    Object.assign(ui.box.style, { display: 'block', left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px' });
    ui.tag.textContent = `${label(el)}  ${Math.round(r.width)}×${Math.round(r.height)}`;
    Object.assign(ui.tag.style, { display: 'block', left: Math.max(0, r.left) + 'px', top: Math.max(0, r.top - 22) + 'px' });
  }

  const inside = (e) => host && e.composedPath().includes(host);
  const target = (e) => { const el = e.composedPath()[0]; return el instanceof Element ? el : null; };

  function onMove(e) {
    if (!e.isTrusted || !enabled || pending || picked || inside(e)) return;
    const el = target(e);
    if (el) highlight(el);
  }

  function onBlock(e) {
    if (!e.isTrusted || !enabled || inside(e)) return;
    e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
    if (e.type !== 'click') return;
    if (pending) return;
    if (markers.size >= limit) return post({ type: 'select', id: markers.keys().next().value });
    if (picked) return reset();
    const el = target(e);
    if (!el) return;
    picked = el;
    highlight(el);
    if (e.metaKey) return submit('');
    ui.el.textContent = label(el);
    ui.text.value = '';
    ui.note.hidden = false;
    grow();
    place(el.getBoundingClientRect());
    ui.text.focus();
  }

  function grow() {
    ui.text.style.height = 'auto';
    ui.text.style.height = ui.text.scrollHeight + 2 + 'px';
  }

  // Below the element when it fits, else above, clamped inside the viewport.
  function place(r) {
    const w = ui.note.offsetWidth, h = ui.note.offsetHeight;
    const top = r.bottom + 8 + h < innerHeight ? r.bottom + 8 : r.top - 8 - h;
    Object.assign(ui.note.style, {
      left: Math.min(Math.max(8, r.left), innerWidth - w - 8) + 'px',
      top: Math.min(Math.max(8, top), innerHeight - h - 8) + 'px',
    });
  }

  function styles(el) {
    const cs = getComputedStyle(el);
    return ['color', 'background-color', 'font-family', 'font-size', 'font-weight', 'line-height',
      'padding', 'margin', 'border-radius', 'display', 'gap']
      .map((k) => `${k}: ${cs.getPropertyValue(k)}`).join('; ');
  }

  // Bound the scan even on a very large selection. Never include form values.
  function selectionData(el) {
    const sensitive = 'input,textarea,select,[contenteditable],iframe';
    const skip = { capture: false, text: '' };
    if (el.closest(sensitive)) return skip;
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
    let text = '';
    for (let i = 0; i < 128; i++) {
      const node = walker.nextNode();
      if (!node) return { capture: true, text: text.trim() };
      if (node.nodeType === Node.ELEMENT_NODE) {
        if (node.matches(sensitive)) return skip;
      } else if (text.length < 400 && !node.parentElement.closest('script,style,noscript')) {
        text += node.data.slice(0, 400 - text.length);
      }
    }
    return skip;
  }

  function submit(comment) {
    const el = picked;
    if (!el || pending || !enabled || !el.isConnected) return;
    let selector = '';
    try {
      selector = finder(el, { timeoutMs: 16, seedMinLength: 1, maxNumberOfPathChecks: 64, attr: () => false });
    } catch { selector = label(el); }
    const r = el.getBoundingClientRect();
    if (location.href.length > 8192) {
      ui.note.hidden = false;
      ui.el.textContent = 'This address is too long to pin.';
      place(r);
      return;
    }
    // Capture only the selected tag's layout attributes, never a whole DOM subtree or form values.
    const { capture, text } = selectionData(el);
    const tag = document.implementation.createHTMLDocument().createElement(el.localName);
    for (const key of ['id','class','role','type']) {
      if (el.hasAttribute(key)) tag.setAttribute(key, el.getAttribute(key).slice(0,256));
    }
    const payload = {
      type: 'annotation', comment: String(comment).slice(0, 4000), url: location.href, capture,
      selector: selector.slice(0,1024), tag: label(el).slice(0,160), text,
      html: tag.outerHTML.slice(0,1024), styles: styles(el).slice(0,1024),
      rect: { x: Math.max(0,r.left), y: Math.max(0,r.top),
        width: Math.min(innerWidth,r.right)-Math.max(0,r.left),
        height: Math.min(innerHeight,r.bottom)-Math.max(0,r.top) }, scrollX, scrollY,
    };
    // Hide our UI so Herm's screenshot shows the page; Herm calls done() after.
    const request = pending = { page, el };
    host.style.display = 'none';
    const send = () => {
      if (request === pending && page === request.page) {
        request.posted = true;
        post(payload);
      }
    };
    // WebKit can deliver a trusted click while its window is occluded and animation frames are suspended.
    if (document.hidden) send();
    else requestAnimationFrame(() => requestAnimationFrame(send));
  }

  function placePins() {
    placement = null;
    if (!enabled || pending) return;
    const positions = Array.from(markers.values(), ({ el, button }) => [button, el.getBoundingClientRect()]);
    const occupied = [];
    for (const [button, r] of positions) {
      button.hidden = !r.width || !r.height || r.bottom < 0 || r.right < 0 || r.left > innerWidth || r.top > innerHeight;
      if (button.hidden) continue;
      const top = Math.max(2, Math.min(innerHeight - 26, r.top - 12));
      let left = Math.max(2, Math.min(innerWidth - 26, r.right - 12));
      const offset = left > innerWidth / 2 ? -26 : 26;
      // Two notes on the same element must both be clickable.
      while (occupied.some(p => Math.abs(p.left - left) < 25 && Math.abs(p.top - top) < 25)) left += offset;
      left = Math.max(2, Math.min(innerWidth - 26, left));
      occupied.push({ top, left });
      button.style.left = left + 'px';
      button.style.top = top + 'px';
    }
  }

  function schedulePins() {
    if (!enabled || !markers.size || pending || placement !== null) return;
    placement = requestAnimationFrame(placePins);
  }

  function keep(epoch, ids) {
    if (page !== epoch) return;
    for (const [id, marker] of markers) {
      if (ids.includes(id)) continue;
      marker.button.remove();
      markers.delete(id);
    }
  }

  function done(epoch, id) {
    if (page !== epoch || !pending) return;
    const el = pending.el;
    pending = null;
    if (id != null) {
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'pin';
      button.textContent = String(id);
      button.setAttribute('aria-label', 'Review pin ' + id);
      button.addEventListener('click', (e) => {
        if (e.isTrusted && enabled && !pending) post({ type: 'select', id });
      });
      markers.set(id, { el, button });
      ui.note.before(button);
    }
    reset();
    host.style.display = enabled ? '' : 'none';
    if (enabled && markers.size) placePins();
  }

  function reset() {
    picked = null;
    if (!ui) return;
    ui.note.hidden = true;
    ui.box.style.display = ui.tag.style.display = 'none';
  }

  function onKey(e) {
    if (!e.isTrusted || !enabled || e.key !== 'Escape' || inside(e)) return;
    setEnabled(false, null, page, limit, !!pending?.posted);
    post({ type: 'mode', enabled: false });
  }

  // Herm supplies every theme color as a CSS custom property on the host.
  function setEnabled(on, theme, epoch = page, maximum = limit, capturing = false) {
    if (page !== epoch) {
      keep(page, []);
      pending = null;
      page = epoch;
      reset();
    }
    limit = maximum;
    enabled = !!on;
    if (!enabled && !capturing) pending = null;
    if (enabled) mount(); else reset();
    if (host && theme) for (const [k, v] of Object.entries(theme)) host.style.setProperty('--' + k, v);
    if (host) host.style.display = enabled && !pending ? '' : 'none';
    if (placement !== null) {
      cancelAnimationFrame(placement);
      placement = null;
    }
    if (enabled && markers.size) placePins();
  }

  for (const t of ['click', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'dblclick', 'contextmenu', 'auxclick'])
    addEventListener(t, onBlock, true);
  addEventListener('mousemove', onMove, true);
  addEventListener('keydown', onKey, true);
  addEventListener('scroll', schedulePins, { capture: true, passive: true });
  addEventListener('resize', schedulePins, { passive: true });

  window.__hermAnnotate = {
    follow(epoch) {
      if (epoch !== page || !destination) return;
      const url = destination;
      destination = null;
      location.assign(url);
    },
    setEnabled,
    done, keep,
    selection: () => String(getSelection() || '').slice(0, 4000),
  };
})();
