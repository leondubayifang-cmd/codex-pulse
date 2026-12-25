// Offline browser checks for both native transports. All records are synthetic.
const assert = require("node:assert/strict");
const { existsSync, mkdirSync } = require("node:fs");
const { join } = require("node:path");
const { pathToFileURL } = require("node:url");
const { chromium } = require("playwright");
const file = join(__dirname, "../Resources/Dashboard.html");
const shots = join(__dirname, "../.build/pulse190");
const unsafe = '<img src=x onerror="window.injected=true"> & "';
const host = { type: "host", language: "zh", dark: false, page: "overview", version: "1.9.1" };
const update = { type: "update", status: "idle", version: "", notes: "", auto: true, message: "", progress: 0 };
const today = "2026-01-01";
function thread(id, project, title, root = id) {
  return { id, root, project, title, manual: false };
}
function row(id, total, cached, output, inputUSD, cachedUSD, outputUSD, savedUSD,
             day = today, model = "gpt-6.3-astra", unpriced = 0) {
  return { day, id, model, total, input: total - output, cached, output,
    inputUSD, cachedUSD, outputUSD, savedUSD, unpriced };
}
const data = {
  type: "data", today, net: false, partial: false, processed: 4, files: 4, issues: 0,
  projects: ["Atlas", unsafe, "Orion"],
  threads: [thread("a", "Atlas", "Root task"), thread("b", "Atlas", "Subtask", "a"),
    thread("c", unsafe, unsafe), thread("d", "", "Draft")],
  rows: [row("a", 10, 6, 1, 1, 2, 3, 4), row("b", 5, 3, 1, 0.5, 0.8, 0.2, 0.4),
    row("c", 4, 2, 1, 0, 0, 0, 0, today, unsafe, 4), row("d", 1, 0, 1, 0, 0, 0.1, 0),
    row("a", 10, 5, 2, 1, 2, 3, 4, "2025-12-31"),
    row("b", 17, 0, 3, 1, 0, 2, 0, "2024-02-29")]
};

async function open(browser, bridge) {
  const page = await browser.newPage({ viewport: { width: 1100, height: 740 }, timezoneId: "America/Los_Angeles" });
  page.setDefaultTimeout(3000);
  const errors = [];
  page.on("pageerror", e => errors.push(e.message));
  page.on("request", r => { if (!r.url().startsWith("file:")) errors.push(r.url()); });
  await page.addInitScript(kind => {
    window.messages = [];
    const postMessage = message => window.messages.push(message);
    if (kind === "windows") {
      window.chrome.webview = {
        postMessage, addEventListener(event, listener) {
          if (event === "message") window.deliver = data => listener({ data });
        }
      };
    } else {
      window.webkit = { messageHandlers: { pulse: { postMessage } } };
      window.deliver = data => window.pulseReceive(data);
    }
  }, bridge);
  await page.goto(pathToFileURL(file).href);
  const send = message => page.evaluate(m => window.deliver(m), message);
  const sent = async expected => assert.deepEqual(await page.evaluate(() => window.messages.splice(0)), [expected]);
  const clean = async () => {
    assert.deepEqual(errors, []);
    assert.equal(await page.locator("img, iframe, a").count(), 0);
    assert.equal(await page.evaluate(() => !!window.injected), false);
  };
  await sent({ type: "ready" });
  await send(host);
  await send(update);
  await send(data);
  return { page, send, sent, clean };
}

