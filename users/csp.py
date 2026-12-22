"""Observe the candidate CSP on authentication and administrative pages."""

AUTH_ROUTES = {
    "users:login", "users:signup", "users:password_reset",
    "users:password_reset_done", "users:password_reset_confirm",
    "users:password_reset_complete", "users:password_change",
    "users:password_change_done",
}

REPORT_ONLY_POLICY = (
    "default-src 'self'; script-src 'self'; style-src 'self'; "
    "img-src 'self' data:; font-src 'self'; object-src 'none'; "
    "base-uri 'none'; frame-ancestors 'none'; form-action 'self'"
)


class AuthenticationCspReportOnlyMiddleware:
    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        response = self.get_response(request)
        match = request.resolver_match
        if (
            match
            and (match.view_name in AUTH_ROUTES or match.namespace == "admin")
            and response.get("Content-Type", "").startswith("text/html")
        ):
            response.headers.setdefault("Content-Security-Policy-Report-Only", REPORT_ONLY_POLICY)
        return response
