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
  spent: string;
};
export type Purchase = {
  id: string;
  version: number;
  purchased_on: string;
  amount: string;
  category_id: string;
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
  recorded_at: string;
};
export type Month = {
  household: string;
  role: "owner" | "editor" | "viewer";
  categories: Category[];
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
