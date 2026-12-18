// Layout tests use a local, synthetic composer only. Run with Node, Playwright and Chrome.
const assert = require("node:assert/strict");
const { readFileSync, existsSync } = require("node:fs");
const { join } = require("node:path");
const { chromium } = require("playwright");
const file = join(__dirname, "../Resources/Composer.js");
const update = existsSync(file) ? readFileSync(file, "utf8") : "(() => {})";
const metrics = { state: "live", speed: "51.8", turn: "31.9K", cache: "93%", totalMode: false, locked: false };
const view = `<section data-codex-composer-root style="position:relative;width:722px;">
  <div data-composer-footer-responsive data-composer-rows="stacked">
    <div contenteditable data-codex-composer>draft</div>
    <div style="display:flex;align-items:center">
      <div data-composer-leading-controls style="display:contents">
        <button data-composer-navigation-target="add-context" style="width:28px">+</button>
        <button data-composer-navigation-target="permissions" style="width:74px">完全访问</button>
      </div>
      <div data-composer-trailing-controls style="display:contents">
        <button data-composer-navigation-target="reasoning" style="margin-left:auto;width:171px">GPT-6.3 Astra Ultra</button>
        <button style="width:72px">发送</button>
      </div>
    </div>
  </div></section>`;

(async () => {
  const browser = await chromium.launch({channel: "chrome", headless: true});
  try {
    const page = await browser.newPage();
    await page.setContent(`<style>body{font:15px system-ui}button{height:28px;flex-shrink:0;padding:0}</style>
      <div hidden>${view}</div>${view}`);
    // Track cleanup while retaining Chrome's real observer delivery.
    await page.locator("body > section").evaluate(() => {
      window.subscriptions = {};
      for (const name of ["ResizeObserver", "MutationObserver"]) {
        const active = window.subscriptions[name] = new Set();
        window[name] = class extends window[name] {
          observe(...args) { super.observe(...args); active.add(this); }
          disconnect() { super.disconnect(); active.delete(this); }
        };
      }
    });
    const observers = () => page.evaluate(() => Object.values(window.subscriptions).map(set => set.size));
    const render = value => page.evaluate('(' + update + ')(' + JSON.stringify(value) + ')');
    const gap = () => page.evaluate(() => {
      const root = document.querySelector("body > section, [data-app-action-timeline-scroll] > section");
      const rect = key => root.querySelector('[data-composer-navigation-target="'+key+'"]:not([hidden]):not([aria-hidden="true"])').getBoundingClientRect();
      const left = rect('permissions'), right = rect('reasoning');
      const label = root.querySelector('[data-codex-pulse]');
      const b = label?.getBoundingClientRect();
      return { left:left.right, right:right.left, y:left.top+left.height/2, count:document.querySelectorAll('[data-codex-pulse]').length,
        text:label?.innerText, box:b?.toJSON(), clicks:b && document.elementFromPoint(b.x+2, b.y+2)!==label,
        edit:root.querySelector('[contenteditable]').textContent };
    });
    const before = await gap();
    let windows;
    if (process.argv.includes("--windows")) {
      const { execFileSync } = require("node:child_process");
      const lines = execFileSync("dotnet", ["run", "--project", "Windows/Pulse.Tests", "--", "--composer-fixture"],
        { cwd: join(__dirname, ".."), encoding:"utf8" });
      const fx = JSON.parse(lines.trim().split(/\r?\n/).pop());
      assert.ok(fx.paint.includes(update), "both builds must ship the same renderer");
      // Use the unmodified .NET expressions with a synthetic desktop location.
      // This is a real HTML composer fixture, not a live Codex connection.
      const invoke = (expr, href="app://-/index.html") => page.evaluate(
        "((location)=>(" + expr + "))(" + JSON.stringify({
          href, origin:"app://-", hash:new URL(href).hash, search:new URL(href).search
        }) + ")");
      windows = operation => invoke(fx[operation]);
      assert.equal((await invoke(fx.probe)).hidden, false);
      for (const suffix of ["?detached=1", "#initialRoute=%2Favatar-overlay", "#/avatar-overlay"]) {
        assert.equal(await invoke(fx.paint,"app://-/index.html"+suffix), undefined);
        assert.equal((await gap()).count, 0);
      }
      for (const zoom of [1,1.25,1.5,2]) {
        await page.locator("body > section").evaluate((el, z) => el.style.zoom = z, zoom);
        assert.equal(await invoke(fx.paint), "visible");
        const row = await gap();
        inside(row);
        assert.equal(row.count, 1);
        assert.ok(row.clicks && row.edit === "draft" && row.text.includes("23.4"));
        // A framework commit can replace the entire footer just as a user
        // disables Pulse. Its clone no longer owns the original dispose hook.
        if (zoom === 2) await page.locator("body > section").evaluate(el => el.replaceWith(el.cloneNode(true)));
        assert.equal(await invoke(fx.remove), true);
        assert.equal((await gap()).count, 0);
        assert.deepEqual(await observers(), [0, 0], "disabled during footer replacement");
      }
      await page.locator("body > section").evaluate(el => el.style.zoom = "");
      console.log("PASS · Windows embedded composer operations at 100%, 125%, 150% and 200% CSS zoom");
    }
    // A pre-upgrade label can have the same API and a cached "visible" status.
    await page.locator("body > section [data-composer-leading-controls]").evaluate(controls => {
      const old = document.createElement("span");
      old.dataset.codexPulse = "";
      old.textContent = "stale";
      old.pulseStatus = "visible";
      old.updatePulse = () => true;
      old.disposePulse = () => old.remove();
      controls.parentElement.append(old);
      document[Symbol.for("codex-pulse.composer.v2")] = old;
    });
    assert.equal(await render(metrics), "visible");
    assert.match((await gap()).text, /51\.8/, "retire the previous renderer even if it reports visible");
    // After upgrading Pulse an old label may survive in a still-open desktop renderer.
    await page.locator("[data-codex-pulse]").evaluate(label => {
      delete label.pulseStatus;
      label.updatePulse = () => true;
    });
    assert.equal(await render(metrics), "visible", "replace the old renderer after an upgrade");
    const full = await gap();
    assert.equal(full.count, 1, 'mount once, only in the visible footer');
    assert.equal(full.edit, "draft");
    assert.equal(full.left, before.left);
    assert.equal(full.right, before.right);
    assert.ok(full.clicks);
    for (const part of ["51.8","tok/s","本轮","31.9K","缓存","93%"]) assert.ok(full.text.includes(part), part);
    function inside(row) {
      assert.ok(row.box.width > 0, 'the inline reading must be visible');
      assert.ok(row.box.left >= row.left+4 && row.box.right <= row.right-4,
        `label [${row.box.left}, ${row.box.right}] outside controls [${row.left}, ${row.right}]`);
      assert.ok(Math.abs(row.box.left+row.box.right-row.left-row.right) <= 2);
      assert.ok(Math.abs(row.box.top+row.box.height/2-row.y) <= 1);
    }
    inside(full);
    const label = page.locator("[data-codex-pulse]");
    const footer = page.locator("body > section [data-composer-footer-responsive]");
    await label.evaluate(el => el.remove());
    assert.equal(await render(metrics), "visible");
    assert.deepEqual(await observers(), [1, 1], "release the observer when only the label is removed");
    inside(await gap());
    await footer.evaluate(el => el.replaceWith(el.cloneNode(true)));
    assert.equal(await render({...metrics, speed:"44.2"}), "visible");
    assert.equal(await label.count(), 1, "remove cloned markup with no live renderer");
    assert.match((await gap()).text, /44\.2/);
    assert.deepEqual(await observers(), [1, 1]);
    await footer.evaluate(el => {
      const replacement = el.cloneNode(false);
      replacement.append(...el.children);
      el.replaceWith(replacement);
    });
    assert.equal(await render(metrics), "visible", "rebind if the row survives a footer replacement");
    assert.deepEqual(await observers(), [1, 1]);
    await label.evaluate(el => el.style.maxWidth = "0px");
    assert.equal(await render(metrics), "visible");
    assert.ok(await label.isVisible(), "a collapsed label must not reuse cached visible geometry");
    await label.evaluate(el => { el.style.visibility = "hidden"; el.replaceChildren(); });
    assert.equal(await render(metrics), "visible");
    assert.ok(await label.isVisible(), "identical metrics must restore a damaged label");
    assert.match((await gap()).text, /51\.8/);
    inside(await gap());
    await page.locator("body > section").evaluate(root => {
      const right = root.querySelector('[data-composer-navigation-target="reasoning"]');
      const clone = right.cloneNode(true);
      clone.hidden = true;
      right.before(clone);
      const left = root.querySelector('[data-composer-navigation-target="permissions"]');
      const inert = left.cloneNode(true);
      inert.setAttribute("aria-hidden","true");
      inert.style.position = "absolute";
      inert.style.visibility = "hidden";
      left.before(inert);
      root.querySelector("[data-composer-rows]").dataset.composerRows = "fit-controls";
    });
    assert.equal(await render(metrics), "visible", "skip hidden copies of controls");
    inside(await gap());
    await page.locator("body > section").evaluate(el=>el.querySelectorAll("button[hidden],button[aria-hidden]").forEach(b=>b.remove()));
    assert.equal(await render({...metrics, language:"en", grade:"good"}), "visible");
    assert.match((await gap()).text, /Turn.*31.9K.*Cache.*93%/su);
    assert.match(await page.locator("[data-codex-pulse]").getAttribute("aria-label"), /Fast.*Cache/su);
    await render(metrics);
    const inks = () => page.locator("[data-codex-pulse]").evaluate(el => {
      const ink = node => getComputedStyle(node).color;
      const part = text => Array.from(el.children).find(child=>child.textContent.includes(text));
      return {base:ink(el), speed:ink(part("tok/s")), turn:ink(part("本轮")), cache:ink(part("缓存")),
              spoken:el.getAttribute("aria-label")};
    });
    for (const dark of [false, true]) {
      await page.locator("body > section").evaluate((el, status)=>{
        el.toggleAttribute("data-composer-dark", status);
        el.style.color=status?"#f0f0f0":"#202020";
      }, dark);
      const colors = new Set();
      for (const [grade, speed, name] of [["caution","12","偏慢"],["normal","24","正常"],["good","36","流畅"]]) {
        await render({...metrics, grade, speed});
        const values = await inks();
        assert.notEqual(values.speed, values.base, "live output speed should be colored");
        assert.equal(values.turn,values.base);
        assert.equal(values.cache,values.base);
        assert.ok(values.spoken.includes(name), "include the grade for assistive technologies");
        assert.ok((await gap()).text.includes(speed));
        await render({...metrics, state:"estimated", grade, speed});
        assert.ok((await gap()).text.includes("≈"+speed+" tok/s"), "qualify approximate rates in both themes");
        const estimated = await inks();
        assert.equal(estimated.speed,values.speed);
        assert.equal(estimated.turn,values.base);
        assert.equal(estimated.cache,values.base);
        assert.match(estimated.spoken, /估算.*tok\/s/u);
        colors.add(values.speed);
        inside(await gap());
      }
      assert.equal(colors.size,3);
      for (const reset of [{state:"average"}, {totalMode:true}, {grade:"neutral"}]) {
        await render({...metrics,grade:"caution",...reset});
        const values = await inks();
        assert.equal(values.speed, values.base, "no performance grade for stale data or total consumption");
        assert.ok(!values.spoken.includes("偏慢"));
      }
    }
    await render({...metrics, state:"estimated", language:"en", speed:"20"});
    assert.match(await label.getAttribute("aria-label"), /Estimated.*20 tok\/s/);
    await render({...metrics, state:"average", language:"en", speed:"24"});
    assert.match((await gap()).text, /Avg.*24 tok\/s/);
    const complete = {...metrics, state:"average", speed:"999K", totalMode:true, locked:true};
    await render(complete);
    const average = await gap();
    assert.equal(average.count, 1);
    assert.match(average.text, /总.*均速.*999K.*tok\/s/u);
    inside(average);
    // ResizeObserver can arrive late on a busy runner. Wait for
    // the label to move or collapse, then check all geometry independently.
    async function resize(width) {
      const previous = (await gap()).box;
      await page.locator("body > section").evaluate((el, width) => { el.style.width = width + "px"; }, width);
      await page.waitForFunction(({left, width}) => {
        const box = document.querySelector("body > section [data-codex-pulse]")?.getBoundingClientRect();
        return box && (box.left !== left || box.width !== width);
      }, previous, {polling: 25, timeout: 3500});
    }
    await resize(512);
    const small = await gap();
    inside(small);
    assert.match(small.text, /均速.*999K/);
    await render({...metrics, state:"estimated", speed:"20.5", locked:true, totalMode:true});
    assert.match((await gap()).text, /≈20\.5.*\/s/, "do not drop the estimated marker at narrow widths");
    await resize(375);
    assert.equal(await label.isVisible(), false);
    assert.equal(await render(complete), "noSpace");
    assert.ok(!(await gap()).box?.width, 'hide if controls nearly touch');
    await resize(722);
    inside(await gap());
    assert.ok(await label.isVisible(), "recover in place when the original width returns");
    assert.equal((await gap()).text, average.text);
    await page.locator("body > section [data-composer-navigation-target=reasoning]").evaluate(el=>el.remove());
    assert.equal(await render(metrics), "noToolbar");
    assert.equal(await page.locator("[data-codex-pulse]").count(), 0, "never draw without the right anchor");
    await page.locator("body > section").evaluate((el, v)=>el.outerHTML=v, view);
    await render(metrics);
    inside(await gap());
    const editor = page.locator('body > section [contenteditable]');
    // Move the field without resizing the footer, row or buttons. No new
    // metrics arrive while the draft enters or leaves the available space.
    const settle = () => page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
    await editor.evaluate(el => el.style.cssText='position:absolute;left:110px;bottom:4px;width:330px;height:20px;transform:translateY(-40px)');
    await settle();
    assert.ok(await label.isVisible());
    await editor.evaluate(el => el.style.transform = "");
    await settle();
    assert.equal(await label.isVisible(), false, "hide as soon as the draft occupies the row");
    assert.equal(await render(metrics), "editing");
    await editor.evaluate(el => el.style.visibility = "hidden");
    await settle();
    assert.ok(await label.isVisible(), "ignore a hidden copy of the draft");
    await editor.evaluate(el => el.style.visibility = "");
    await settle();
    assert.equal(await label.isVisible(), false);
    await editor.evaluate(el => el.style.transform = "translateY(-40px)");
    await settle();
    assert.ok(await label.isVisible(), "restore as soon as the draft releases the row");
    inside(await gap());
    await editor.evaluate(el=>el.removeAttribute("style"));
    await footer.evaluate(el => el.style.visibility = "hidden");
    await settle();
    assert.equal(await label.isVisible(), false, "the label must not override a hidden toolbar");
    await footer.evaluate(el => el.style.visibility = "");
    await settle();
    assert.ok(await label.isVisible());
    await page.evaluate(v => document.body.insertAdjacentHTML('beforeend', v), view);
    await page.locator("body > section:last-of-type [contenteditable]").focus();
    await render(metrics);
    assert.equal(await page.locator('body > section:last-of-type [data-codex-pulse]').count(), 1, 'follow the focused composer');
    assert.equal(await page.locator('[data-codex-pulse]').count(), 1);
    await page.locator("body > section:last-of-type").evaluate(el=>el.remove());
    await render(metrics);
    await render(null);
    await editor.evaluate(el => el.style.width = "50%");
    await settle();
    assert.equal((await gap()).count,0,'remove on hide');
    assert.deepEqual(await observers(), [0, 0]);
    await render(metrics);
    await label.evaluate(el => {
      el.after(el.cloneNode(true));
      el.disposePulse();
    });
    assert.equal(await label.count(), 0, "remove stale copies on disconnect with no later paint");
    await page.clock.install({time: new Date("2026-01-01T00:00:00Z")});
    await page.clock.pauseAt(new Date("2026-01-01T00:00:10Z"));
    await render(metrics);
    await page.clock.fastForward(7499);
    await editor.evaluate(el => el.style.width = "75%");
    assert.equal(await label.count(), 1);
    await page.clock.fastForward(1);
    assert.equal(await label.count(), 0, "layout changes must not renew the 7.5 second expiry");
    assert.deepEqual(await observers(), [0, 0], "release observers on expiry");
    console.log("PASS · inline composer layout, controls, resize, remount, hide and expiry");

    // Fixed 1s paints, like the two native hosts. An existing answer is the
    // baseline, never a burst of newly generated tokens.
    const pending = {...metrics, state:"thinking", speed:"等待输出", turnKey:1700000000000};
    const fallback = {...pending, state:"estimated", speed:"7", grade:"caution"};
    const answer = `<article data-turn-key="one"><div data-user-message-bubble>q</div>
      <div data-conversation-role="assistant">
        <div data-markdown-text-style="assistant-message"><span id="output">initial text</span>
          <span hidden>hidden</span><span data-tool-call>tool</span><button>copy</button></div>
      </div></article>`;
    await page.evaluate(html => document.body.insertAdjacentHTML("afterbegin",html), answer);
    async function tick(value = pending, addition = "", delay = 1000) {
      await page.clock.fastForward(delay);
      if (addition) await page.evaluate(text => document.querySelector("#output").append(text), addition);
      assert.equal(await render(value), "visible", "no content or counts returned to native host");
      const row = await gap();
      inside(row);
      return row.text;
    }
    const latin = "abcd".repeat(20), han = "文".repeat(20);
    assert.match(await tick(), /等待输出/);
    assert.match(await tick(pending, latin), /≈20 tok\/s/, "fill a missing sample from growing text");
    assert.match((await inks()).spoken, /估算.*正常/);
    assert.match(await tick(fallback, han), /≈20 tok\/s/, "prefer streaming over a log estimate");
    assert.match(await tick({...metrics, turnKey:pending.turnKey}, latin), /^51\.8 tok\/s/, "prefer measured rates");
    assert.match(await tick(pending, "文".repeat(50)), /≈30 tok\/s/, "keep sampling through measured rates");
    assert.match((await inks()).spoken, /流畅/);
    assert.match(await tick(fallback), /≈7 tok\/s/, "return to the journal when text stops growing");
    assert.match(await tick(), /等待输出/, "do not replay a stale estimate");
    assert.match(await tick({...pending, low:22, high:40}, han), /≈20 tok\/s/);
    assert.match((await inks()).spoken, /偏慢/, "honor calibrated bands");
    assert.match(await tick({...pending, low:33, high:22}, han.repeat(3), 2200), /≈25 tok\/s/,
      "weight uneven paints by elapsed time");
    assert.match((await inks()).spoken, /正常/, "invalid calibrated bands use the defaults");
    assert.match(await tick({...pending, turnKey:pending.turnKey + 1}, latin), /等待输出/, "reset between turns");
    assert.match(await tick(pending, han), /等待输出/);
    assert.match(await tick(pending, han, 4000), /等待输出/, "ignore gaps after reconnect");
    assert.match(await tick(pending, han.repeat(100)), /等待输出/, "ignore pasted replies");
    assert.match(await tick(pending, han), /≈20 tok\/s/);
    await page.evaluate(() => {
      const node = document.querySelector("[data-conversation-role]");
      node.replaceWith(node.cloneNode(true));
    });
    assert.match(await tick(pending, han), /等待输出/, "a new message starts its own sample");
    await page.evaluate(() => document.querySelector("#output").parentElement.style.visibility = "hidden");
    assert.match(await tick(pending, han), /等待输出/, "ignore invisible replies");
    await page.evaluate(() => document.querySelector("#output").parentElement.style.visibility = "");
    await page.evaluate(() => document.querySelector("#output").textContent = "visible");
    assert.match(await tick(pending, han), /等待输出/, "visibility changes cannot fake a burst");
    assert.match(await tick(pending, han), /≈20 tok\/s/);
    await page.evaluate(() => document.querySelector("#output").textContent = "new");
    assert.match(await tick(), /等待输出/, "reset when output shrinks");
    for (const disable of [{locked:true}, {totalMode:true}, {turnKey:null}, {state:"waiting"}, {state:"error"}]) {
      assert.match(await tick({...pending, ...disable}, han), /等待输出/);
      assert.match(await tick(pending, han), /等待输出/, "do not accumulate while sampling is disabled");
    }
    assert.match(await tick({...pending, state:"average", speed:"10"}, han), /均速 10 tok\/s/);
    assert.match(await tick(pending, han), /等待输出/, "no estimate survives completion");

    // Growth anywhere else must never leak into the estimate.
    await page.evaluate(text => {
      for (const node of document.querySelectorAll("article [hidden],article [data-tool-call],article button,[data-user-message-bubble]")) {
        node.append(text);
      }
      document.querySelector("body > section [contenteditable]").append(text);
    }, han);
    assert.match(await tick(), /等待输出/, "ignore toolbar, draft, user, tool and hidden text");
    await page.evaluate(() => document.querySelector("article").insertAdjacentHTML("afterend",
      '<article data-turn-key="two"><div data-conversation-role="user">next</div></article>'));
    assert.match(await tick(pending, han), /等待输出/);
    assert.match(await tick(pending, han), /等待输出/, "ignore previous turns");
    await page.evaluate(() => {
      document.querySelectorAll("article").forEach(el => el.remove());
      document.body.insertAdjacentHTML("afterbegin", '<div data-message-author-role="user">q</div>' +
        '<div data-message-author-role="assistant" id="output">initial</div>');
    });
    assert.match(await tick(), /等待输出/);
    assert.match(await tick(pending, han), /≈20 tok\/s/, "also recognize explicit ChatGPT author roles");
    await page.evaluate(() => document.querySelector("#output").setAttribute("data-message-author-role","user"));
    assert.match(await tick(pending, han), /等待输出/);
    assert.match(await tick(pending, han), /等待输出/, "never estimate user input");
    await page.evaluate(() => document.querySelector("#output").setAttribute("data-message-author-role","assistant"));
    assert.match(await tick(), /等待输出/);
    assert.match(await tick(pending, latin), /≈20 tok\/s/);
    await page.clock.fastForward(7500);
    assert.equal(await label.count(),0);
    assert.deepEqual(await observers(), [0, 0]);
    assert.match(await tick(pending, han), /等待输出/, "expiry releases stream state");

    // The installed desktop retains other timelines. Role and markdown are
    // siblings under the same response item in the active transcript.
    await page.evaluate(() => {
      document.querySelectorAll("[data-message-author-role]").forEach(el => el.remove());
      const root = document.querySelector("body > section");
      root.before(document.createElement("main"));
      const timeline = root.previousElementSibling;
      timeline.setAttribute("data-app-action-timeline-scroll","");
      timeline.innerHTML = `<article data-turn-key="active"><div data-turn-transcript>
        <div data-local-conversation-user-anchor="true"><div data-user-message-bubble>q</div></div>
        <div data-history-message-id="one"><div data-response-update-item>
          <div data-conversation-role="assistant"></div>
          <div data-markdown-text-style="assistant-message" id="output">baseline</div>
        </div></div>
      </div></article>`;
      const other = timeline.cloneNode(true);
      other.querySelector("#output").id = "background";
      timeline.append(root);
      timeline.after(other);
    });
    assert.match(await tick(), /等待输出/);
    await page.evaluate(text => document.querySelector("#background").append(text), han);
    assert.match(await tick(), /等待输出/, "never sample a different timeline");
    assert.match(await tick(pending, han), /≈20 tok\/s/, "bind to the composer's own timeline");
    await page.evaluate(() => document.querySelector("[data-conversation-role]").dataset.conversationRole = "tool");
    assert.match(await tick(pending, han), /等待输出/, "never infer an assistant when a conflicting author exists");
    await page.evaluate(() => document.querySelector("[data-conversation-role]").remove());
    assert.match(await tick(pending, han), /等待输出/);
    assert.match(await tick(pending, han), /≈20 tok\/s/, "support active assistant markdown before the author sibling mounts");
    // A short reply can end before the next one-second native paint.
    assert.match(await tick(), /等待输出/);
    await page.evaluate(() => document.querySelector("#output").append("文".repeat(10)));
    await page.clock.runFor(500);
    assert.match((await gap()).text, /≈20 tok\/s/, "show growth halfway between native paints");
    assert.match(await tick(pending, "", 500), /≈20 tok\/s/, "avoid flashing back to waiting between chunks");
    assert.match(await tick(), /等待输出/, "expire an idle mid-paint sample");
    await page.evaluate(() => document.querySelector("#output").append("文".repeat(10)));
    await render({...pending, state:"average", speed:"16"});
    await page.clock.runFor(550);
    assert.match((await gap()).text, /均速 16 tok\/s/, "a pending half-second update cannot overwrite a finished turn");
    await render(pending);
    await page.evaluate(() => document.querySelector("#output").append("文".repeat(10)));
    await render(null);
    await page.clock.runFor(600);
    assert.equal(await label.count(), 0, "a pending sample cannot remount after disconnect");
    assert.deepEqual(await observers(), [0, 0]);
    if (windows) {
      await windows("remove");
      assert.equal(await windows("thinking"), "visible");
      assert.match((await gap()).text, /等待输出/);
      await page.clock.fastForward(1000);
      await page.evaluate(text => document.querySelector("#output").append(text), latin);
      assert.equal(await windows("thinking"), "visible");
      assert.match((await gap()).text, /≈20 tok\/s/, "Windows passes the active-turn key");
      assert.equal(await windows("average"), "visible");
      assert.match((await gap()).text, /均速 20 tok\/s/);
    }
    await render(null);
    assert.deepEqual(await observers(), [0, 0]);
    console.log("PASS · in-page streaming, precedence, reset, privacy boundaries and fallback");
  } finally { await browser.close(); }
})().catch(error=>{ console.error(error); process.exitCode = 1; });
