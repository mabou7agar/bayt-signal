// Run on a development machine with node --test tests/kiosk_browser.cjs.
// Set PLAYWRIGHT_PATH to an installed playwright module when using a separate tool directory.
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const { test } = require("node:test");
const playwright = require(process.env.PLAYWRIGHT_PATH || "playwright");

const html = readFileSync(join(__dirname, "../app/static/kiosk/index.html"), "utf8");
const base = "http://fixture.kiosk.test";
const launchOptions = { executablePath: process.env.KIOSK_BROWSER_EXECUTABLE };
const launchBrowser = () => playwright[process.env.KIOSK_BROWSER || "chromium"].launch(launchOptions);

async function kioskPage(browser, {
  setupCompleted = true,
  viewport = { width: 390, height: 844 },
  populated = false,
  dvrRestartFailures = 0,
  language = "en",
  localConsole = false,
  pairedPhones = [],
  pairingPostGate,
} = {}) {
  const origin = localConsole ? "http://127.0.0.1:43880" : base;
  const page = await browser.newPage({ viewport });
  if (language) {
    await page.addInitScript((preference) => {
      if (localStorage.getItem("fh_kiosk_language") === null) {
        localStorage.setItem("fh_kiosk_language", preference);
      }
    }, language);
  }
  const state = {
    relays: ["Kitchen's lights", "Outside lights", "Auxiliary relay", "Alarm siren"].map((name, index) => ({
      id: index + 1, pin: index + 17, name, is_on: false,
    })),
    sensors: [],
    alarm: { phase: "idle", alarm_relay_id: 1 },
    recent_events: [],
    aux_alarm: { enabled: true, volume_percent: 90 },
  };
  if (populated) {
    state.sensors = [{ id: "front_door", pin: 5, name: "Front door", armed: true, triggered: false }];
    state.recent_events = Array.from({ length: 20 }, (_, index) => ({
      category: "sensor", action: "armed", details: `Sensor activity ${index + 1}`,
    }));
  }
  const dvr = {
    ip: "192.168.0.50", port: 80, username: "admin", has_password: true, service_status: "active",
    bridge_enabled: false, channels: [{
      index: 2, name: "Driveway", enabled: true, triggers_alarm: false, alarm_relay_id: 4,
      audio_file: "", tts_fallback: "Motion detected in the driveway",
    }],
  };
  const completionRequests = [];
  const mutations = [];
  const errors = [];
  let socket;
  let markSocketReady;
  const socketReady = new Promise((resolve) => { markSocketReady = resolve; });
  const publish = () => socket.send(JSON.stringify({ data: state }));

  page.on("pageerror", (error) => errors.push(error.message));
  await page.routeWebSocket("**/ws?**", (connection) => {
    socket = connection;
    markSocketReady();
  });
  await page.route(`${origin}/**`, async (route) => {
    const request = route.request();
    const path = new URL(request.url()).pathname;
    if (request.method() !== "GET") mutations.push({ path, payload: request.postDataJSON() });
    if (path === "/kiosk") return route.fulfill({ contentType: "text/html", body: html });
    if (path === "/kiosk/gpio-pinout.png") {
      return route.fulfill({ contentType: "image/png", path: join(__dirname, "../app/static/kiosk/gpio-pinout.png") });
    }
    if (path === "/api/state") return route.fulfill({ json: state });
    if (path === "/api/v1/pairing/session") {
      if (request.method() === "DELETE") return route.fulfill({ status: 204 });
      await pairingPostGate;
      const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100"/>';
      return route.fulfill({ json: {
        svg_data_url: "data:image/svg+xml;base64," + Buffer.from(svg).toString("base64"),
        valid_for_seconds: 120,
      } });
    }
    if (path === "/api/v1/pairing/devices" && request.method() === "GET") {
      return route.fulfill({ json: pairedPhones });
    }
    if (path === "/api/v1/pairing/devices" && request.method() === "DELETE") {
      pairedPhones.length = 0;
      return route.fulfill({ status: 204 });
    }
    if (path.startsWith("/api/v1/pairing/devices/")) {
      const index = pairedPhones.findIndex(phone => path.endsWith(phone.id));
      if (index === -1) return route.fulfill({ status: 404 });
      if (request.method() === "DELETE") {
        pairedPhones.splice(index, 1);
        return route.fulfill({ status: 204 });
      }
      Object.assign(pairedPhones[index], request.postDataJSON());
      return route.fulfill({ json: pairedPhones[index] });
    }
    if (path === "/api/system/network") return route.fulfill({ json: { setup_completed: setupCompleted, interfaces: [] } });
    if (path === "/api/system/setup/complete") {
      completionRequests.push({ method: request.method(), payload: request.postDataJSON() });
      setupCompleted = request.postDataJSON().completed;
      return route.fulfill({ json: { setup_completed: setupCompleted } });
    }
    if (path === "/api/relays/1") {
      state.relays[0].is_on = request.postDataJSON().is_on;
      publish();
      return route.fulfill({ json: state.relays[0] });
    }
    if (path === "/api/sensors/front_door") {
      state.sensors[0].armed = request.postDataJSON().armed;
      publish();
      return route.fulfill({ json: state.sensors[0] });
    }
    if (path === "/api/aux-alarm") {
      Object.assign(state.aux_alarm, request.postDataJSON());
      publish();
      return route.fulfill({ json: state.aux_alarm });
    }
    if (path === "/api/dvr/config") {
      if (request.method() === "GET") return route.fulfill({ json: dvr });
      Object.assign(dvr, request.postDataJSON());
      return route.fulfill({ json: { ...dvr, restart_result: dvrRestartFailures-- > 0 ? "saved_restart_manual" : "restarted" } });
    }
    if (path === "/api/alarm/snooze") {
      const { minutes } = request.postDataJSON();
      state.alarm.phase = "snoozed";
      state.alarm.snoozed_until = new Date(Date.now() + minutes * 60000).toISOString();
      publish();
      return route.fulfill({ json: state.alarm });
    }
    if (path === "/api/alarm/dismiss") {
      state.alarm.phase = "idle";
      publish();
      return route.fulfill({ json: state.alarm });
    }
    return route.fulfill({ json: {} });
  });
  await page.goto(`${origin}/kiosk#key=test-key`);
  await page.waitForFunction(
    (label) => document.getElementById("conn-label").textContent === label,
    language === "en" ? "Pi online" : "متصل",
  );
  await socketReady;
  return { page, state, errors, completionRequests, mutations, publish };
}

