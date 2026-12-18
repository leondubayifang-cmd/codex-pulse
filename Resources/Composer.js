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
  if (previous?.parentElement === row && previous.pulseStatus && previous.updatePulse?.(target, metrics)) {
    return previous.pulseStatus;
  }
  previous?.disposePulse?.();

  // Keep the text inside the composer's clipping and stacking context. The host's
  // own buttons keep their original flex widths, event targets and tab order.
  const label = document.createElement("span");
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
  let expiry, current, lastLayout;
  function dispose() {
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
    const hasRate = state === "live" || state === "last";
    const en = current.language === "en";
    const note = en
      ? (locked ? "Pinned " : "") + (state === "last" ? "Last " : "") + (totalMode ? "Total " : "")
      : (locked ? "锁定 " : "") + (state === "last" ? "上次" : "") + (totalMode ? "总速" : "");
    const speedText = (note ? note + " " : "") + speed + (hasRate ? " tok/s" : "");
    // Keep the surrounding toolbar and both usage counters in the host's text color.
    const palette = {
      caution: [dark ? "#ffb65c" : "#a04b00", en ? "Slow" : "偏慢"],
      normal:  [dark ? "#65d9ad" : "#08704d", en ? "Normal" : "正常"],
      good:    [dark ? "#81bbff" : "#075cbb", en ? "Fast" : "流畅"]
    };
    const grade = state === "live" && !totalMode && Object.hasOwn(palette, current.grade)
      ? palette[current.grade] : null;
    rate.style.color = grade?.[0] ?? "inherit";
    dot.style.color = grade?.[0] ?? (state === "error" ? "#e89736" : "inherit");
    dot.style.background = state === "live" ? "currentColor" : "transparent";
    set(rate, speedText);
    set(turn, (en ? "Turn " : "本轮 ") + current.turn);
    set(cache, (en ? "Cache " : "缓存 ") + current.cache);
    label.setAttribute("aria-label", [grade ? speedText + " " + grade[1] : speedText, turn.textContent, (en ? "Cache hit rate " : "会话缓存命中率 ") + current.cache].join(en ? ", " : "，"));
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
      const compact = en ? note : (locked ? "锁 " : "") + (state === "last" ? "上次" : "") + (totalMode ? "总" : "");
      set(rate, (compact ? compact + " " : "") + speed + "/s");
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
    current = value;
    clearTimeout(expiry);
    expiry = setTimeout(dispose, 7500);
    layout();
    return true;
  };
  label.updatePulse(target, metrics);
  return label.pulseStatus;
}
