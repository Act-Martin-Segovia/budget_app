import { useState } from "react";
import {
  PaymentField,
  usePurchaseAllocations,
  useSubmit,
  type Common,
} from "./forms";
import {
  money,
  splitName,
  type Month,
  type Purchase,
  type Split,
} from "./model";

type ExpenseDetails = {
  id: string;
  version: number;
  merchant: string;
  amount: string;
  label_id: string;
  allocations: Split[];
};
type Rule = ExpenseDetails & {
  starts_on: string;
  frequency: "weekly" | "monthly";
  anchor_day: number | null;
  mode: "automatic" | "confirmation";
  status: "active" | "paused" | "ended";
  next_on: string | null;
};
type Pending = ExpenseDetails & {
  scheduled_on: string;
  needs_attention: boolean;
};
export type RecurringState = {
  timezone: string | null;
  today: string | null;
  rules: Rule[];
  pending: Pending[];
};

function ExpenseEditor({
  api,
  data,
  onSaved,
  today,
  rule,
  occurrence,
  cancel,
}: Common & {
  today: string;
  rule?: Rule;
  occurrence?: Pending;
  cancel: () => void;
}) {
  const expense = occurrence ?? rule;
  const [id] = useState(() => expense?.id ?? crypto.randomUUID());
  const [frequency, setFrequency] = useState(rule?.frequency ?? "monthly");
  const [start, setStart] = useState(rule?.starts_on ?? today);
  const [anchor, setAnchor] = useState(rule?.anchor_day?.toString() ?? "");
  const { amount, lines, valid, amountField, allocationFields } =
    usePurchaseAllocations(
      data,
      expense && { amount: expense.amount, splits: expense.allocations },
    );
  const { submit, busy, feedback } = useSubmit();
  return (
    <form
      onSubmit={submit(async (fields) => {
        if (!valid) return;
        const details = {
          expected_version: expense?.version ?? 0,
          description: String(fields.get("description")).trim(),
          expense_amount: amount,
          paid_with: fields.get("label"),
          parts: lines,
        };
        if (occurrence) {
          await api("recurring/occurrences/" + id, "PUT", details);
        } else {
          await api("recurring/rules/" + id, "PUT", {
            ...details,
            start_date: start,
            cadence: frequency,
            monthly_day:
              frequency === "monthly"
                ? Number(anchor || start.slice(-2))
                : null,
            posting_mode: fields.get("mode"),
          });
        }
        cancel();
        onSaved(
          occurrence ? "Pending expense updated." : "Recurring rule saved.",
        );
      })}
    >
      <h3>
        {occurrence
          ? "Edit pending expense"
          : rule
            ? "Edit recurring rule"
            : "New recurring rule"}
      </h3>
      <label>
        Description or merchant
        <input
          name="description"
          maxLength={160}
          required
          defaultValue={expense?.merchant}
        />
      </label>
      <div className="fields">
        {amountField}
        <PaymentField data={data} selected={expense?.label_id} />
      </div>
      {allocationFields}
      {!occurrence && (
        <>
          <div className="fields">
            <label>
              Start date
              <input
                type="date"
                required
                min={rule && start === rule.starts_on ? undefined : today}
                value={start}
                onChange={(e) => setStart(e.target.value)}
              />
            </label>
            <label>
              Frequency
              <select
                aria-label="Frequency"
                value={frequency}
                onChange={(e) =>
                  setFrequency(
                    e.target.value === "weekly" ? "weekly" : "monthly",
                  )
                }
              >
                <option value="weekly">Weekly</option>
                <option value="monthly">Monthly</option>
              </select>
            </label>
            {frequency === "monthly" && (
              <label>
                Monthly anchor day
                <input
                  type="number"
                  min={1}
                  max={31}
                  step={1}
                  value={anchor}
                  placeholder={String(Number(start.slice(-2)) || "")}
                  onChange={(e) => setAnchor(e.target.value)}
                />
              </label>
            )}
          </div>
          {frequency === "monthly" && (
            <small>
              The first expense uses the start date. Later months use the anchor
              day, or the last day of shorter months.
            </small>
          )}
          <label>
            Posting mode
            <select
              aria-label="Posting mode"
              name="mode"
              defaultValue={rule?.mode ?? "confirmation"}
            >
              <option value="confirmation">Requires confirmation</option>
              <option value="automatic">Automatic</option>
            </select>
          </label>
          <small>
            Automatic expenses post when someone with edit access opens Sobio.
            Confirmation keeps each expense pending until reviewed.
          </small>
        </>
      )}
      {feedback}
      <div className="actions">
        <button className="primary" disabled={!valid || busy}>
          {occurrence ? "Save pending details" : "Save recurring rule"}
        </button>
        <button type="button" onClick={cancel}>
          Cancel
        </button>
      </div>
    </form>
  );
}

