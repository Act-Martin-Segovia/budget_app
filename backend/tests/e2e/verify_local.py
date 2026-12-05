"""Verify a freshly started, disposable CLI native stack with real Auth and PostgREST.

Run through the documented local smoke-test command. This creates synthetic users
and a new household. It never reads a project .env or accepts a hosted URL.
"""

import json
import os
import secrets
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from decimal import Decimal
from pathlib import Path
from tempfile import TemporaryFile
from threading import Barrier
from urllib.parse import unquote, urlsplit
from uuid import uuid4

import httpx

ROOT = Path(__file__).resolve().parents[3]


def main() -> None:
    work = Path(sys.argv[1]).resolve()
    if work.parent != Path("/tmp").resolve() or not work.name.startswith("sobio-mvp-stack."):
        raise ValueError("Expected a new disposable stack in /tmp")
    status = json.loads((work / "start.log").read_text().splitlines()[-1])
    env = status["env"]
    database = urlsplit(env["DB_URL"])
    origin = env["API_URL"]
    if (
        status["runtime"] != "native"
        or urlsplit(origin).hostname != "127.0.0.1"
        or database.hostname != "127.0.0.1"
        or database.path != "/postgres"
    ):
        raise ValueError("Local native stack required")
    # Check both live port bindings came from this CLI stack start.
    if (
        status["endpoints"]["database.sql"]["port"] != database.port
        or status["endpoints"]["auth.http"]["port"] != urlsplit(origin).port
    ):
        raise ValueError("Local stack endpoint mismatch")
    key = env["PUBLISHABLE_KEY"]
    password = secrets.token_urlsafe(24)
    headers = {"apikey": key}
    with httpx.Client(base_url=origin, headers=headers, trust_env=False) as supabase:

        def account():
            email = f"sobio-{uuid4().hex}@example.test"
            res = supabase.post("/auth/v1/signup", json={"email": email, "password": password})
            res.raise_for_status()
            user = res.json()
            return email, user["user"]["id"], user["access_token"]

        email, subject, token = account()
        _, _, outsider = account()
        db_env = {
            **os.environ,
            "PGHOST": "127.0.0.1",
            "PGPORT": str(database.port),
            "PGDATABASE": "postgres",
            "PGUSER": unquote(database.username),
            "PGPASSWORD": unquote(database.password),
        }
        subprocess.run(
            ["psql", "-X", "-q", "-f", str(ROOT / "backend/db/verify_release.sql")],
            env=db_env,
            check=True,
        )
        setup = subprocess.run(
            [
                "psql",
                "-X",
                "-q",
                "-v",
                f"owner_id={subject}",
                "-v",
                "household_name=Test household",
                "-v",
                "first_release=1",
                "-f",
                str(ROOT / "backend/db/provision_personal.sql"),
            ],
            env=db_env,
            capture_output=True,
            text=True,
            check=True,
        )
        repeated = subprocess.run(setup.args, env=db_env, capture_output=True, text=True)
        assert repeated.returncode != 0 and "Household already exists" in repeated.stderr
        household = setup.stdout.strip().split("SOBIO_HOUSEHOLD_ID=")[-1]
        from uuid import UUID

        household = str(UUID(household))
        rpc_headers = {
            "Authorization": f"Bearer {token}",
            "Content-Profile": "sobio_api",
            "X-Sobio-Household": household,
        }

        def read(overrides, target=household):
            return supabase.post(
                "/rest/v1/rpc/month_view",
                headers={**rpc_headers, **overrides},
                json={"target_household": target, "plan_month": "2026-12-01"},
            )

        assert read({}).status_code == 200
        assert read({"Authorization": "Bearer invalid"}).status_code in (401, 403)
        assert read({"Authorization": "Bearer " + outsider}).status_code == 403
        assert read({"X-Sobio-Household": str(uuid4())}).status_code == 403
        assert read({"X-Sobio-Household": ""}).status_code == 403
        for private_schema in ("sobio", "public", "graphql_public"):
            assert read({"Content-Profile": private_schema}).status_code == 406
        unauthenticated = supabase.post(
            "/rest/v1/rpc/month_view",
            headers={"Content-Profile": "sobio_api"},
            json={"target_household": household, "plan_month": "2026-12-01"},
        )
        assert unauthenticated.status_code in (401, 403)
        definition = {
            "target_household": household,
            "kind": "savings",
            "new_name": "Denied",
            "definition_id": None,
            "destination_label": "",
            "is_archived": False,
        }
        denied = supabase.post(
            "/rest/v1/rpc/manage_definition",
            json=definition,
            headers={**rpc_headers, "Authorization": "Bearer " + outsider},
        )
        assert denied.status_code == 403
        premature = supabase.post(
            "/rest/v1/rpc/set_guide",
            headers=rpc_headers,
            json={
                "target_household": household,
                "plan_month": "2026-12-01",
                "guide_state": "completed",
            },
        )
        assert premature.status_code == 400
        print("PASS real Supabase JWT, PostgREST membership, scope and private schema", flush=True)
        run_env = {
            **os.environ,
            "SUPABASE_URL": origin,
            "SUPABASE_PUBLISHABLE_KEY": key,
            "SOBIO_HOUSEHOLD_ID": household,
        }
        # Use an OS-assigned loopback port, handed directly to uvicorn via fd.
        import socket

        with socket.socket() as server, TemporaryFile() as log:
            server.bind(("127.0.0.1", 0))
            port = server.getsockname()[1]
            api_url = f"http://127.0.0.1:{port}"
            process = subprocess.Popen(
                [
                    sys.executable,
                    "-m",
                    "uvicorn",
                    "sobio.api:app",
                    "--app-dir",
                    "backend",
                    "--fd",
                    str(server.fileno()),
                ],
                cwd=ROOT,
                env=run_env,
                stdout=log,
                stderr=log,
                pass_fds=(server.fileno(),),
            )
            try:
                for _ in range(100):
                    if process.poll() is not None:
                        raise RuntimeError("Local FastAPI failed to start")
                    try:
                        if httpx.get(
                            api_url + "/api/config", timeout=1, trust_env=False
                        ).is_success:
                            break
                    except httpx.RequestError:
                        pass
                    time.sleep(0.1)
                with httpx.Client(base_url=api_url, trust_env=False) as api:
                    for credential in ("", "Bearer invalid", "Bearer " + outsider):
                        assert api.get(
                            "/api/export", headers={"Authorization": credential}
                        ).status_code in (401, 403)
                subprocess.run(
                    ["node", "smoke.mjs"],
                    cwd=ROOT / "frontend",
                    check=True,
                    env={
                        **os.environ,
                        "SOBIO_TEST_ORIGIN": api_url,
                        "SOBIO_TEST_EMAIL": email,
                        "SOBIO_TEST_PASSWORD": password,
                    },
                )
                # Exercise two simultaneous direct RPCs, independently of FastAPI.
                month_data = read({}).json()
                purchase = str(uuid4())
                allocation = str(uuid4())
                purchase_command = {
                    "target_household": household,
                    "purchase_id": purchase,
                    "expected_version": 0,
                    "purchase_date": "2026-12-01",
                    "purchase_amount": "500.00",
                    "allocations": [
                        {
                            "split_id": allocation,
                            "category_id": month_data["categories"][0]["id"],
                            "amount": "100.00",
                        },
                        {
                            "split_id": str(uuid4()),
                            "category_id": month_data["categories"][1]["id"],
                            "amount": "400.00",
                        },
                    ],
                    "paid_with": month_data["labels"][0]["id"],
                    "merchant_name": "",
                    "note": "",
                }
                rpc_path = "/rest/v1/rpc/save_allocated_purchase"
                outsider_headers = {**rpc_headers, "Authorization": "Bearer " + outsider}
                assert (
                    supabase.post(
                        rpc_path, headers=outsider_headers, json=purchase_command
                    ).status_code
                    == 403
                )
                purchase_result = supabase.post(
                    rpc_path, headers=rpc_headers, json=purchase_command
                )
                purchase_result.raise_for_status()
                commands = [
                    {
                        "target_household": household,
                        "purchase": purchase,
                        "allocation_id": allocation,
                        "command_id": str(uuid4()),
                        "entry_id": str(uuid4()),
                        "expected_version": 0,
                        "entry_date": "2026-12-02",
                        "credit_kind": "refund",
                        "amount": "60.00",
                        "receiving_label": None,
                        "note": "",
                        "void_entry": False,
                    }
                    for _ in range(2)
                ]
                assert (
                    supabase.post(
                        "/rest/v1/rpc/save_split_credit", headers=outsider_headers, json=commands[0]
                    ).status_code
                    == 403
                )
                barrier = Barrier(2)

                def submit_credit(command):
                    barrier.wait(timeout=5)
                    return supabase.post(
                        "/rest/v1/rpc/save_split_credit", headers=rpc_headers, json=command
                    )

                with ThreadPoolExecutor(max_workers=2) as pool:
                    responses = list(pool.map(submit_credit, commands))
                assert sorted(r.status_code for r in responses) == [200, 400]
                accepted = commands[next(i for i, r in enumerate(responses) if r.is_success)]
                assert (
                    supabase.post(
                        "/rest/v1/rpc/save_split_credit", headers=rpc_headers, json=accepted
                    ).status_code
                    == 200
                )
                credits = [c for c in read({}).json()["credits"] if c["purchase_id"] == purchase]
                assert len(credits) == 1 and credits[0]["amount"] == "-60.00"
                print(
                    "PASS concurrent split credit cap and idempotent replay through PostgREST",
                    flush=True,
                )

                def recurring(operation, payload=None, **overrides):
                    return supabase.post(
                        "/rest/v1/rpc/" + operation,
                        headers={**rpc_headers, **overrides},
                        json={"target_household": household, **(payload or {})},
                    )

                assert recurring("process_recurring", Authorization="Bearer " + outsider).status_code == 403
                assert recurring("process_recurring", Authorization="Bearer invalid").status_code in (401, 403)
                scheduled = recurring("process_recurring").json()["today"]
                month = scheduled[:7]
                api_headers = {"Authorization": "Bearer " + token}
                with httpx.Client(base_url=api_url, headers=api_headers, trust_env=False) as api:
                    before = api.get("/api/months/" + month).json()
                    rule = {
                        "rule": str(uuid4()),
                        "expected_version": 0,
                        "description": "Concurrent recurring split",
                        "expense_amount": "500.00",
                        "paid_with": purchase_command["paid_with"],
                        "parts": purchase_command["allocations"],
                        "start_date": scheduled,
                        "cadence": "weekly",
                        "monthly_day": None,
                        "posting_mode": "automatic",
                    }
                    denied = recurring("save_recurring_rule", rule, Authorization="Bearer " + outsider)
                    assert denied.status_code == 403
                    invalid = recurring("save_recurring_rule", rule | {"expense_amount": "500.01"})
                    assert invalid.status_code == 400
                    recurring("save_recurring_rule", rule).raise_for_status()
                    barrier = Barrier(2)

                    def run_recurring(_):
                        barrier.wait(timeout=5)
                        return recurring("process_recurring")

                    with ThreadPoolExecutor(max_workers=2) as pool:
                        for result in pool.map(run_recurring, range(2)):
                            result.raise_for_status()
                    api.post("/api/recurring/process").raise_for_status()
                    after = api.get("/api/months/" + month).json()
                    recorded = [
                        p for p in after["purchases"] if p["merchant"] == rule["description"]
                    ]
                    assert len(recorded) == 1 and recorded[0]["purchased_on"] == scheduled
                    assert Decimal(after["spent"]) - Decimal(before["spent"]) == 500

                    def by_id(data, collection, amount):
                        return {item["id"]: Decimal(item[amount]) for item in data[collection]}

                    before_categories = by_id(before, "categories", "spent")
                    after_categories = by_id(after, "categories", "spent")
                    for part in rule["parts"]:
                        cat = part["category_id"]
                        assert after_categories[cat] - before_categories[cat] == Decimal(part["amount"])
                    label = rule["paid_with"]
                    assert by_id(after, "labels", "gross")[label] - by_id(before, "labels", "gross")[label] == 500
                    hist = api.get(f"/api/purchases/{recorded[0]['id']}/history").json()
                    assert len(hist) == 1 and hist[0]["version"] == 1

                    pending_rule = rule | {
                        "rule": str(uuid4()),
                        "description": "Concurrent recurring confirmation",
                        "posting_mode": "confirmation",
                    }
                    recurring("save_recurring_rule", pending_rule).raise_for_status()
                    d = recurring("process_recurring")
                    d.raise_for_status()
                    item = next(o for o in d.json()["pending"] if o["rule_id"] == pending_rule["rule"])
                    barrier = Barrier(2)

                    def confirm_recurring(_):
                        barrier.wait(timeout=5)
                        return recurring("resolve_recurring", {
                            "occurrence": item["id"],
                            "action": "confirm",
                            "expected_version": item["version"],
                        })

                    with ThreadPoolExecutor(max_workers=2) as pool:
                        versions = []
                        for result in pool.map(confirm_recurring, range(2)):
                            result.raise_for_status()
                            versions.append(result.json())
                    assert versions == [2, 2]
                    assert len(api.get(f"/api/purchases/{item['id']}/history").json()) == 1
                print("PASS concurrent recurring processing, direct RPC authorization, exact split totals and retry", flush=True)
            except Exception:
                log.seek(0)
                for line in log.read().decode().splitlines():
                    if "Error:" in line or "Exception:" in line:
                        print(line)
                raise
            finally:
                process.terminate()
                process.wait(timeout=15)


if __name__ == "__main__":
    main()
