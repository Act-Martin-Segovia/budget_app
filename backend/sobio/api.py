"""Personal planner HTTP boundary. The configured household is still subject to RLS."""

import base64
import json
import logging
import os
import re
import time
from contextlib import asynccontextmanager
from dataclasses import dataclass
from datetime import date
from decimal import Decimal
from pathlib import Path
from typing import Annotated, Literal
from urllib.parse import urlsplit
from uuid import UUID

import httpx
from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, ConfigDict, Field, StringConstraints

from .budget_status import BudgetStatus, budget_status
from .spending_capacity import calculate_monthly_spending_capacity


def jwt_payload(token: str) -> dict:
    _, payload, _ = token.split(".")
    data = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
    if not isinstance(data, dict):
        raise ValueError("Invalid token")
    return data


logger = logging.getLogger("uvicorn.error")
dist = Path(__file__).resolve().parents[2] / "frontend/dist"


def hosted_origin(value: str) -> str:
    # The release uses the default HTTPS port and an exact DNS host.
    origin = value.rstrip("/").lower()
    if not re.fullmatch(r"https://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}", origin):
        raise ValueError("Expected an HTTPS origin with a DNS hostname")
    return origin


@dataclass(frozen=True)
class Settings:
    url: str
    key: str
    household: UUID
    public_url: str | None = None

    @classmethod
    def load(cls) -> "Settings":
        url = os.environ["SUPABASE_URL"].rstrip("/")
        parsed = urlsplit(url)
        if (
            not parsed.hostname
            or parsed.username
            or parsed.password
            or parsed.query
            or parsed.fragment
            or parsed.path
            or (
                parsed.scheme != "https"
                and not (
                    parsed.scheme == "http" and parsed.hostname in {"localhost", "127.0.0.1", "::1"}
                )
            )
        ):
            raise ValueError("Configure an HTTPS Supabase origin or HTTP loopback")
        key = os.environ["SUPABASE_PUBLISHABLE_KEY"]
        mode = os.environ.get("SOBIO_ENV", "local")
        if mode not in {"local", "production"}:
            raise ValueError("Invalid SOBIO_ENV")
        deployed = mode == "production" or os.environ.get("RENDER") == "true"
        public_url = None
        if deployed:
            public_url = hosted_origin(
                os.environ.get("SOBIO_PUBLIC_URL") or os.environ.get("RENDER_EXTERNAL_URL", "")
            )
            url = hosted_origin(url)
            if not re.fullmatch(r"sb_publishable_[A-Za-z0-9_-]+", key):
                raise ValueError("Production requires a publishable key")
        if not key.startswith("sb_publishable_") and jwt_payload(key).get("role") != "anon":
            raise ValueError("A publishable or legacy anon key is required")
        return cls(url, key, UUID(os.environ["SOBIO_HOUSEHOLD_ID"]), public_url)


@asynccontextmanager
async def lifespan(app: FastAPI):
    try:
        app.state.settings = Settings.load()
    except (KeyError, ValueError, TypeError):
        raise RuntimeError(
            "Invalid Sobio startup configuration. Check the required environment variables."
        ) from None
    if app.state.settings.public_url and not (dist / "index.html").is_file():
        raise RuntimeError("Compiled Sobio frontend is missing")
    logger.info("Sobio startup configuration validated")
    async with httpx.AsyncClient(timeout=15, trust_env=False) as client:
        app.state.client = client
        yield


app = FastAPI(title="Sobio household planner", lifespan=lifespan)
bearer = HTTPBearer(auto_error=False)


