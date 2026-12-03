"""Personal planner HTTP boundary. The configured household is still subject to RLS."""

import base64
import json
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


@dataclass(frozen=True)
class Settings:
    url: str
    key: str
    household: UUID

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
        if not key.startswith("sb_publishable_") and jwt_payload(key).get("role") != "anon":
            raise ValueError("A publishable or legacy anon key is required")
        return cls(url, key, UUID(os.environ["SOBIO_HOUSEHOLD_ID"]))


@asynccontextmanager
async def lifespan(app: FastAPI):
    app.state.settings = Settings.load()
    async with httpx.AsyncClient(timeout=15, trust_env=False) as client:
        app.state.client = client
        yield


app = FastAPI(title="Sobio household planner", lifespan=lifespan)
bearer = HTTPBearer(auto_error=False)


@app.middleware("http")
async def cache_policy(request: Request, call_next):
    response = await call_next(request)
    if request.url.path.startswith("/api/"):
        response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Referrer-Policy"] = "no-referrer"
    return response


@app.exception_handler(httpx.RequestError)
async def upstream_unavailable(request: Request, exc: httpx.RequestError) -> JSONResponse:
    return JSONResponse({"detail": "Supabase is unavailable. Please retry."}, status_code=503)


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
    kind: Literal["category", "credit", "debit"]
    name: str = Field(min_length=1, max_length=80)


class Version(Command):
    expected_version: int = Field(ge=0, strict=True)


class Plan(Version):
    planned_income: Money
    planned_savings: Money
    allocations: dict[UUID, Money]


class Purchase(Version):
    purchase_date: date
    purchase_amount: Money
    category: UUID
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
            categories[purchase["category_id"]] += amount
            labels[purchase["label_id"]] += amount
    spent = sum(categories.values(), Decimal(0))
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
            progress=int(min(actual / budget, 1) * 100) if budget else (100 if actual else 0),
        )
    for row in data["labels"]:
        row["spent"] = str(labels[row["id"]])
    data.update(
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
    return await rpc("save_plan", plan_month=first_day(month), **plan.model_dump(mode="json"))


@app.post("/api/definitions", status_code=201)
async def add_definition(definition: Definition, rpc: Scope):
    return await rpc("add_definition", **definition.model_dump())


@app.put("/api/purchases/{purchase_id}")
async def save_purchase(purchase_id: UUID, purchase: Purchase, rpc: Scope):
    if Decimal(purchase.purchase_amount) <= 0:
        raise HTTPException(422, "Purchase amount must be positive")
    return await rpc(
        "save_purchase", purchase_id=str(purchase_id), **purchase.model_dump(mode="json")
    )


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


dist = Path(__file__).resolve().parents[2] / "frontend/dist"
if dist.is_dir():
    app.mount("/", StaticFiles(directory=dist, html=True), name="frontend")
