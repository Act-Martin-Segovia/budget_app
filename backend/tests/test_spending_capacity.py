from decimal import Decimal, Inexact, localcontext
from unittest import TestCase

from sobio.spending_capacity import calculate_monthly_spending_capacity


class MonthlySpendingCapacityTests(TestCase):
    def test_planned_income_funds_the_month_without_receipt_confirmation(self) -> None:
        result = calculate_monthly_spending_capacity(
            planned_income=Decimal("4200"),
            planned_savings=Decimal("800"),
            incoming_carryovers=Decimal("0"),
            net_spending=Decimal("1250"),
        )
        self.assertEqual(result.spending_allowance, Decimal("3400"))
        self.assertEqual(result.remaining_capacity, Decimal("2150"))

    def test_bonus_split_between_groceries_and_planned_savings(self) -> None:
        # Of the 500 bonus, 300 is reserved for savings and 200 funds groceries.
        before = calculate_monthly_spending_capacity(
            Decimal("4000"), Decimal("700"), Decimal("0"), Decimal("1800")
        )
        after = calculate_monthly_spending_capacity(
            Decimal("4500"), Decimal("1000"), Decimal("0"), Decimal("1800")
        )
        self.assertEqual(after.spending_allowance - before.spending_allowance, Decimal("200"))
        self.assertEqual(after.remaining_capacity - before.remaining_capacity, Decimal("200"))

    def test_approved_category_carryovers_increase_household_capacity_once(self) -> None:
        # Approved carryovers of 75 for groceries and 25 for clothing.
        result = calculate_monthly_spending_capacity(
            Decimal("2000"), Decimal("500"), Decimal("100"), Decimal("250")
        )
        self.assertEqual(result.spending_allowance, Decimal("1600"))
        self.assertEqual(result.remaining_capacity, Decimal("1350"))

    def test_refunds_and_reimbursements_reduce_spending_in_month_received(self) -> None:
        # Purchases of 40, a refund of 50, and a reimbursement of 20.
        net_spending = Decimal("40") - Decimal("50") - Decimal("20")
        result = calculate_monthly_spending_capacity(
            Decimal("1000"), Decimal("200"), Decimal("0"), net_spending
        )
        self.assertEqual(result.spending_allowance, Decimal("800"))
        self.assertEqual(result.remaining_capacity, Decimal("830"))

    def test_exhausted_and_overspent_allowance(self) -> None:
        for spending, remaining in (("80", "0"), ("80.01", "-0.01")):
            with self.subTest(spending=spending):
                result = calculate_monthly_spending_capacity(
                    Decimal("100"), Decimal("20"), Decimal("0"), Decimal(spending)
                )
                self.assertEqual(result.spending_allowance, Decimal("80"))
                self.assertEqual(result.remaining_capacity, Decimal(remaining))

    def test_zero_plan(self) -> None:
        zero = Decimal("0")
        result = calculate_monthly_spending_capacity(zero, zero, zero, zero)
        self.assertEqual(result.spending_allowance, zero)
        self.assertEqual(result.remaining_capacity, zero)

    def test_savings_can_exceed_income_and_carryovers(self) -> None:
        result = calculate_monthly_spending_capacity(
            Decimal("100"), Decimal("120"), Decimal("5"), Decimal("10")
        )
        self.assertEqual(result.spending_allowance, Decimal("-15"))
        self.assertEqual(result.remaining_capacity, Decimal("-25"))

    def test_exact_decimal_arithmetic_independent_of_caller_precision(self) -> None:
        with localcontext() as context:
            context.prec = 2
            context.traps[Inexact] = True
            result = calculate_monthly_spending_capacity(
                Decimal("123456789012345678901234567890.10"),
                Decimal("0.20"),
                Decimal("0.035"),
                Decimal("123456789012345678901234567889.93"),
            )
        self.assertEqual(result.spending_allowance, Decimal("123456789012345678901234567889.935"))
        self.assertEqual(result.remaining_capacity, Decimal("0.005"))

    def test_invalid_inputs_are_rejected_for_each_field(self) -> None:
        valid = dict.fromkeys(
            ("planned_income", "planned_savings", "incoming_carryovers", "net_spending"),
            Decimal("0"),
        )
        for field in valid:
            for value in (0.1, 1, True, "1.00", None):
                with (
                    self.subTest(field=field, value=value),
                    self.assertRaisesRegex(TypeError, field),
                ):
                    calculate_monthly_spending_capacity(**{**valid, field: value})
            for value in ("NaN", "sNaN", "Infinity", "-Infinity"):
                with (
                    self.subTest(field=field, value=value),
                    self.assertRaisesRegex(ValueError, field),
                ):
                    calculate_monthly_spending_capacity(**{**valid, field: Decimal(value)})

    def test_negative_plan_inputs_are_rejected(self) -> None:
        for field in ("planned_income", "planned_savings", "incoming_carryovers"):
            amounts = dict.fromkeys(
                ("planned_income", "planned_savings", "incoming_carryovers", "net_spending"),
                Decimal("0"),
            )
            amounts[field] = Decimal("-0.01")
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, field):
                calculate_monthly_spending_capacity(**amounts)