function RecordedPurchasePicker({
  api,
  date,
  buttonLabel,
  onLink,
}: {
  api: Common["api"];
  date: string;
  buttonLabel: string;
  onLink: (purchase: string) => Promise<void>;
}) {
  const [purchases, setPurchases] = useState<Purchase[] | null>(null);
  const { submit, busy, feedback } = useSubmit();
  return (
    <form
      onSubmit={submit(async (fields) => {
        if (purchases === null) {
          const month = await api<Month>("months/" + date.slice(0, 7));
          setPurchases(
            month.purchases.filter((p) => !p.voided && p.purchased_on === date),
          );
        } else {
          await onLink(String(fields.get("purchase")));
        }
      })}
    >
      {purchases === null ? (
        <button disabled={busy}>{buttonLabel}</button>
      ) : (
        <>
          {purchases.length ? (
            <label>
              Recorded purchase on {date}
              <select name="purchase" required defaultValue="">
                <option value="" disabled>
                  Choose a purchase
                </option>
                {purchases.map((p) => (
                  <option key={p.id} value={p.id}>
                    {p.merchant || "Purchase"} · {money(p.amount)}
                  </option>
                ))}
              </select>
            </label>
          ) : (
            <p>No purchases recorded on {date}.</p>
          )}
          <div className="actions compact">
            {!!purchases.length && (
              <button disabled={busy}>Link purchase</button>
            )}
            <button type="button" onClick={() => setPurchases(null)}>
              Cancel link
            </button>
          </div>
        </>
      )}
      {feedback}
    </form>
  );
}

export function RecurringPlan({
  state,
  ...common
}: Common & { state: RecurringState }) {
  const { api, data, onSaved } = common;
  const [editing, setEditing] = useState<Rule | "new" | null>(null);
  const { submit, busy, feedback } = useSubmit();
  const canWrite = data.role !== "viewer";
  const ready =
    data.categories.some((c) => !c.archived) &&
    data.labels.some((l) => !l.archived);
  return (
    <section className="panel" id="recurring">
      <h2>Recurring Expenses</h2>
      <p>
        Schedules start today or on a future date in the household timezone.
        Sobio catches up on missed active dates and skips paused dates.
      </p>
      {data.role === "owner" ? (
        <details open={!state.timezone}>
          <summary>
            {state.timezone
              ? "Household timezone · " + state.timezone
              : "Set the household timezone"}
          </summary>
          <form
            onSubmit={submit(async (fields) => {
              await api("recurring/timezone", "PUT", {
                zone: String(fields.get("zone")).trim(),
              });
              onSaved("Household timezone saved.");
            })}
          >
            <label>
              Timezone
              <input
                name="zone"
                required
                maxLength={128}
                defaultValue={
                  state.timezone ??
                  Intl.DateTimeFormat().resolvedOptions().timeZone
                }
              />
            </label>
            <button disabled={busy}>Save timezone</button>
          </form>
        </details>
      ) : (
        !state.timezone && (
          <p>A household owner needs to set the timezone first.</p>
        )
      )}
      {!state.rules.length && <p>No recurring expenses yet.</p>}
      {state.rules.map((rule) => (
        <article className="purchase" key={rule.id}>
          <div className="line">
            <strong>{rule.merchant}</strong>
            <b>{money(rule.amount)}</b>
          </div>
          <div>
            {rule.frequency === "weekly"
              ? "Weekly"
              : "Monthly · day " + rule.anchor_day}{" "}
            · {data.labels.find((l) => l.id === rule.label_id)?.name}
          </div>
          <small>
            {rule.mode === "automatic" ? "Automatic" : "Requires confirmation"}{" "}
            ·{" "}
            {rule.status === "active"
              ? "Active"
              : rule.status === "paused"
                ? "Paused"
                : "Ended"}
            {rule.next_on && " · Next " + rule.next_on}
          </small>
          {canWrite && rule.status !== "ended" && (
            <form
              className="actions compact"
              onSubmit={submit(async (fields) => {
                if (
                  fields.get("status") === "ended" &&
                  !window.confirm(
                    "End this recurring rule? Existing purchases and pending expenses will be kept.",
                  )
                )
                  return;
                await api("recurring/rules/" + rule.id + "/status", "PUT", {
                  expected_version: rule.version,
                  new_status: fields.get("status"),
                });
                setEditing(null);
                onSaved("Recurring rule status updated.");
              })}
            >
              <button
                type="button"
                disabled={busy}
                onClick={() => setEditing(rule)}
              >
                Edit rule
              </button>
              <button
                name="status"
                value={rule.status === "active" ? "paused" : "active"}
                disabled={busy}
              >
                {rule.status === "active" ? "Pause" : "Resume"}
              </button>
              <button name="status" value="ended" disabled={busy}>
                End rule
              </button>
            </form>
          )}
          {canWrite && rule.next_on && (
            <RecordedPurchasePicker
              key={rule.next_on}
              api={api}
              date={rule.next_on}
              buttonLabel="Link purchase to next date"
              onLink={async (purchase) => {
                await api("recurring/rules/" + rule.id + "/link", "POST", {
                  expected_version: rule.version,
                  scheduled_date: rule.next_on,
                  existing_purchase: purchase,
                });
                onSaved("Recorded purchase linked.");
              }}
            />
          )}
          {state.today && editing !== "new" && editing?.id === rule.id && (
            <ExpenseEditor
              {...common}
              today={state.today}
              rule={editing}
              cancel={() => setEditing(null)}
            />
          )}
        </article>
      ))}
      {feedback}
      {canWrite && state.today && !ready && (
        <p>
          Add an active spending category and payment label to create a rule.
        </p>
      )}
      {canWrite && state.today && ready && !editing && (
        <button onClick={() => setEditing("new")}>Add recurring expense</button>
      )}
      {state.today && editing === "new" && (
        <ExpenseEditor
          {...common}
          today={state.today}
          cancel={() => setEditing(null)}
        />
      )}
    </section>
  );
}

