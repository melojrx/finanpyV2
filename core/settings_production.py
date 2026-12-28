"""
Production settings for FinanPy.

This module keeps production explicit and boring: configuration comes from
environment variables, logs go to stdout/stderr, PostgreSQL is the database,
and WhiteNoise serves immutable static assets from the application image.
"""

import os
from ipaddress import ip_network
from django.core.exceptions import ImproperlyConfigured

from .settings import *  # noqa: F401,F403
from .secrets import env_secret


def env(name, default=None, required=False):
    """Read an environment variable and optionally fail fast when it is missing."""
    value = os.getenv(name, default)
    if required and (value is None or value == ""):
        raise ImproperlyConfigured(f"Missing required environment variable: {name}")
    return value


def env_bool(name, default=False):
    """Read a boolean environment variable using common truthy values."""
    value = os.getenv(name)
    if value is None:
        return default
    return value.strip().lower() in {"1", "true", "yes", "on"}


def env_int(name, default):
    """Read an integer environment variable with a safe default."""
    value = os.getenv(name)
    if value is None or value == "":
        return default
    return int(value)


def env_list(name, default="", required=False):
    """Read a comma-separated environment variable as a clean list."""
    raw_value = os.getenv(name, default)
    values = [item.strip() for item in raw_value.split(",") if item.strip()]
    if required and not values:
        raise ImproperlyConfigured(f"Missing required environment variable: {name}")
    return values


# Set only for verified ingress peers that preserve a trusted client IP header.
AUTH_REQUIRE_TRUSTED_PROXY = env_bool("AUTH_REQUIRE_TRUSTED_PROXY")
try:
    AUTH_TRUSTED_PROXY_NETWORKS = tuple(
        ip_network(value) for value in env_list("AUTH_TRUSTED_PROXY_NETWORKS")
    )
except ValueError as exc:
    raise ImproperlyConfigured("Invalid AUTH_TRUSTED_PROXY_NETWORKS") from exc

if AUTH_REQUIRE_TRUSTED_PROXY and (
    not AUTH_TRUSTED_PROXY_NETWORKS
    or any(peer.prefixlen != peer.max_prefixlen for peer in AUTH_TRUSTED_PROXY_NETWORKS)
):
    raise ImproperlyConfigured(
        "AUTH_TRUSTED_PROXY_NETWORKS must name verified individual ingress peers"
    )


# Core
DEBUG = False
ENABLE_DJANGO_ADMIN = env_bool("ENABLE_DJANGO_ADMIN")
SECRET_KEY = env_secret("SECRET_KEY", required=True)
ALLOWED_HOSTS = env_list("ALLOWED_HOSTS", required=True)
CSRF_TRUSTED_ORIGINS = env_list("CSRF_TRUSTED_ORIGINS")


# Database
DATABASES = {
    "default": {
        "ENGINE": "django.db.backends.postgresql",
        "NAME": env("POSTGRES_DB", "finanpy"),
        "USER": env("POSTGRES_USER", "finanpy"),
        "PASSWORD": env_secret("POSTGRES_PASSWORD", required=True),
        "HOST": env("POSTGRES_HOST", "db"),
        "PORT": env("POSTGRES_PORT", "5432"),
        "CONN_MAX_AGE": env_int("DB_CONN_MAX_AGE", 600),
        "CONN_HEALTH_CHECKS": True,
    }
}


# Static assets are built into the immutable image and served by WhiteNoise,
# matching the UrbanLive deployment pattern on the shared Traefik stack.
if "whitenoise.middleware.WhiteNoiseMiddleware" not in MIDDLEWARE:
    MIDDLEWARE.insert(1, "whitenoise.middleware.WhiteNoiseMiddleware")

STATIC_ROOT = BASE_DIR / "staticfiles"  # noqa: F405
MEDIA_ROOT = BASE_DIR / "media"  # noqa: F405

STORAGES = {
    "default": {
        "BACKEND": "django.core.files.storage.FileSystemStorage",
    },
    "staticfiles": {
        "BACKEND": "whitenoise.storage.CompressedManifestStaticFilesStorage",
    },
}
WHITENOISE_MAX_AGE = env_int("WHITENOISE_MAX_AGE", 31536000)
SERVE_MEDIA_FILES = env_bool("SERVE_MEDIA_FILES", True)


# Reverse proxy and HTTPS.
USE_X_FORWARDED_HOST = env_bool("USE_X_FORWARDED_HOST", True)
SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")

SECURE_SSL_REDIRECT = env_bool("SECURE_SSL_REDIRECT", True)
SECURE_HSTS_SECONDS = env_int("SECURE_HSTS_SECONDS", 31536000)
SECURE_HSTS_INCLUDE_SUBDOMAINS = env_bool("SECURE_HSTS_INCLUDE_SUBDOMAINS", True)
SECURE_HSTS_PRELOAD = env_bool("SECURE_HSTS_PRELOAD", True)
SECURE_CONTENT_TYPE_NOSNIFF = True
X_FRAME_OPTIONS = "DENY"
REFERRER_POLICY = "same-origin"

SESSION_COOKIE_SECURE = env_bool("SESSION_COOKIE_SECURE", True)
SESSION_COOKIE_HTTPONLY = True
SESSION_COOKIE_SAMESITE = "Lax"
SESSION_COOKIE_AGE = env_int("SESSION_COOKIE_AGE", 3600)
SESSION_COOKIE_DOMAIN = env("SESSION_COOKIE_DOMAIN", "") or None

CSRF_COOKIE_SECURE = env_bool("CSRF_COOKIE_SECURE", True)
CSRF_COOKIE_HTTPONLY = True
CSRF_COOKIE_SAMESITE = "Lax"
CSRF_COOKIE_DOMAIN = env("CSRF_COOKIE_DOMAIN", "") or None


# Email. SMTP can be enabled by setting EMAIL_HOST and credentials.
EMAIL_BACKEND = env(
    "EMAIL_BACKEND",
    "django.core.mail.backends.smtp.EmailBackend",
)
EMAIL_HOST = env("EMAIL_HOST", "localhost")
EMAIL_PORT = env_int("EMAIL_PORT", 587)
EMAIL_USE_TLS = env_bool("EMAIL_USE_TLS", True)
EMAIL_HOST_USER = env("EMAIL_HOST_USER", "")
EMAIL_HOST_PASSWORD = env_secret("EMAIL_HOST_PASSWORD", "")
DEFAULT_FROM_EMAIL = env("DEFAULT_FROM_EMAIL", "FinanPy <noreply@finanpy.local>")
SERVER_EMAIL = env("SERVER_EMAIL", DEFAULT_FROM_EMAIL)


# Production logs should be collected by Docker/systemd from stdout/stderr.
LOG_LEVEL = env("LOG_LEVEL", "INFO")
LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "formatters": {
        "standard": {
            "format": "[{levelname}] {asctime} {name}: {message}",
            "style": "{",
        },
    },
    "handlers": {
        "console": {
            "class": "logging.StreamHandler",
            "formatter": "standard",
        },
    },
    "root": {
        "handlers": ["console"],
        "level": LOG_LEVEL,
    },
    "loggers": {
        "django": {
            "handlers": ["console"],
            "level": LOG_LEVEL,
            "propagate": False,
        },
        "django.security": {
            "handlers": ["console"],
            "level": "WARNING",
            "propagate": False,
        },
        "security": {
            "handlers": ["console"],
            "level": "INFO",
            "propagate": False,
        },
    },
}
