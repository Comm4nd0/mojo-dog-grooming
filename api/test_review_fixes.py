"""Bugs found by the December 2026 review, each pinned by the way it went wrong."""

import shutil
import tempfile
from datetime import date, timedelta
from decimal import Decimal
from io import StringIO
from pathlib import Path
from unittest import mock

from django.core.files.storage import FileSystemStorage
from django.core.files.uploadedfile import SimpleUploadedFile
from django.core.management import call_command
from django.utils import timezone
from rest_framework import status
from rest_framework.test import APIClient

from .models import (
    Appointment, AppointmentStatus, BookingGroup, Client, ConsentKind, Dog, DogDocument, DogPhoto,
    IntakeInvite, IntakeSubmission, Service, ServiceType,
)
from .signals import UPLOADS
from .tests import BaseAPITestCase


class ClientRequestTests(BaseAPITestCase):
    """What a client can say about a booking they are asking for."""

    def _request(self, **extra):
        return self.alice_client.post('/api/appointments/', {
            'dog': self.alice_dog.pk,
            'start_at': (timezone.now() + timedelta(days=3)).isoformat(),
            **extra,
        }, format='json')

    def test_a_client_cannot_name_their_own_price(self):
        response = self._request(price_quoted='0.01')
        self.assertEqual(response.status_code, status.HTTP_201_CREATED, response.data)
        booking = Appointment.objects.get(pk=response.data['id'])
        self.assertEqual(booking.price_quoted, self.alice_dog.groom_price)

    def test_a_client_cannot_join_another_households_visit(self):
        group = BookingGroup.objects.create()
        response = self._request(group=group.pk)
        self.assertEqual(response.status_code, status.HTTP_201_CREATED, response.data)
        self.assertIsNone(Appointment.objects.get(pk=response.data['id']).group_id)

    def test_only_the_whitelist_gets_through(self):
        start = timezone.now() + timedelta(days=3)
        response = self._request(
            end_at=(start + timedelta(minutes=1)).isoformat(),
            booking_type='SCHEDULED', status='CONFIRMED', notes='Back leg is sore',
        )
        booking = Appointment.objects.get(pk=response.data['id'])
        self.assertEqual(booking.status, AppointmentStatus.REQUESTED)
        self.assertEqual(booking.booking_type, 'ADHOC')
        self.assertEqual(booking.duration_minutes, self.alice_dog.effective_groom_minutes)
        self.assertEqual(booking.notes, 'Back leg is sore')

    def test_a_client_can_still_ask_for_a_particular_service(self):
        nails = Service.objects.create(
            code='nails-test', name='Nails', category=ServiceType.NAILS_FLEAS_TICKS,
            default_minutes=20, default_price=Decimal('12.00'),
        )
        response = self._request(
            services=[nails.pk], service_type=ServiceType.NAILS_FLEAS_TICKS,
        )
        booking = Appointment.objects.get(pk=response.data['id'])
        self.assertEqual(booking.duration_minutes, 20)
        self.assertEqual(booking.price_quoted, Decimal('12.00'))


