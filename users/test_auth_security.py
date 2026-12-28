from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
from time import time
from unittest.mock import patch

from django.core import mail
from django.db import connection, connections
from django.test import Client, TestCase, TransactionTestCase, override_settings
from django.urls import reverse

from .models import User


class SignupSecurityTests(TestCase):
    def test_closed_signup_returns_404_even_before_csrf_and_hides_links(self):
        signup = reverse("users:signup")
        client = Client(enforce_csrf_checks=True)
        self.assertEqual(client.get(signup).status_code, 404)
        self.assertEqual(client.post(signup, {"email": "new@example.test"}).status_code, 404)
        self.assertFalse(User.objects.exists())
        for route in ("home", "users:login"):
            self.assertNotContains(client.get(reverse(route)), f'href="{signup}"')

    def test_landing_avoids_unverified_security_and_usage_claims(self):
        response = self.client.get(reverse("home"))
        for claim in ("10.000", "Segurança Bancária", "AES-256"):
            self.assertNotContains(response, claim)

    @override_settings(ALLOW_SIGNUP=True)
    def test_explicit_signup_preserves_form_and_csrf(self):
        signup = reverse("users:signup")
        client = Client(enforce_csrf_checks=True)
        self.assertEqual(client.get(signup).status_code, 200)
        self.assertContains(client.get(reverse("home")), f'href="{signup}"')
        self.assertEqual(client.post(signup).status_code, 403)

    @override_settings(ENABLE_DJANGO_ADMIN=False)
    def test_disabled_admin_blocks_index_login_and_post(self):
        client = Client(enforce_csrf_checks=True)
        for route in ("admin:index", "admin:login"):
            with self.subTest(route=route):
                url = reverse(route)
                for response in (client.get(url), client.post(url)):
                    self.assertEqual(response.status_code, 404)
                    self.assertIn("no-store", response["Cache-Control"])


@override_settings(
    ALLOW_SIGNUP=True,
    AUTHENTICATION_RATE_LIMITS={
        "users:login": 1, "admin:login": 1, "api-token": 1,
        "users:password_reset": 1, "users:signup": 1,
    },
)
class AuthenticationRateTests(TestCase):
    def test_each_endpoint_limits_post_without_sharing_route_or_direct_origin(self):
        for route in ("users:login", "admin:login", "api-token",
                      "users:password_reset", "users:signup"):
            with self.subTest(route=route):
                url = reverse(route)
                self.assertNotEqual(self.client.post(url).status_code, 429)
                blocked = self.client.post(url, HTTP_CF_CONNECTING_IP="192.0.2.10")
                self.assertEqual(blocked.status_code, 429)
                self.assertGreater(int(blocked["Retry-After"]), 0)
                self.assertNotEqual(self.client.get(url).status_code, 429)
                self.assertNotEqual(
                    self.client.post(url, REMOTE_ADDR="192.0.2.20").status_code, 429
                )

    @override_settings(AUTH_TRUSTED_PROXY_NETWORKS=["192.0.2.0/24"])
    def test_trusted_ingress_tracks_separate_client_addresses(self):
        url = reverse("users:login")
        kwargs = {"REMOTE_ADDR": "192.0.2.5", "HTTP_CF_CONNECTING_IP": "203.0.113.9"}
        self.assertNotEqual(self.client.post(url, **kwargs).status_code, 429)
        self.assertEqual(self.client.post(url, **kwargs).status_code, 429)
        kwargs["HTTP_CF_CONNECTING_IP"] = "203.0.113.10"
        self.assertNotEqual(self.client.post(url, **kwargs).status_code, 429)

    @override_settings(
        AUTH_REQUIRE_TRUSTED_PROXY=True,
        AUTH_TRUSTED_PROXY_NETWORKS=["192.0.2.5/32"],
    )
    def test_swarm_rejects_unverified_requests_without_creating_shared_bucket(self):
        from .models import AuthenticationWindow

        url = reverse("users:login")
        for peer, header in (
            ("192.0.2.99", "203.0.113.9"),
            ("192.0.2.5", ""),
            ("192.0.2.5", "203.0.113.9, 203.0.113.10"),
        ):
            with self.subTest(peer=peer, header=header):
                response = self.client.post(
                    url, REMOTE_ADDR=peer, HTTP_CF_CONNECTING_IP=header
                )
                self.assertEqual(response.status_code, 403)
        self.assertFalse(AuthenticationWindow.objects.exists())
        self.assertEqual(self.client.get(url).status_code, 200)

    def test_ipv6_bucket_groups_addresses_within_the_same_64(self):
        url = reverse("users:login")
        self.assertNotEqual(self.client.post(url, REMOTE_ADDR="2001:db8:1::1").status_code, 429)
        self.assertEqual(self.client.post(url, REMOTE_ADDR="2001:db8:1::2").status_code, 429)
        self.assertNotEqual(self.client.post(url, REMOTE_ADDR="2001:db8:2::1").status_code, 429)

    def test_new_window_restores_allowance(self):
        url = reverse("users:login")
        with patch("users.auth_limits.time", return_value=1799):
            self.assertNotEqual(self.client.post(url).status_code, 429)
            self.assertEqual(self.client.post(url)["Retry-After"], "1")
        with patch("users.auth_limits.time", return_value=1800):
            self.assertNotEqual(self.client.post(url).status_code, 429)


