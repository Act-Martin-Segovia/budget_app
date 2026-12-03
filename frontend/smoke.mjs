import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { chromium } from "playwright-core";

const origin = process.env.SOBIO_TEST_ORIGIN;
if (new URL(origin).hostname !== "127.0.0.1")
  throw Error("Local test server required");
const browser = await chromium.launch({ channel: "chrome", headless: true });
const page = await browser.newPage({
  viewport: { width: 390, height: 844 },
  isMobile: true,
  hasTouch: true,
});
try {
  page.on("response", async (response) => {
    if (response.url().startsWith(origin + "/api/") && response.status() >= 400)
      console.error(
        "HTTP",
        response.status(),
        new URL(response.url()).pathname,
        await response.text(),
      );
  });
  page.setDefaultTimeout(10000);
  page.on("dialog", (d) => d.accept());
  const button = (name) => page.getByRole("button", { name, exact: true });
  const label = (name) => page.getByLabel(name, { exact: true });
  const shown = async (text) =>
    page.getByText(text, { exact: true }).first().waitFor();
  await page.goto(origin);
  await label("Email").fill(process.env.SOBIO_TEST_EMAIL);
  await label("Password").fill(process.env.SOBIO_TEST_PASSWORD);
  await button("Sign in").click();
  await shown("Test household");
  await button("Plan").click();
  await label("Planned income").fill("3000.00");
  await label("Planned savings").fill("500.00");
  for (const [kind, name] of [
    ["category", "Groceries"],
    ["credit", "Gold card"],
    ["debit", "Household debit"],
  ]) {
    await label("Definition type").selectOption(kind);
    await label("Name").fill(name);
    await button("Add definition").click();
    await page.waitForFunction(
      () => document.querySelector('input[name="name"]')?.value === "",
    );
  }
  assert.equal(await label("Planned income").inputValue(), "3000.00");
  assert.equal(await label("Planned savings").inputValue(), "500.00");
  await label("Groceries").fill("100.00");
  await button("Save monthly budget").click();
  await shown("Monthly budget saved.");
  await button("Overview").click();
  await shown("$2,500.00");
  await button("＋ Quick add").click();
  await label("Amount").fill("80.00");
  await label("Category").selectOption({ label: "Groceries" });
  await label("Paid with").selectOption({ label: "Gold card · credit" });
  await label("Merchant (optional)").fill("Test market");
  await button("Record purchase").click();
  await shown("Test market");
  await page.reload();
  await shown("$2,420.00");
  await shown("Warning");
  await button("Activity").click();
  await button("Edit").click();
  await label("Amount").fill("100.01");
  await label("Paid with").selectOption({ label: "Household debit · debit" });
  await button("Save changes").click();
  await shown("Purchase updated.");
  await button("Report").click();
  await shown("Over Budget");
  assert.ok(
    (
      await page
        .locator(".reportRow")
        .filter({ hasText: "Household debit" })
        .innerText()
    ).includes("$100.01"),
  );
  assert.ok(
    (
      await page
        .locator(".reportRow")
        .filter({ hasText: "Gold card" })
        .innerText()
    ).includes("$0.00"),
  );
  await button("Activity").click();
  await button("Void").click();
  await shown("Purchase voided.");
  await button("History").click();
  await shown("Recorded · $80.00");
  await shown("Edited · $100.01");
  await shown("Voided · $100.01");
  await button("Report").click();
  await shown("$2,500.00");
  const download = page.waitForEvent("download");
  await button("Export household data").click();
  const backup = JSON.parse(
    await readFile(await (await download).path(), "utf8"),
  );
  assert.equal(backup.purchases.length, 3);
  assert.equal(backup.purchases[2].voided, true);
  assert.equal(backup.plans[0].income, "3000.00");
  assert.ok(
    backup.purchases.every((r) => r.household_id === backup.household.id),
  );
  assert.ok(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= window.innerWidth,
    ),
  );
  await button("Sign out").click();
  await button("Sign in").waitFor();
  console.log(
    "PASS mobile sign-in, setup, persistence after refresh, warning/over-budget, edit, void, audit, card/debit report, export and sign-out",
  );
} catch (error) {
  console.error(
    "Last screen:",
    await page.locator("h1").allTextContents(),
    await page.locator("[role=alert]").allTextContents(),
  );
  throw error;
} finally {
  await browser.close();
}
