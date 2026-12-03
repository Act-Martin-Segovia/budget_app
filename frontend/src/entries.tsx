import { useRef, useState } from "react";
import { Dollars, useSubmit, type Common } from "./forms";
import {
  money,
  splitName,
  today,
  type Contribution,
  type Credit,
  type Purchase,
  type Entry,
  type Month,
} from "./model";
type CreditedPurchase = Pick<
  Purchase,
  "id" | "purchased_on" | "merchant" | "splits"
>;
export type EntryEditor =
  | { kind: "contribution"; entry?: Contribution }
  | { kind: "credit"; purchase: CreditedPurchase; entry?: Credit };
export function EntryForm({
  data,
  api,
  onSaved,
  editor,
  cancel,
  month,
}: Common & { editor: EntryEditor; cancel: () => void; month: string }) {
  const { busy, feedback, submit } = useSubmit();
  const edit = editor.entry,
    saving = editor.kind === "contribution";
  const [id] = useState(() => edit?.id || crypto.randomUUID()),
    [combined, setCombined] = useState(false);
  const [date, setDate] = useState(edit?.date || today());
  const last = useRef({ payload: "", id: "" });
  return (
    <section className="panel">
      <h2>
        {saving
          ? edit
            ? "Edit contribution"
            : "Savings contribution"
          : edit
            ? "Edit credit"
            : "Record reimbursement or refund"}
      </h2>
      {editor.kind === "credit" && (
        <p>
          Linked purchase · {editor.purchase.merchant || "Expense"} ·{" "}
          {editor.purchase.purchased_on}
        </p>
      )}
      <form
        onSubmit={submit(async (fields) => {
          const payload = saving
            ? {
                goal: fields.get("goal"),
                confirmed: fields.get("confirmed") === "on",
                confirm_target_change:
                  combined && fields.get("confirm_target") === "on",
                new_target: combined ? fields.get("target") : null,
                plan_version: combined ? data.plan?.version : null,
              }
            : {
                purchase: editor.purchase.id,
                allocation_id: fields.get("allocation"),
                credit_kind: fields.get("kind"),
                receiving_label: fields.get("label") || null,
              };
          const body = {
            ...payload,
            entry_date: date,
            amount: fields.get("amount"),
            note: fields.get("note"),
            expected_version: edit?.version || 0,
          };
          const key = JSON.stringify(body);
          if (last.current.payload !== key)
            last.current = { payload: key, id: crypto.randomUUID() };
          await api((saving ? "contributions/" : "credits/") + id, "PUT", {
            ...body,
            command_id: last.current.id,
          });
          onSaved(
            saving ? "Contribution saved." : "Credit recorded.",
            date.slice(0, 7),
          );
        })}
      >
        <div className="fields">
          {!saving && (
            <>
              <label>
                Purchase allocation
                <select
                  aria-label="Purchase allocation"
                  name="allocation"
                  required
                  defaultValue={
                    editor.entry?.split_id ??
                    (editor.purchase.splits.length === 1
                      ? editor.purchase.splits[0].split_id
                      : "")
                  }
                >
                  <option value="">Choose an allocation</option>
                  {editor.purchase.splits.map((s) => (
                    <option key={s.split_id} value={s.split_id}>
                      {splitName(data, s)} · {money(s.amount)}
                    </option>
                  ))}
                </select>
              </label>
              <label>
                Credit type
                <select
                  name="kind"
                  aria-label="Credit type"
                  defaultValue={editor.entry?.kind || "reimbursement"}
                >
                  <option value="reimbursement">Reimbursement</option>
                  <option value="refund">Merchant refund</option>
                </select>
              </label>
            </>
          )}
          <Dollars
            caption="Amount"
            name="amount"
            initial={edit?.amount.replace(/^-/, "")}
          />
          <label>
            {saving ? "Contribution date" : "Receipt date"}
            <input
              type="date"
              value={date}
              onChange={(e) => {
                setDate(e.target.value);
                if (e.target.value.slice(0, 7) !== month) setCombined(false);
              }}
              required
            />
          </label>
          {editor.kind === "contribution" ? (
            <label>
              Savings category
              <select
                name="goal"
                aria-label="Savings category"
                defaultValue={editor.entry?.goal_id || ""}
                required
              >
                <option value="">Choose a savings category</option>
                {data.goals
                  .filter((g) => !g.archived || g.id === editor.entry?.goal_id)
                  .map((g) => (
                    <option key={g.id} value={g.id}>
                      {g.name}
                      {g.destination ? " · " + g.destination : ""}
                    </option>
                  ))}
              </select>
            </label>
          ) : (
            <label>
              Received on
              <select
                name="label"
                aria-label="Received on"
                defaultValue={editor.entry?.label_id || ""}
              >
                <option value="">Unknown payment method</option>
                {data.labels
                  .filter((l) => !l.archived || l.id === editor.entry?.label_id)
                  .map((l) => (
                    <option key={l.id} value={l.id}>
                      {l.name}
                    </option>
                  ))}
              </select>
            </label>
          )}
        </div>
        <label>
          Notes (optional)
          <textarea name="note" defaultValue={edit?.notes} maxLength={2000} />
        </label>
        {saving && (
          <>
            <label className="check">
              <input type="checkbox" name="confirmed" required />I confirm this
              contribution actually occurred.
            </label>
            {data.plan && date.slice(0, 7) === month && (
              <label className="check">
                <input
                  type="checkbox"
                  checked={combined}
                  onChange={(e) => setCombined(e.target.checked)}
                />
                Also change this category’s monthly target
              </label>
            )}
            {combined && (
              <>
                <Dollars name="target" caption="New monthly target" />
                <label className="check">
                  <input type="checkbox" name="confirm_target" required />I
                  confirm both the target change and the contribution.
                </label>
              </>
            )}
          </>
        )}
        {feedback}
        <div className="actions">
          <button
            className="primary"
            disabled={busy || (combined && date.slice(0, 7) !== month)}
          >
            {saving ? "Save contribution" : "Save credit"}
          </button>
          <button type="button" onClick={cancel}>
            Cancel
          </button>
        </div>
      </form>
    </section>
  );
}
function description(row: Entry, kind: string, data: Month) {
  if (kind === "contribution") {
    const c = row as Contribution;
    return [data.goals.find((g) => g.id === c.goal_id)?.name, c.destination]
      .filter(Boolean)
      .join(" · ");
  }
  const c = row as Credit;
  return [
    c.kind === "refund" ? "Merchant refund" : "Reimbursement",
    splitName(data, c),
    data.labels.find((l) => l.id === c.label_id)?.name ||
      "Unknown payment method",
  ].join(" · ");
}
export function Entries({
  data,
  api,
  onSaved,
  open,
}: Common & { open: (v: EntryEditor) => void }) {
  const [history, setHistory] = useState<{ id: string; rows: Entry[] } | null>(
      null,
    ),
    [error, setError] = useState(""),
    [busy, setBusy] = useState(false);
  async function act(fn: () => Promise<void>) {
    setBusy(true);
    setError("");
    try {
      await fn();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(false);
    }
  }
  return (
    <>
      {error && <p role="alert">{error}</p>}
      {(["contribution", "credit"] as const).map((kind) => {
        const rows =
          kind === "contribution" ? data.contributions : data.credits;
        return (
          <section className="panel" key={kind}>
            <h2>
              {kind === "contribution"
                ? "Savings contributions"
                : "Refunds & reimbursements"}
            </h2>
            {!rows.length && (
              <p>
                No{" "}
                {kind === "credit"
                  ? "credits received"
                  : "contributions recorded"}{" "}
                this month.
              </p>
            )}
            {rows.map((r) => (
              <article className="purchase" key={r.id}>
                <div className="line">
                  <strong>{description(r, kind, data)}</strong>
                  <b>{money(r.amount)}</b>
                </div>
                <small>
                  {r.date}
                  {r.voided ? " · Voided" : ""}
                </small>
                {"purchase_id" in r && (
                  <p>
                    Purchase · {r.merchant || "Expense"} · {r.purchase_date}
                  </p>
                )}
                {r.notes && <p>{r.notes}</p>}
                <div className="actions compact">
                  <button
                    disabled={busy}
                    onClick={() =>
                      act(async () =>
                        setHistory(
                          history?.id === r.id
                            ? null
                            : {
                                id: r.id,
                                rows: await api("history/" + kind + "/" + r.id),
                              },
                        ),
                      )
                    }
                  >
                    History
                  </button>
                  {!r.voided && data.role !== "viewer" && (
                    <>
                      <button
                        onClick={() =>
                          open(
                            "goal_id" in r
                              ? { kind: "contribution", entry: r }
                              : {
                                  kind: "credit",
                                  entry: r,
                                  purchase: {
                                    id: r.purchase_id,
                                    purchased_on: r.purchase_date,
                                    merchant: r.merchant,
                                    splits: r.purchase_splits,
                                  },
                                },
                          )
                        }
                      >
                        Edit
                      </button>
                      <button
                        disabled={busy}
                        onClick={() =>
                          act(async () => {
                            if (
                              !confirm(
                                "Void this entry and retain its history?",
                              )
                            )
                              return;
                            const fields =
                              "goal_id" in r
                                ? { goal: r.goal_id, confirmed: false }
                                : {
                                    purchase: r.purchase_id,
                                    credit_kind: r.kind,
                                    receiving_label: r.label_id,
                                  };
                            await api(
                              (kind === "credit"
                                ? "credits/"
                                : "contributions/") + r.id,
                              "PUT",
                              {
                                ...fields,
                                command_id: crypto.randomUUID(),
                                expected_version: r.version,
                                entry_date: r.date,
                                amount: r.amount.replace(/^-/, ""),
                                void_entry: true,
                              },
                            );
                            setHistory(null);
                            onSaved("Entry voided.");
                          })
                        }
                      >
                        Void
                      </button>
                    </>
                  )}
                </div>
                {history?.id === r.id && (
                  <ol className="history">
                    {history.rows.map((v) => (
                      <li key={v.version}>
                        <b>
                          {v.voided
                            ? "Voided"
                            : v.version === 1
                              ? "Recorded"
                              : "Edited"}{" "}
                          · {money(v.amount)}
                        </b>
                        <div>
                          {v.date} · {description(v, kind, data)} {v.notes}
                        </div>
                        <small>
                          Revision {v.version} ·{" "}
                          {new Date(v.recorded_at).toLocaleString()}
                        </small>
                      </li>
                    ))}
                  </ol>
                )}
              </article>
            ))}
          </section>
        );
      })}
    </>
  );
}
