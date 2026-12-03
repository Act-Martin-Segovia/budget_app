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
import { DefinitionForm, PlanForm, PurchaseForm } from "./forms";
import {
  money,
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
            {data.categories.find((c) => c.id === r.category_id)?.name} ·{" "}
            {data.labels.find((l) => l.id === r.label_id)?.name}
          </div>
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
  changed,
}: {
  data: Month;
  api: Api;
  edit: (r: Purchase) => void;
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
                data.categories.find((c) => c.id === r.category_id)?.name}
            </strong>
            <b>{money(r.amount)}</b>
          </div>
          <small>
            {r.purchased_on} ·{" "}
            {data.categories.find((c) => c.id === r.category_id)?.name} ·{" "}
            {data.labels.find((l) => l.id === r.label_id)?.name}
            {r.voided ? " · Voided" : ""}
          </small>
          {r.notes && <p>{r.notes}</p>}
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
  const [purchase, setPurchase] = useState<Purchase | "new" | null>(null);
  const [exporting, setExporting] = useState(false);
  useEffect(() => {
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
  }, [month, refresh, api]);
  function navigate(to: Tab) {
    setTab(to);
    setPurchase(null);
    setNotice("");
  }
  function saved(message: string, newMonth?: string) {
    setNotice(message);
    setPurchase(null);
    if (newMonth) {
      if (month !== newMonth) setData(null);
      setMonth(newMonth);
      setTab("Activity");
    }
    setRefresh((r) => r + 1);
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
          <button
            className="quiet"
            onClick={() => signOut().catch((e) => setError(e.message))}
          >
            Sign out
          </button>
        </div>
      </header>
      <main>
        <div className="heading">
          <div>
            <p className="kicker">{data?.household || "Household planner"}</p>
            <h1>
              {purchase
                ? "Purchase"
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
                if (e.target.value) {
                  setMonth(e.target.value);
                  setData(null);
                  setPurchase(null);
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
        {!data && !error && <p role="status">Loading household…</p>}
        {data && (
          <>
            {purchase ? (
              <PurchaseForm
                key={purchase === "new" ? "new" : purchase.id}
                api={api}
                data={data}
                edit={purchase === "new" ? undefined : purchase}
                onSaved={saved}
                cancel={() => setPurchase(null)}
              />
            ) : (
              <>
                {(tab === "Overview" || tab === "Activity") &&
                  data.role !== "viewer" && (
                    <div className="toolbar">
                      {!data.labels.length ||
                      !data.categories.some((c) => !c.archived) ? (
                        <button
                          className="primary"
                          onClick={() => navigate("Plan")}
                        >
                          Set up categories &amp; payment labels
                        </button>
                      ) : (
                        <button
                          className="primary"
                          onClick={() => {
                            setNotice("");
                            setPurchase("new");
                          }}
                        >
                          ＋ Quick add
                        </button>
                      )}
                    </div>
                  )}
                {tab === "Overview" && (
                  <>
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
                  </>
                )}
                {tab === "Plan" &&
                  (data.role === "viewer" ? (
                    <>
                      <Summary data={data} />
                      <CategoryRows data={data} />
                    </>
                  ) : (
                    <>
                      <PlanForm
                        key={month + "/" + (data.plan?.version ?? 0)}
                        data={data}
                        api={api}
                        onSaved={saved}
                        month={month}
                      />
                      <DefinitionForm
                        key={data.categories.length + "/" + data.labels.length}
                        api={api}
                        onSaved={saved}
                      />
                    </>
                  ))}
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
                  <Activity
                    data={data}
                    api={api}
                    edit={setPurchase}
                    changed={() => saved("Purchase voided.")}
                  />
                )}
                {tab === "Report" && (
                  <>
                    <Summary data={data} />
                    <CategoryRows data={data} />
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
                              <b>{money(l.spent)}</b>
                            </div>
                          ))}
                      </section>
                    ))}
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
