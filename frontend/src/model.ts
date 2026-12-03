import type { SupabaseClient } from "@supabase/supabase-js";

export type Status = "Normal" | "Warning" | "Over Budget";
export type Category = {
  id: string;
  name: string;
  archived: boolean;
  budget: string;
  spent: string;
  status: Status;
  progress: number;
};
export type Label = {
  id: string;
  name: string;
  kind: "credit" | "debit";
  archived: boolean;
  gross: string;
  credits: string;
  net: string;
  spent: string;
};
export type Split = {
  split_id: string;
  category_id: string;
  subcategory_id: string | null;
  amount: string;
};
export function splitName(
  data: Month,
  line: Pick<Split, "category_id" | "subcategory_id">,
) {
  return [
    data.categories.find((c) => c.id === line.category_id)?.name,
    data.subcategories.find((s) => s.id === line.subcategory_id)?.name,
  ]
    .filter(Boolean)
    .join(" / ");
}
export type Purchase = {
  splits: Split[];
  id: string;
  version: number;
  linked_credits: Pick<
    Credit,
    "date" | "kind" | "amount" | "label_id" | "split_id"
  >[];
  purchased_on: string;
  amount: string;
  category_id: string | null;
  label_id: string;
  merchant: string;
  notes: string;
  voided: boolean;
  recorded_at: string;
  actor: string;
};
export type PlanSnapshot = {
  version: number;
  income: string;
  savings: string;
  allocations: Record<string, string>;
  targets: Record<string, string>;
  allowance: string;
  unallocated: string;
  recorded_at: string;
};
export type Goal = {
  id: string;
  name: string;
  destination: string;
  archived: boolean;
  target: string;
  actual: string;
  percent: number | null;
};
export type Entry = {
  id: string;
  version: number;
  date: string;
  amount: string;
  notes: string;
  voided: boolean;
  recorded_at: string;
  actor: string;
};
export type Contribution = Entry & { goal_id: string; destination: string };
export type Credit = Entry & {
  purchase_id: string;
  split_id: string;
  purchase_splits: Split[];
  subcategory_id: string | null;
  kind: "refund" | "reimbursement";
  label_id: string | null;
  category_id: string;
  merchant: string;
  purchase_date: string;
};
export type Month = {
  goals: Goal[];
  contributions: Contribution[];
  credits: Credit[];
  steps: boolean[];
  guide_state: null | "dismissed" | "completed";
  savings_percent: number | null;
  saved: string;
  planned_savings: string;
  gross: string;
  total_credits: string;
  unknown_credits: string;
  household: string;
  role: "owner" | "editor" | "viewer";
  categories: Category[];
  subcategories: {
    id: string;
    category_id: string;
    name: string;
    archived: boolean;
  }[];
  labels: Label[];
  plan: null | PlanSnapshot;
  plan_history: PlanSnapshot[];
  purchases: Purchase[];
  spent: string;
  allowance: string;
  remaining: string;
  status: Status;
};
export function money(value: string) {
  const [units, cents = ""] = value.replace(/^-/, "").split(".");
  return (
    (value.startsWith("-") ? "−$" : "$") +
    units.replace(/\B(?=(\d{3})+(?!\d))/g, ",") +
    "." +
    cents.padEnd(2, "0").slice(0, 2)
  );
}
export function today() {
  const now = new Date();
  return [
    now.getFullYear(),
    String(now.getMonth() + 1).padStart(2, "0"),
    String(now.getDate()).padStart(2, "0"),
  ].join("-");
}
export function apiFor(client: SupabaseClient, subject: string) {
  return async function api<T>(
    path: string,
    method = "GET",
    body?: unknown,
  ): Promise<T> {
    const {
      data: { session },
    } = await client.auth.getSession();
    if (!session || session.user.id !== subject)
      throw Error("Please sign in again.");
    const response = await fetch("/api/" + path, {
      method,
      cache: "no-store",
      headers: {
        Authorization: "Bearer " + session.access_token,
        "Content-Type": "application/json",
      },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    if (!response.ok) {
      const error = await response.json().catch(() => ({}));
      throw Error(
        typeof error.detail === "string"
          ? error.detail
          : "Check the form and try again.",
      );
    }
    const result = await response.json();
    const current = await client.auth.getSession();
    if (current.data.session?.user.id !== subject)
      throw Error("Session changed. Please sign in again.");
    return result;
  };
}
export type Api = ReturnType<typeof apiFor>;