@app.middleware("http")
async def cache_policy(request: Request, call_next):
    public_url = request.app.state.settings.public_url
    if public_url:
        hostname = urlsplit(public_url).hostname
        if request.headers.get("host", "").lower() not in {hostname, f"{hostname}:443"}:
            return JSONResponse({"detail": "Unrecognized host"}, status_code=400)
        if request.headers.get("origin", public_url) != public_url:
            return JSONResponse({"detail": "Origin denied"}, status_code=403)
    response = await call_next(request)
    if public_url:
        response.headers["Strict-Transport-Security"] = "max-age=31536000"
        response.headers["Content-Security-Policy"] = (
            "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
            f"connect-src 'self' {request.app.state.settings.url}; "
            "object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
        )
    if request.url.path.startswith("/api/"):
        response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Referrer-Policy"] = "no-referrer"
    return response


@app.exception_handler(httpx.RequestError)
async def upstream_unavailable(request: Request, exc: httpx.RequestError) -> JSONResponse:
    logger.warning("Supabase request unavailable")
    return JSONResponse({"detail": "Supabase is unavailable. Please retry."}, status_code=503)


@app.get("/healthz", include_in_schema=False)
def health() -> dict[str, str]:
    return {"status": "ok"}


@app.get("/api/config")
def config(request: Request):
    settings = request.app.state.settings
    return {"url": settings.url, "publishableKey": settings.key}


async def authenticated(
    request: Request, credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)]
):
    error = HTTPException(401, "Sign in again")
    if credentials is None:
        raise error
    settings: Settings = request.app.state.settings
    token = credentials.credentials
    headers = {"apikey": settings.key, "Authorization": f"Bearer {token}"}
    # Auth verifies the signature and resolves the user on this specific project.
    # Never accept a decoded claim by itself or forward a privileged role token.
    result = await request.app.state.client.get(settings.url + "/auth/v1/user", headers=headers)
    if result.status_code >= 500 or result.status_code == 429:
        raise HTTPException(503, "Authentication temporarily unavailable")
    if result.status_code != 200:
        raise error
    try:
        claims, user = jwt_payload(token), result.json()
        if (
            claims["role"] != "authenticated"
            or claims["aud"] != "authenticated"
            or claims["iss"] != settings.url + "/auth/v1"
            or claims["exp"] <= time.time()
            or str(UUID(claims["sub"])) != user["id"]
            or user.get("is_anonymous")
            or claims.get("is_anonymous")
        ):
            raise error
    except (KeyError, TypeError, ValueError) as exc:
        raise error from exc

    async def rpc(operation: str, /, **arguments):
        response = await request.app.state.client.post(
            f"{settings.url}/rest/v1/rpc/{operation}",
            headers={
                **headers,
                "X-Sobio-Household": str(settings.household),
                "Content-Profile": "sobio_api",
            },
            json={"target_household": str(settings.household), **arguments},
        )
        if response.is_success:
            return response.json()
        try:
            code = response.json()["code"]
        except (ValueError, KeyError, TypeError):
            code = ""
        if response.status_code in (401, 403) or code == "42501":
            raise HTTPException(
                response.status_code if response.status_code == 401 else 403,
                "Household access denied",
            )
        if code in ("23505", "40001"):
            raise HTTPException(409, "Already saved or changed. Reload to see the latest version.")
        if code == "22023":
            raise HTTPException(422, response.json()["message"])
        if code.startswith(("22", "23")):
            raise HTTPException(422, "Check the amounts, dates and household definitions.")
        raise HTTPException(502, "The database operation could not be completed")

    return rpc


Scope = Annotated[object, Depends(authenticated)]
Money = Annotated[str, StringConstraints(pattern=r"^(0|[1-9][0-9]{0,11})(\.[0-9]{1,2})?$")]


class Command(BaseModel):
    model_config = ConfigDict(extra="forbid")


class Definition(Command):
    kind: Literal["category", "credit", "debit", "savings"]
    destination: str = Field(default="", max_length=160)
    archived: bool = False
    name: str = Field(min_length=1, max_length=80)


class Version(Command):
    expected_version: int = Field(ge=0, strict=True)


class Plan(Version):
    planned_income: Money
    savings_targets: dict[UUID, Money]
    allocations: dict[UUID, Money]


