"""Monthly household spending capacity from approved planning totals."""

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


@dataclass(frozen=True, slots=True)
class MonthlySpendingCapacity:
    spending_allowance: Decimal
    remaining_capacity: Decimal


def calculate_monthly_spending_capacity(
    planned_income: Decimal,
    planned_savings: Decimal,
    incoming_carryovers: Decimal,
    net_spending: Decimal,
) -> MonthlySpendingCapacity:
    """Calculate the allowance and remainder for one month from finite Decimal totals.

    Planned income is assumed realized and includes approved additional income.
    Planned savings includes any additional savings allocations. Incoming carryovers
    are the sum of approved amounts brought into this month's category budgets.
    Refunds and reimbursements reduce net spending in the month received.
    """
    for name, amount in (
        ("planned_income", planned_income),
        ("planned_savings", planned_savings),
        ("incoming_carryovers", incoming_carryovers),
        ("net_spending", net_spending),
    ):
        if not isinstance(amount, Decimal):
            raise TypeError(f"{name} must be a Decimal")
        if not amount.is_finite():
            raise ValueError(f"{name} must be finite")
        if name != "net_spending" and amount < 0:
            raise ValueError(f"{name} must be nonnegative")

    # Use an independent context so the caller's precision cannot round away money.
    exact = Context(
        prec=MAX_PREC, Emin=MIN_EMIN, Emax=MAX_EMAX, traps=[Inexact, InvalidOperation, Overflow]
    )
    after_savings = exact.subtract(planned_income, planned_savings)
    spending_allowance = exact.add(after_savings, incoming_carryovers)
    remaining_capacity = exact.subtract(spending_allowance, net_spending)
    return MonthlySpendingCapacity(spending_allowance, remaining_capacity)
