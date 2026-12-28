"""Accounts, search and saving a groom: the second half of the December 2026 review."""

from datetime import timedelta

from django.contrib.auth.models import User
from django.utils import timezone
from rest_framework.authtoken.models import Token
from rest_framework.test import APIClient

from .models import (
    Appointment, Client, ClientClaimRequest, DeviceToken, GroomSession, PasswordResetToken, Service,
)
from .tests import BaseAPITestCase


class DeviceTokenTests(BaseAPITestCase):
    def setUp(self):
        super().setUp()
        self.alice_user.set_password('groom-table-9')
        self.alice_user.save()

    def _device(self, key=None):
        if key is None:
            response = APIClient().post('/api/auth/token/login/', {
                'username': self.alice_user.username, 'password': 'groom-table-9',
            })
            self.assertEqual(response.status_code, 200, response.data)
            key = response.data['auth_token']
        device = APIClient()
        device.credentials(HTTP_AUTHORIZATION=f'Token {key}')
        return device

    def _works(self, device):
        return device.get('/api/auth/users/me/').status_code == 200

    def test_signing_out_on_one_device_leaves_the_other_signed_in(self):
        phone, tablet = self._device(), self._device()
        self.assertEqual(phone.post('/api/auth/token/logout/').status_code, 204)
        self.assertFalse(self._works(phone))
        self.assertTrue(self._works(tablet))

    def test_a_phone_signed_in_before_the_change_stays_signed_in(self):
        old = self._device(Token.objects.create(user=self.alice_user).key)
        self.assertTrue(self._works(old))
        new = self._device()
        self.assertEqual(old.post('/api/auth/token/logout/').status_code, 204)
        self.assertFalse(self._works(old))
        self.assertTrue(self._works(new))

    def test_a_reset_signs_every_device_out(self):
        devices = [self._device(), self._device(Token.objects.create(user=self.alice_user).key)]
        reset = PasswordResetToken.objects.create(user=self.alice_user)
        response = APIClient().post(
            f'/api/password-reset/{reset.token}/', {'password': 'clipper-blade-10'}, format='json',
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.assertFalse(any(self._works(device) for device in devices))

    def test_a_switched_off_login_cannot_use_its_token(self):
        device = self._device()
        User.objects.filter(pk=self.alice_user.pk).update(is_active=False)
        self.assertFalse(self._works(device))

    def test_the_key_is_never_in_the_name(self):
        token = DeviceToken.objects.create(user=self.alice_user)
        self.assertNotIn(token.key, str(token))


class AccountRouteTests(BaseAPITestCase):
    def test_the_unused_reset_route_tells_nobody_anything(self):
        for email in (self.alice_user.email or 'alice@example.com', 'nobody@example.com'):
            response = APIClient().post('/api/auth/users/reset_password/', {'email': email})
            self.assertEqual(response.status_code, 404)

    def test_one_login_cannot_take_anothers_email(self):
        User.objects.filter(pk=self.bob_user.pk).update(email='Bob@Example.com')
        for path in ('/api/me/', '/api/auth/users/me/'):
            response = self.alice_client.patch(path, {'email': 'bob@example.com'}, format='json')
            self.assertEqual(response.status_code, 400, path)
        self.alice_user.refresh_from_db()
        self.assertNotEqual(self.alice_user.email.lower(), 'bob@example.com')

    def test_saving_a_profile_with_the_same_email_is_fine(self):
        """Including for two old logins that already share one."""
        User.objects.filter(pk__in=[self.alice_user.pk, self.bob_user.pk]).update(email='us@example.com')
        self.alice_user.refresh_from_db()
        self.alice_client.force_authenticate(self.alice_user)
        response = self.alice_client.patch(
            '/api/me/', {'email': 'us@example.com', 'phone': '07700900009'}, format='json',
        )
        self.assertEqual(response.status_code, 200, response.data)


class ClaimTests(BaseAPITestCase):
    def _claim(self, user):
        return ClientClaimRequest.objects.create(
            user=user, claimed_name='Alice Smith', claimed_email='a@example.com', claimed_postcode='SL7 2HE',
        )

    def test_a_login_with_a_record_cannot_be_given_a_second(self):
        spare = Client.objects.create(uid='SPARE-1', first_name='Spare', last_name='Record')
        claim = self._claim(self.alice_user)
        response = self.staff_client.post(
            f'/api/claim-requests/{claim.pk}/approve/', {'client_id': spare.pk}, format='json',
        )
        self.assertEqual(response.status_code, 409)
        self.assertIn('already linked', response.data['detail'])

    def test_an_approved_claim_cannot_be_turned_down(self):
        claim = self._claim(self.alice_user)
        claim.status = 'APPROVED'
        claim.save()
        response = self.staff_client.post(f'/api/claim-requests/{claim.pk}/reject/')
        self.assertEqual(response.status_code, 409)

    def test_a_detail_too_long_for_its_column_is_refused_when_asked_for(self):
        response = self.alice_client.post(
            '/api/client-change-requests/', {'changes': {'postcode': 'X' * 300}}, format='json',
        )
        self.assertEqual(response.status_code, 400)


class SearchTests(BaseAPITestCase):
    def setUp(self):
        super().setUp()
        Client.objects.filter(pk=self.alice.pk).update(
            first_name='Alice', last_name='Smith', phone='07700 900001',
        )
        Client.objects.filter(pk=self.bob.pk).update(
            first_name='Bob', last_name='Brown', phone='+44 (7700) 900-222',
        )

    def _found(self, path, text):
        response = self.staff_client.get(path, {'search': text})
        self.assertEqual(response.status_code, 200)
        return [row['id'] for row in response.data['results']]

    def test_clients(self):
        for text in ('Alice Smith', 'smith alice', 'ali', '07700900001', '07700 900001', '900001'):
            self.assertEqual(self._found('/api/clients/', text), [self.alice.pk], text)
        for text in ('07700900222', '+447700900222', '07700 900 222'):
            self.assertEqual(self._found('/api/clients/', text), [self.bob.pk], text)
        self.assertEqual(self._found('/api/clients/', 'Alice Brown'), [])

    def test_dogs(self):
        dog = self.alice_dog
        for text in ('Alice Smith', f'{dog.name} Smith', '07700900001'):
            self.assertIn(dog.pk, self._found('/api/dogs/', text), text)

    def test_a_date_that_is_not_one_is_refused_not_an_error(self):
        for path in ('/api/appointments/', '/api/blocked-times/'):
            for bad in ('yesterday', '2026-02-31'):
                self.assertEqual(self.staff_client.get(path, {'from': bad}).status_code, 400)


class SetAsUsualTests(BaseAPITestCase):
    def test_a_part_groom_saves_and_leaves_the_usual_time_alone(self):
        tidy = Service.objects.create(code='tidy-test', name='Tidy Up', default_minutes=25)
        start = timezone.now() - timedelta(hours=1)
        booking = Appointment.objects.create(
            dog=self.alice_dog, start_at=start, end_at=start + timedelta(minutes=25), status='BOOKED',
        )
        booking.services.set([tidy])
        before = self.alice_dog.groom_minutes
        response = self.staff_client.post('/api/groom-sessions/', {
            'dog': self.alice_dog.pk, 'appointment': booking.pk, 'apply_to_dog': True,
            'started_at': start.isoformat(), 'finished_at': timezone.now().isoformat(),
            'timings': [{'phase': 'CLIP', 'duration_seconds': 1500}],
        }, format='json')
        self.assertEqual(response.status_code, 201, response.data)
        self.assertIsNone(response.data['applied_to_dog_at'])
        self.assertTrue(GroomSession.objects.filter(pk=response.data['id']).exists())
        self.alice_dog.refresh_from_db()
        self.assertEqual(self.alice_dog.groom_minutes, before)
