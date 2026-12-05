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
  const dialog = page.getByRole("dialog");
  await dialog.waitFor();
  await button("Next").click();
  await button("Back").click();
  await button("Dismiss guide").click();
  await dialog.waitFor({ state: "hidden" });
  await page.reload();
  await shown("Test household");
  assert.equal(await dialog.count(), 0);
  await button("Help / Setup guide").click();
  await button("Configure income").click();
  await label("Planned income").fill("3000.00");
  async function add(section, name, action, kind) {
    const form = page.locator("#" + section + " > form");
    if (kind) await form.getByLabel("Payment type").selectOption(kind);
    await form.getByLabel("Name", { exact: true }).fill(name);
    await form.getByRole("button", { name: action, exact: true }).click();
    await page
      .locator("#" + section + " .definition-row strong")
      .filter({ hasText: name })
      .waitFor();
  }
  await add("spending", "Groceries", "Add spending category");
  await add("savings", "Vacation", "Add savings category");
  await add("savings", "General Savings", "Add savings category");
  await add("labels", "Gold card", "Add payment label", "credit");
  await add("labels", "Household debit", "Add payment label", "debit");
  assert.equal(await label("Planned income").inputValue(), "3000.00");
  await label("Groceries").fill("100.00");
  await label("Vacation target").fill("200.00");
  await label("General Savings target").fill("300.00");
  await button("Save monthly budget").click();
  await shown("Monthly budget saved.");
  await page.reload();
  await shown("Test household");
  await button("Plan").click();
  for (const name of [
    "Gold card",
    "Household debit",
    "Groceries",
    "Vacation",
    "General Savings",
  ])
    await page
      .locator(".definition-row strong")
      .filter({ hasText: name })
      .first()
      .waitFor();
  await button("Overview").click();
  await shown("$2,500.00");
  await button("＋ Quick add").click();
  await button("Savings contribution").click();
  await label("Savings category").selectOption({ label: "Vacation" });
  await label("Amount").fill("100.00");
  await page
    .getByLabel("I confirm this contribution actually occurred.")
    .check();
  await button("Save contribution").click();
  await shown("Contribution saved.");
  await button("Overview").click();
  await shown("$2,500.00");
  await shown("$100.00 contributed / $200.00 target");
  await button("Help / Setup guide").click();
  while (
    await dialog.getByRole("button", { name: "Next", exact: true }).count()
  )
    await button("Next").click();
  await button("Finish setup").click();
  await shown("Household setup complete.");
  await button("Plan").click();
  await label("Vacation target").fill("300.00");
  await button("Save monthly budget").click();
  await shown("Monthly budget saved.");
  await button("Overview").click();
  await shown("$2,400.00");
  await button("Activity").click();
  const savingsPanel = page.locator("section.panel").filter({
    has: page.getByRole("heading", {
      name: "Savings contributions",
      exact: true,
    }),
  });
  await savingsPanel.getByRole("button", { name: "Edit", exact: true }).click();
  await label("Amount").fill("400.00");
  await page
    .getByLabel("I confirm this contribution actually occurred.")
    .check();
  await button("Save contribution").click();
  await shown("Contribution saved.");
  await button("Overview").click();
  await shown("133%");
  await shown("$400.00 contributed / $300.00 target");
  await button("Activity").click();
  await savingsPanel.getByRole("button", { name: "Void", exact: true }).click();
  await shown("Entry voided.");
  await savingsPanel
    .getByRole("button", { name: "History", exact: true })
    .click();
  await shown("Voided · $400.00");
  await button("Overview").click();
  await shown("$2,400.00");
  await button("＋ Quick add").click();
  await label("Amount").fill("80.00");
  await label("Category").selectOption({ label: "Groceries" });
  await label("Paid with").selectOption({ label: "Gold card · credit" });
  await label("Merchant (optional)").fill("Test market");
  await button("Record purchase").click();
  await shown("Test market");
  await page.reload();
  await shown("$2,320.00");
  await shown("Warning");
  await button("Activity").click();
  const purchases = page.locator("section.panel").filter({
    has: page.getByRole("heading", { name: "Purchase history", exact: true }),
  });
  await purchases.getByRole("button", { name: "Edit", exact: true }).click();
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
  await purchases.getByRole("button", { name: "Edit", exact: true }).click();
  await label("Amount").fill("100.00");
  await label("Paid with").selectOption({ label: "Gold card · credit" });
  await button("Save changes").click();
  await shown("Purchase updated.");
  await button("Record reimbursement").click();
  await label("Amount").fill("40.00");
  await label("Received on").selectOption({ label: "Household debit" });
  await button("Save credit").click();
  await shown("Credit recorded.");
  await button("Report").click();
  await shown(
    "$100.00 gross purchases less $40.00 received credits = $60.00 net spending.",
  );
  const card = page.locator(".reportRow").filter({ hasText: "Gold card" });
  assert.ok((await card.innerText()).includes("$100.00 purchases"));
  await button("Activity").click();
  const creditPanel = page.locator("section.panel").filter({
    has: page.getByRole("heading", {
      name: "Refunds & reimbursements",
      exact: true,
    }),
  });
  await creditPanel.getByRole("button", { name: "Edit", exact: true }).click();
  const oldMonth = await label("Month").inputValue(),
    nextDate = new Date(oldMonth + "-15T12:00:00Z");
  nextDate.setUTCMonth(nextDate.getUTCMonth() + 1);
  const receipt = nextDate.toISOString().slice(0, 10);
  await label("Receipt date").fill(receipt);
  await button("Save credit").click();
  await shown("Credit recorded.");
  await button("Report").click();
  await shown(
    "$0.00 gross purchases less $40.00 received credits = −$40.00 net spending.",
  );
  await button("Activity").click();
  await creditPanel.getByRole("button", { name: "Void", exact: true }).click();
  await shown("Entry voided.");
  const previousMonthLoaded = page.waitForResponse(
    (r) => r.url().endsWith("/api/months/" + oldMonth) && r.ok(),
  );
  await label("Month").fill(oldMonth);
  await previousMonthLoaded;
  await shown("Test market");
  await purchases.getByRole("button", { name: "Void", exact: true }).click();
  await shown("Purchase voided.");
  await purchases.getByRole("button", { name: "History", exact: true }).click();
  await shown("Recorded · $80.00");
  await shown("Edited · $100.01");
  await shown("Voided · $100.00");
  await button("Report").click();
  await shown("$2,400.00");
  await button("Overview").click();
  await button("＋ Quick add").click();
  await button("Savings contribution").click();
  await label("Savings category").selectOption({ label: "Vacation" });
  await label("Amount").fill("10.00");
  await page
    .getByLabel("I confirm this contribution actually occurred.")
    .check();
  await page.getByLabel("Also change this category’s monthly target").check();
  await label("New monthly target").fill("325.00");
  await page
    .getByLabel("I confirm both the target change and the contribution.")
    .check();
  await button("Save contribution").click();
  await shown("Contribution saved.");
  await button("Report").click();
  await shown("$2,375.00");
  await shown("$10.00 contributed / $325.00 target");
  const download = page.waitForEvent("download");
  await button("Export household data").click();
  const backup = JSON.parse(
    await readFile(await (await download).path(), "utf8"),
  );
  assert.equal(backup.purchases.length, 4);
  assert.equal(backup.purchases.at(-1).voided, true);
  assert.equal(backup.contributions.length, 4);
  assert.equal(backup.credits.length, 3);
  assert.equal(backup.targets.length, 6);
  assert.equal(backup.plans[0].income, "3000.00");
  assert.ok(
    backup.purchases.every((r) => r.household_id === backup.household.id),
  );
  assert.ok(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= window.innerWidth,
    ),
  );
  await button("Plan").click();
  await add("spending", "Baby expenses", "Add spending category");
  await add("labels", "RBC Visa", "Add payment label", "credit");
  await page.getByText("Add subcategory", { exact: true }).click();
  await label("Parent category").selectOption({ label: "Baby expenses" });
  await label("Subcategory name").fill("Diapers");
  await button("Save subcategory").click();
  await shown("Subcategory added.");
  await button("Overview").click();
  await button("＋ Quick add").click();
  await label("Amount").fill("500.00");
  await label("Category").selectOption({ label: "Groceries" });
  await label("Paid with").selectOption({ label: "RBC Visa · credit" });
  await label("Merchant (optional)").fill("Walmart");
  await button("Record purchase").click();
  await shown("Purchase recorded.");
  await button("Activity").click();
  const walmart = purchases.locator("article").filter({ hasText: "Walmart" });
  await walmart.getByRole("button", { name: "Edit", exact: true }).click();
  await button("Split into categories").click();
  await label("Category 2").selectOption({ label: "Baby expenses" });
  await label("Subcategory 2").selectOption({ label: "Diapers" });
  await label("Allocation amount 1").fill("400.00");
  await label("Allocation amount 2").fill("99.99");
  await shown("Allocated $499.99 · Unallocated $0.01");
  assert.ok(await button("Save changes").isDisabled());
  await label("Allocation amount 2").fill("100.00");
  await shown("Allocated $500.00 · Unallocated $0.00");
  await button("Save changes").click();
  await shown("Purchase updated.");
  await page.reload();
  await button("Activity").click();
  await walmart.getByText("Baby expenses / Diapers", { exact: true }).waitFor();
  await walmart.getByRole("button", { name: "History", exact: true }).click();
  await shown("Recorded · $500.00");
  await shown("Edited · $500.00");
  await button("Report").click();
  await shown(
    "$500.00 gross purchases less $0.00 received credits = $500.00 net spending.",
  );
  assert.match(
    await page
      .locator(".reportRow")
      .filter({ hasText: "RBC Visa" })
      .innerText(),
    /\$500\.00 purchases/,
  );
  await button("Activity").click();
  await walmart.getByRole("button", { name: "Record reimbursement" }).click();
  await label("Purchase allocation").selectOption({
    label: "Baby expenses / Diapers · $100.00",
  });
  await label("Credit type").selectOption("refund");
  await label("Amount").fill("30.00");
  await label("Received on").selectOption({ label: "RBC Visa" });
  await button("Save credit").click();
  await shown("Credit recorded.");
  await button("Report").click();
  await shown(
    "$500.00 gross purchases less $30.00 received credits = $470.00 net spending.",
  );
  assert.match(
    await page
      .locator(".category")
      .filter({ hasText: "Baby expenses" })
      .innerText(),
    /\$70\.00 spent/,
  );
  assert.match(
    await page
      .locator(".category")
      .filter({ hasText: "Groceries" })
      .innerText(),
    /\$400\.00 spent/,
  );
  const splitDownload = page.waitForEvent("download");
  await button("Export household data").click();
  const splitBackup = JSON.parse(
    await readFile(await (await splitDownload).path(), "utf8"),
  );
  const revisions = splitBackup.purchases.filter(
    (p) => p.merchant === "Walmart",
  );
  assert.equal(revisions.length, 2);
  assert.deepEqual(
    revisions.map((p) => p.splits.map((s) => s.amount)),
    [["500.00"], ["400.00", "100.00"]],
  );
  const refund = splitBackup.credits.find(
    (c) => c.purchase_id === revisions[0].id,
  );
  assert.equal(refund.split_id, revisions[1].splits[1].split_id);
  assert.equal(refund.amount, "-30.00");
  console.log(
    "PASS mobile single-to-split conversion, exact validation, subcategory, revision history, per-split refund, gross/net report and export",
  );
  await button("Overview").click();
  await button("＋ Quick add").click();
  await label("Amount").fill("0.30");
  await button("Split into categories").click();
  await label("Category 1").selectOption({ label: "Groceries" });
  await label("Allocation amount 1").fill("0.10");
  await label("Category 2").selectOption({ label: "Baby expenses" });
  await label("Allocation amount 2").fill("0.20");
  await label("Paid with").selectOption({ label: "RBC Visa · credit" });
  await label("Merchant (optional)").fill("Cent test");
  await button("Record purchase").click();
  await shown("Purchase recorded.");
  await button("Activity").click();
  const centPurchase = purchases
    .locator("article")
    .filter({ hasText: "Cent test" });
  await centPurchase.getByRole("button", { name: "Void", exact: true }).click();
  await shown("Purchase voided.");
  await centPurchase
    .getByRole("button", { name: "History", exact: true })
    .click();
  await shown("Voided · $0.30");
  assert.equal(
    await centPurchase
      .locator("li")
      .filter({ hasText: "Voided · $0.30" })
      .locator(".split-breakdown li")
      .count(),
    2,
  );
  await button("Plan").click();
  const recurring = page.locator("#recurring");
  await recurring
    .getByLabel("Timezone", { exact: true })
    .fill("America/Regina");
  await button("Save timezone").click();
  await shown("Household timezone saved.");
  await button("Add recurring expense").click();
  const scheduledDate = await label("Start date").inputValue();
  await label("Description or merchant").fill("Weekly review fixture");
  await label("Amount").fill("10.00");
  await label("Category").selectOption({ label: "Groceries" });
  await label("Paid with").selectOption({ label: "RBC Visa · credit" });
  await label("Frequency").selectOption("weekly");
  await button("Save recurring rule").click();
  await shown("Recurring rule saved.");
  await button("Overview").click();
  await shown("Recurring expenses to review");
  await button("Edit pending expense").click();
  await label("Amount").fill("12.50");
  await button("Save pending details").click();
  await shown("Pending expense updated.");
  await button("Confirm").click();
  await shown("Recurring expense posted.");
  await page.reload();
  await shown("Test household");
  assert.equal(await button("Confirm").count(), 0);
  await label("Month").fill(scheduledDate.slice(0, 7));
  await button("Activity").click();
  const recurringPurchase = purchases
    .locator("article")
    .filter({ hasText: "Weekly review fixture" });
  await recurringPurchase.waitFor();
  assert.equal(await recurringPurchase.count(), 1);
  assert.match(await recurringPurchase.innerText(), /\$12\.50/);
  await button("Plan").click();
  const recurringRule = recurring
    .locator("article")
    .filter({ hasText: "Weekly review fixture" });
  assert.match(await recurringRule.innerText(), /\$10\.00/);
  await recurringRule
    .getByRole("button", { name: "Pause", exact: true })
    .click();
  await shown("Recurring rule status updated.");
  await recurringRule
    .getByRole("button", { name: "Resume", exact: true })
    .click();
  await shown("Recurring rule status updated.");
  await recurringRule
    .getByRole("button", { name: "End rule", exact: true })
    .click();
  await shown("Recurring rule status updated.");
  await recurringRule.getByText(/Ended/).waitFor();
  await button("Report").click();
  const recurringDownload = page.waitForEvent("download");
  await button("Export household data").click();
  const recurringBackup = JSON.parse(
    await readFile(await (await recurringDownload).path(), "utf8"),
  );
  assert.equal(recurringBackup.format, "sobio-personal-v4");
  assert.equal(recurringBackup.recurring_timezone, "America/Regina");
  const exportedRule = recurringBackup.recurring_rules.find(
    (rule) => rule.merchant === "Weekly review fixture",
  );
  assert.equal(exportedRule.status, "ended");
  const [exportedOccurrence] = recurringBackup.recurring_occurrences.filter(
    (occurrence) => occurrence.rule_id === exportedRule.id,
  );
  assert.equal(exportedOccurrence.resolution, "confirm");
  const matchingPurchases = recurringBackup.purchases.filter(
    (purchase) => purchase.id === exportedOccurrence.purchase_id,
  );
  assert.equal(matchingPurchases.length, 1);
  assert.equal(
    matchingPurchases[0].version,
    exportedOccurrence.purchase_version,
  );
  assert.equal(matchingPurchases[0].amount, "12.50");
  console.log(
    "PASS mobile recurring setup, pending edit, confirm, refresh, pause, resume, end and export",
  );
  await button("Sign out").click();
  await button("Sign in").waitFor();
  console.log(
    "PASS mobile sign-in, guide dismissal/reopening/completion, definitions after refresh, targets, confirmed savings, edits and voids, cross-month reimbursement, gross/net label reporting, history, export and sign-out",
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