export function PendingExpenses({
  state,
  ...common
}: Common & { state: RecurringState }) {
  const { api, data, onSaved } = common;
  const [editing, setEditing] = useState("");
  const { submit, busy, feedback } = useSubmit();
  if (!state.pending.length) return null;
  return (
    <section className="panel">
      <h2>Recurring expenses to review</h2>
      <p>
        Pending expenses stay out of spending totals until confirmed. Link a
        purchase if you already recorded it.
      </p>
      {state.pending.map((item) => (
        <article className="purchase" key={item.id}>
          <div className="line">
            <strong>{item.merchant}</strong>
            <b>{money(item.amount)}</b>
          </div>
          <small>
            {item.scheduled_on} ·{" "}
            {data.labels.find((l) => l.id === item.label_id)?.name}
          </small>
          <ul className="split-breakdown">
            {item.allocations.map((part) => (
              <li key={part.split_id}>
                <span>{splitName(data, part)}</span>
                <span>{money(part.amount)}</span>
              </li>
            ))}
          </ul>
          {item.needs_attention && (
            <p className="callout">
              Automatic posting needs review. Check the payment label and
              categories before confirming.
            </p>
          )}
          {editing === item.id && state.today && (
            <ExpenseEditor
              {...common}
              occurrence={item}
              today={state.today}
              cancel={() => setEditing("")}
            />
          )}
          {data.role !== "viewer" && (
            <>
              <form
                className="actions compact"
                onSubmit={submit(async (fields) => {
                  const action = fields.get("action");
                  await api(
                    "recurring/occurrences/" + item.id + "/resolve",
                    "POST",
                    {
                      expected_version: item.version,
                      action,
                    },
                  );
                  setEditing("");
                  onSaved(
                    action === "skip"
                      ? "Recurring expense skipped."
                      : "Recurring expense posted.",
                  );
                })}
              >
                <button
                  className="primary"
                  name="action"
                  value="confirm"
                  disabled={busy || editing === item.id}
                >
                  Confirm
                </button>
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => setEditing(item.id)}
                >
                  Edit pending expense
                </button>
                <button name="action" value="skip" disabled={busy}>
                  Skip
                </button>
              </form>
              <RecordedPurchasePicker
                api={api}
                date={item.scheduled_on}
                buttonLabel="Use recorded purchase"
                onLink={async (purchase) => {
                  await api(
                    "recurring/occurrences/" + item.id + "/resolve",
                    "POST",
                    {
                      expected_version: item.version,
                      action: "link",
                      existing_purchase: purchase,
                    },
                  );
                  onSaved("Recorded purchase linked.");
                }}
              />
            </>
          )}
        </article>
      ))}
      {feedback}
    </section>
  );
}