async function assertFocused(page, id) {
  await page.waitForFunction((expected) => document.activeElement.id === expected, id);
}

test("board reference shows live BCM and physical assignments and supports keyboard zoom", async () => {
  const browser = await launchBrowser();
  try {
    const { page, state, errors, mutations, publish } = await kioskPage(browser, {
      viewport: { width: 320, height: 760 }, language: null, populated: true,
    });
    await page.getByRole("button", { name: "لوحة GPIO" }).press("Enter");
    const dialog = page.getByRole("dialog", { name: "دليل لوحة GPIO" });
    await dialog.waitFor();
    await page.waitForFunction(() => document.getElementById("board-image").naturalWidth === 2064);
    const row = dialog.getByRole("row", { name: /Front door/ });
    assert.deepEqual(await row.getByRole("cell").allTextContents(), ["٥", "٢٩"]);
    assert.deepEqual(await dialog.getByRole("row", { name: /Kitchen's lights/ }).getByRole("cell").allTextContents(), ["١٧", "١١"]);
    await page.keyboard.press("Tab");
    await assertFocused(page, "board-zoom");
    await page.keyboard.press("Enter");
    await dialog.getByRole("button", { name: "ملاءمة المخطط" }).waitFor();
    await page.keyboard.press("Tab");
    await page.keyboard.press("Tab");
    await assertFocused(page, "board-diagram");
    await page.keyboard.press("ArrowRight");
    await page.waitForFunction(() => document.getElementById("board-diagram").scrollLeft > 0);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);

    state.sensors[0].pin = 6;
    publish();
    await row.getByRole("cell", { name: "٣١", exact: true }).waitFor();
    await page.keyboard.press("Escape");
    await dialog.waitFor({ state: "hidden" });
    await assertFocused(page, "btn-board");
    await page.getByRole("button", { name: "Switch to English" }).click();
    await page.getByRole("button", { name: "GPIO board" }).press("Enter");
    await page.getByRole("button", { name: "Actual size" }).waitFor();
    assert.equal(await page.locator("#board-diagram").getAttribute("data-zoomed"), "false");
    assert.deepEqual(mutations, []);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("forgetting phones during a pending QR leaves the pairing editor usable", async () => {
  const browser = await launchBrowser();
  let finishQr;
  const pairingPostGate = new Promise((resolve) => { finishQr = resolve; });
  try {
    const { page, errors } = await kioskPage(browser, { localConsole: true, pairingPostGate });
    await page.getByRole("button", { name: "Pair phone", exact: true }).press("Enter");
    const pairing = page.getByRole("dialog", { name: "Pair phone" });
    await pairing.getByRole("button", { name: "Generate QR" }).press("Enter");
    await pairing.getByText("Creating setup QR…", { exact: true }).waitFor();
    await pairing.getByRole("button", { name: "Manage paired phones" }).press("Enter");
    const manager = page.getByRole("dialog", { name: "Manage paired phones" });
    await manager.getByRole("button", { name: "Forget paired phones", exact: true }).press("Enter");
    const confirming = manager.getByRole("button", { name: "Confirm forgetting all paired phones" });
    await confirming.press("Enter");
    finishQr();
    await manager.getByText("Paired phones were disconnected.", { exact: true }).waitFor();
    await page.keyboard.press("Escape");
    await pairing.getByLabel("Phone name").fill("Next phone");
    assert.equal(await pairing.getByLabel("Phone name").inputValue(), "Next phone");
    assert.deepEqual(errors, []);
  } finally {
    finishQr();
    await browser.close();
  }
});

test("Arabic shows built-in names and activity summaries while preserving original copy", async () => {
  const browser = await launchBrowser();
  try {
    const { page, state, errors, publish } = await kioskPage(browser, { language: null });
    state.sensors = [
      { id: "front_door", name: "Front Door Contact", pin: 5, armed: true, triggered: true },
      { id: "custom", name: "On", pin: 6, armed: true, triggered: false },
    ];
    state.relays[0].name = "Living Room Light";
    state.relays[3].name = "Alarm Siren";
    state.alarm.alarm_relay_id = 4;
    const trigger = "Front Door Contact (BCM 5) triggered (armed=True)";
    state.recent_events = [
      { category: "sensor", action: "triggered", details: trigger },
      { id: 2, category: "alarm", action: "snoozed", details: "Alarm on Relay 4 snoozed for 60 min by kiosk" },
      { id: 3, category: "relay", action: "turned_on", details: "Relay 1 (Living Room Light) -> ON by kiosk" },
      { id: 4, category: "system", action: "other", details: "<img src=x> Original record" },
      { id: 5, category: "sensor", action: "updated", details: "Old record format" },
      { category: "sensor", action: "triggered", details: trigger },
    ];
    publish();
    await page.locator(".sensor-name").getByText("مستشعر الباب الأمامي", { exact: true }).waitFor();
    await page.locator(".sensor-name").getByText("On", { exact: true }).waitFor();
    await page.locator("#relay-toggle-1").getByText("إضاءة غرفة المعيشة").waitFor();
    await page.locator("#alarm-sub").getByText(/صفّارة الإنذار/).waitFor();
    await page.getByText("تم تأجيل الإنذار لمدة ٦٠ دقيقة").waitFor();
    await page.locator("#event-detail-id-3").getByText(/تم تشغيل.*إضاءة غرفة المعيشة/).waitFor();
    await page.getByText("<img src=x> Original record", { exact: true }).waitFor();
    await page.getByText("تم تحديث إعدادات مستشعر", { exact: true }).waitFor();
    const summaries = page.locator(".event-original summary").filter({ hasText: /رصد.*مستشعر الباب الأمامي/ });
    const summary = summaries.first();
    const summaryId = await summary.getAttribute("id");
    assert.notEqual(summaryId, await summaries.last().getAttribute("id"));
    assert.match(await summary.textContent(), /رصد.*مستشعر الباب الأمامي.*نشاطًا/);
    const original = page.getByText(trigger, { exact: true }).first();
    assert.equal(await original.isVisible(), false);
    await summary.press("Enter");
    await original.waitFor();
    state.recent_events.unshift({ id: 6, category: "system", action: "started", details: "Server started" });
    publish();
    await page.getByText("بدأ تشغيل وحدة التحكم", { exact: true }).waitFor();
    assert.equal(await original.isVisible(), true);
    await assertFocused(page, summaryId);
    await page.getByRole("button", { name: "Switch to English" }).click();
    await page.locator(".sensor-name").getByText("Front Door Contact", { exact: true }).waitFor();
    assert.equal(await original.isVisible(), true);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("phone pairing is local, keyboard accessible, and cancels on Escape", async () => {
  const browser = await launchBrowser();
  try {
    const remote = await kioskPage(browser);
    assert.equal(await remote.page.locator("#btn-pair").isVisible(), false);
    const { page, errors } = await kioskPage(browser, { localConsole: true, language: null });
    await page.getByRole("button", { name: "إقران الهاتف" }).press("Enter");
    const dialog = page.getByRole("dialog", { name: "إقران الهاتف" });
    const qr = dialog.getByRole("img", { name: "رمز إقران الهاتف لمرة واحدة" });
    await dialog.getByRole("button", { name: "إنشاء رمز QR" }).press("Enter");
    await qr.waitFor();
    const cancelling = page.waitForResponse(response =>
      response.url().endsWith("/api/v1/pairing/session") &&
      response.request().method() === "DELETE"
    );
    await page.keyboard.press("Escape");
    assert.equal((await cancelling).status(), 204);
    assert.equal(await qr.isVisible(), false);
    assert.equal(await page.locator("#pairing-image").getAttribute("src"), null);
    await assertFocused(page, "btn-pair");
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("phone grants scope a QR and allow individual edits and revocation", async () => {
  const browser = await launchBrowser();
  try {
    const id = "d".repeat(32);
    const { page, errors, mutations } = await kioskPage(browser, {
      localConsole: true, populated: true, viewport: { width: 1280, height: 720 },
      pairedPhones: [{ id, label: "Kitchen phone", access: { role: "full", relay_ids: [], sensor_ids: [] } }],
    });
    await page.getByRole("button", { name: "Pair phone", exact: true }).press("Enter");
    const pairing = page.getByRole("dialog", { name: "Pair phone" });
    assert.equal(await pairing.getByLabel("Access role").inputValue(), "view_only");
    await pairing.getByLabel("Phone name").fill("Guest");
    await pairing.getByLabel("Access role").selectOption("selected");
    await pairing.getByRole("checkbox", { name: /Outside lights/ }).check();
    await pairing.getByRole("checkbox", { name: /Front door/ }).check();
    await pairing.getByRole("button", { name: "Generate QR" }).press("Enter");
    await pairing.getByRole("img", { name: "One-time phone pairing QR" }).waitFor();
    assert.deepEqual(mutations.at(-1).payload, {
      label: "Guest", access: { role: "selected", relay_ids: [2], sensor_ids: ["front_door"] },
    });

    await pairing.getByRole("button", { name: "Manage paired phones" }).press("Enter");
    const manager = page.getByRole("dialog", { name: "Manage paired phones" });
    await manager.getByRole("button", { name: "Save permissions" }).waitFor();
    await manager.getByLabel("Access role").selectOption("settings");
    await manager.getByRole("button", { name: "Save permissions" }).press("Enter");
    await manager.getByText("Permissions saved.", { exact: true }).waitFor();
    await assertFocused(page, "save-phone-access");
    assert.deepEqual(mutations.at(-1), {
      path: `/api/v1/pairing/devices/${id}`,
      payload: { label: "Kitchen phone", access: { role: "settings", relay_ids: [], sensor_ids: [] } },
    });
    await manager.getByRole("button", { name: "Forget phone", exact: true }).press("Enter");
    assert.notEqual(mutations.at(-1).payload, null);
    await manager.getByRole("button", { name: "Confirm forgetting this phone" }).press("Enter");
    await manager.getByText("Phone disconnected.", { exact: true }).waitFor();
    await manager.getByRole("button", { name: "Forget paired phones", exact: true }).press("Enter");
    await manager.getByRole("button", { name: "Confirm forgetting all paired phones" }).press("Enter");
    await manager.getByText("Paired phones were disconnected.", { exact: true }).waitFor();
    await page.keyboard.press("Escape");
    await assertFocused(page, "btn-paired-phones");
    assert.equal(await pairing.getByRole("img", { name: "One-time phone pairing QR" }).isVisible(), false);
    await pairing.getByText("Choose Generate QR to apply these permissions.").waitFor();
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("a fresh kiosk opens in Arabic and remembers an explicit English choice", async () => {
  const browser = await launchBrowser();
  try {
    const { page, errors } = await kioskPage(browser, { language: null });
    await page.getByRole("heading", { name: "إشارة البيت", exact: true }).waitFor();
    assert.equal(await page.title(), "إشارة البيت — لوحة التحكم");
    await page.waitForFunction(() => {
      const logo = document.querySelector(".brand-icon");
      return logo?.complete && logo.naturalWidth === 120;
    });
    await page.getByRole("heading", { name: "المستشعرات", exact: true }).waitFor();
    assert.equal(await page.locator("html").getAttribute("lang"), "ar");
    assert.equal(await page.locator("html").getAttribute("dir"), "rtl");

    await page.getByRole("button", { name: "Switch to English" }).press("Enter");
    await page.reload();
    await page.getByRole("heading", { name: "Bayt Signal", exact: true }).waitFor();
    assert.equal(await page.title(), "Bayt Signal — HDMI Dashboard");
    await page.getByRole("heading", { name: "Sensors", exact: true }).waitFor();
    assert.equal(await page.locator("html").getAttribute("lang"), "en");
    assert.equal(await page.locator("html").getAttribute("dir"), "ltr");
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("Arabic kiosk preserves RTL, camera drafts, and keyboard controls", async () => {
  const browser = await launchBrowser();
  try {
    const { page, state, publish, mutations, errors } = await kioskPage(browser, { populated: true });
    await page.keyboard.press("Alt+6");
    await page.getByRole("button", { name: "3. DVR alerts" }).press("Enter");
    await page.getByLabel("Target Relay (BCM Pin)").selectOption("2");
    await page.keyboard.press("Escape");
    await page.getByRole("button", { name: "التبديل إلى العربية" }).press("Enter");
    assert.equal(await page.locator("html").getAttribute("lang"), "ar");
    assert.equal(await page.locator("html").getAttribute("dir"), "rtl");
    assert.equal(await page.getByRole("heading", { name: "المستشعرات", exact: true }).isVisible(), true);
    assert.equal(await page.getByText("Front door", { exact: true }).isVisible(), true);
    await page.keyboard.press("Alt+6");
    await page.getByRole("heading", { name: "الاتصال بشبكة Wi-Fi" }).waitFor();
    await page.getByRole("button", { name: "٢. عنوان IP" }).press("Enter");
    await page.getByLabel("وضع IPv4").waitFor();
    await page.getByRole("button", { name: "٤. المراجعة" }).press("Enter");
    await page.getByText("إصدار البرنامج والتحديث عن بُعد", { exact: true }).waitFor();
    await page.getByRole("button", { name: "٣. تنبيهات الكاميرات" }).press("Enter");
    assert.equal(await page.getByLabel("المرحّل المحدد (طرف BCM)").inputValue(), "2");
    await page.getByRole("checkbox", { name: "المرحّل عند الحركة", exact: true }).waitFor();
    await page.keyboard.press("Escape");
    state.alarm.phase = "triggered";
    publish();
    const alarm = page.getByRole("alertdialog", { name: "إنذار المنزل نشط" });
    await alarm.getByRole("button", { name: "ساعة واحدة", exact: true }).press("Enter");
    await alarm.waitFor({ state: "hidden" });
    assert.deepEqual(mutations, [{ path: "/api/alarm/snooze", payload: { minutes: 60, actor: "pi_hdmi_kiosk" } }]);
    await page.reload();
    await page.getByRole("heading", { name: "المستشعرات", exact: true }).waitFor();
    await page.setViewportSize({ width: 320, height: 640 });
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    await page.getByRole("button", { name: "Switch to English" }).press("Enter");
    await page.getByRole("heading", { name: "Sensors", exact: true }).waitFor();
    assert.equal(await page.locator("html").getAttribute("dir"), "ltr");
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("the active alarm and banner accept a one-hour and a valid custom snooze", async () => {
  const browser = await launchBrowser();
  try {
    const { page, state, mutations, publish, errors } = await kioskPage(browser);
    state.alarm.phase = "triggered";
    publish();
    const alarm = page.getByRole("alertdialog");
    await alarm.getByRole("button", { name: "1 hour", exact: true }).press("Enter");
    await alarm.waitFor({ state: "hidden" });
    await page.getByRole("heading", { name: /Alarm snoozed/ }).waitFor();
    await page.locator("#alarm-snooze-options summary").press("Enter");
    const controls = page.locator("#banner-snooze-controls");
    const minutes = controls.getByRole("spinbutton", { name: "Custom minutes (1–120)" });
    await minutes.fill("121");
    await minutes.press("Enter");
    assert.equal(mutations.length, 1);
    await minutes.fill("37");
    const snooze = page.waitForResponse(`${base}/api/alarm/snooze`);
    await minutes.press("Enter");
    await snooze;
    assert.deepEqual(mutations, [60, 37].map((duration) => ({
      path: "/api/alarm/snooze", payload: { minutes: duration, actor: "pi_hdmi_kiosk" },
    })));
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("DVR drafts survive wizard steps and Finish waits for settings to apply", async () => {
  const browser = await launchBrowser();
  try {
    const { page, mutations, errors } = await kioskPage(browser, { dvrRestartFailures: 1 });
    await page.keyboard.press("Alt+6");
    const setup = page.getByRole("dialog", { name: "Console Setup" });
    const stepDvr = setup.getByRole("button", { name: "3. DVR alerts" });
    const stepReview = setup.getByRole("button", { name: "4. Review" });
    await stepDvr.press("Enter");
    const relay = setup.getByLabel("Target Relay (BCM Pin)");
    await relay.selectOption("2");
    await setup.getByRole("checkbox", { name: "Relay on motion", exact: true }).press("Space");
    await setup.getByText("Routing paused by global setting").waitFor();
    await setup.getByLabel("Enable camera alarm routing").press("Space");
    await setup.getByText("Motion triggers Relay 2").waitFor();
    await setup.getByRole("button", { name: "Test Alarm", exact: true }).press("Enter");
    await setup.getByText("Save & apply DVR settings before running a test.").waitFor();
    assert.equal(mutations.length, 0);
    await stepReview.press("Enter");
    await stepDvr.press("Enter");
    assert.equal(await relay.inputValue(), "2");

    await stepReview.press("Enter");
    const finish = setup.getByRole("button", { name: "Finish setup", exact: true });
    await finish.press("Enter");
    await setup.getByText(/saved, but the DVR listener could not restart/).waitFor();
    assert.equal(mutations.length, 1);
    assert.equal(mutations[0].payload.channels[0].alarm_relay_id, 2);
    assert.equal(mutations[0].payload.channels[0].triggers_alarm, true);
    assert.equal(mutations[0].payload.bridge_enabled, true);
    assert.equal("password" in mutations[0].payload, false);
    await setup.getByRole("button", { name: "Save DVR & continue" }).press("Enter");
    await finish.waitFor();
    await finish.press("Enter");
    await setup.waitFor({ state: "hidden" });
    assert.deepEqual(mutations.map(({ path }) => path), ["/api/dvr/config", "/api/dvr/config", "/api/system/setup/complete"]);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("a saved dashboard voice switch survives a subsequent wizard change", async () => {
  const browser = await launchBrowser();
  try {
    const { page, mutations, errors } = await kioskPage(browser);
    const setup = page.getByRole("dialog", { name: "Console Setup" });
    const dvrStep = setup.getByRole("button", { name: "3. DVR alerts" });
    await page.keyboard.press("Alt+6");
    await dvrStep.press("Enter");
    const relay = setup.getByLabel("Target Relay (BCM Pin)");
    await relay.selectOption("3");
    await page.keyboard.press("Escape");
    await page.keyboard.press("Alt+2");
    const voice = page.getByRole("switch", { name: "Voice alerts for Driveway" });
    await voice.press("Space");
    await page.getByText(/Apply or discard the pending DVR edits/).waitFor();
    assert.deepEqual(mutations, []);
    await page.keyboard.press("Alt+6");
    await dvrStep.press("Enter");
    await setup.getByRole("button", { name: "Discard DVR edits" }).press("Enter");
    assert.equal(await relay.inputValue(), "4");
    await page.keyboard.press("Escape");
    await voice.press("Space");
    await page.locator("#dvr-toggle-2[aria-checked=false]").waitFor();
    await page.keyboard.press("Alt+6");
    await dvrStep.press("Enter");
    assert.equal(await setup.getByRole("checkbox", { name: "Voice Enabled" }).isChecked(), false);
    await relay.selectOption("2");
    await setup.getByRole("button", { name: "4. Review" }).press("Enter");
    await setup.getByRole("button", { name: "Finish setup" }).press("Enter");
    await setup.waitFor({ state: "hidden" });
    assert.deepEqual(mutations.map(({ path }) => path), ["/api/dvr/config", "/api/dvr/config", "/api/system/setup/complete"]);
    const channel = mutations[1].payload.channels[0];
    assert.equal(channel.enabled, false);
    assert.equal(channel.alarm_relay_id, 2);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("Setup can finish with a saved DVR configuration that needs a manual restart", async () => {
  const browser = await launchBrowser();
  try {
    const { page, mutations, errors } = await kioskPage(browser, { dvrRestartFailures: Infinity });
    await page.keyboard.press("Alt+6");
    const setup = page.getByRole("dialog", { name: "Console Setup" });
    await setup.getByRole("button", { name: "3. DVR alerts" }).press("Enter");
    await setup.getByLabel("Target Relay (BCM Pin)").selectOption("2");
    await setup.getByRole("button", { name: "Save DVR & continue" }).press("Enter");
    await setup.getByText(/saved, but the DVR listener could not restart/).waitFor();
    await setup.getByRole("button", { name: "4. Review" }).press("Enter");
    await setup.getByText("DVR settings are saved. Restart the DVR listener to apply them.").waitFor();
    await setup.getByRole("button", { name: "Finish with DVR pending" }).press("Enter");
    await setup.waitFor({ state: "hidden" });
    assert.deepEqual(mutations.map(({ path }) => path), ["/api/dvr/config", "/api/system/setup/complete"]);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("the dashboard and console tools are reachable without a pointer", async () => {
  const browser = await launchBrowser();
  try {
    const { page, mutations, errors } = await kioskPage(browser, { populated: true });
    const { keyboard } = page;
    await keyboard.press("Tab");
    assert.equal(await page.getByRole("link", { name: "Skip to console controls" }).evaluate((link) => link === document.activeElement), true);
    await keyboard.press("Enter");
    await assertFocused(page, "console");
    assert.equal(new URL(page.url()).hash, "");

    await keyboard.press("Alt+2");
    await assertFocused(page, "tab-dvr");
    assert.equal(await page.getByRole("heading", { name: "DVR alerts" }).isVisible(), true);
    await keyboard.press("Alt+1");
    await keyboard.press("Tab");
    await keyboard.press("Tab");
    await keyboard.press("Tab");
    await assertFocused(page, "arm-sensor-front_door");
    await keyboard.down("Space");
    await keyboard.down("Space");
    await keyboard.up("Space");
    await page.locator("#arm-sensor-front_door[aria-checked=false]").waitFor();
    await assertFocused(page, "arm-sensor-front_door");

    await keyboard.press("Alt+3");
    await assertFocused(page, "activity-body");
    await keyboard.press("PageDown");
    await page.waitForFunction(() => document.getElementById("activity-body").scrollTop > 0);

    await keyboard.press("Alt+4");
    await assertFocused(page, "relay-heading");
    await keyboard.press("Tab");
    await assertFocused(page, "relay-toggle-1");
    await keyboard.down("Enter");
    const repeatWasCancelled = await page.evaluate(() => !document.activeElement.dispatchEvent(
      new KeyboardEvent("keydown", { key: "Enter", code: "Enter", bubbles: true, cancelable: true }),
    ));
    assert.equal(repeatWasCancelled, true);
    await keyboard.down("Enter");
    await keyboard.up("Enter");
    await page.locator("#relay-toggle-1[aria-checked=true]").waitFor();
    assert.equal(mutations.filter(({ path }) => path === "/api/relays/1").length, 1);

    await keyboard.press("Alt+5");
    await keyboard.press("Tab");
    await assertFocused(page, "aux-toggle");
    await keyboard.press("Tab");
    await assertFocused(page, "aux-vol-slider");
    const volumeRequest = page.waitForResponse(`${base}/api/aux-alarm`);
    await keyboard.press("ArrowLeft");
    await volumeRequest;
    await page.waitForFunction(() => document.getElementById("aux-vol-label").textContent === "85%");
    assert.ok(mutations.some(({ path, payload }) => path === "/api/aux-alarm" && payload.volume_percent === 85));

    if (await page.evaluate(() => document.fullscreenEnabled)) {
      await keyboard.press("Alt+7");
      await page.waitForFunction(() => document.fullscreenElement !== null);
      await keyboard.press("Alt+7");
      await page.waitForFunction(() => document.fullscreenElement === null);
    }

    await keyboard.press("Alt+9");
    await assertFocused(page, "alarm-title");
    await keyboard.press("Alt+0");
    const help = page.getByRole("dialog", { name: "Keyboard shortcuts" });
    await help.waitFor();
    await keyboard.press("Tab");
    assert.equal(await help.getByRole("button", { name: "Close" }).evaluate((button) => button === document.activeElement), true);
    await keyboard.press("Shift+Tab");
    assert.equal(await help.getByRole("region", { name: "Keyboard commands" }).evaluate((region) => region === document.activeElement), true);
    await keyboard.press("Escape");
    await assertFocused(page, "alarm-title");

    await keyboard.press("Alt+8");
    const auth = page.getByRole("dialog", { name: "Connect HDMI console" });
    await auth.waitFor();
    await assertFocused(page, "modal-input");
    await keyboard.press("Alt+4");
    assert.equal(await auth.isVisible(), true);
    await keyboard.press("Escape");
    await assertFocused(page, "alarm-title");

    await keyboard.press("Alt+6");
    const setup = page.getByRole("dialog", { name: "Console Setup" });
    await setup.waitFor();
    await keyboard.press("Tab");
    await assertFocused(page, "wizard-close");
    await keyboard.press("Tab");
    await keyboard.press("Tab");
    await assertFocused(page, "wstep-2");
    await keyboard.press("Enter");
    assert.equal(await setup.getByLabel("IPv4 Mode").isVisible(), true);
    await keyboard.press("Escape");
    await assertFocused(page, "alarm-title");
    assert.deepEqual(mutations.map(({ path }) => path), ["/api/sensors/front_door", "/api/relays/1", "/api/aux-alarm"]);

    await page.evaluate(() => { document.documentElement.dir = "rtl"; });
    await page.setViewportSize({ width: 320, height: 450 });
    await keyboard.press("Alt+0");
    await help.waitFor();
    await keyboard.press("Shift+Tab");
    await keyboard.press("PageDown");
    await page.waitForFunction(() => document.querySelector(".shortcuts-body").scrollTop > 0);
    const helpBounds = await help.boundingBox();
    assert.ok(helpBounds.y >= 0 && helpBounds.y + helpBounds.height <= 450);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    await keyboard.press("Escape");
    await assertFocused(page, "alarm-title");
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("Escape minimizes an alarm above setup without sending an alarm command", async () => {
  const browser = await launchBrowser();
  try {
    const { page, state, mutations, publish, errors } = await kioskPage(browser);
    const { keyboard } = page;
    await keyboard.press("Alt+6");
    const setup = page.getByRole("dialog", { name: "Console Setup" });
    await setup.waitFor();
    await keyboard.press("Tab");
    await assertFocused(page, "wizard-close");
    state.alarm.phase = "triggered";
    publish();
    const alarm = page.getByRole("alertdialog");
    await alarm.waitFor();
    await keyboard.press("Alt+4");
    assert.equal(await alarm.isVisible(), true);
    await keyboard.down("Escape");
    await keyboard.down("Escape");
    await keyboard.up("Escape");
    await alarm.waitFor({ state: "hidden" });
    assert.equal(await setup.isVisible(), true);
    await assertFocused(page, "wizard-close");
    assert.deepEqual(mutations, []);
    await keyboard.press("Escape");
    await setup.waitFor({ state: "hidden" });
    await page.getByRole("heading", { name: "Alarm active" }).waitFor();
    await assertFocused(page, "btn-setup");
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("keyboard relay control and the alarm still work with incomplete activity data", async () => {
  const browser = await launchBrowser();
  try {
    const { page, state, errors, publish } = await kioskPage(browser);
    const relay = page.getByRole("switch", { name: "Kitchen's lights", exact: true });
    await relay.focus();
    await page.keyboard.press("Space");
    await page.locator("#relay-toggle-1[aria-checked=true]").waitFor();
    assert.equal(await relay.evaluate((control) => control === document.activeElement), true);
    await page.getByRole("button", { name: "Rename Kitchen's lights" }).click();
    assert.equal(await page.getByRole("textbox", { name: "Relay name" }).inputValue(), "Kitchen's lights");
    await page.keyboard.press("Escape");
    assert.equal(await page.getByRole("dialog").isVisible(), false);

    state.recent_events = [null, { category: "alarm", details: "Door contact opened" }];
    state.alarm = { phase: "triggered", alarm_relay_id: 1, message: "Door contact opened" };
    publish();
    const alarm = page.getByRole("alertdialog", { name: "Home alarm active" });
    await alarm.waitFor();
    assert.equal(await alarm.evaluate((dialog) => dialog.contains(document.activeElement)), true);
    await alarm.getByRole("button", { name: "Minimize" }).click();
    await alarm.waitFor({ state: "hidden" });
    const dismiss = page.getByRole("button", { name: "Dismiss alarm" });
    await dismiss.focus();
    await page.keyboard.press("Enter");
    const trigger = page.getByRole("button", { name: "Trigger alarm" });
    await trigger.waitFor();
    assert.equal(await trigger.evaluate((control) => control === document.activeElement), true);
    await page.locator("#activity-body").getByText("Door contact opened").waitFor();
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("only Finish setup persists completion across reloads", async () => {
  const browser = await launchBrowser();
  try {
    const { page, errors, completionRequests } = await kioskPage(browser, { setupCompleted: false });
    const setup = page.getByRole("dialog", { name: "Console Setup" });
    await setup.waitFor();
    await setup.getByRole("button", { name: "Close", exact: true }).click();
    await setup.waitFor({ state: "hidden" });
    await page.getByRole("button", { name: "Setup", exact: true }).click();
    await page.keyboard.press("Escape");
    await setup.waitFor({ state: "hidden" });
    await page.getByRole("button", { name: "Setup", exact: true }).click();
    await setup.getByRole("button", { name: "Finish later" }).click();
    assert.deepEqual(completionRequests, []);

    await page.reload();
    await setup.waitFor();
    await setup.getByRole("button", { name: "4. Review" }).click();
    await setup.getByRole("button", { name: "Finish setup" }).click();
    await setup.waitFor({ state: "hidden" });
    assert.deepEqual(completionRequests, [{ method: "POST", payload: { completed: true } }]);

    const networkResponse = page.waitForResponse(`${base}/api/system/network`);
    await page.reload();
    await networkResponse;
    await page.getByText("No sensors configured.").waitFor();
    assert.equal(await setup.isVisible(), false);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("sensor and activity panels share the HDMI viewport and relay cells do not overlap", async () => {
  const browser = await launchBrowser();
  try {
    for (const viewport of [{ width: 1920, height: 1080 }, { width: 1280, height: 720 }]) {
      const { page, errors } = await kioskPage(browser, { viewport });
      for (const id of ["#panel-body", "#activity-body"]) {
        const bounds = await page.locator(id).boundingBox();
        assert.ok(bounds.y >= 0 && bounds.y + bounds.height <= viewport.height);
      }
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
      const cards = await page.locator(".relay-card").all();
      assert.equal(cards.length, 4);
      const bounds = await Promise.all(cards.map((card) => card.boundingBox()));
      for (let index = 1; index < bounds.length; index++) {
        assert.equal(bounds[index].y, bounds[0].y);
        assert.ok(bounds[index - 1].x + bounds[index - 1].width <= bounds[index].x);
      }
      assert.deepEqual(errors, []);
      await page.close();
    }
  } finally {
    await browser.close();
  }
});
