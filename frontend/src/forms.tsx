import { useState, type FormEvent } from "react";
import { money, today, type Api, type Month, type Purchase } from "./model";

type Common = {
  api: Api;
  data: Month;
  onSaved: (message: string, month?: string) => void;
};
const amountPattern = "(0|[1-9][0-9]{0,11})([.][0-9]{1,2})?";
function Dollars({
  name,
  initial = "",
  caption,
}: {
  name: string;
  initial?: string;
  caption: string;
}) {
  return (
    <label>
      {caption}
      <input
        name={name}
        defaultValue={initial}
        inputMode="decimal"
        pattern={amountPattern}
        placeholder="0.00"
        required
      />
    </label>
  );
}
function useSubmit() {
  const [error, setError] = useState(""),
    [busy, setBusy] = useState(false);
  function submit(action: (fields: FormData) => Promise<void>) {
    return async (e: FormEvent<HTMLFormElement>) => {
      e.preventDefault();
      if (busy) return;
      const fields = new FormData(e.currentTarget);
      setBusy(true);
      setError("");
      try {
        await action(fields);
      } catch (err) {
        setError(err instanceof Error ? err.message : "Save failed.");
      } finally {
        setBusy(false);
      }
    };
  }
  return { submit, busy, feedback: error && <p role="alert">{error}</p> };
}
export function PlanForm({
  api,
  data,
  month,
  onSaved,
}: Common & { month: string }) {
  const { submit, busy, feedback } = useSubmit();
  const plan = data.plan;
  return (
    <section className="panel">
      <h2>Monthly budget</h2>
      <form
        onSubmit={submit(async (fields) => {
          const allocations = Object.fromEntries(
            data.categories.map((c) => [
              c.id,
              String(fields.get(c.id) ?? c.budget),
            ]),
          );
          await api("months/" + month + "/plan", "PUT", {
            expected_version: plan?.version ?? 0,
            planned_income: fields.get("income"),
            planned_savings: fields.get("savings"),
            allocations,
          });
          onSaved("Monthly budget saved.");
        })}
      >
        <div className="fields">
          <Dollars
            caption="Planned income"
            name="income"
            initial={plan?.income}
          />
          <Dollars
            caption="Planned savings"
            name="savings"
            initial={plan?.savings}
          />
        </div>
        <h3>Category budgets</h3>
        {data.categories.length === 0 && (
          <p>Add your spending categories below.</p>
        )}
        <div className="fields">
          {data.categories.map((c) => (
            <Dollars
              key={c.id}
              name={c.id}
              caption={c.name + (c.archived ? " (archived)" : "")}
              initial={c.budget}
            />
          ))}
        </div>
        {feedback}
        <button disabled={busy} className="primary">
          Save monthly budget
        </button>
      </form>
    </section>
  );
}
export function DefinitionForm({
  api,
  onSaved,
}: {
  api: Api;
  onSaved: Common["onSaved"];
}) {
  const { submit, busy, feedback } = useSubmit();
  return (
    <section className="panel">
      <h2>Categories &amp; payment labels</h2>
      <form
        onSubmit={submit(async (f) => {
          await api("definitions", "POST", {
            kind: f.get("kind"),
            name: f.get("name"),
          });
          onSaved("Definition added.");
        })}
      >
        <div className="fields">
          <label>
            Definition type
            <select aria-label="Definition type" name="kind">
              <option value="category">Spending category</option>
              <option value="credit">Credit card</option>
              <option value="debit">Debit account</option>
            </select>
          </label>
          <label>
            Name
            <input name="name" maxLength={80} required />
          </label>
        </div>
        {feedback}
        <button disabled={busy}>Add definition</button>
      </form>
    </section>
  );
}
export function PurchaseForm({
  api,
  data,
  onSaved,
  edit,
  cancel,
}: Common & { edit?: Purchase; cancel: () => void }) {
  const { submit, busy, feedback } = useSubmit();
  const [id] = useState(() => edit?.id || crypto.randomUUID());
  return (
    <section className="panel">
      <h2>{edit ? "Edit purchase" : "Quick add"}</h2>
      <form
        onSubmit={submit(async (fields) => {
          const amount = String(fields.get("amount")),
            date = String(fields.get("date"));
          if (
            !edit &&
            data.purchases.some(
              (p) =>
                !p.voided &&
                p.purchased_on === date &&
                money(p.amount) === money(amount) &&
                p.category_id === fields.get("category") &&
                p.label_id === fields.get("label"),
            ) &&
            !window.confirm(
              "A similar purchase exists. Save this as a separate purchase?",
            )
          )
            return;
          await api("purchases/" + id, "PUT", {
            expected_version: edit?.version ?? 0,
            purchase_date: date,
            purchase_amount: amount,
            category: fields.get("category"),
            paid_with: fields.get("label"),
            merchant_name: fields.get("merchant"),
            note: fields.get("notes"),
          });
          onSaved(
            edit ? "Purchase updated." : "Purchase recorded.",
            date.slice(0, 7),
          );
        })}
      >
        <div className="fields">
          <Dollars name="amount" caption="Amount" initial={edit?.amount} />
          <label>
            Purchase date
            <input
              name="date"
              type="date"
              defaultValue={edit?.purchased_on || today()}
              required
            />
          </label>
          <label>
            Category
            <select
              aria-label="Category"
              name="category"
              defaultValue={edit?.category_id || ""}
              required
            >
              <option value="">Choose category</option>
              {data.categories
                .filter((c) => !c.archived || c.id === edit?.category_id)
                .map((c) => (
                  <option key={c.id} value={c.id}>
                    {c.name}
                  </option>
                ))}
            </select>
          </label>
          <label>
            Paid with
            <select
              aria-label="Paid with"
              name="label"
              defaultValue={edit?.label_id || ""}
              required
            >
              <option value="">Choose payment label</option>
              {data.labels.map((l) => (
                <option key={l.id} value={l.id}>
                  {l.name} · {l.kind}
                </option>
              ))}
            </select>
          </label>
        </div>
        <label>
          Merchant (optional)
          <input
            name="merchant"
            maxLength={160}
            defaultValue={edit?.merchant}
          />
        </label>
        <label>
          Notes (optional)
          <textarea name="notes" maxLength={2000} defaultValue={edit?.notes} />
        </label>
        {feedback}
        <div className="actions">
          <button disabled={busy} className="primary">
            {edit ? "Save changes" : "Record purchase"}
          </button>
          <button type="button" onClick={cancel}>
            Cancel
          </button>
        </div>
      </form>
    </section>
  );
}