class PurchaseSplit(Command):
    split_id: UUID
    category_id: UUID
    subcategory_id: UUID | None = None
    amount: Money


class Purchase(Version):
    purchase_date: date
    purchase_amount: Money
    category: UUID | None = None
    splits: list[PurchaseSplit] | None = None
    paid_with: UUID
    merchant_name: str = Field(default="", max_length=160)
    note: str = Field(default="", max_length=2000)


def first_day(month: str) -> str:
    try:
        if not re.fullmatch(r"[0-9]{4}-[0-9]{2}", month):
            raise ValueError
        return date.fromisoformat(month + "-01").isoformat()
    except ValueError:
        raise HTTPException(422, "Use YYYY-MM for the month") from None


def monthly_report(data: dict) -> dict:
    plan = data["plan"] or {"income": "0", "savings": "0", "allocations": {}}
    categories = {row["id"]: Decimal(0) for row in data["categories"]}
    labels = {row["id"]: Decimal(0) for row in data["labels"]}
    for purchase in data["purchases"]:
        if not purchase["voided"]:
            amount = Decimal(purchase["amount"])
            for split in purchase.get("splits", [purchase]):
                categories[split["category_id"]] += Decimal(split["amount"])
            labels[purchase["label_id"]] += amount
    received = {row["id"]: Decimal(0) for row in data["labels"]}
    unattributed = Decimal(0)
    for credit in data.get("credits", []):
        if credit["voided"]:
            continue
        signed = Decimal(credit["amount"])
        categories[credit["category_id"]] += signed
        if credit["label_id"] is None:
            unattributed -= signed
        else:
            received[credit["label_id"]] -= signed
    contributions = {row["id"]: Decimal(0) for row in data.get("goals", [])}
    for entry in data.get("contributions", []):
        if not entry["voided"]:
            contributions[entry["goal_id"]] += Decimal(entry["amount"])
    for row in data.get("goals", []):
        target = Decimal(plan.get("targets", {}).get(row["id"], "0"))
        actual = contributions[row["id"]]
        row.update(
            target=str(target),
            actual=str(actual),
            percent=int(actual * 100 / target) if target else None,
        )
    for snapshot in data.get("plan_history", []):
        available = Decimal(snapshot["income"]) - Decimal(snapshot["savings"])
        snapshot.update(
            allowance=str(available),
            unallocated=str(
                available
                - sum((Decimal(value) for value in snapshot["allocations"].values()), Decimal(0))
            ),
        )
    spent = sum(labels.values(), Decimal(0)) - sum(received.values(), unattributed)
    capacity = calculate_monthly_spending_capacity(
        Decimal(plan["income"]), Decimal(plan["savings"]), Decimal(0), spent
    )
    allowance = capacity.spending_allowance
    for row in data["categories"]:
        budget = Decimal(plan["allocations"].get(row["id"], "0"))
        actual = categories[row["id"]]
        row.update(
            budget=str(budget),
            spent=str(actual),
            status=budget_status(budget, actual),
            progress=int(max(0, min(actual / budget, 1)) * 100)
            if budget
            else (100 if actual > 0 else 0),
        )
    for row in data["labels"]:
        gross = labels[row["id"]]
        credits = received[row["id"]]
        row.update(
            spent=str(gross), gross=str(gross), credits=str(credits), net=str(gross - credits)
        )
    saved = sum(contributions.values(), Decimal(0))
    planned = Decimal(plan["savings"])
    data.update(
        savings_percent=int(saved * 100 / planned) if planned else None,
        gross=str(sum(labels.values(), Decimal(0))),
        unknown_credits=str(unattributed),
        total_credits=str(sum(received.values(), unattributed)),
        saved=str(saved),
        planned_savings=plan["savings"],
        spent=str(spent),
        allowance=str(allowance),
        remaining=str(capacity.remaining_capacity),
        status=BudgetStatus.OVER_BUDGET if allowance < 0 else budget_status(allowance, spent),
    )
    return data


