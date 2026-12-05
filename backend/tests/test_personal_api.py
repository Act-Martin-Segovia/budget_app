import unittest
from copy import deepcopy

from pydantic import ValidationError
from sobio.api import Plan, monthly_report


class MonthlyReportTests(unittest.TestCase):
    def setUp(self):
        self.data = {
            "plan": {"income": "1000", "savings": "200", "allocations": {"food": "100"}},
            "categories": [{"id": "food"}],
            "labels": [{"id": "credit"}, {"id": "debit"}],
            "purchases": [
                {"category_id": "food", "label_id": "credit", "amount": "79.99", "voided": False},
                {"category_id": "food", "label_id": "debit", "amount": "0.01", "voided": False},
                {"category_id": "food", "label_id": "credit", "amount": "100", "voided": True},
            ],
        }

    def test_exact_spending_and_card_totals(self):
        report = monthly_report(deepcopy(self.data))
        self.assertEqual(
            (report["allowance"], report["remaining"], report["spent"]), ("800", "720.00", "80.00")
        )
        self.assertEqual([label["spent"] for label in report["labels"]], ["79.99", "0.01"])
        self.assertEqual(report["categories"][0]["status"], "Warning")

    def test_exactly_one_hundred_and_one_cent_over(self):
        self.data["purchases"][0]["amount"] = "99.99"
        self.assertEqual(monthly_report(deepcopy(self.data))["categories"][0]["status"], "Warning")
        self.data["purchases"][0]["amount"] = "100.00"
        self.assertEqual(
            monthly_report(deepcopy(self.data))["categories"][0]["status"], "Over Budget"
        )

    def test_negative_allowance_and_missing_plan(self):
        self.data["plan"]["income"] = "50"
        report = monthly_report(deepcopy(self.data))
        self.assertEqual(
            (report["status"], report["allowance"], report["remaining"]),
            ("Over Budget", "-150", "-230.00"),
        )
        self.data["plan"] = None
        self.assertEqual(monthly_report(self.data)["remaining"], "-80.00")

    def test_reimbursement_and_actual_savings_have_independent_totals(self):
        self.data["plan"].update(
            income="3000", savings="500", targets={"vac": "200", "general": "300"}
        )
        self.data.update(
            goals=[{"id": "vac"}, {"id": "general"}],
            contributions=[{"goal_id": "vac", "amount": "100", "voided": False}],
            purchases=[
                {"category_id": "food", "label_id": "credit", "amount": "100", "voided": False}
            ],
            credits=[
                {"category_id": "food", "label_id": "debit", "amount": "-40", "voided": False}
            ],
        )
        report = monthly_report(deepcopy(self.data))
        self.assertEqual(
            (report["allowance"], report["spent"], report["saved"], report["remaining"]),
            ("2500", "60", "100", "2440"),
        )
        self.assertEqual(report["labels"][0]["gross"], "100")
        self.assertEqual(report["labels"][1]["net"], "-40")
        self.assertEqual(report["goals"][0]["percent"], 50)
        self.data["plan"].update(savings="600", targets={"vac": "300", "general": "300"})
        self.data["contributions"][0]["amount"] = "450"
        report = monthly_report(self.data)
        self.assertEqual((report["allowance"], report["goals"][0]["percent"]), ("2400", 150))

    def test_walmart_splits_and_partial_refund(self):
        self.data.update(
            categories=[{"id": "baby"}, {"id": "groceries"}],
            purchases=[
                {
                    "amount": "500.00",
                    "label_id": "credit",
                    "voided": False,
                    "category_id": None,
                    "splits": [
                        {"category_id": "baby", "amount": "100.00"},
                        {"category_id": "groceries", "amount": "400.00"},
                    ],
                }
            ],
        )
        report = monthly_report(deepcopy(self.data))
        self.assertEqual([row["spent"] for row in report["categories"]], ["100.00", "400.00"])
        self.assertEqual((report["spent"], report["labels"][0]["gross"]), ("500.00", "500.00"))
        self.data["credits"] = [
            {"category_id": "baby", "label_id": "credit", "voided": False, "amount": "-30.00"}
        ]
        report = monthly_report(self.data)
        self.assertEqual([row["spent"] for row in report["categories"]], ["70.00", "400.00"])
        self.assertEqual((report["spent"], report["labels"][0]["gross"]), ("470.00", "500.00"))

    def test_money_wire_contract(self):
        for bad in (1.2, "NaN", "1.001", "-1", "Infinity", True):
            with self.subTest(bad=bad), self.assertRaises(ValidationError):
                Plan(expected_version=0, planned_income=bad, savings_targets={}, allocations={})