class AgreedQuoteTests(BaseAPITestCase):
    """The quote is what was agreed. Editing something else must not move it."""

    def setUp(self):
        super().setUp()
        self.full = Service.objects.create(code='full-test', name='Full', takes_dog_defaults=True)
        self.tidy = Service.objects.create(
            code='tidy-test', name='Tidy', default_minutes=30, default_price=Decimal('20.00'),
        )
        start = timezone.now().replace(microsecond=0) + timedelta(days=2)
        created = self.staff_client.post('/api/appointments/', {
            'dog': self.alice_dog.pk, 'start_at': start.isoformat(), 'services': [self.full.pk],
        }, format='json')
        self.booking = Appointment.objects.get(pk=created.data['id'])
        self.agreed = self.booking.price_quoted
        self.breed.avg_price += Decimal('10.00')
        self.breed.save()

    def _patch(self, **body):
        response = self.staff_client.patch(
            f'/api/appointments/{self.booking.pk}/', body, format='json',
        )
        self.assertEqual(response.status_code, status.HTTP_200_OK, response.data)
        self.booking.refresh_from_db()

    def test_a_note_does_not_reprice_the_booking(self):
        # Exactly what the app's form posts when only the note changed.
        self._patch(
            dog=self.alice_dog.pk, services=[self.full.pk], service_type='GROOM',
            start_at=self.booking.start_at.isoformat(), end_at=self.booking.end_at.isoformat(),
            notes='Bring the blue lead',
        )
        self.assertEqual(self.booking.price_quoted, self.agreed)

    def test_changing_what_is_being_done_does_reprice_it(self):
        self._patch(services=[self.tidy.pk])
        self.assertEqual(self.booking.price_quoted, Decimal('20.00'))

    def test_changing_the_dog_does_reprice_it(self):
        self.bob_dog.price = Decimal('33.00')
        self.bob_dog.save()
        self._patch(dog=self.bob_dog.pk, services=[self.full.pk])
        self.assertEqual(self.booking.price_quoted, Decimal('33.00'))

    def test_a_blank_quote_is_filled_once_there_is_a_price(self):
        Service.objects.filter(pk=self.tidy.pk).update(default_price=None)
        self._patch(services=[self.tidy.pk])
        self.assertIsNone(self.booking.price_quoted)
        Service.objects.filter(pk=self.tidy.pk).update(default_price=Decimal('20.00'))
        self._patch(services=[self.tidy.pk], notes='Priced now')
        self.assertEqual(self.booking.price_quoted, Decimal('20.00'))


class MovingAVisitTests(BaseAPITestCase):
    """A household whose dogs do not all arrive at the same minute."""

    def setUp(self):
        super().setUp()
        self.tank = Dog.objects.create(client=self.bob, name='Tank', breed=self.breed)
        self.nine = (timezone.now() + timedelta(days=5)).replace(minute=0, second=0, microsecond=0)
        self.group = BookingGroup.objects.create()
        self.first = Appointment.objects.create(
            dog=self.bob_dog, group=self.group,
            start_at=self.nine, end_at=self.nine + timedelta(hours=4),
        )
        self.later = Appointment.objects.create(
            dog=self.tank, group=self.group,
            start_at=self.nine + timedelta(hours=1), end_at=self.nine + timedelta(hours=3),
        )

    def _reshape(self, **body):
        response = self.staff_client.patch(
            f'/api/booking-groups/{self.group.pk}/',
            {k: v.isoformat() if hasattr(v, 'isoformat') else v for k, v in body.items()},
            format='json',
        )
        self.first.refresh_from_db()
        self.later.refresh_from_db()
        return response

    def test_moving_by_the_later_dog_moves_everybody_by_the_same_amount(self):
        response = self._reshape(
            start_at=self.later.start_at + timedelta(days=1), anchor=self.later.pk,
        )
        self.assertEqual(response.status_code, status.HTTP_200_OK, response.data)
        self.assertEqual(self.first.start_at, self.nine + timedelta(days=1))
        self.assertEqual(self.first.duration_minutes, 240)
        self.assertEqual(self.later.start_at, self.nine + timedelta(days=1, hours=1))
        self.assertEqual(self.later.duration_minutes, 120)

    def test_sending_the_same_move_twice_moves_it_once(self):
        target = self.first.start_at + timedelta(hours=1)
        self._reshape(start_at=target, anchor=self.first.pk)
        self._reshape(start_at=target, anchor=self.first.pk)
        self.assertEqual(self.first.start_at, target)
        self.assertEqual(self.later.start_at, target + timedelta(hours=1))

    def test_lining_up_gives_every_dog_the_same_start_and_end(self):
        start, end = self.nine + timedelta(hours=2), self.nine + timedelta(hours=5)
        self._reshape(start_at=start, end_at=end, align=True)
        for booking in (self.first, self.later):
            self.assertEqual((booking.start_at, booking.end_at), (start, end))

    def test_an_anchor_from_somewhere_else_is_refused(self):
        stranger = Appointment.objects.create(
            dog=self.alice_dog, start_at=self.nine, end_at=self.nine + timedelta(hours=1),
        )
        response = self._reshape(start_at=self.nine, anchor=stranger.pk)
        self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)


