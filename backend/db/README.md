# Household database foundation

For the personal planner migration (0002), provisioning, financial RPCs, and app setup, see the [personal MVP guide](../../docs/PERSONAL_MVP.md).

Migration 0001 targets PostgreSQL 16+ with Supabase's `anon`, `authenticated`, `service_role`, `auth.uid()` and `auth.jwt()` contracts. The four tables and authorization helpers live in the private `sobio` schema. The initial migration exposes `sobio_api.list_categories(target_household uuid)`. It returns category IDs, names and archival flags, ordered by name and ID.

## Request and authorization contract

1. React signs in through Supabase Auth. Future FastAPI handlers must verify the user's access token against the configured project, signing algorithm, issuer, audience and expiry, then forward that original token in the Bearer authorization header to the project's Data API with a publishable API key. Keep request tokens separate across simultaneous calls.
2. A scoped FastAPI route must derive both the RPC argument and the `X-Sobio-Household` header from its single selected household. For a POST to `/rest/v1/rpc/list_categories`, use `Content-Profile: sobio_api` and a JSON body containing `target_household`. PostgREST authenticates the JWT and executes the request as the shared `authenticated` role, with transaction-scoped claims and lower-case header names. No per-user database principals or direct user SQL credentials are needed.
3. The header selects one household. The invoker RPC rejects missing or conflicting scope and denied membership. RLS checks the same header even on queries that omit a household filter. A malformed UUID or malformed headers JSON produces an error. The membership lookup requires a matching `auth.uid()`, active membership, and a non-anonymous account. Household-role claims and user-editable metadata have no authority.
4. Membership changes are read from the database on each statement. A committed revocation takes effect for the next READ COMMITTED statement even if the user's token remains valid. Already-running statements retain their snapshot. Each future report, export, backup, AI tool and financial command must use exactly one household and reauthorize any subsequent delivery.
5. A user with a publishable key and valid JWT can call an exposed RPC directly. Each future write RPC must enforce monetary invariants and authorization in its own atomic database transaction. FastAPI validation alone cannot protect that boundary.

Only expose `sobio_api` for Sobio through the Data API. Keep `sobio` outside exposed schemas and audit other exposed views, functions and enabled API surfaces for alternate access. Schema exposure and real JWT verification are deployment/integration checks. ACLs grant authenticated invoker functions the underlying SQL rights they need; clients must never receive a database login or an arbitrary-SQL endpoint that can manufacture request claims. No ordinary operation uses a secret API key, service-role credential, table owner or BYPASSRLS connection. [Supabase RLS](https://supabase.com/docs/guides/database/postgres/row-level-security) · [Data API exposure](https://supabase.com/docs/guides/api/securing-your-api) · [JWT verification](https://supabase.com/docs/guides/auth/jwts)

| Active membership | Private database permissions within the selected household |
| --- | --- |
| Viewer | Read household details, own membership, categories and subcategories. |
| Editor | Viewer permissions plus create, rename, archive and restore category definitions. |
| Owner | Editor permissions plus household rename, roster inspection, role changes between editor and viewer, and revocation of an active non-owner. |

Ordinary writes cannot delete definitions, change their keys, grant ownership, insert a membership or reactivate a revoked membership. Archive retains IDs and parent references for history. Case-folded, space-trimmed names are unique among active siblings. New-use pickers should check both a child and its parent for archival.

## Migration and administration

Use a separate migration administrator with permission to create schemas and roles, reference the platform Auth functions and grant role membership. The migration temporarily grants it SET (without inheritance) on the new function-owner role and temporarily grants that role CREATE on the private schema. Both temporary grants are revoked in the migration transaction. [Supabase ownership transfers](https://supabase.com/kb/troubleshooting/cant-revoke-a-role-membership-granted-by-supabase_admin-d08922)

The reader role can select four membership columns under forced RLS. Its dedicated policy restricts visibility to the verified user's active, selected membership. Platform Auth functions are resolved when the migration defines this policy; the reader needs EXECUTE on those functions (the platform default). It needs no grant option or schema-wide access to Auth. Its only definer function has a fixed search path and qualified table reference. [Supabase Auth schema permissions](https://supabase.com/kb/troubleshooting/permission-errors-when-granting-custom-roles-access-to-the-auth-schema-9e32e7)

Membership user IDs are external Supabase subject UUIDs. A future trusted bootstrap must verify the permanent identity and consume a one-time onboarding authorization while creating a new household and its first owner atomically. A future invitation must bind the selected household, intended verified recipient and non-owner role to an expiring one-time token. Recheck the inviter's current authority at acceptance, derive the recipient from the authenticated session, and consume the token and create/reactivate membership atomically. Owner succession requires separately authorized administration. No bootstrap, invitations or workers are implemented here.

## Local verification and recovery

From the repository root with PostgreSQL 16+ tools on PATH:

```sh
bash backend/tests/postgres/run_household_scope.sh
```

The runner creates a fresh private socket-only cluster. It verifies the database, socket transport, cluster name, local data directory and system identifier before running fixtures, migration or rollback. The migration runs as a non-superuser role administrator. Permission tests use the shared restricted role on a reused session. The runner verifies rollback, preserves the platform fixtures, reapplies and reruns the isolation tests.

The plain PostgreSQL fixture simulates verified request claims and headers. It does not authenticate tokens or test HTTP schema exposure. Before deployment, exercise missing, expired, wrong-project and tampered tokens, concurrent users, selector propagation, private-schema denial, direct RPC calls and revocation through a real local Supabase/PostgREST flow using a publishable key and user tokens. Keep administrative setup credentials out of the request client.

The provided rollback is guarded for the disposable local cluster. Populated environments require an independently reviewed recovery plan and a verified, authorized recovery copy.