async function interactions(browser, bridge) {
  const { page, send, sent, clean } = await open(browser, bridge);
  const click = selector => page.locator(selector).click();
  const read = selector => page.locator(selector).innerText();
  const nav = key => click('[data-nav="' + key + '"]');
  const metric = period => read('[data-metric="' + period + '"]');
  assert.match(await metric("day"), /20\s*tok/i);
  assert.match(await metric("day"), /100%/);
  assert.match(await metric("month"), /\$7\.60/);
  assert.match(await metric("year"), /部分/);
  await click('[data-mode="net"]');
  await sent({ type: "mode", net: true });
  await send({ ...data, net: true });
  assert.match(await metric("day"), /9\s*tok/i);
  assert.match(await metric("month"), /\$4\.80/);
  await click('[data-mode="all"]');
  await sent({ type: "mode", net: false });
  await send(data);

  await nav("projects");
  const first = ".rank-row:first-of-type";
  assert.match(await read(first), /Atlas/);
  assert.match(await read(first), /15/);
  assert.match(await read(first), /75%/);
  assert.match(await read(first), /\$7\.50/);
  assert.ok((await read(".rank-list")).includes(unsafe));
  const unknown = await page.locator(".rank-row").filter({ hasText: unsafe }).innerText();
  assert.match(unknown, /未定价/);
  assert.doesNotMatch(unknown, /\$0/);
  await click(first + " .rank-name");
  assert.equal(await page.locator(".rank-row").count(), 1);
  assert.match(await read(first), /Root task/);
  assert.match(await read(first), /100%/);
  // An index update arriving while the mouse button is held must not swallow the click.
  const rect = await page.locator(first + " .rank-name").boundingBox();
  await page.mouse.move(rect.x + 12, rect.y + 12);
  await page.mouse.down();
  await send({ ...data, partial: true });
  await page.mouse.up();
  assert.equal(await page.locator(".children").count(), 1, "refresh during pointer press must preserve the target");
  assert.match(await read(".children"), /10\s+66\.7%/);
  assert.match(await read(".children"), /Subtask[\s\S]*5\s+33\.3%/);
  await page.locator(first + " .rank-name").focus();
  await send({ ...data, partial: true, processed: 2, issues: 1 });
  assert.equal(await page.locator(first + " .rank-name").evaluate(el => el === document.activeElement), true,
    "live data must preserve keyboard focus");
  assert.match(await read(".children"), /Subtask/);
  assert.match(await read("#coverage"), /2\s*\/\s*4/);
  await click(".assign");
  await page.locator("dialog input").fill("  Nebula  ");
  await send(data);
  assert.equal(await page.locator("dialog input").inputValue(), "  Nebula  ");
  assert.equal(await page.locator("dialog input").evaluate(el => document.activeElement === el), true);
  await click("dialog .primary");
  await sent({ type: "assign", ids: ["a"], project: "Nebula" });

  await nav("threads");
  assert.equal(await page.locator(".rank-row").count(), 3);
  await page.locator(".rank-row input").nth(0).check();
  await page.locator(".rank-row input").nth(1).check();
  await send(data);
  await click("#bulk");
  await page.locator("dialog select").selectOption({ label: "Orion" });
  await click("dialog .primary");
  await sent({ type: "assign", ids: ["a", "c"], project: "Orion" });
  await click(first + " .assign");
  await click("dialog .reset");
  await sent({ type: "assign", ids: ["a"], project: "" });
  await click(first + " .assign");
  const unicode = "𠮷".repeat(80);
  await page.locator("dialog input").fill(unicode);
  await click("dialog .primary");
  await sent({ type: "assign", ids: ["a"], project: unicode });
  for (const [message, expected] of [["assign", /归类/], ["index", /记录/], ["mode", /缓存/]]) {
    await send({ type: "statsError", message });
    await send(data);
    assert.match(await page.getByRole("alert").innerText(), expected);
    await page.getByRole("alert").getByRole("button").click();
    assert.equal(await page.getByRole("alert").count(), 0);
  }

  await nav("cost");
  assert.ok((await read(".models")).includes(unsafe));
  assert.match(await read(".models"), /未定价/);
  for (const amount of ["$1.50", "$2.80", "$3.30", "$4.40"]) {
    assert.ok((await read("main")).includes(amount), "missing component or savings " + amount);
  }
  // 11 cached tokens out of 16 input tokens, independent of the display mode.
  const hitRatio = await page.locator(".analysis > :last-child .meter i").evaluate(bar =>
    bar.getBoundingClientRect().width / bar.closest(".card").querySelector(".parts").getBoundingClientRect().width);
  assert.ok(Math.abs(hitRatio - .6875) < .01, "cache meter must represent 11 of 16 inputs");
  await send({ ...data, rows: [data.rows[2]] });
  assert.doesNotMatch(await read("main"), /\$0/);
  await send(data);
  await nav("history");
  await click('[data-period="year"]');
  await click("#previous");
  await click("#previous");
  assert.equal(await page.locator(".heatmap [data-day]").count(), 366);
  await click('[data-day="2024-02-29"]');
  assert.match(await read("main"), /17\s*tok/i);
  await click('[data-period="month"]');
  assert.equal(await page.locator(".heatmap [data-day]").count(), 29);
  await click("#current");
  await click('[data-period="day"]');
  await click("#previous");
  assert.match(await read("main"), /2025年12月31日/);
  await click("#next");
  assert.equal(await page.locator("#next").isDisabled(), true);

  await send({ ...update, version: "1.9.2", notes: unsafe, status: "available" });
  assert.ok(await page.locator(".badge").isVisible());
  await send({ ...host, language: "en", dark: true, page: "settings" });
  assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).colorScheme), "dark");
  assert.ok((await read("main")).includes(unsafe));
  await click("#install");
  await sent({ type: "install" });
  await send({ ...update, status: "downloading", progress: 33 });
  assert.match(await read("main"), /33%/);
  await send({ ...update, status: "error", message: unsafe });
  await click("#manual");
  await sent({ type: "manual" });
  await click("#auto");
  await sent({ type: "auto", enabled: false });
  await click("#check");
  await sent({ type: "check" });
  await send({ ...update, status: "manual", message: "verify" });
  assert.equal(await page.locator("#install").count(), 0);
  assert.ok(await page.locator("#manual").isVisible());
  await send({ ...update, status: "current", auto: false });
  assert.equal(await page.locator("#auto").getAttribute("aria-checked"), "false");
  assert.equal(await page.locator(".badge").count(), 0);
  await send({ ...host, language: "en", dark: true });
  await send({ ...data, threads: null, rows: null, projects: null });
  assert.match(await read("main"), /Today/);
  await clean();
  await page.close();
  console.log("PASS · " + bridge + " bridge, dates, totals, task shares, local assignment, unpriced data, updates");
}

