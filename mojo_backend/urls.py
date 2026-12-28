from django.conf import settings
from django.conf.urls.static import static
from django.contrib import admin
from django.urls import include, path

from api.views import (
    DeviceTokenDestroyView, PasswordResetFormView, PublicIntakeFormView, ThrottledTokenCreateView,
)
from djoser.views import UserViewSet

urlpatterns = [
    path('admin/', admin.site.urls),
    # The intake form is a web page, not part of the API: it is opened from an
    # emailed link by someone who has no account and no app installed.
    path('intake/<str:token>/', PublicIntakeFormView.as_view(), name='intake-form'),
    path('intake/<str:token>', PublicIntakeFormView.as_view()),
    # Likewise the password reset page: whoever opens it cannot get into the
    # app, so the way back in cannot live inside the app.
    path('reset/<str:token>/', PasswordResetFormView.as_view(), name='password-reset-form'),
    path('reset/<str:token>', PasswordResetFormView.as_view()),
    path('api/', include('api.urls')),
    path('api/auth/token/login/', ThrottledTokenCreateView.as_view(), name='login'),
    path('api/auth/token/logout/', DeviceTokenDestroyView.as_view(), name='logout'),
    # Named one by one rather than `include('djoser.urls')`. The rest of that
    # set was never used and one of it did harm: its own emailed password reset
    # has no page here to link to, so it failed for an address on file and
    # succeeded for one that was not — which told anybody who asked whether
    # somebody is a client. Ways back in are Jess's reset links.
    path('api/auth/users/', UserViewSet.as_view({'post': 'create'}), name='user-create'),
    path('api/auth/users/me/', UserViewSet.as_view({
        'get': 'me', 'put': 'me', 'patch': 'me', 'delete': 'me',
    }), name='user-me'),
    path('api/auth/users/set_password/', UserViewSet.as_view({
        'post': 'set_password',
    }), name='user-set-password'),
]

if settings.DEBUG:
    urlpatterns += static(settings.MEDIA_URL, document_root=settings.MEDIA_ROOT)