class IntakeForAnExistingClientTests(BaseAPITestCase):
    """The only kind of intake form the app can send: one for a client on file."""

    def setUp(self):
        super().setUp()
        self.alice_dog.allergies = 'None known'
        self.alice_dog.pref_body = ''
        self.alice_dog.save()
        self.invite = self._invite()

    def _invite(self):
        return IntakeInvite.objects.create(
            client=self.alice, email='a@example.com', expires_at=timezone.now() + timedelta(days=7),
        )

    def _submit(self, *dogs, invite=None, **overrides):
        body = {
            'first_name': 'Alice', 'last_name': 'Changed', 'email': 'new@example.com',
            'phone': '07700900555', 'address': '9 New Road', 'postcode': 'SL6 1AA',
            'emergency_contact_name': 'Sam', 'emergency_contact_phone': '07700900556',
            'signature': 'Alice', 'consents': {kind.value: True for kind in ConsentKind},
            'dogs': list(dogs), **overrides,
        }
        token = (invite or self.invite).token
        sent = APIClient().post(f'/api/intake/{token}/', body, format='json')
        self.assertEqual(sent.status_code, status.HTTP_201_CREATED, sent.data)
        return IntakeSubmission.objects.latest('id')

    def _approve(self, submission, **body):
        response = self.staff_client.post(
            f'/api/intake-submissions/{submission.pk}/approve/', body, format='json',
        )
        self.assertEqual(response.status_code, status.HTTP_200_OK, response.data)
        self.alice.refresh_from_db()
        self.alice_dog.refresh_from_db()
        return response.data['applied']

    def test_the_new_contact_details_reach_the_client(self):
        uid, last_name = self.alice.uid, self.alice.last_name
        self._approve(self._submit({'name': 'Biscuit'}))
        self.assertEqual(self.alice.phone, '07700900555')
        self.assertEqual(self.alice.address, '9 New Road')
        self.assertEqual(self.alice.emergency_contact_name, 'Sam')
        self.assertEqual(self.alice.uid, uid)
        self.assertEqual(self.alice.last_name, last_name)
        self.assertEqual(Client.objects.count(), 2)

    def test_an_empty_box_does_not_wipe_what_is_on_file(self):
        self.alice.address = '1 Old Road'
        self.alice.save()
        self._approve(self._submit({'name': 'Biscuit'}, address='', emergency_contact_name=''))
        self.assertEqual(self.alice.address, '1 Old Road')

    def test_a_dog_on_file_is_updated_and_not_duplicated(self):
        applied = self._approve(self._submit({
            'name': ' biscuit ', 'pref_body': 'Short all over', 'allergies': 'Chicken',
            'problem_areas': [{'grid_cells': ['r2c4'], 'reason': 'Sore hip'}],
        }))
        self.assertEqual(self.alice.dogs.count(), 1)
        self.assertEqual(applied['dogs_updated'], ['Biscuit'])
        # A gap is filled; what was there stays, and the new answer is kept.
        self.assertEqual(self.alice_dog.pref_body, 'Short all over')
        self.assertEqual(self.alice_dog.allergies, 'None known')
        self.assertIn('Allergies: Chicken', self.alice_dog.general_notes)
        self.assertEqual(applied['answers_in_notes'], 1)
        self.assertEqual(self.alice_dog.problem_areas.filter(reason='Sore hip').count(), 1)

    def test_a_dog_not_on_file_is_added(self):
        applied = self._approve(self._submit({'name': 'Biscuit'}, {'name': 'Waffle'}))
        self.assertEqual(applied['dogs_added'], ['Waffle'])
        self.assertEqual(self.alice.dogs.count(), 2)

    def test_a_retired_dog_comes_back_when_its_owner_fills_a_form_in(self):
        self.alice_dog.is_active = False
        self.alice_dog.date_of_birth = date(2010, 5, 1)
        self.alice_dog.save()
        self._approve(self._submit({'name': 'Biscuit', 'date_of_birth': '2010-05-01'}))
        self.assertTrue(self.alice_dog.is_active)
        self.assertEqual(self.alice.dogs.count(), 1)

    def test_a_puppy_named_after_a_retired_dog_is_a_new_dog(self):
        self.alice_dog.is_active = False
        self.alice_dog.date_of_birth = date(2010, 5, 1)
        self.alice_dog.save()
        self._approve(self._submit({'name': 'Biscuit', 'date_of_birth': '2026-08-01'}))
        self.assertFalse(self.alice_dog.is_active)
        self.assertEqual(self.alice.dogs.count(), 2)

    def test_the_review_screen_is_told_who_and_what_is_on_file(self):
        self._submit({'name': 'Biscuit'}, {'name': 'Waffle'})
        row = self.staff_client.get('/api/intake-submissions/').data['results'][0]
        self.assertEqual(row['client'], self.alice.pk)
        self.assertEqual(row['client_name'], self.alice.full_name)
        self.assertEqual(row['dogs_on_file'], [True, False])

    def test_the_page_never_shows_a_placeholder(self):
        page = APIClient().get(f'/intake/{self.invite.token}/')
        self.assertNotContains(page, '{name}')


