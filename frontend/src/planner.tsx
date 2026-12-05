import { useEffect, useState } from "react";
export function Brand() {
  return (
    <div className="brand">
      <i aria-hidden="true">
        <b />
        <b />
        <b />
      </i>
      Sobio
    </div>
  );
}
import { PurchaseForm } from "./forms";
import { PlanSections, SavingsProgress } from "./plan";
import { Entries, EntryForm, type EntryEditor } from "./entries";
import { SetupGuide } from "./setup-guide";
import {
  PendingExpenses,
  RecurringPlan,
  type RecurringState,
} from "./recurring";
import {
  money,
  splitName,
  today,
  type Api,
  type Month,
  type Purchase,
  type Status,
} from "./model";

const tabs = ["Overview", "Activity", "Plan", "Report"] as const;
type Tab = (typeof tabs)[number];
function Badge({ status }: { status: Status }) {
  return (
    <span
      className={
        "badge " +
        (status === "Normal"
          ? "normal"
          : status === "Warning"
            ? "warn"
            : "over")
      }
    >
      {status}
    </span>
  );
}
function CategoryRows({ data }: { data: Month }) {
  return (
    <section className="panel">
      <h2>Category spending</h2>
      {data.categories.length === 0 && <p>No spending categories yet.</p>}
      {data.categories.map((c) => (
        <div className="category" key={c.id}>
          <div className="line">
            <strong>{c.name}</strong>
            <Badge status={c.status} />
          </div>
          <div
            className={
              "track " +
              (c.status === "Over Budget"
                ? "over"
                : c.status === "Warning"
                  ? "warn"
                  : "")
            }
          >
            <i style={{ width: c.progress + "%" }} />
          </div>
          <small>
            {money(c.spent)} spent of {money(c.budget)}
          </small>
        </div>
      ))}
    </section>
  );
}
function Summary({ data }: { data: Month }) {
  return (
    <section className="summary">
      <div className="lead">
        <p className="kicker">Remaining spending capacity</p>
        <strong>{money(data.remaining)}</strong>
        <Badge status={data.status} />
      </div>
      <dl>
        <div>
          <dt>Spending allowance</dt>
          <dd>{money(data.allowance)}</dd>
        </div>
        <div>
          <dt>Net spending</dt>
          <dd>{money(data.spent)}</dd>
        </div>
      </dl>
    </section>
  );
}
function Breakdown({ purchase, data }: { purchase: Purchase; data: Month }) {
  return (
    <ul className="split-breakdown" aria-label="Category breakdown">
      {purchase.splits.map((s) => (
        <li key={s.split_id}>
          <span>{splitName(data, s)}</span>
          <span>{money(s.amount)}</span>
        </li>
      ))}
    </ul>
  );
}
function History({ items, data }: { items: Purchase[]; data: Month }) {
  return (
    <ol className="history">
      {items.map((r) => (
        <li key={r.version}>
          <b>
            {r.voided ? "Voided" : r.version === 1 ? "Recorded" : "Edited"} ·{" "}
            {money(r.amount)}
          </b>
          <div>
            {r.purchased_on} ·{" "}
            {data.labels.find((l) => l.id === r.label_id)?.name}
          </div>
          <Breakdown purchase={r} data={data} />
          {r.merchant && <div>{r.merchant}</div>}
          {r.notes && <div>{r.notes}</div>}
          <small>
            Revision {r.version} · {new Date(r.recorded_at).toLocaleString()}
          </small>
        </li>
      ))}
    </ol>
  );
}
function Activity({
  data,
  api,
  edit,
  credit,
  changed,
}: {
  data: Month;
  api: Api;
  edit: (r: Purchase) => void;
  credit: (r: Purchase) => void;
  changed: () => void;
}) {
  const [history, setHistory] = useState<{
    id: string;
    items: Purchase[];
  } | null>(null);
  const [error, setError] = useState(""),
    [busy, setBusy] = useState(false);
  async function action(run: () => Promise<void>) {
    setBusy(true);
    setError("");
    try {
      await run();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(false);
    }
  }
  return (
    <section className="panel">
      <h2>Purchase history</h2>
      {error && <p role="alert">{error}</p>}
      {!data.purchases.length && <p>No purchases recorded this month.</p>}
      {data.purchases.map((r) => (
        <article className="purchase" key={r.id}>
          <div className="line">
            <strong>
              {r.merchant ||
                data.categories.find((c) => c.id === r.category_id)?.name ||
                "Split purchase"}
            </strong>
            <b>{money(r.amount)}</b>
          </div>
          <small>
            {r.purchased_on} ·{" "}
            {data.labels.find((l) => l.id === r.label_id)?.name}
            {r.voided ? " · Voided" : ""}
          </small>
          {r.notes && <p>{r.notes}</p>}
          <Breakdown purchase={r} data={data} />
          {r.linked_credits?.map((c, i) => (
            <p key={i}>
              {c.kind === "refund" ? "Refund" : "Reimbursement"} ·{" "}
              {money(c.amount)} ·{" "}
              {splitName(
                data,
                r.splits.find((s) => s.split_id === c.split_id)!,
              )}{" "}
              · {c.date} ·{" "}
              {data.labels.find((l) => l.id === c.label_id)?.name ||
                "Unknown payment method"}
            </p>
          ))}
          <div className="actions compact">
            <button
              disabled={busy}
              onClick={() =>
                action(async () =>
                  setHistory(
                    history?.id === r.id
                      ? null
                      : {
                          id: r.id,
                          items: await api("purchases/" + r.id + "/history"),
                        },
                  ),
                )
              }
            >
              History
            </button>
            {!r.voided && data.role !== "viewer" && (
              <>
                <button onClick={() => credit(r)}>Record reimbursement</button>
                <button onClick={() => edit(r)}>Edit</button>
                <button
                  disabled={busy}
                  onClick={() =>
                    action(async () => {
                      if (
                        window.confirm(
                          "Void this purchase? Its history will be retained.",
                        )
                      ) {
                        await api("purchases/" + r.id + "/void", "POST", {
                          expected_version: r.version,
                        });
                        changed();
                      }
                    })
                  }
                >
                  Void
                </button>
              </>
            )}
          </div>
          {history?.id === r.id && (
            <History items={history.items} data={data} />
          )}
        </article>
      ))}
    </section>
  );
}
export function Planner({
  api,
  signOut,
}: {
  api: Api;
  signOut: () => Promise<void>;
}) {
  const [tab, setTab] = useState<Tab>("Overview"),
    [month, setMonth] = useState(today().slice(0, 7)),
    [refresh, setRefresh] = useState(0);
  const [data, setData] = useState<Month | null>(null),
    [error, setError] = useState(""),
    [notice, setNotice] = useState("");
  const [recurring, setRecurring] = useState<RecurringState | null>(null);
  const [recurringError, setRecurringError] = useState("");
  const [recurringRun, setRecurringRun] = useState(0);
  const [processingRecurring, setProcessingRecurring] = useState(true);
  const [purchase, setPurchase] = useState<Purchase | "new" | null>(null);
  const [entry, setEntry] = useState<EntryEditor | null>(null);
  const [quick, setQuick] = useState(false),
    [guide, setGuide] = useState(false);
  const [guideError, setGuideError] = useState("");
  const [section, setSection] = useState("");
  useEffect(() => {
    if (section) {
      const el = document.getElementById(section);
      if (el) {
        el.scrollIntoView({ block: "start" });
        el.querySelector<HTMLElement>("input,button,summary")?.focus({
          preventScroll: true,
        });
        setSection("");
      }
    }
  }, [section, tab, data]);
  async function closeGuide(finished = false, step?: number) {
    if (!data) return;
    setGuideError("");
    try {
      const state = finished ? "completed" : "dismissed";
      await api("months/" + month + "/guide", "PUT", { guide_state: state });
      setData((prev) =>
        prev
          ? {
              ...prev,
              guide_state:
                prev.guide_state === "completed" ? "completed" : state,
            }
          : null,
      );
      setGuide(false);
      if (step !== undefined) {
        if (step === 4) {
          navigate("Activity");
          if (data.role !== "viewer") setQuick(true);
        } else {
          navigate("Plan");
          setSection(["income", "spending", "savings", "labels"][step]);
        }
      }
      if (finished) setNotice("Household setup complete.");
    } catch (e) {
      setGuideError((e as Error).message);
    }
  }
  const [exporting, setExporting] = useState(false);
  useEffect(() => {
    let active = true;
    setRecurringError("");
    // Process first so this month's report includes any newly posted purchases.
    api<RecurringState>("recurring/process", "POST")
      .then((value) => {
        if (active) setRecurring(value);
      })
      .catch((e) => {
        if (active) {
          setRecurring(null);
          setRecurringError(e.message);
        }
      })
      .finally(() => {
        if (active) setProcessingRecurring(false);
      });
    return () => {
      active = false;
    };
  }, [api, recurringRun]);
  useEffect(() => {
    if (processingRecurring) return;
    let active = true;
    setError("");
    api<Month>("months/" + month)
      .then((value) => {
        if (active) setData(value);
      })
      .catch((e) => {
        if (active) {
          setData(null);
          setError(e.message);
        }
      });
    return () => {
      active = false;
    };
  }, [month, refresh, api, processingRecurring]);
  function navigate(to: Tab) {
    setTab(to);
    setPurchase(null);
    setEntry(null);
    setQuick(false);
    setNotice("");
  }
  function saved(message: string, newMonth?: string) {
    setNotice(message);
    setPurchase(null);
    setEntry(null);
    setQuick(false);
    if (newMonth) {
      if (month !== newMonth) setData(null);
      setMonth(newMonth);
      setTab("Activity");
    }
    setRefresh((r) => r + 1);
  }
  function reloadRecurring() {
    setRecurring(null);
    setProcessingRecurring(true);
    setRecurringRun((run) => run + 1);
  }
  function recurringSaved(message: string) {
    reloadRecurring();
    saved(message);
  }
  async function download() {
    setExporting(true);
    setError("");
    try {
      const json = await api("export");
      const url = URL.createObjectURL(
        new Blob([JSON.stringify(json, null, 2)], { type: "application/json" }),
      );
      const a = document.createElement("a");
      a.href = url;
      a.download = "sobio-household-" + today() + ".json";
      document.body.append(a);
      a.click();
      a.remove();
      window.setTimeout(() => URL.revokeObjectURL(url), 2000);
      setNotice("Household export ready.");
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setExporting(false);
    }
  }
  return (
    <>
      <header>
        <div className="bar">
          <Brand />
          <div className="actions">
            <button className="quiet" onClick={() => setGuide(true)}>
              Help / Setup guide
            </button>
            <button
              className="quiet"
              onClick={() => signOut().catch((e) => setError(e.message))}
            >
              Sign out
            </button>
          </div>
        </div>
      </header>
      <main>
        <div className="heading">
          <div>
            <p className="kicker">{data?.household || "Household planner"}</p>
            <h1>
              {purchase || quick || entry
                ? "Quick add"
                : tab === "Plan"
                  ? "Monthly plan"
                  : tab === "Report"
                    ? "Monthly report"
                    : tab}
            </h1>
          </div>
          <label className="month">
            Month
            <input
              aria-label="Month"
              type="month"
              value={month}
              onChange={(e) => {
                if (e.target.value && e.target.value !== month) {
                  setMonth(e.target.value);
                  setData(null);
                  setPurchase(null);
                  setEntry(null);
                  setQuick(false);
                  setNotice("");
                }
              }}
            />
          </label>
        </div>
        <nav aria-label="Main navigation">
          {tabs.map((t) => (
            <button
              key={t}
              aria-current={tab === t && !purchase ? "page" : undefined}
              onClick={() => navigate(t)}
            >
              {t}
            </button>
          ))}
        </nav>
        {error && (
          <div role="alert">
            {error}{" "}
            <button onClick={() => setRefresh((r) => r + 1)}>Reload</button>
          </div>
        )}
        {notice && <p role="status">{notice}</p>}
        {data && recurringError && (
          <p role="alert">
            Recurring expenses could not be loaded. {recurringError}{" "}
            <button onClick={reloadRecurring}>Retry recurring expenses</button>
          </p>
        )}
        {!data && !error && <p role="status">Loading household…</p>}
        {data && (
          <>
            {(guide || data.guide_state === null) && (
              <SetupGuide
                error={guideError}
                steps={data.steps}
                canWrite={data.role !== "viewer"}
                onClose={() => void closeGuide()}
                onAction={(i) => void closeGuide(false, i)}
                onFinish={() => void closeGuide(true)}
              />
            )}
            {quick && (
              <div className="entry-switch">
                <button aria-pressed={!entry} onClick={() => setEntry(null)}>
                  Expense
                </button>
                <button
                  aria-pressed={entry?.kind === "contribution"}
                  onClick={() => setEntry({ kind: "contribution" })}
                >
                  Savings contribution
                </button>
              </div>
            )}
            {entry?.kind === "contribution" &&
            !entry.entry &&
            !data.goals.some((g) => !g.archived) ? (
              <section className="panel">
                <h2>Add a savings category</h2>
                <p>
                  Choose a destination for the contributions you want to track.
                </p>
                <button
                  onClick={() => {
                    navigate("Plan");
                    setSection("savings");
                  }}
                >
                  Configure savings categories
                </button>
              </section>
            ) : entry ? (
              <EntryForm
                key={entry.kind + (entry.entry?.id || "new")}
                data={data}
                api={api}
                onSaved={saved}
                month={month}
                editor={entry}
                cancel={() => {
                  setEntry(null);
                  setQuick(false);
                }}
              />
            ) : quick &&
              (!data.categories.some((c) => !c.archived) ||
                !data.labels.some((l) => !l.archived)) ? (
              <section className="panel">
                <h2>Set up expense entry</h2>
                <p>
                  Choose a spending category and a payment label for each
                  expense.
                </p>
                <button onClick={() => navigate("Plan")}>
                  Open monthly plan
                </button>
              </section>
            ) : purchase || quick ? (
              <PurchaseForm
                key={purchase && purchase !== "new" ? purchase.id : "new"}
                api={api}
                data={data}
                edit={purchase && purchase !== "new" ? purchase : undefined}
                onSaved={saved}
                cancel={() => {
                  setPurchase(null);
                  setQuick(false);
                }}
              />
            ) : (
              <>
                {(tab === "Overview" || tab === "Activity") &&
                  data.role !== "viewer" && (
                    <div className="toolbar">
                      <button
                        className="primary"
                        onClick={() => {
                          setNotice("");
                          setQuick(true);
                        }}
                      >
                        ＋ Quick add
                      </button>
                    </div>
                  )}
                {tab === "Overview" && (
                  <>
                    {recurring && (
                      <PendingExpenses
                        state={recurring}
                        data={data}
                        api={api}
                        onSaved={recurringSaved}
                      />
                    )}
                    {!data.plan && (
                      <p className="callout">
                        This month has no saved budget.{" "}
                        {data.role !== "viewer" && (
                          <button onClick={() => navigate("Plan")}>
                            Configure budget
                          </button>
                        )}
                      </p>
                    )}
                    <Summary data={data} />
                    <CategoryRows data={data} />
                    <SavingsProgress data={data} />
                  </>
                )}
                {tab === "Plan" && (
                  <PlanSections
                    data={data}
                    api={api}
                    onSaved={saved}
                    month={month}
                  />
                )}
                {tab === "Plan" && recurring && (
                  <RecurringPlan
                    state={recurring}
                    data={data}
                    api={api}
                    onSaved={recurringSaved}
                  />
                )}
                {tab === "Plan" && data.plan_history.length > 0 && (
                  <details className="panel">
                    <summary>Plan history</summary>
                    {data.plan_history.map((v) => (
                      <article className="purchase" key={v.version}>
                        <b>
                          {v.version === 1
                            ? "Original plan"
                            : "Revision " + v.version}
                        </b>
                        <p>{new Date(v.recorded_at).toLocaleString()}</p>
                        <div>
                          Income {money(v.income)} · Planned savings{" "}
                          {money(v.savings)}
                        </div>
                        {Object.entries(v.targets).map(([id, amount]) => (
                          <div key={id}>
                            {data.goals.find((g) => g.id === id)?.name} target:{" "}
                            {money(amount)}
                          </div>
                        ))}
                        {Object.entries(v.allocations).map(([id, amount]) => (
                          <div key={id}>
                            {data.categories.find((c) => c.id === id)?.name}:{" "}
                            {money(amount)}
                          </div>
                        ))}
                      </article>
                    ))}
                  </details>
                )}
                {tab === "Activity" && (
                  <>
                    <Activity
                      data={data}
                      api={api}
                      edit={setPurchase}
                      credit={(p) => setEntry({ kind: "credit", purchase: p })}
                      changed={() => saved("Purchase voided.")}
                    />
                    <Entries
                      data={data}
                      api={api}
                      onSaved={saved}
                      open={setEntry}
                    />
                  </>
                )}
                {tab === "Report" && (
                  <>
                    <Summary data={data} />
                    <CategoryRows data={data} />
                    <SavingsProgress data={data} />
                    {(["credit", "debit"] as const).map((kind) => (
                      <section className="panel" key={kind}>
                        <h2>
                          {kind === "credit"
                            ? "Credit card purchases"
                            : "Debit purchases"}
                        </h2>
                        {!data.labels.some((l) => l.kind === kind) && (
                          <p>No {kind} labels.</p>
                        )}
                        {data.labels
                          .filter((l) => l.kind === kind)
                          .map((l) => (
                            <div className="line reportRow" key={l.id}>
                              <span>{l.name}</span>
                              <div>
                                <b>{money(l.gross)} purchases</b>
                                <small>
                                  {money(l.credits)} credits · {money(l.net)}{" "}
                                  net
                                </small>
                              </div>
                            </div>
                          ))}
                      </section>
                    ))}
                    <section className="panel">
                      <h2>Spending reconciliation</h2>
                      <p>
                        {money(data.gross)} gross purchases less{" "}
                        {money(data.total_credits)} received credits ={" "}
                        {money(data.spent)} net spending.
                      </p>
                      <small>
                        Credits with unknown payment method:{" "}
                        {money(data.unknown_credits)}
                      </small>
                    </section>
                    <section className="panel">
                      <h2>Household backup</h2>
                      <p>
                        Download all months, definitions, and revision histories
                        as JSON.
                      </p>
                      <button onClick={download} disabled={exporting}>
                        Export household data
                      </button>
                    </section>
                  </>
                )}
              </>
            )}
          </>
        )}
      </main>
    </>
  );
}
