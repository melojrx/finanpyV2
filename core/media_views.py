"""Controlled delivery of uploads stored in ``MEDIA_ROOT``."""

from django.conf import settings
from django.http import Http404
from django.utils.cache import add_never_cache_headers
from django.views.static import serve

from profiles.models import Profile


def serve_media(request, path):
    """Serve uploads when media delivery is enabled for this environment."""
    if not settings.DEBUG and not getattr(settings, "SERVE_MEDIA_FILES", False):
        raise Http404

    if not request.user.is_authenticated or not Profile.objects.filter(
        user=request.user, avatar=path
    ).exists():
        raise Http404

    response = serve(request, path, document_root=settings.MEDIA_ROOT)
    add_never_cache_headers(response)
    return response
