"""One sign-in token per device.

DRF's own ``Token`` is one-to-one with the user, so every phone signed in to an
account held the same key and signing out on one deleted it for all of them:
Jess signing out on the iPad signed the phone out in the middle of a groom.
Each sign-in now gets its own :class:`~api.models.DeviceToken`, and signing out
removes that one alone.

The old shared tokens are still honoured. Phones signed in before this change
carry one, and refusing it would have signed everybody out on the day it
shipped. None are issued any more, so they go as people sign out.
"""

from rest_framework.authentication import TokenAuthentication
from rest_framework.exceptions import AuthenticationFailed

from .models import DeviceToken


class DeviceTokenAuthentication(TokenAuthentication):
    def authenticate_credentials(self, key):
        token = DeviceToken.objects.select_related('user').filter(key=key).first()
        if token is None:
            return super().authenticate_credentials(key)
        if not token.user.is_active:
            raise AuthenticationFailed('User inactive or deleted.')
        return token.user, token


def sign_out_everywhere(user):
    """Drop every token an account holds, old and new."""
    from rest_framework.authtoken.models import Token

    DeviceToken.objects.filter(user=user).delete()
    Token.objects.filter(user=user).delete()
