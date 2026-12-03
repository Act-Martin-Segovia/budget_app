import { useEffect, useRef, useState } from "react";
import "./setup-guide.css";

const guide = [
  {
    title: "Plan your monthly income",
    text: "Enter the regular income your household plans to use this month. Sobio includes it in your spending allowance as soon as you save.",
    action: "Configure income",
    view: "View monthly plan",
    preview: "Monthly income",
    rows: [["Planned income", "$3,000"]],
  },
  {
    title: "Fund your spending categories",
    text: "Create categories for everyday spending, then give each one a dollar budget. Your plan shows how much is still unallocated.",
    action: "Configure spending categories",
    view: "View spending categories",
    preview: "Spending budgets",
    rows: [
      ["Groceries", "$400"],
      ["Transport", "$150"],
    ],
  },
  {
    title: "Set savings targets",
    text: "Set a monthly target for each savings category. The targets add up to planned savings. Confirmed contributions show how much you actually saved.",
    action: "Configure savings categories",
    view: "View savings categories",
    preview: "Monthly savings targets",
    rows: [
      ["Vacation", "$200"],
      ["General savings", "$300"],
    ],
  },
  {
    title: "Add your payment labels",
    text: "Give your cards and debit accounts recognizable names so each expense appears under the right payment method in your report.",
    action: "Configure payment labels",
    view: "View payment labels",
    preview: "Payment methods",
    rows: [
      ["Visa", "Credit card"],
      ["Everyday debit", "Debit account"],
    ],
  },
  {
    title: "Record your first entry",
    text: "Use Quick Add for an expense or a savings contribution. For savings, pick the category and confirm the contribution actually happened.",
    action: "Open Quick Add",
    view: "View activity",
    preview: "Quick Add · Expense",
    rows: [
      ["Amount", "$24.50"],
      ["Category", "Groceries"],
    ],
  },
] as const;

type GuideProps = {
  steps: boolean[];
  error?: string;
  onClose: () => void;
  onAction: (index: number) => void;
  onFinish: () => void;
  canWrite: boolean;
};

export function SetupGuide({
  steps,
  onClose,
  onAction,
  onFinish,
  error,
  canWrite,
}: GuideProps) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [index, setIndex] = useState(() =>
    Math.max(
      0,
      guide.findIndex((_, step) => !steps[step]),
    ),
  );
  const step = guide[index];
  const complete = guide.every((_, i) => steps[i]);
  const last = index === guide.length - 1;

  useEffect(() => {
    const element = dialog.current;
    element?.showModal();
    return () => {
      element?.close();
    };
  }, []);

  return (
    <dialog
      ref={dialog}
      className="setup-guide"
      aria-labelledby="setup-guide-title"
      onCancel={(event) => {
        event.preventDefault();
        onClose();
      }}
    >
      <div className="setup-guide-top">
        <div>
          <p className="kicker">Household setup guide</p>
          <h2 id="setup-guide-title">Welcome to Sobio</h2>
        </div>
        <button
          className="quiet setup-guide-close"
          type="button"
          aria-label="Dismiss guide"
          onClick={onClose}
        >
          ×
        </button>
      </div>

      <ol className="setup-guide-progress" aria-label="Setup steps">
        {guide.map((item, i) => (
          <li
            key={item.title}
            data-complete={!!steps[i]}
            aria-current={i === index ? "step" : undefined}
          >
            <span className="setup-guide-sr">
              {item.title} · {steps[i] ? "Configured" : "To do"}
            </span>
          </li>
        ))}
      </ol>

      <div className="setup-guide-body">
        <div aria-live="polite" aria-atomic="true">
          <div className="setup-guide-meta">
            <span>
              Step {index + 1} of {guide.length}
            </span>
            <span
              className={steps[index] ? "setup-guide-configured" : undefined}
            >
              {steps[index] ? "✓ Configured" : "To do"}
            </span>
          </div>
          <h3>{step.title}</h3>
          <p>{step.text}</p>
        </div>
        <figure
          className="setup-guide-preview"
          data-layout={
            ["income", "budget", "savings", "methods", "entry"][index]
          }
        >
          <figcaption>
            <span>{step.preview}</span>
            <span>Example</span>
          </figcaption>
          {step.rows.map(([label, value]) => (
            <div className="setup-guide-preview-row" key={label}>
              <span>{label}</span>
              <strong>{value}</strong>
            </div>
          ))}
        </figure>
        <button
          className="primary"
          type="button"
          onClick={() => onAction(index)}
        >
          {canWrite ? step.action : step.view}
        </button>
      </div>

      {error && <p role="alert">{error}</p>}
      <div className="setup-guide-footer">
        <button
          className="quiet"
          type="button"
          disabled={index === 0}
          onClick={() => setIndex(index - 1)}
        >
          Back
        </button>
        {last ? (
          <button type="button" onClick={complete ? onFinish : onClose}>
            {complete ? "Finish setup" : "Close guide"}
          </button>
        ) : (
          <button type="button" onClick={() => setIndex(index + 1)}>
            Next
          </button>
        )}
      </div>
    </dialog>
  );
}
