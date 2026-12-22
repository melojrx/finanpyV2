from django.conf import settings


def signup_availability(request):
    return {"allow_signup": settings.ALLOW_SIGNUP}
