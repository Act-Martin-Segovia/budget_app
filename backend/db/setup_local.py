"""Start a personal native Supabase stack and configure the first local owner."""

import getpass
import json
import os
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote, urlsplit
from uuid import UUID

import httpx

ROOT = Path(__file__).resolve().parents[2]


def main() -> None:
    config = ROOT / ".env"
    print("Starting the local Sobio Supabase stack…", flush=True)
    result = subprocess.run(
        [
            "supabase",
            "--output-format",
            "json",
            "--workdir",
            str(ROOT),
            "stack",
            "start",
            "--runtime",
            "native",
            "--stack",
            "personal",
            "--eager",
            "--exclude",
            "realtime,storage,functions,studio,mail,analytics,pooler",
        ],
        env={**os.environ, "DO_NOT_TRACK": "1", "SUPABASE_EXPERIMENTAL_STACK": "1"},
        capture_output=True,
        text=True,
    )
    if result.returncode:
        sys.exit(
            "Local stack startup failed. Check the CLI installation and available local ports."
        )
    status = json.loads(result.stdout.strip().splitlines()[-1])
    settings = status["env"]
    url = settings["API_URL"]
    db = urlsplit(settings["DB_URL"])
    if (
        status["runtime"] != "native"
        or urlsplit(url).hostname != "127.0.0.1"
        or db.hostname != "127.0.0.1"
        or db.path != "/postgres"
    ):
        sys.exit("Expected a local native stack.")
    # A running named stack can predate the checked-out migrations.
    subprocess.run(
        ["supabase", "--workdir", str(ROOT), "migration", "up", "--stack", "personal"],
        env={**os.environ, "DO_NOT_TRACK": "1", "SUPABASE_EXPERIMENTAL_STACK": "1"},
        check=True,
    )
    if config.exists():
        print(
            "Local services ready. Existing .env preserved. Check its local URL and household before launch."
        )
        return

    email = input("Local owner email: ").strip()
    password = getpass.getpass("Local owner password (at least 8 characters): ")
    if len(password) < 8:
        sys.exit("Choose a password of at least 8 characters.")
    with httpx.Client(
        base_url=url, headers={"apikey": settings["PUBLISHABLE_KEY"]}, trust_env=False
    ) as auth:
        credentials = {"email": email, "password": password}
        user = auth.post("/auth/v1/token?grant_type=password", json=credentials)
        if user.status_code == 400:
            user = auth.post("/auth/v1/signup", json=credentials)
        if not user.is_success or not user.json().get("access_token"):
            sys.exit("Local email/password authentication failed. Check the user and password.")
        subject = str(UUID(user.json()["user"]["id"]))

    # Recover an existing owner relationship following interrupted setup. The
    # administrator connection exists only inside this local provisioning process.
    pg_env = {
        **os.environ,
        "PGHOST": db.hostname,
        "PGPORT": str(db.port),
        "PGDATABASE": "postgres",
        "PGUSER": unquote(db.username),
        "PGPASSWORD": unquote(db.password),
    }
    psql = ["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1", "-v", "owner_id=" + subject]
    previous = subprocess.run(
        psql + ["-At"],
        input="""SELECT household_id FROM sobio.household_members
        WHERE user_id=:'owner_id' AND member_role='owner' AND revoked_at IS NULL ORDER BY household_id;""",
        env=pg_env,
        capture_output=True,
        text=True,
        check=True,
    ).stdout.splitlines()
    if len(previous) > 1:
        sys.exit("This user already owns multiple households. Select one explicitly in .env.")
    if previous:
        household = str(UUID(previous[0]))
    else:
        name = input("Household name: ").strip()
        created = subprocess.run(
            psql
            + [
                "-v",
                "household_name=" + name,
                "-f",
                str(ROOT / "backend/db/provision_personal.sql"),
            ],
            env=pg_env,
            capture_output=True,
            text=True,
            check=True,
        )
        household = str(UUID(created.stdout.strip().split("SOBIO_HOUSEHOLD_ID=")[-1]))
    with os.fdopen(os.open(config, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as file:
        file.write(
            f"SUPABASE_URL={url}\nSUPABASE_PUBLISHABLE_KEY={settings['PUBLISHABLE_KEY']}\nSOBIO_HOUSEHOLD_ID={household}\n"
        )
    print(
        "Local household configured. Start FastAPI and sign in with the email and password you just used."
    )


if __name__ == "__main__":
    main()
