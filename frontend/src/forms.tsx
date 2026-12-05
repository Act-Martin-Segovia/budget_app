import { useState, type FormEvent } from "react";
import {
  money,
  today,
  type Api,
  type Month,
  type Purchase,
  type Split,
} from "./model";

export type Common = {
  api: Api;
  data: Month;
  onSaved: (message: string, month?: string) => void;
};
const amountPattern = "(0|[1-9][0-9]{0,11})([.][0-9]{1,2})?";
export function Dollars({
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
export function useSubmit() {
  const [error, setError] = useState(""),
    [busy, setBusy] = useState(false);
  function submit(action: (fields: FormData) => Promise<void>) {
    return async (e: FormEvent<HTMLFormElement>) => {
      e.preventDefault();
      if (busy) return;
      const fields = new FormData(
        e.currentTarget,
        (e.nativeEvent as SubmitEvent).submitter,
      );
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
function cents(value: string): bigint | null {
  if (!/^(0|[1-9][0-9]{0,11})([.][0-9]{1,2})?$/.test(value)) return null;
  const [units, fraction = ""] = value.split(".");
  return BigInt(units) * 100n + BigInt(fraction.padEnd(2, "0"));
}
function displayCents(value: bigint) {
  const abs = value < 0n ? -value : value;
  return money(
    (value < 0n ? "-" : "") +
      String(abs / 100n) +
      "." +
      String(abs % 100n).padStart(2, "0"),
  );
}
function blankSplit(): Split {
  return {
    split_id: crypto.randomUUID(),
    category_id: "",
    subcategory_id: null,
    amount: "",
  };
}
function allocationKey(lines: Split[]): string {
  return JSON.stringify(
    lines
      .map((s) =>
        [s.category_id, s.subcategory_id ?? "", money(s.amount)].join("/"),
      )
      .sort(),
  );
}
export function usePurchaseAllocations(
  data: Month,
  edit?: Pick<Purchase, "amount" | "splits">,
) {
  const [amount, setAmount] = useState(edit?.amount ?? "");
  const [rows, setRows] = useState<Split[]>(
    () => edit?.splits ?? [blankSplit()],
  );
  const split = rows.length > 1;
  const lines = split ? rows : [{ ...rows[0], amount }];
  const total = cents(amount);
  const allocated = lines.reduce((sum, r) => sum + (cents(r.amount) ?? 0n), 0n);
  const valid =
    total !== null &&
    total > 0n &&
    total === allocated &&
    lines.every((r) => r.category_id && (cents(r.amount) ?? 0n) > 0n);
  function update(id: string, patch: Partial<Split>) {
    setRows((prev) =>
      prev.map((r) => (r.split_id === id ? { ...r, ...patch } : r)),
    );
  }
  const amountField = (
    <label>
      Amount
      <input
        name="amount"
        value={amount}
        onChange={(e) => setAmount(e.target.value)}
        inputMode="decimal"
        pattern={amountPattern}
        placeholder="0.00"
        required
      />
    </label>
  );
  const allocationFields = (
    <>
      {lines.map((r, i) => {
        const original = edit?.splits.find(
          (part) => part.split_id === r.split_id,
        );
        const subs = data.subcategories.filter(
          (sub) =>
            sub.category_id === r.category_id &&
            (!sub.archived || sub.id === original?.subcategory_id),
        );
        return (
          <fieldset className="allocation-row" key={r.split_id}>
            {split && <legend>Allocation {i + 1}</legend>}
            <div className="fields">
              <label>
                Category
                <select
                  aria-label={split ? "Category " + (i + 1) : "Category"}
                  value={r.category_id}
                  onChange={(e) =>
                    update(r.split_id, {
                      category_id: e.target.value,
                      subcategory_id: null,
                    })
                  }
                  required
                >
                  <option value="">Choose category</option>
                  {data.categories
                    .filter(
                      (c) => !c.archived || c.id === original?.category_id,
                    )
                    .map((c) => (
                      <option key={c.id} value={c.id}>
                        {c.name}
                      </option>
                    ))}
                </select>
              </label>
              {subs.length > 0 && (
                <label>
                  Subcategory (optional)
                  <select
                    aria-label={
                      split ? "Subcategory " + (i + 1) : "Subcategory"
                    }
                    value={r.subcategory_id ?? ""}
                    onChange={(e) =>
                      update(r.split_id, {
                        subcategory_id: e.target.value || null,
                      })
                    }
                  >
                    <option value="">No subcategory</option>
                    {subs.map((s) => (
                      <option key={s.id} value={s.id}>
                        {s.name}
                      </option>
                    ))}
                  </select>
                </label>
              )}
              {split && (
                <label>
                  Allocation amount
                  <input
                    inputMode="decimal"
                    aria-label={"Allocation amount " + (i + 1)}
                    value={r.amount}
                    onChange={(e) =>
                      update(r.split_id, { amount: e.target.value })
                    }
                    pattern={amountPattern}
                    required
                    placeholder="0.00"
                  />
                </label>
              )}
            </div>
            {split && (
              <button
                type="button"
                onClick={() =>
                  setRows(rows.filter((s) => s.split_id !== r.split_id))
                }
              >
                Remove allocation {i + 1}
              </button>
            )}
          </fieldset>
        );
      })}
      <button type="button" onClick={() => setRows([...lines, blankSplit()])}>
        {split ? "Add allocation" : "Split into categories"}
      </button>
      {split && (
        <p aria-live="polite">
          Allocated {displayCents(allocated)} · Unallocated{" "}
          {total === null ? "—" : displayCents(total - allocated)}
        </p>
      )}
    </>
  );
  return { amount, lines, valid, amountField, allocationFields };
}

export function PaymentField({
  data,
  selected,
}: {
  data: Month;
  selected?: string;
}) {
  return (
    <label>
      Paid with
      <select
        aria-label="Paid with"
        name="label"
        defaultValue={selected || ""}
        required
      >
        <option value="">Choose payment label</option>
        {data.labels
          .filter((l) => !l.archived || l.id === selected)
          .map((l) => (
            <option key={l.id} value={l.id}>
              {l.name} · {l.kind}
            </option>
          ))}
      </select>
    </label>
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
  const { amount, lines, valid, amountField, allocationFields } =
    usePurchaseAllocations(data, edit);
  return (
    <section className="panel">
      <h2>{edit ? "Edit purchase" : "Quick add"}</h2>
      <form
        onSubmit={submit(async (fields) => {
          if (!valid) return;
          const date = String(fields.get("date"));
          if (
            !edit &&
            data.purchases.some(
              (p) =>
                !p.voided &&
                p.purchased_on === date &&
                money(p.amount) === money(amount) &&
                allocationKey(p.splits) === allocationKey(lines) &&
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
            splits: lines,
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
          {amountField}
          <label>
            Purchase date
            <input
              name="date"
              type="date"
              defaultValue={edit?.purchased_on || today()}
              required
            />
          </label>
          <PaymentField data={data} selected={edit?.label_id} />
        </div>
        {allocationFields}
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
          <button disabled={busy || !valid} className="primary">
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
