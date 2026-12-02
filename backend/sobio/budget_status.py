"""Classify recognized net spending against an effective allowance."""

from decimal import MAX_EMAX, MAX_PREC, MIN_EMIN, ROUND_CEILING, Context, Decimal
from enum import StrEnum


class BudgetStatus(StrEnum):
    NORMAL = "Normal"
    WARNING = "Warning"
    OVER_BUDGET = "Over Budget"


def budget_status(allowance: Decimal, net_spending: Decimal) -> BudgetStatus:
    """Return the current spending status. Both inputs must be finite Decimals."""
    for name, amount in (("allowance", allowance), ("net_spending", net_spending)):
        if not isinstance(amount, Decimal):
            raise TypeError(f"{name} must be a Decimal")
        if not amount.is_finite():
            raise ValueError(f"{name} must be finite")
    if allowance < 0:
        raise ValueError("allowance must be nonnegative")

    if net_spending > allowance:
        return BudgetStatus.OVER_BUDGET
    if net_spending <= 0:
        return BudgetStatus.NORMAL

    # Keep the cutoff independent of the caller's precision. At Decimal's
    # representational limit, round up to the first amount that qualifies.
    context = Context(
        prec=MAX_PREC, Emin=MIN_EMIN, Emax=MAX_EMAX, rounding=ROUND_CEILING, traps=[]
    )
    warning_threshold = context.multiply(allowance, Decimal("0.8"))
    if net_spending >= warning_threshold:
        return BudgetStatus.WARNING
    return BudgetStatus.NORMAL