@app.get("/api/months/{month}")
async def month_view(month: str, rpc: Scope):
    return monthly_report(await rpc("month_view", plan_month=first_day(month)))


@app.put("/api/months/{month}/plan")
async def save_plan(month: str, plan: Plan, rpc: Scope):
    return await rpc("save_month_plan", plan_month=first_day(month), **plan.model_dump(mode="json"))


@app.post("/api/definitions", status_code=201)
async def add_definition(definition: Definition, rpc: Scope):
    return await definition_command(rpc, None, definition)


async def definition_command(rpc, definition_id: UUID | None, definition: Definition):
    return await rpc(
        "manage_definition",
        definition_id=str(definition_id) if definition_id else None,
        kind=definition.kind,
        new_name=definition.name,
        destination_label=definition.destination,
        is_archived=definition.archived,
    )


@app.put("/api/definitions/{definition_id}")
async def edit_definition(definition_id: UUID, definition: Definition, rpc: Scope):
    return await definition_command(rpc, definition_id, definition)


class Subcategory(Command):
    parent_category: UUID
    new_name: str = Field(min_length=1, max_length=80)


@app.post("/api/subcategories", status_code=201)
async def add_subcategory(command: Subcategory, rpc: Scope):
    return await rpc("add_subcategory", **command.model_dump(mode="json"))


class Guide(Command):
    guide_state: Literal["dismissed", "completed"]


@app.put("/api/months/{month}/guide")
async def set_guide(month: str, command: Guide, rpc: Scope):
    return await rpc("set_guide", plan_month=first_day(month), **command.model_dump())


class Entry(Version):
    command_id: UUID
    entry_date: date
    amount: Money
    note: str = Field(default="", max_length=2000)
    void_entry: bool = False


class Contribution(Entry):
    goal: UUID
    confirmed: bool = Field(strict=True)
    confirm_target_change: bool = Field(default=False, strict=True)
    new_target: Money | None = None
    plan_version: int | None = Field(default=None, ge=1)


class Credit(Entry):
    purchase: UUID
    allocation_id: UUID | None = None
    credit_kind: Literal["refund", "reimbursement"]
    receiving_label: UUID | None = None


@app.put("/api/contributions/{entry_id}")
async def save_contribution(entry_id: UUID, entry: Contribution, rpc: Scope):
    if not entry.void_entry and (not entry.confirmed or Decimal(entry.amount) <= 0):
        raise HTTPException(422, "Confirm a positive contribution")
    return await rpc("save_contribution", entry_id=str(entry_id), **entry.model_dump(mode="json"))


@app.put("/api/credits/{entry_id}")
async def save_credit(entry_id: UUID, entry: Credit, rpc: Scope):
    if Decimal(entry.amount) <= 0:
        raise HTTPException(422, "Enter the positive amount received")
    return await rpc("save_split_credit", entry_id=str(entry_id), **entry.model_dump(mode="json"))


@app.get("/api/history/{entry_kind}/{entry_id}")
async def entry_history(entry_kind: Literal["contribution", "credit"], entry_id: UUID, rpc: Scope):
    return await rpc("entry_history", entry_kind=entry_kind, entry_id=str(entry_id))


@app.put("/api/purchases/{purchase_id}")
async def save_purchase(purchase_id: UUID, purchase: Purchase, rpc: Scope):
    if Decimal(purchase.purchase_amount) <= 0:
        raise HTTPException(422, "Purchase amount must be positive")
    body = purchase.model_dump(mode="json", exclude={"category", "splits"})
    if purchase.splits is None and purchase.category is not None:
        return await rpc(
            "save_purchase", purchase_id=str(purchase_id), category=str(purchase.category), **body
        )
    splits = purchase.splits
    if purchase.category is not None or not splits:
        raise HTTPException(422, "Choose a category or supply a breakdown")
    return await rpc(
        "save_allocated_purchase",
        purchase_id=str(purchase_id),
        allocations=checked_allocations(purchase.purchase_amount, splits),
        **body,
    )


