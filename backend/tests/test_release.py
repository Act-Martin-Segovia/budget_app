import os
import unittest
from unittest.mock import patch
from uuid import uuid4

from fastapi.testclient import TestClient
from sobio.api import Settings, app


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.env = {
            "SOBIO_ENV": "production",
            "RENDER_EXTERNAL_URL": "https://planner.example.test",
            "SUPABASE_URL": "https://project.example.test",
            "SUPABASE_PUBLISHABLE_KEY": "sb_publishable_example",
            "SOBIO_HOUSEHOLD_ID": str(uuid4()),
        }

    def test_health_and_browser_boundary(self):
        with patch.dict(os.environ, self.env, clear=True), patch("sobio.api.dist") as dist:
            (dist / "index.html").is_file.return_value = True
            with TestClient(app, base_url=self.env["RENDER_EXTERNAL_URL"]) as client:
                self.assertEqual(client.get("/healthz").json(), {"status": "ok"})
                self.assertEqual(
                    client.get("/healthz", headers={"Host": "other.test"}).status_code, 400
                )
                self.assertEqual(
                    client.get("/api/config", headers={"Origin": "https://other.test"}).status_code,
                    403,
                )
                self.assertEqual(client.get("/api/export").status_code, 401)
                config = client.get(
                    "/api/config", headers={"Origin": self.env["RENDER_EXTERNAL_URL"]}
                )
                self.assertEqual(set(config.json()), {"url", "publishableKey"})
                self.assertIn("no-store", config.headers["cache-control"])
                self.assertIn(self.env["SUPABASE_URL"], config.headers["content-security-policy"])

    def test_configuration_fails_closed(self):
        for override in [
            {"RENDER_EXTERNAL_URL": ""},
            {"SOBIO_PUBLIC_URL": "https://*.example.test"},
            {"SUPABASE_URL": "http://127.0.0.1:54321"},
            {"SUPABASE_PUBLISHABLE_KEY": "sb_secret_example"},
            {"SOBIO_HOUSEHOLD_ID": "invalid"},
            {"SOBIO_ENV": "typo"},
        ]:
            with (
                self.subTest(names=tuple(override)),
                patch.dict(os.environ, self.env | override, clear=True),
            ):
                with self.assertRaises(ValueError):
                    Settings.load()

    def test_missing_frontend_prevents_production_startup(self):
        with patch.dict(os.environ, self.env, clear=True), patch("sobio.api.dist") as dist:
            (dist / "index.html").is_file.return_value = False
            with self.assertRaisesRegex(RuntimeError, "frontend"):
                with TestClient(app):
                    pass