class SplitCommandTests(unittest.IsolatedAsyncioTestCase):
    async def test_split_validation_and_forwarding(self):
        from unittest.mock import AsyncMock
        from uuid import uuid4

        from fastapi import HTTPException
        from sobio.api import Purchase, save_purchase

        rpc = AsyncMock()
        purchase_id = uuid4()
        category = str(uuid4())
        base = dict(
            expected_version=0,
            purchase_date="2026-12-01",
            purchase_amount="0.30",
            paid_with=uuid4(),
        )
        a = dict(category_id=category, split_id=str(uuid4()), amount="0.10")
        b = dict(category_id=category, split_id=str(uuid4()), amount="0.20")
        for changes in (
            {},
            {"splits": []},
            {"splits": [a, b], "category": category},
            {"splits": [a, a]},
            {"splits": [a]},
            {"splits": [a, dict(b, amount="0.21")]},
            {"splits": [dict(a, amount="0"), dict(b, amount="0.30")]},
        ):
            with self.subTest(changes=changes), self.assertRaises(HTTPException) as error:
                await save_purchase(purchase_id, Purchase(**base, **changes), rpc)
            self.assertEqual(error.exception.status_code, 422)
        rpc.assert_not_awaited()
        for bad in ("NaN", "-0.01", "0.001", 0.1):
            with self.subTest(bad=bad), self.assertRaises(ValidationError):
                Purchase(**base, splits=[dict(a, amount=bad)])
        await save_purchase(purchase_id, Purchase(**base, splits=[a, b]), rpc)
        self.assertEqual(rpc.await_args.args, ("save_allocated_purchase",))
        self.assertEqual(
            [s["amount"] for s in rpc.await_args.kwargs["allocations"]], ["0.10", "0.20"]
        )


class RecurringCommandTests(unittest.IsolatedAsyncioTestCase):
    async def test_recurring_rule_and_pending_use_exact_split_validation(self):
        from unittest.mock import AsyncMock
        from uuid import uuid4

        from fastapi import HTTPException
        from sobio.api import RecurringDetails, RecurringRule, edit_recurring_occurrence, save_recurring_rule

        rpc = AsyncMock()
        entry = uuid4()
        details = {
            "expected_version": 1,
            "description": "Subscriptions",
            "expense_amount": "0.30",
            "paid_with": str(uuid4()),
            "parts": [
                {"split_id": str(uuid4()), "category_id": str(uuid4()), "amount": amount}
                for amount in ("0.10", "0.20")
            ],
        }
        schedule = {
            "start_date": "2026-12-04",
            "cadence": "monthly",
            "monthly_day": 31,
            "posting_mode": "automatic",
        }
        await save_recurring_rule(entry, RecurringRule(**details, **schedule), rpc)
        rpc.assert_awaited_once_with(
            "save_recurring_rule", rule=str(entry), **(details | {"parts": [
                part | {"subcategory_id": None} for part in details["parts"]
            ]}), **schedule,
        )
        rpc.reset_mock()
        for amount in ("0.29", "0.00"):
            with self.subTest(amount=amount), self.assertRaises(HTTPException) as error:
                await edit_recurring_occurrence(entry, RecurringDetails(
                    **(details | {"expense_amount": amount}),
                ), rpc)
            self.assertEqual(error.exception.status_code, 422)
        rpc.assert_not_awaited()