def checked_allocations(amount: str, splits: list[PurchaseSplit]) -> list[dict]:
    if (
        not splits
        or len({s.split_id for s in splits}) != len(splits)
        or any(Decimal(s.amount) <= 0 for s in splits)
        or sum((Decimal(s.amount) for s in splits), Decimal(0)) != Decimal(amount)
    ):
        raise HTTPException(
            422, "Use distinct allocation IDs and positive amounts totaling the purchase"
        )
    return [s.model_dump(mode="json") for s in splits]


class RecurringDetails(Version):
    description: str = Field(min_length=1, max_length=160)
    expense_amount: Money
    paid_with: UUID
    parts: list[PurchaseSplit]

    def rpc_payload(self) -> dict:
        return {
            **self.model_dump(mode="json", exclude={"parts"}),
            "parts": checked_allocations(self.expense_amount, self.parts),
        }


class RecurringRule(RecurringDetails):
    start_date: date
    cadence: Literal["weekly", "monthly"]
    monthly_day: int | None = Field(default=None, ge=1, le=31, strict=True)
    posting_mode: Literal["automatic", "confirmation"]


class RecurringTimezone(Command):
    zone: str = Field(min_length=1, max_length=128)


class RecurringStatus(Version):
    new_status: Literal["active", "paused", "ended"]


class RecurringLink(Version):
    scheduled_date: date
    existing_purchase: UUID


class RecurringResolution(Version):
    action: Literal["confirm", "skip", "link"]
    existing_purchase: UUID | None = None


@app.post("/api/recurring/process")
async def process_recurring(rpc: Scope):
    return await rpc("process_recurring")


@app.put("/api/recurring/timezone")
async def set_recurring_timezone(command: RecurringTimezone, rpc: Scope):
    await rpc("set_recurring_timezone", zone=command.zone)
    return {"saved": True}


@app.put("/api/recurring/rules/{rule}")
async def save_recurring_rule(rule: UUID, command: RecurringRule, rpc: Scope):
    return await rpc("save_recurring_rule", rule=str(rule), **command.rpc_payload())


@app.put("/api/recurring/rules/{rule}/status")
async def set_recurring_status(rule: UUID, command: RecurringStatus, rpc: Scope):
    return await rpc("set_recurring_status", rule=str(rule), **command.model_dump())


@app.post("/api/recurring/rules/{rule}/link")
async def link_next_recurring(rule: UUID, command: RecurringLink, rpc: Scope):
    return await rpc("link_next_recurring", rule=str(rule), **command.model_dump(mode="json"))


@app.put("/api/recurring/occurrences/{occurrence}")
async def edit_recurring_occurrence(occurrence: UUID, command: RecurringDetails, rpc: Scope):
    return await rpc("resolve_recurring", occurrence=str(occurrence), action="edit", **command.rpc_payload())


@app.post("/api/recurring/occurrences/{occurrence}/resolve")
async def resolve_recurring(occurrence: UUID, command: RecurringResolution, rpc: Scope):
    return await rpc("resolve_recurring", occurrence=str(occurrence), **command.model_dump(mode="json"))


@app.post("/api/purchases/{purchase_id}/void")
async def void_purchase(purchase_id: UUID, command: Version, rpc: Scope):
    return await rpc("void_purchase", purchase_id=str(purchase_id), **command.model_dump())


@app.get("/api/purchases/{purchase_id}/history")
async def purchase_history(purchase_id: UUID, rpc: Scope):
    return await rpc("purchase_history", purchase_id=str(purchase_id))


@app.get("/api/export")
async def export_planner(rpc: Scope):
    return JSONResponse(
        await rpc("export_planner"),
        headers={"Content-Disposition": 'attachment; filename="sobio-household.json"'},
    )


if dist.is_dir():
    app.mount("/", StaticFiles(directory=dist, html=True), name="frontend")
