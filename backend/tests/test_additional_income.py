from decimal import Decimal, Inexact, localcontext
from unittest import TestCase

from sobio.additional_income import IncomeAllocation, validate_additional_income_allocation
from sobio.spending_capacity import calculate_monthly_spending_capacity


class AdditionalIncomeAllocationTests(TestCase):
    def test_bonus_split_and_monthly_capacity(self) -> None:
        bonus = Decimal("500")
        rows = [
            IncomeAllocation("spending_category", "groceries", Decimal("200")),
            IncomeAllocation("planned_savings", "emergency", Decimal("300")),
        ]
        result = validate_additional_income_allocation(bonus, rows)
        self.assertEqual(result.allocations, tuple(rows))
        self.assertEqual(result.spending_total, Decimal("200"))
        self.assertEqual(result.planned_savings_total, Decimal("300"))

        income, savings = Decimal("4000"), Decimal("700")
        carryovers, spent = Decimal("50"), Decimal("1800")
        before = calculate_monthly_spending_capacity(income, savings, carryovers, spent)
        after = calculate_monthly_spending_capacity(
            income + bonus, savings + result.planned_savings_total, carryovers, spent
        )
        self.assertEqual(after.spending_allowance - before.spending_allowance, Decimal("200"))
        self.assertEqual(after.remaining_capacity - before.remaining_capacity, Decimal("200"))

    def test_all_income_can_go_to_either_destination_type(self) -> None:
        bonus, zero = Decimal("500"), Decimal("0")
        for kind, spending, savings in (
            ("spending_category", bonus, zero),
            ("planned_savings", zero, bonus),
        ):
            with self.subTest(kind=kind):
                row = IncomeAllocation(kind, "destination", bonus)
                result = validate_additional_income_allocation(bonus, [row])
                self.assertEqual(result.spending_total, spending)
                self.assertEqual(result.planned_savings_total, savings)
                self.assertEqual(result.allocations, (row,))

    def test_multiple_destinations_and_fractional_amounts_are_exact(self) -> None:
        rows = [
            IncomeAllocation("spending_category", "housing", Decimal("120.17")),
            IncomeAllocation("planned_savings", "holiday", Decimal("10.003")),
            IncomeAllocation("spending_category", "groceries", Decimal("5.08")),
            IncomeAllocation("planned_savings", "emergency", Decimal("2.007")),
            IncomeAllocation("planned_savings", "education", Decimal("0")),
        ]
        with localcontext() as context:
            context.prec = 2
            context.traps[Inexact] = True
            result = validate_additional_income_allocation(Decimal("137.26"), rows)
            with self.assertRaises(ValueError):
                validate_additional_income_allocation(Decimal("137.2601"), rows)
        self.assertEqual(result.spending_total, Decimal("125.25"))
        self.assertEqual(result.planned_savings_total, Decimal("12.010"))
        self.assertEqual(result.allocations, tuple(rows))

    def test_empty_under_and_over_allocations(self) -> None:
        for amounts in ([], ["0"], ["499.99"], ["250.00", "250.01"]):
            with self.subTest(amounts=amounts), self.assertRaisesRegex(ValueError, "total"):
                rows = [IncomeAllocation("spending_category", "food", Decimal(a)) for a in amounts]
                validate_additional_income_allocation(Decimal("500"), rows)

    def test_invalid_income_and_allocation_amounts(self) -> None:
        for value, error in (
            (Decimal("-1"), ValueError),
            (Decimal("NaN"), ValueError),
            (Decimal("sNaN"), ValueError),
            (Decimal("Infinity"), ValueError),
            (Decimal("-Infinity"), ValueError),
            (1.0, TypeError),
            (1, TypeError),
            (True, TypeError),
            ("1", TypeError),
            (None, TypeError),
        ):
            with self.subTest(income=value), self.assertRaisesRegex(error, "additional_income"):
                validate_additional_income_allocation(value, [])
            with self.subTest(amount=value), self.assertRaisesRegex(error, "amount"):
                row = IncomeAllocation("planned_savings", "holiday", value)
                validate_additional_income_allocation(Decimal("1"), [row])

    def test_zero_income_cannot_be_allocated(self) -> None:
        row = IncomeAllocation("spending_category", "food", Decimal("0"))
        with self.assertRaisesRegex(ValueError, "positive"):
            validate_additional_income_allocation(Decimal("0"), [row])

    def test_destination_is_required_even_on_zero_rows(self) -> None:
        valid = IncomeAllocation("spending_category", "food", Decimal("500"))
        for destination_id in (None, "", "  ", 7):
            with self.subTest(destination_id=destination_id), self.assertRaisesRegex(
                ValueError, "destination_id"
            ):
                row = IncomeAllocation("planned_savings", destination_id, Decimal("0"))
                validate_additional_income_allocation(Decimal("500"), [valid, row])
        for kind in (None, "account_transfer"):
            with self.subTest(kind=kind), self.assertRaisesRegex(ValueError, "destination_type"):
                row = IncomeAllocation(kind, "holiday", Decimal("0"))
                validate_additional_income_allocation(Decimal("500"), [valid, row])

    def test_wrong_breakdown_and_row_types(self) -> None:
        for breakdown in (None, [None], [{"amount": Decimal("1")}]):
            with self.subTest(breakdown=breakdown), self.assertRaises(TypeError):
                validate_additional_income_allocation(Decimal("1"), breakdown)
