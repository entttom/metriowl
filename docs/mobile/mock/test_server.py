import json
import re
import threading
import unittest
from http.client import HTTPConnection

from examples import HERE, PNG, ROUTES
from server import PATTERNS, make_server


class MobileMockTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = make_server(port=0)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def request(self, route, scenario="default", **headers):
        conn = HTTPConnection(*self.server.server_address, timeout=5)
        try:
            headers["X-MetriOwl-Scenario"] = scenario
            conn.request(*route.split(" ", 1), headers=headers)
            response = conn.getresponse()
            raw = response.read()
            if raw and response.headers.get_content_type() == "application/json":
                raw = json.loads(raw)
            return response.status, raw, response.headers
        finally:
            conn.close()

    def test_contract(self):
        operations = (HERE.parent / "operations.txt").read_text(encoding="utf-8").splitlines()
        self.assertEqual(set(ROUTES), {line.split("#")[0].strip() for line in operations} - {""})
        for operation, route in ROUTES.items():
            with self.subTest(operation=operation):
                concrete = re.sub(r"\{\w+\}", "test-id", route)
                matched = next(op for pattern, op in PATTERNS if pattern.fullmatch(concrete))
                self.assertEqual(operation, matched)
                status, result, _ = self.request(concrete + "?test=1")
                self.assertIn(status, (200, 201))
                if operation == "support_attachment_download":
                    self.assertEqual(result, PNG)
                else:
                    self.assertIn("data", result)
                recorded = HERE / "recorded" / (operation + ".json")
                if recorded.exists():
                    req = json.loads(recorded.read_text(encoding="utf-8"))["request"]
                    self.assertRegex(req["method"] + " " + req["path"], "^" + re.sub(r"\{\w+\}", "[^/]+", route) + "$")

    def test_writes_return_contract_fields_even_without_finance(self):
        for op, keys in [
            ("reviews_review_note_add", {"reviewId", "noteId"}),
            ("support_attachment_upload", {"id", "size", "contentType", "expiresAt"}),
        ]:
            with self.subTest(operation=op):
                route = re.sub(r"\{\w+\}", "id", ROUTES[op])
                status, result, headers = self.request(route, "no-finance")
                self.assertEqual(status, 201)
                self.assertTrue(keys.issubset(result["data"]))
                self.assertEqual(headers["Connection"], "close")

    def test_errors_and_paging(self):
        queue = ROUTES["reviews_queue_list"]
        self.assertEqual(self.request("GET /other")[0], 404)
        self.assertEqual(self.request("DELETE /api/v1/home/summary")[0], 404)
        self.assertEqual(self.request(queue, "401")[0], 401)
        self.assertEqual(self.request(ROUTES["meta_get"], "401")[0], 200)
        limited, _, headers = self.request(queue, "429")
        self.assertEqual((limited, headers.get("Retry-After")), (429, "30"))
        self.assertEqual(self.request(queue, "empty")[1], {"data": [], "nextCursor": None})
        self.assertTrue(self.request(queue)[1]["data"])

    def test_finance_and_revalidation(self):
        home = ROUTES["home_summary_get"]
        _, full, headers = self.request(home)
        self.assertIsNotNone(full["data"]["sales"]["earnings"])
        conditional = {"If-None-Match": headers["ETag"]}
        self.assertEqual(self.request(home, **conditional)[:2], (304, b""))
        status, limited, _ = self.request(home, "no-finance", **conditional)
        self.assertEqual(status, 200)
        sales = limited["data"]["sales"]
        self.assertTrue(sales["amountsWithheld"])
        self.assertIsNone(sales["earnings"])
        self.assertIsNone(sales["goal"])
        self.assertTrue(sales["units"])
        self.assertEqual(full, self.request(home)[1])
        permissions = self.request(ROUTES["permissions_me_get"], "no-finance")[1]["data"]
        self.assertNotIn("sales:financial", permissions["effective"])
        for operation, route in ROUTES.items():
            if operation.startswith("sales_"):
                with self.subTest(operation=operation):
                    body = self.request(re.sub(r"\{\w+\}", "id", route), "no-finance")[1]
                    self.assertNotRegex(json.dumps(body), r'"(revenue|proceeds|earnings|refundProceeds|goal|forecast)"')
