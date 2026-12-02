from decimal import Decimal, Inexact, localcontext
from unittest import TestCase

from sobio.budget_status import BudgetStatus, budget_status


class BudgetStatusTests(TestCase):
    def test_positive_allowance_boundaries(self) -> None:
        cases = (
            ("-5", BudgetStatus.NORMAL),
            ("0", BudgetStatus.NORMAL),
            ("79.99", BudgetStatus.NORMAL),
            ("80", BudgetStatus.WARNING),
            ("80.01", BudgetStatus.WARNING),
            ("99.99", BudgetStatus.WARNING),
            ("100", BudgetStatus.WARNING),
            ("100.01", BudgetStatus.OVER_BUDGET),
        )
        for spending, expected in cases:
            with self.subTest(spending=spending):
                self.assertIs(budget_status(Decimal("100"), Decimal(spending)), expected)

    def test_zero_allowance(self) -> None:
        for spending, expected in (
            ("-0.01", BudgetStatus.NORMAL),
            ("0", BudgetStatus.NORMAL),
            ("0.01", BudgetStatus.OVER_BUDGET),
        ):
            with self.subTest(spending=spending):
                self.assertIs(budget_status(Decimal("0"), Decimal(spending)), expected)

    def test_fractional_threshold(self) -> None:
        allowance = Decimal("0.30")
        self.assertIs(budget_status(allowance, Decimal("0.23999")), BudgetStatus.NORMAL)
        self.assertIs(budget_status(allowance, Decimal("0.24")), BudgetStatus.WARNING)

    def test_cutoff_is_independent_of_caller_precision(self) -> None:
        with localcontext() as context:
            context.prec = 2
            context.traps[Inexact] = True
            allowance = Decimal("100.01")
            self.assertIs(budget_status(allowance, Decimal("80.0079")), BudgetStatus.NORMAL)
            self.assertIs(budget_status(allowance, Decimal("80.008")), BudgetStatus.WARNING)

    def test_negative_allowance_is_invalid(self) -> None:
        with self.assertRaisesRegex(ValueError, "allowance"):
            budget_status(Decimal("-0.01"), Decimal("0"))

    def test_nonfinite_decimals_are_invalid_in_either_position(self) -> None:
        for value in ("NaN", "sNaN", "Infinity", "-Infinity"):
            invalid = Decimal(value)
            with self.subTest(value=value, field="allowance"), self.assertRaisesRegex(
                ValueError, "allowance"
            ):
                budget_status(invalid, Decimal("0"))
            with self.subTest(value=value, field="net_spending"), self.assertRaisesRegex(
                ValueError, "net_spending"
            ):
                budget_status(Decimal("0"), invalid)

    def test_non_decimal_inputs_are_rejected_in_either_position(self) -> None:
        for value in (0.8, 1, True, "80", None):
            with self.subTest(value=value, field="allowance"), self.assertRaisesRegex(
                TypeError, "allowance"
            ):
                budget_status(value, Decimal("0"))
            with self.subTest(value=value, field="net_spending"), self.assertRaisesRegex(
                TypeError, "net_spending"
            ):
                budget_status(Decimal("0"), value)
