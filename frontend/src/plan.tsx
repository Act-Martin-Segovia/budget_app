import { useState } from "react";
import { money, type Month, type Api } from "./model";
import { Dollars, useSubmit, type Common } from "./forms";

const sections = [
  "Spending categories",
  "Savings categories",
  "Payment methods",
] as const;
type Section = (typeof sections)[number];
type Definition = {
  id: string;
  name: string;
  archived: boolean;
  destination?: string;
  kind?: string;
};
function SubcategoryForm({ api, data, onSaved }: Common) {
  const { submit, busy, feedback } = useSubmit();
  return (
    <details>
      <summary>Add subcategory</summary>
      <form
        onSubmit={submit(async (fields) => {
          await api("subcategories", "POST", {
            parent_category: fields.get("parent"),
            new_name: fields.get("name"),
          });
          onSaved("Subcategory added.");
        })}
      >
        <label>
          Parent category
          <select
            aria-label="Parent category"
            name="parent"
            required
            defaultValue=""
          >
            <option value="">Choose category</option>
            {data.categories
              .filter((c) => !c.archived)
              .map((c) => (
                <option key={c.id} value={c.id}>
                  {c.name}
                </option>
              ))}
          </select>
        </label>
        <label>
          Subcategory name
          <input name="name" required maxLength={80} />
        </label>
        {feedback}
        <button disabled={busy}>Save subcategory</button>
      </form>
    </details>
  );
}
function DefinitionEditor({
  api,
  onSaved,
  section,
  row,
}: {
  api: Api;
  onSaved: Common["onSaved"];
  section: Section;
  row?: Definition;
}) {
  const { busy, feedback, submit } = useSubmit();
  const [archived, setArchived] = useState(row?.archived || false);
  const kind =
    section === sections[0]
      ? "category"
      : section === sections[1]
        ? "savings"
        : row?.kind;
  return (
    <form
      className="definition-form"
      onSubmit={submit(async (fields) => {
        await api(
          row ? "definitions/" + row.id : "definitions",
          row ? "PUT" : "POST",
          {
            kind: kind || fields.get("kind"),
            name: fields.get("name"),
            destination: fields.get("destination") || "",
            archived,
          },
        );
        onSaved(row ? "Definition updated." : "Definition added.");
      })}
    >
      {!kind && (
        <label>
          Payment type
          <select name="kind" aria-label="Payment type">
            <option value="credit">Credit card</option>
            <option value="debit">Debit account</option>
          </select>
        </label>
      )}
      <label>
        Name
        <input name="name" defaultValue={row?.name} maxLength={80} required />
      </label>
      {kind === "savings" && (
        <label>
          Destination label (optional)
          <input
            name="destination"
            defaultValue={row?.destination}
            maxLength={160}
          />
        </label>
      )}
      {row && (
        <label className="check">
          <input
            type="checkbox"
            checked={archived}
            onChange={(e) => setArchived(e.target.checked)}
          />
          Archived
        </label>
      )}
      {feedback}
      <button disabled={busy}>
        {row
          ? "Save definition"
          : "Add " +
            (kind === "category"
              ? "spending category"
              : kind === "savings"
                ? "savings category"
                : "payment label")}
      </button>
    </form>
  );
}
export function PlanSections({
  data,
  api,
  month,
  onSaved,
}: Common & { month: string }) {
  const { busy, feedback, submit } = useSubmit();
  const current = data.plan_history[0],
    original = data.plan_history.at(-1),
    editable = data.role !== "viewer";
  const fields = [
    ["Planned income", "income"],
    ["Planned savings", "savings"],
    ["Spending allowance", "allowance"],
    ["Unallocated allowance", "unallocated"],
  ] as const;
  return (
    <>
      <section id={editable ? undefined : "income"} className="panel">
        <h2>Plan comparison</h2>
        <p>{data.steps.filter(Boolean).length} of 5 setup steps complete</p>
        <table className="comparison">
          <thead>
            <tr>
              <th>Monthly plan</th>
              <th>Original</th>
              <th>Current</th>
            </tr>
          </thead>
          <tbody>
            {fields.map(([title, key]) => (
              <tr key={key}>
                <th>{title}</th>
                <td>{original ? money(original[key]) : "—"}</td>
                <td>{current ? money(current[key]) : "—"}</td>
              </tr>
            ))}
            {data.categories.map((c) => (
              <tr key={c.id}>
                <th>{c.name}</th>
                <td>{money(original?.allocations[c.id] || "0")}</td>
                <td>{money(c.budget)}</td>
              </tr>
            ))}
            {data.goals.map((c) => (
              <tr key={c.id}>
                <th>{c.name} target</th>
                <td>{money(original?.targets[c.id] || "0")}</td>
                <td>{money(c.target)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </section>
      {editable && (
        <section className="panel" id="income">
          <h2>Monthly funding</h2>
          <form
            key={month + "/" + (current?.version || 0)}
            onSubmit={submit(async (f) => {
              const amounts = (rows: Definition[]) =>
                Object.fromEntries(
                  rows.map((r) => [r.id, String(f.get(r.id) || "0")]),
                );
              await api("months/" + month + "/plan", "PUT", {
                expected_version: current?.version || 0,
                planned_income: f.get("income"),
                allocations: amounts(data.categories),
                savings_targets: amounts(data.goals),
              });
              onSaved("Monthly budget saved.");
            })}
          >
            <Dollars
              caption="Planned income"
              name="income"
              initial={current?.income}
            />
            <h3 id="spending-budgets">Spending budgets</h3>
            {!data.categories.length && (
              <p>Add a spending category below to assign it a budget.</p>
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
            <h3 id="savings-targets">Savings targets</h3>
            {!data.goals.length && (
              <p>Add a savings category below to set its monthly target.</p>
            )}
            <div className="fields">
              {data.goals.map((c) => (
                <Dollars
                  key={c.id}
                  name={c.id}
                  caption={
                    c.name + " target" + (c.archived ? " (archived)" : "")
                  }
                  initial={c.target}
                />
              ))}
            </div>
            {feedback}
            <button disabled={busy} className="primary">
              Save monthly budget
            </button>
          </form>
        </section>
      )}
      {sections.map((section, i) => {
        const rows: Definition[] = [data.categories, data.goals, data.labels][
          i
        ];
        return (
          <section
            id={["spending", "savings", "labels"][i]}
            key={section}
            className="panel"
          >
            <h2>{section}</h2>
            {editable && rows.length > 0 && i < 2 && (
              <p>
                <a
                  className="fund-link"
                  href={i === 0 ? "#spending-budgets" : "#savings-targets"}
                >
                  {i === 0 ? "Set monthly budgets" : "Set monthly targets"}
                </a>
              </p>
            )}
            {!rows.length && (
              <p>
                {
                  [
                    "Create your first spending category, then fund it under Monthly funding.",
                    "Create a savings category for each goal you want to plan for.",
                    "Add the card or debit label you use for purchases.",
                  ][i]
                }
              </p>
            )}
            {rows.map((r) => (
              <div className="definition-row" key={r.id}>
                <div>
                  <strong>{r.name}</strong>{" "}
                  {i === 0 && (
                    <small>
                      {data.subcategories
                        .filter((s) => s.category_id === r.id && !s.archived)
                        .map((s) => s.name)
                        .join(", ")}
                    </small>
                  )}
                  <small>
                    {r.archived
                      ? "Archived"
                      : r.destination ||
                        (r.kind === "credit"
                          ? "Credit card"
                          : r.kind === "debit"
                            ? "Debit account"
                            : "")}
                  </small>
                </div>
                {editable && (
                  <details
                    key={JSON.stringify([r.name, r.archived, r.destination])}
                  >
                    <summary>Manage {r.name}</summary>
                    <DefinitionEditor {...{ api, onSaved, section, row: r }} />
                  </details>
                )}
              </div>
            ))}
            {editable && (
              <DefinitionEditor
                key={rows.length}
                {...{ api, onSaved, section }}
              />
            )}
            {editable && i === 0 && rows.length > 0 && (
              <SubcategoryForm
                key={data.subcategories.length}
                {...{ api, data, onSaved }}
              />
            )}
          </section>
        );
      })}
    </>
  );
}
export function SavingsProgress({ data }: { data: Month }) {
  return (
    <section className="panel savings-progress">
      <h2>Savings progress</h2>
      <p>
        <strong>{money(data.saved)}</strong> confirmed of{" "}
        {money(data.planned_savings)} planned
        {data.savings_percent !== null
          ? " · " + data.savings_percent + "% of total target"
          : ""}
      </p>
      {data.goals.length === 0 && (
        <p>Your savings goals will appear here once added in Plan.</p>
      )}
      {data.goals.map((g) => (
        <div className="category" key={g.id}>
          <div className="line">
            <strong>{g.name}</strong>
            <small>{g.percent === null ? "No target" : g.percent + "%"}</small>
          </div>
          <div className="track">
            <i style={{ width: Math.min(100, g.percent || 0) + "%" }} />
          </div>
          <small>
            {money(g.actual)} contributed / {money(g.target)} target
          </small>
        </div>
      ))}
    </section>
  );
}
