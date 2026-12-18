// This function lives only in the active desktop renderer. No application or skin files are changed.
(metrics) => {
  const selector = "[data-codex-pulse]";
  // Each paint runs a fresh copy of this function. Keep the owner even if
  // a toolbar rebuild detached the label or copied its markup without its hooks.
  const owner = Symbol.for("codex-pulse.composer.v2");
  const previous = document[owner];
  for (const other of document.querySelectorAll(selector)) {
    if (other === previous) continue;
    other.disposePulse?.();
    other.remove();
  }
  const fields = '[contenteditable]:not([contenteditable=false]),textarea,input,[role=textbox]';
  const nav = name => '[data-composer-navigation-target="' + name + '"]';
  const visible = el => el.offsetWidth && el.offsetHeight &&
    !el.closest('[inert],[aria-hidden="true"]') &&
    el.checkVisibility({visibilityProperty:true,opacityProperty:true});
  const find = preferredRow => {
    let candidate;
    for (const footer of document.querySelectorAll("[data-composer-footer-responsive]")) {
      if (!visible(footer)) continue;
      const left = Array.from(footer.querySelectorAll(nav("permissions"))).find(visible);
      const row = left?.closest("[data-composer-leading-controls]")?.parentElement;
      if (!row || row.isContentEditable) continue;
      const right = Array.from(row.querySelectorAll(nav("reasoning") + "," + nav("model"))).find(visible);
      if (!right) continue;
      const match = {footer, row, left, right};
      if (footer.contains(document.activeElement)) return match;
      if (!candidate || preferredRow === row) candidate = match;
    }
    return candidate;
  };
  const target = metrics && find(previous?.parentElement);
  if (!target) {
    previous?.disposePulse?.();
    return "noToolbar";
  }
  const {footer, row, left, right} = target;
  if (previous?.pulseVersion === 3 && previous.parentElement === row &&
      previous.pulseStatus && previous.updatePulse?.(target, metrics)) {
    return previous.pulseStatus;
  }
  previous?.disposePulse?.();

  // Keep the text inside the composer's clipping and stacking context. The host's
  // own buttons keep their original flex widths, event targets and tab order.
  const label = document.createElement("span");
  label.pulseVersion = 3;
  label.dataset.codexPulse = "";
  label.setAttribute("role", "img");
  label.style.cssText = `
    position:absolute;display:inline-flex;align-items:center;justify-content:center;
    width:max-content;white-space:nowrap;line-height:18px;font-size:14px;
    font-weight:450;font-variant-numeric:tabular-nums;pointer-events:none;
    user-select:none;overflow:hidden;visibility:hidden;gap:10px;
  `;
  row.append(label);
  const part = (css = "") => {
    const el = document.createElement("span");
    el.style.cssText = "flex:none;pointer-events:none;" + css;
    label.append(el);
    return el;
  };
  const dot = part("width:7px;height:7px;box-sizing:border-box;border-radius:50%;border:1.4px solid currentColor;margin-right:-4px");
  const rate = part("font-weight:520");
  const turn = part("opacity:.9");
  const cache = part("opacity:.9");
  const set = (el, text) => { if (el.textContent !== text) el.textContent = text; };
  // Only inspect the current assistant body. Unknown markup, prompts, tools
  // and hidden pages fall back to the native counter reading.
  const excluded = fields + ',[hidden],[inert],[aria-hidden="true"],[data-codex-pulse],' +
    '[data-composer-footer-responsive],[data-codex-composer-root],[data-user-message-bubble],' +
    '[data-local-conversation-user-anchor="true"],[data-conversation-role]:not([data-conversation-role="assistant"]),' +
    '[data-message-author-role]:not([data-message-author-role="assistant"]),[data-tool-call],[data-tool-name],' +
    'button,[role=button],[role=status],[role=toolbar],script,style,svg,template';
  function latestReply() {
    // The desktop keeps previous timelines mounted. Match only the timeline
    // containing this toolbar, even if a cached one comes later in the DOM.
    const timeline = footer.closest("[data-app-action-timeline-scroll]") ||
      footer.closest("[data-request-input-activity-root]");
    if (!timeline && document.querySelector("[data-app-action-timeline-scroll]")) return;
    const scope = timeline || document;
    const turns = scope.querySelectorAll("[data-turn-key]");
    const turn = turns[turns.length - 1];
    if (turn) {
      const parts = turn.querySelectorAll('[data-markdown-text-style="assistant-message"],' +
        '[data-user-message-bubble],[data-local-conversation-user-anchor="true"],[data-conversation-role="user"]');
      const reply = parts[parts.length - 1];
      if (!reply?.matches('[data-markdown-text-style="assistant-message"]')) return;
      // Depending on the desktop build, the author marker is either a
      // sibling in the same response item or an ancestor of the markdown.
      const item = reply.closest("[data-response-update-item]");
      if (item?.querySelector('[data-conversation-role]:not([data-conversation-role="assistant"])')) return;
      if (item?.querySelector('[data-conversation-role="assistant"]') ||
          reply.closest('[data-conversation-role="assistant"],[data-local-conversation-final-assistant="true"],[data-turn-response="answer"]')) return reply;
      // During streaming the assistant marker may not have mounted yet.
      if (timeline && item?.closest("[data-turn-transcript]") && turn.contains(item)) return reply;
    } else {
      const messages = scope.querySelectorAll("[data-message-author-role]");
      const reply = messages[messages.length - 1];
      if (reply?.dataset.messageAuthorRole === "assistant") return reply;
    }
  }
  function tokenEstimate(reply) {
    // Keep only a running number. Bound work on long replies or highlighted code.
    const walker = document.createTreeWalker(reply, NodeFilter.SHOW_TEXT);
    let units = 0, characters = 0, nodes = 0;
    for (let node; (node = walker.nextNode());) {
      if (++nodes > 2048) return;
      const el = node.parentElement;
      if (el.closest(excluded) || !el.checkVisibility({visibilityProperty:true, opacityProperty:true})) continue;
      characters += node.length;
      if (characters > 65536) return;
      const text = node.data;
      // Roughly four ASCII characters or one CJK character per token.
      for (let i = 0; i < text.length; i++) units += text.charCodeAt(i) < 128 ? 1 : 4;
    }
    return units / 4;
  }
  let stream;
  const maySample = value => !value.totalMode && !value.locked && !document.hidden &&
    Number.isSafeInteger(value.turnKey) && value.turnKey > 0 &&
    ["thinking", "estimated", "live"].includes(value.state);
  function sample(value) {
    const previousSample = stream;
    stream = null;
    if (!maySample(value)) return value;
    const reply = latestReply();
    if (!reply || reply.closest(excluded) || !visible(reply)) return value;
    const tokens = tokenEstimate(reply);
    if (!Number.isFinite(tokens)) return value;
    // Do not watch or retain the conversation tree.
    const now = performance.now();
    stream = {key:value.turnKey, reply:new WeakRef(reply), at:now, tokens, intervals:[]};
    if (previousSample?.key !== value.turnKey || previousSample.reply.deref() !== reply) return value;
    const seconds = (now - previousSample.at) / 1000;
    const growth = tokens - previousSample.tokens;
    // One quiet half-tick between bursts must not shorten the next interval
    // or flash back to waiting. Never extend a quiet sample's timestamp.
    if (growth === 0 && seconds >= 0 && seconds < 0.85) {
      stream = previousSample;
      if (value.state === "live" || !stream.estimate) return value;
      return {...value, ...stream.estimate};
    }
    if (seconds < 0.25 || seconds > 2.5 || growth <= 0 || growth > 250 * seconds) return value;
    const intervals = stream.intervals = previousSample.intervals.slice(-2);
    intervals.push({seconds, growth});
    if (value.state === "live") return value;
    const rate = intervals.reduce((sum, i) => sum + i.growth, 0) /
      intervals.reduce((sum, i) => sum + i.seconds, 0);
    const valid = Number.isFinite(value.low) && Number.isFinite(value.high) && value.low > 0 && value.low < value.high;
    const grade = rate < (valid ? value.low : 18) ? "caution" : rate < (valid ? value.high : 30) ? "normal" : "good";
    stream.estimate = {state:"estimated", speed:String(Math.floor(rate * 10) / 10), grade};
    return {...value, ...stream.estimate};
  }
  let expiry, halfway, current, lastLayout;
  function dispose() {
    stream = null;
    clearTimeout(halfway);
    clearTimeout(expiry);
    resize.disconnect();
    changes.disconnect();
    label.remove();
    if (document[owner] === label) {
      delete document[owner];
      // A cloned footer has no dispose hook of its own. A disconnect may
      // leave no subsequent paint to remove that stale copy.
      for (const copy of document.querySelectorAll(selector)) {
        if (!copy.disposePulse) copy.remove();
      }
    }
  }
  function hide(reason) {
    stream = null;
    clearTimeout(halfway);
    label.style.visibility = "hidden";
    label.pulseStatus = reason;
    lastLayout = null;
  }
  function layout() {
    if (!label.isConnected || label.parentElement !== row || !footer.contains(row) ||
        !row.contains(left) || !row.contains(right)) return dispose();
    if (!visible(footer) || !visible(left) || !visible(right)) return hide("noToolbar");
    const a = left.getBoundingClientRect(), b = right.getBoundingClientRect();
    const parent = label.offsetParent;
    const root = footer.closest("[data-codex-composer-root]") || footer.closest("[data-composer-body]");
    if (!parent || !root?.contains(parent) || !a.width || !b.width ||
        Math.abs(a.top + a.height/2 - b.top - b.height/2) > 3) {
      return hide("noToolbar");
    }
    let start = a.right, end = b.left;
    // A single-line composer can put the draft in this same row.
    for (const field of footer.querySelectorAll(fields)) {
      if (!visible(field)) continue;
      const box = field.getBoundingClientRect();
      if (box.width && box.bottom > a.top && box.top < a.bottom && box.left < end && box.right > start) {
        return hide("editing");
      }
    }
    // Additional tools (for example a plan mode control) can narrow the gap.
    for (const el of row.querySelectorAll("button, [role=button]")) {
      if (el === left || el === right || !visible(el)) continue;
      const box = el.getBoundingClientRect();
      if (box.width && box.bottom > a.top && box.top < a.bottom && box.right > start && box.left < end) {
        if (box.left + box.right < a.right + b.left) start = box.right;
        else end = box.left;
      }
    }
    const origin = parent.getBoundingClientRect();
    const sx = origin.width / parent.offsetWidth || 1, sy = origin.height / parent.offsetHeight || 1;
    const x = ((start + end)/2 - origin.left) / sx - parent.clientLeft + parent.scrollLeft;
    const y = (a.top + a.height/2 - origin.top) / sy - parent.clientTop + parent.scrollTop;
    const available = Math.floor((end - start) / sx) - 16;
    const dark = !!footer.closest("[data-composer-dark]:not([data-composer-dark=false]),.dark");
    const signature = JSON.stringify([x, y, available, dark, current]);
    if (signature === lastLayout) return;
    lastLayout = signature;
    label.style.left = x + "px";
    label.style.top = y + "px";
    label.style.transform = "translate(-50%,-50%)";
    const {speed, state, locked, totalMode} = current;
    const estimated = state === "estimated", average = state === "average";
    const hasRate = state === "live" || estimated || average;
    const en = current.language === "en";
    function prefix(compact) {
      if (en) return (locked ? "Pinned " : "") + (average ? "Avg " : "") + (totalMode ? "Total " : "");
      const pin = locked ? (compact ? "锁 " : "锁定 ") : "";
      if (average) return pin + (totalMode ? "总均速 " : "均速 ");
      return pin + (totalMode ? (compact ? "总 " : "总速 ") : "");
    }
    const reading = (estimated ? "≈" : "") + speed;
    const speedText = prefix(false) + reading + (hasRate ? " tok/s" : "");
    // Keep the surrounding toolbar and both usage counters in the host's text color.
    const palette = {
      caution: [dark ? "#ffb65c" : "#a04b00", en ? "Slow" : "偏慢"],
      normal:  [dark ? "#65d9ad" : "#08704d", en ? "Normal" : "正常"],
      good:    [dark ? "#81bbff" : "#075cbb", en ? "Fast" : "流畅"]
    };
    const grade = (state === "live" || estimated) && !totalMode && Object.hasOwn(palette, current.grade)
      ? palette[current.grade] : null;
    rate.style.color = grade?.[0] ?? "inherit";
    dot.style.color = grade?.[0] ?? (state === "error" ? "#e89736" : "inherit");
    dot.style.background = state === "live" ? "currentColor" : "transparent";
    set(rate, speedText);
    set(turn, (en ? "Turn " : "本轮 ") + current.turn);
    set(cache, (en ? "Cache " : "缓存 ") + current.cache);
    const spoken = (estimated ? en ? "Estimated " : "估算 " : "") + speedText + (grade ? " " + grade[1] : "");
    label.setAttribute("aria-label", [spoken, turn.textContent, (en ? "Cache hit rate " : "会话缓存命中率 ") + current.cache].join(en ? ", " : "，"));
    label.style.maxWidth = "none";
    cache.style.display = turn.style.display = "";
    label.style.gap = "14px";
    dot.style.marginRight = "-7px";
    if (label.offsetWidth > available) {
      label.style.gap = "9px";
      dot.style.marginRight = "-3px";
    }
    if (label.offsetWidth > available) cache.style.display = "none";
    if (label.offsetWidth > available) turn.style.display = "none";
    if (label.offsetWidth > available && hasRate) {
      set(rate, prefix(true) + reading + "/s");
    }
    if (label.offsetWidth > available) label.style.maxWidth = "0px";
    label.pulseStatus = label.style.maxWidth === "0px" ? "noSpace" : "visible";
    label.style.visibility = label.pulseStatus === "visible" ? "visible" : "hidden";
  }
  // A single-line draft can move without resizing any of the anchors.
  // Ignore our own writes and edits inside the draft. Only a paint renews expiry.
  const changes = new MutationObserver(records => {
    if (records.some(({target, type}) => {
      if (label.contains(target)) return false;
      const field = target.closest(fields);
      return !field || (field === target && type === "attributes");
    })) layout();
  });
  changes.observe(footer, {
    subtree:true, childList:true, attributeFilter:["class","style","hidden","aria-hidden","inert","data-composer-rows"]
  });
  const resize = new ResizeObserver(layout);
  for (const el of [row, footer, left, right]) resize.observe(el);
  document[owner] = label;
  label.disposePulse = dispose;
  label.updatePulse = (next, value) => {
    if (next.footer !== footer || next.row !== row || next.left !== left || next.right !== right) return false;
    if (!label.matches(selector) || label.hidden || label.style.display !== "inline-flex" ||
        (label.pulseStatus === "visible" && !visible(label)) ||
        [dot, rate, turn, cache].some(el => el.parentElement !== label)) return false;
    clearTimeout(halfway);
    current = sample(value);
    clearTimeout(expiry);
    expiry = setTimeout(dispose, 7500);
    layout();
    // Catch shorter replies between the hosts' one-second refreshes. This
    // single extra sample never renews expiry or starts another polling loop.
    if (label.pulseStatus === "visible" && value.state !== "live" && maySample(value)) {
      const painted = performance.now();
      halfway = setTimeout(() => {
        if (performance.now() - painted >= 900 || !label.isConnected ||
            !visible(footer) || document[owner] !== label) return;
        current = sample(value);
        layout();
      }, 500);
    }
    return true;
  };
  label.updatePulse(target, metrics);
  return label.pulseStatus;
}
