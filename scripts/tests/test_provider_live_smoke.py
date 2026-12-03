from pathlib import Path
import io
import json
import sys
import unittest
import urllib.error

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from provider_live_smoke import probe


class Response(io.BytesIO):
    status = 200
    headers = {"Content-Type": "application/json"}


class ProviderLiveSmokeTests(unittest.TestCase):
    def setUp(self):
        self.config = {"PROVIDER_ID": "chosen-provider", "PROVIDER_BASE_URL": "https://chosen.invalid/v1", "PROVIDER_MODEL": "chosen-model", "PROVIDER_PROTOCOL": "openai_chat", "PROVIDER_API_KEY": "synthetic-value"}

    def test_no_selection_or_key_never_sends_request(self):
        def forbidden(*args, **kwargs):
            self.fail("request sent without explicit selection")
        for missing in self.config:
            config = self.config | {missing: ""}
            self.assertEqual(probe(config, forbidden)["status"], "BLOCKED")

    def test_only_selected_endpoint_model_and_key_used(self):
        calls = []
        def selected(request, **kwargs):
            calls.append(request)
            return Response(json.dumps({"choices": [{"message": {"content": "OK"}}]}).encode())
        result = probe(self.config, selected)
        self.assertEqual(result["status"], "PASS")
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0].full_url, "https://chosen.invalid/v1/chat/completions")
        self.assertEqual(json.loads(calls[0].data)["model"], "chosen-model")
        self.assertNotIn("synthetic-value", json.dumps(result))

    def test_auth_capacity_and_service_outage_are_blocked(self):
        for code in (401, 402, 403, 429, 500, 503):
            def unavailable(*args, **kwargs):
                raise urllib.error.HTTPError("https://chosen.invalid", code, "rejected", {}, None)
            with self.subTest(code=code):
                self.assertEqual(probe(self.config, unavailable)["status"], "BLOCKED")

    def test_connection_failure_is_blocked(self):
        def unavailable(*args, **kwargs):
            raise urllib.error.URLError("unavailable")
        self.assertEqual(probe(self.config, unavailable)["status"], "BLOCKED")

    def test_html_success_status_is_not_inference_success(self):
        def html(*args, **kwargs):
            response = Response(b"<html>OK</html>")
            response.headers = {"Content-Type": "text/html"}
            return response
        self.assertEqual(probe(self.config, html)["status"], "FAIL")

    def test_empty_or_error_json_is_not_inference_success(self):
        for payload in ({}, {"choices": []}, {"error": "quota"}, {"choices": [{"message": {"content": ""}}]}):
            self.assertEqual(probe(self.config, lambda *a, **k: Response(json.dumps(payload).encode()))["status"], "FAIL")

    def test_credentials_in_url_rejected_without_request(self):
        config = self.config | {"PROVIDER_BASE_URL": "https://user:password@chosen.invalid/v1"}
        self.assertEqual(probe(config, lambda *a, **k: self.fail("request sent"))["status"], "FAIL")


if __name__ == "__main__":
    unittest.main()