class DeletedFilesTests(BaseAPITestCase):
    """Deleting something deletes the file, not only the row."""

    def setUp(self):
        super().setUp()
        # Every upload field is pointed at a throwaway folder for the length
        # of the test. Overriding MEDIA_ROOT is not enough: the paperwork
        # storage is built once, when the models load, and would go on writing
        # to - and deleting from - the real private-media directory.
        self.folder = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.folder, True)
        storage = FileSystemStorage(location=self.folder)
        for model, name in UPLOADS:
            patch = mock.patch.object(model._meta.get_field(name), 'storage', storage)
            patch.start()
            self.addCleanup(patch.stop)

        self.photo = DogPhoto.objects.create(
            dog=self.alice_dog, image=SimpleUploadedFile('one.png', b'not really a png'),
        )
        self.document = DogDocument.objects.create(
            dog=self.alice_dog, title='Signed form', file=SimpleUploadedFile('form.pdf', b'%PDF-'),
        )

    def _files(self):
        return sorted(path.suffix for path in Path(self.folder).rglob('*') if path.is_file())

    def test_deleting_a_photo_removes_the_file(self):
        self.assertEqual(self._files(), ['.pdf', '.png'])
        with self.captureOnCommitCallbacks(execute=True):
            response = self.staff_client.delete(f'/api/dog-photos/{self.photo.pk}/')
        self.assertEqual(response.status_code, status.HTTP_204_NO_CONTENT)
        self.assertEqual(self._files(), ['.pdf'])

    def test_deleting_a_document_removes_the_file(self):
        with self.captureOnCommitCallbacks(execute=True):
            self.staff_client.delete(f'/api/dog-documents/{self.document.pk}/')
        self.assertEqual(self._files(), ['.png'])

    def test_deleting_a_dog_for_good_takes_photos_and_paperwork_with_it(self):
        with self.captureOnCommitCallbacks(execute=True):
            self.staff_client.delete(f'/api/dogs/{self.alice_dog.pk}/')
        self.assertEqual(self._files(), [])

    def test_a_delete_that_never_commits_keeps_the_file(self):
        with self.captureOnCommitCallbacks(execute=False):
            self.photo.delete()
        self.assertEqual(self._files(), ['.pdf', '.png'])

    def test_leftovers_are_listed_and_left_alone(self):
        stray = Path(self.folder) / 'dog_photos' / 'left-behind.png'
        stray.write_bytes(b'x')
        out = StringIO()
        call_command('orphaned_files', stdout=out)
        self.assertIn('left-behind.png', out.getvalue())
        self.assertNotIn('one.png', out.getvalue())
        self.assertTrue(stray.exists())
