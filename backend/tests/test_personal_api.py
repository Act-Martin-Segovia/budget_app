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

    def test_money_wire_contract(self):
        for bad in (1.2, "NaN", "1.001", "-1", "Infinity", True):
            with self.subTest(bad=bad), self.assertRaises(ValidationError):
                Plan(expected_version=0, planned_income=bad, planned_savings="0", allocations={})