function sample() {
  const projects = ["Lumina Studio", "Atlas", "Pocket Notes", "雾岛日历", "Studio Blog", "Arbor"];
  const titles = ["优化首页图片加载策略", "完善多语言切换逻辑", "同步离线笔记", "设计日历周视图", "准备发布说明", "整理组件测试"];
  const threads = Array.from({ length: 1200 }, (_, i) =>
    thread(String(i), projects[i % 6], i < 6 ? titles[i] : "Task " + (i + 1), i === 6 ? "0" : String(i)));
  const rows = [];
  for (let i = 0; i < 380; i++) {
    const day = new Date(Date.UTC(2026, 11, 20 - i)).toISOString().slice(0, 10);
    for (let j = 0; j < 8; j++) {
      const n = Math.floor((1.3 + Math.cos(i / 4) * 0.6 + Math.sin(i * 1.2) * 0.24 + Math.cos(i * 3.9) * 0.22)
        * [1520000, 870000, 465000, 352000, 248000, 116000, 334000, 130000][j]);
      rows.push(row(String(j), n, Math.floor(n * .72), Math.floor(n * .067),
        n * .000001, n * .0000004, n * .0000018, n * .0000032, day, j % 2 ? "gpt-6.3-astra" : "gpt-6.2"));
    }
  }
  for (let i = 8; i < threads.length; i++) rows.push(row(String(i), 100, 70, 10, .001, .001, .002, .003, "2026-12-20"));
  return { ...data, today: "2026-12-20", projects, rows, threads, files: 1200, processed: 1200 };
}

async function largeDashboard(browser) {
  const { page, send, clean } = await open(browser, "mac");
  const demo = sample();
  await send(demo);
  await send({ ...update, version: "1.9.2", status: "available", notes: "Improved local usage history." });
  const shot = async name => {
    const fits = await page.evaluate(() => [...document.querySelectorAll("body, main, .card")].every(el =>
      el.scrollWidth <= el.clientWidth + 1));
    assert.ok(fits, "horizontal overflow in " + name);
    if (process.argv.includes("--screenshots")) {
      mkdirSync(shots, { recursive: true });
      await page.screenshot({ path: join(shots, name + ".png"), animations: "disabled" });
    }
  };
  const nav = key => page.locator('[data-nav="' + key + '"]').click();
  await shot("overview-zh");
  await nav("history");
  await page.locator('[data-period="year"]').click();
  await shot("year-zh");
  const separated = await page.locator(".month-links button").evaluateAll(buttons => buttons.every(button => {
    const usage = button.querySelector("strong").getBoundingClientRect();
    const cost = button.lastElementChild.getBoundingClientRect();
    return cost.top >= usage.bottom || cost.left > usage.right + 3;
  }));
  assert.ok(separated, "monthly usage and currency must be visually separated");
  await page.locator('[data-period="month"]').click();
  await shot("month-zh");
  await nav("cost");
  await shot("cost-zh");
  await nav("threads");
  await page.locator(".rank-name").first().click();
  await shot("tasks-zh");
  assert.ok(await page.locator(".rank-row").count() <= 50, "bound rendered rows");
  await page.locator("main").evaluate(el => { el.scrollTop = 900; });
  await send({ ...demo, rows: [...demo.rows, row("4", 20, 5, 5, 1, 2, 3, 4, demo.today)] });
  assert.equal(await page.locator("main").evaluate(el => el.scrollTop), 900);
  const search = page.getByRole("searchbox");
  await search.fill("Task 1200");
  await send(demo);
  await send({ type: "host", language: "zh", dark: true, version: "1.9.1" });
  assert.equal(await search.evaluate(el => el === document.activeElement), true,
    "theme changes should not interrupt typing");
  assert.equal(await search.inputValue(), "Task 1200");
  assert.equal(await page.locator(".rank-row").count(), 1);
  assert.match(await page.locator(".rank-row").innerText(), /Task 1200/);
  await send({ ...host, language: "en", dark: true });
  await shot("overview-en-dark");
  await page.setViewportSize({ width: 800, height: 560 });
  for (const name of ["overview", "projects", "threads", "cost", "history", "settings"]) {
    await nav(name);
    await shot(name + "-compact");
    await page.setViewportSize({ width: 460, height: 340 });
    await shot(name + "-small");
    await page.setViewportSize({ width: 800, height: 560 });
  }
  await clean();
  await page.close();
  console.log("PASS · 1,200 threads, live search and scroll, layout in light and dark mode");
}

(async () => {
  assert.ok(existsSync(file), "the shared dashboard must ship as Resources/Dashboard.html");
  const browser = await chromium.launch({ channel: "chrome", headless: true });
  try {
    await interactions(browser, "mac");
    await interactions(browser, "windows");
    await largeDashboard(browser);
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
