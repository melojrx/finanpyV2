from pathlib import Path
from tempfile import TemporaryDirectory

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.urls import reverse


class AvatarMediaTests(TestCase):
    def test_only_owner_can_serve_current_avatar(self):
        user_model = get_user_model()
        owner = user_model.objects.create_user(email="owner@example.test")
        other = user_model.objects.create_user(email="other@example.test")
        avatar = f"avatars/{owner.pk}/test.png"
        owner.profile.avatar = avatar
        owner.profile.save(update_fields=["avatar"])
        url = reverse("media", kwargs={"path": avatar})

        with TemporaryDirectory() as root, self.settings(MEDIA_ROOT=root, SERVE_MEDIA_FILES=True):
            file = Path(root, avatar)
            file.parent.mkdir(parents=True)
            file.write_bytes(b"local avatar fixture")
            self.assertEqual(self.client.get(url).status_code, 404)
            self.client.force_login(other)
            self.assertEqual(self.client.get(url).status_code, 404)
            self.client.force_login(owner)
            response = self.client.get(url)
            self.assertEqual(response.status_code, 200)
            self.assertIn("private", response["Cache-Control"])
            self.assertEqual(b"".join(response.streaming_content), b"local avatar fixture")

            owner.profile.avatar = ""
            owner.profile.save(update_fields=["avatar"])
            self.assertEqual(self.client.get(url).status_code, 404)
