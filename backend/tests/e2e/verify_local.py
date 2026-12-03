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
from pathlib import Path
from tempfile import TemporaryFile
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
        setup = subprocess.run(
            [
                "psql",
                "-X",
                "-q",
                "-v",
                f"owner_id={subject}",
                "-v",
                "household_name=Test household",
                "-f",
                str(ROOT / "backend/db/provision_personal.sql"),
            ],
            env=db_env,
            capture_output=True,
            text=True,
            check=True,
        )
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
        assert read({"Content-Profile": "sobio"}).status_code in (404, 406)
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
