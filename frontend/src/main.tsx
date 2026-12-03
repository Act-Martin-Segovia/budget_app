import { useEffect, useState, useMemo, type FormEvent } from "react";
import { createRoot } from "react-dom/client";
import {
  createClient,
  type Session,
  type SupabaseClient,
} from "@supabase/supabase-js";
import { Brand, Planner } from "./planner";
import { apiFor } from "./model";
import "./styles.css";

function App({ client }: { client: SupabaseClient }) {
  const [session, setSession] = useState<Session | null | undefined>(undefined);
  const [error, setError] = useState(""),
    [busy, setBusy] = useState(false);
  useEffect(() => {
    const { data } = client.auth.onAuthStateChange((_event, value) =>
      setSession(value),
    );
    return () => data.subscription.unsubscribe();
  }, [client]);
  const api = useMemo(
    () => apiFor(client, session?.user.id || ""),
    [client, session?.user.id],
  );
  async function login(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const fields = new FormData(e.currentTarget);
    setBusy(true);
    setError("");
    try {
      const { error } = await client.auth.signInWithPassword({
        email: String(fields.get("email")).trim(),
        password: String(fields.get("password")),
      });
      if (error) throw error;
    } catch (err) {
      setError(err instanceof Error ? err.message : "Sign-in failed.");
    } finally {
      setBusy(false);
    }
  }
  if (session)
    return (
      <Planner
        key={session.user.id}
        api={api}
        signOut={async () => {
          const { error } = await client.auth.signOut({ scope: "local" });
          if (error) throw error;
        }}
      />
    );
  return (
    <main className="login">
      <div className="loginBody">
        <Brand />
        <p className="kicker">Household planner</p>
        <h1>Sign in to Sobio</h1>
        {session === undefined ? (
          <p>Checking session…</p>
        ) : (
          <form onSubmit={login}>
            <label>
              Email
              <input
                name="email"
                type="email"
                autoComplete="username"
                required
              />
            </label>
            <label>
              Password
              <input
                name="password"
                type="password"
                autoComplete="current-password"
                required
              />
            </label>
            {error && <p role="alert">{error}</p>}
            <button className="primary" disabled={busy}>
              {busy ? "Signing in…" : "Sign in"}
            </button>
          </form>
        )}
      </div>
    </main>
  );
}
const root = createRoot(document.getElementById("root")!);
fetch("/api/config", { cache: "no-store" })
  .then(async (r) => {
    if (!r.ok) throw Error();
    const cfg = await r.json();
    root.render(<App client={createClient(cfg.url, cfg.publishableKey)} />);
  })
  .catch(() =>
    root.render(
      <main role="alert">
        <h1>Sobio is unavailable</h1>
        <p>Check the API configuration and reload.</p>
      </main>,
    ),
  );
