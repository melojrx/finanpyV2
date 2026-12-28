"""Shared limits for public authentication POSTs."""

from ipaddress import IPv6Address, ip_address, ip_network
from time import time

from django.conf import settings
from django.db.models import F
from django.http import HttpResponse, HttpResponseForbidden, HttpResponseNotFound, JsonResponse
from django.utils.cache import add_never_cache_headers
from django.utils.crypto import salted_hmac

from .models import AuthenticationWindow

WINDOW_SECONDS = 15 * 60
RETENTION_SECONDS = 24 * 60 * 60


def _parse_address(value):
    try:
        address = ip_address(value)
    except ValueError:
        return None

    if isinstance(address, IPv6Address):
        return address.ipv4_mapped or address
    return address


def _client_origin(request):
    peer = _parse_address(request.META.get("REMOTE_ADDR", ""))
    if peer is None:
        return None

    if any(peer in ip_network(network) for network in settings.AUTH_TRUSTED_PROXY_NETWORKS):
        address = _parse_address(request.META.get("HTTP_CF_CONNECTING_IP", ""))
    elif settings.AUTH_REQUIRE_TRUSTED_PROXY:
        return None
    else:
        address = peer

    if isinstance(address, IPv6Address):
        return str(ip_network((address, 64), strict=False))
    return str(address) if address is not None else None


def _take_attempt(route, address, window_end, limit):
    key = salted_hmac(
        "finanpy.auth-attempts", f"{route}:{address}:{window_end}", algorithm="sha256"
    ).hexdigest()
    bucket, created = AuthenticationWindow.objects.get_or_create(
        key=key, defaults={"expires_at": window_end}
    )
    if created:
        expired = AuthenticationWindow.objects.filter(
            expires_at__lt=window_end - RETENTION_SECONDS
        ).order_by("expires_at").values("pk")[:100]
        AuthenticationWindow.objects.filter(pk__in=expired).delete()
        return True
    return bool(AuthenticationWindow.objects.filter(
        pk=bucket.pk, attempts__lt=limit
    ).update(attempts=F("attempts") + 1))


class AuthenticationLimitMiddleware:
    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        return self.get_response(request)

    def process_view(self, request, view_func, view_args, view_kwargs):
        route = request.resolver_match.view_name
        if request.resolver_match.app_name == "admin" and not settings.ENABLE_DJANGO_ADMIN:
            response = HttpResponseNotFound()
            add_never_cache_headers(response)
            return response

        if route == "users:signup" and not settings.ALLOW_SIGNUP:
            response = HttpResponseNotFound("Cadastro indisponível.")
            add_never_cache_headers(response)
            return response

        limit = settings.AUTHENTICATION_RATE_LIMITS.get(route)
        if request.method != "POST" or limit is None:
            return None

        origin = _client_origin(request)
        if origin is None:
            response = HttpResponseForbidden(
                "Origem da solicitação indisponível.", content_type="text/plain; charset=utf-8"
            )
            add_never_cache_headers(response)
            return response

        now = int(time())
        window_end = (now // WINDOW_SECONDS + 1) * WINDOW_SECONDS
        if _take_attempt(route, origin, window_end, limit):
            return None

        message = "Muitas tentativas. Aguarde alguns minutos e tente novamente."
        if route == "api-token":
            response = JsonResponse({"detail": message}, status=429)
        else:
            response = HttpResponse(
                message, status=429, content_type="text/plain; charset=utf-8"
            )
        response["Retry-After"] = str(window_end - now)
        add_never_cache_headers(response)
        return response