class AuthenticationPrivacyTests(TestCase):
    def test_login_does_not_log_form_or_request_values(self):
        with self.assertLogs("security", level="INFO") as events:
            self.client.post(reverse("users:login"), {
                "username": "private@example.test", "password": "private-password",
            }, HTTP_USER_AGENT="private-agent")
        self.assertEqual(events.output, ["WARNING:security:auth.login_failed"])

    def test_logout_does_not_log_session_key_or_email(self):
        user = User.objects.create_user(email="private@example.test", password=None)
        self.client.force_login(user)
        with self.assertLogs("security", level="INFO") as events:
            self.client.post(reverse("users:logout"))
        self.assertEqual(events.output, [f"INFO:security:auth.logout user_id={user.pk}"])

    @override_settings(EMAIL_BACKEND="django.core.mail.backends.locmem.EmailBackend")
    def test_recovery_has_same_public_response_and_only_one_email(self):
        User.objects.create_user(email="existing@example.test", password="fixture-only-2026")
        route = reverse("users:password_reset")
        existing = self.client.post(route, {"email": "existing@example.test"}, follow=True)
        unknown = self.client.post(route, {"email": "unknown@example.test"}, follow=True)
        self.assertRedirects(existing, reverse("users:password_reset_done"))
        self.assertRedirects(unknown, reverse("users:password_reset_done"))
        self.assertEqual(existing.content, unknown.content)
        self.assertEqual(len(mail.outbox), 1)

    def test_drf_token_endpoint_preserves_existing_token(self):
        from rest_framework.authtoken.models import Token

        user = User.objects.create_user(email="api@example.test", password="fixture-only-2026")
        token = Token.objects.create(user=user)
        response = self.client.post(reverse("api-token"), {
            "username": user.email, "password": "fixture-only-2026",
        })
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"token": token.key})

    def test_token_uses_the_configured_twenty_attempt_limit_and_json_response(self):
        route = reverse("api-token")
        with patch("users.auth_limits.time", return_value=900):
            for _ in range(20):
                self.assertEqual(self.client.post(route).status_code, 400)
            response = self.client.post(route)
        self.assertEqual(response.status_code, 429)
        self.assertEqual(response["Retry-After"], "900")
        self.assertIn("detail", response.json())

    def test_public_auth_pages_have_report_only_policy(self):
        for route in ("users:login", "users:password_reset", "admin:login"):
            with self.subTest(route=route):
                response = self.client.get(reverse(route))
                self.assertIn("script-src 'self'", response["Content-Security-Policy-Report-Only"])
                self.assertNotIn("Content-Security-Policy", response)

    def test_login_no_longer_advertises_persistent_login(self):
        response = self.client.get(reverse("users:login"))
        self.assertNotContains(response, 'name="remember_me"')
        self.assertNotContains(response, "onclick=\"togglePassword")


class AuthenticationDatabaseConcurrencyTests(TransactionTestCase):
    def test_simultaneous_requests_cannot_exceed_limit(self):
        if connection.vendor != "postgresql":
            self.skipTest("Concurrency contract is verified on PostgreSQL")

        from .auth_limits import _take_attempt

        workers = 6
        ready = Barrier(workers)
        window_end = (int(time()) // 900 + 1) * 900

        def attempt(_):
            try:
                ready.wait(timeout=10)
                return _take_attempt("users:login", "192.0.2.10", window_end, 2)
            finally:
                connections.close_all()

        with ThreadPoolExecutor(max_workers=workers) as executor:
            self.assertEqual(sum(executor.map(attempt, range(workers))), 2)
