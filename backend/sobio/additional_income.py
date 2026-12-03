"""Validate how a household allocates one-off income in its plan."""

from collections.abc import Iterable
from dataclasses import dataclass
from decimal import (
    MAX_EMAX,
    MAX_PREC,
    MIN_EMIN,
    Context,
    Decimal,
    Inexact,
    InvalidOperation,
    Overflow,
)
from typing import Literal


@dataclass(frozen=True, slots=True)
class IncomeAllocation:
    destination_type: Literal["spending_category", "planned_savings"]
    destination_id: str
    amount: Decimal


@dataclass(frozen=True, slots=True)
class ValidatedIncomeAllocation:
    spending_total: Decimal
    planned_savings_total: Decimal
    allocations: tuple[IncomeAllocation, ...]


def _validate_amount(value: Decimal, field: str) -> None:
    if not isinstance(value, Decimal):
        raise TypeError(f"{field} must be a Decimal")
    if not value.is_finite() or value < 0:
        raise ValueError(f"{field} must be finite and nonnegative")


def validate_additional_income_allocation(
    additional_income: Decimal, allocations: Iterable[IncomeAllocation]
) -> ValidatedIncomeAllocation:
    """Require a positive income amount to be allocated in full.

    Preserve each row in input order, including valid zero-valued rows.
    Destination IDs are opaque, nonblank strings. Savings totals represent plans.
    """
    _validate_amount(additional_income, "additional_income")
    if additional_income == 0:
        raise ValueError("additional_income must be positive")

    # Enforce exact equality even when the caller uses a low decimal precision.
    exact = Context(
        prec=MAX_PREC, Emin=MIN_EMIN, Emax=MAX_EMAX, traps=[Inexact, InvalidOperation, Overflow]
    )
    spending_total = Decimal(0)
    planned_savings_total = Decimal(0)
    breakdown = tuple(allocations)
    for index, row in enumerate(breakdown):
        field = f"allocations[{index}]"
        if not isinstance(row, IncomeAllocation):
            raise TypeError(f"{field} must be an IncomeAllocation")
        if not isinstance(row.destination_id, str) or not row.destination_id.strip():
            raise ValueError(f"{field}.destination_id must be a nonblank string")
        _validate_amount(row.amount, f"{field}.amount")
        if row.destination_type == "spending_category":
            spending_total = exact.add(spending_total, row.amount)
        elif row.destination_type == "planned_savings":
            planned_savings_total = exact.add(planned_savings_total, row.amount)
        else:
            raise ValueError(
                f"{field}.destination_type must be spending_category or planned_savings"
            )

    allocated = exact.add(spending_total, planned_savings_total)
    if allocated != additional_income:
        raise ValueError(
            f"Allocated total {allocated} must equal additional income {additional_income}"
        )
    return ValidatedIncomeAllocation(spending_total, planned_savings_total, breakdown)
