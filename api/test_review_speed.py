"""A longer list must not cost more queries.

Each of these made one or two trips to the database for every row on the page,
so the app slowed down with every client added. What is pinned is that the
number does not move, not what the number is.
"""

from datetime import timedelta

from django.contrib.auth import get_user_model
from django.db import connection
from django.test import TestCase
from django.test.utils import CaptureQueriesContext
from django.utils import timezone
from rest_framework.test import APIClient

from .models import (
    Appointment, AppointmentChangeRequest, Client, Consent, ConsentKind, Dog,
    GroomSession, Invoice, Service,
)


class ListQueryTests(TestCase):
    LISTS = (
        'appointments', 'clients', 'dogs', 'groom-sessions', 'dogs/offline',
        'dogs/due', 'invoices', 'appointment-change-requests', 'booking-series',
    )

    def setUp(self):
        self.staff = get_user_model().objects.create_user('jess', password='x', is_staff=True)
        self.api = APIClient()
        self.api.force_authenticate(self.staff)
        self.service = Service.objects.create(code='TEST_TIDY', name='Tidy')
        self.made = 0

    def grow_to(self, size):
        while self.made < size:
            n = self.made
            client = Client.objects.create(uid=f'Q-{n}', first_name=f'C{n}', last_name='X')
            Consent.objects.create(client=client, kind=ConsentKind.PHOTOS, agreed=True)
            dog = Dog.objects.create(client=client, name=f'D{n}')
            start = timezone.now() + timedelta(days=1, hours=n)
            booking = Appointment.objects.create(
                dog=dog, start_at=start, end_at=start + timedelta(hours=1))
            booking.services.add(self.service)
            GroomSession.objects.create(dog=dog, appointment=booking, started_at=start)
            Invoice.objects.create(client=client).lines.create(
                description='x', quantity=1, unit_price=1)
            AppointmentChangeRequest.objects.create(
                appointment=booking, requested_by=self.staff, kind='CANCEL')
            self.made += 1

    def count(self, name):
        with CaptureQueriesContext(connection) as queries:
            response = self.api.get(f'/api/{name}/?page_size=200')
        self.assertEqual(response.status_code, 200, name)
        return len(queries)

    def test_the_number_of_queries_does_not_grow_with_the_list(self):
        self.grow_to(3)
        # Once to fill the label cache, which is not what is being measured.
        for name in self.LISTS:
            self.count(name)
        few = {name: self.count(name) for name in self.LISTS}
        self.grow_to(15)
        self.assertEqual({name: self.count(name) for name in self.LISTS}, few)

    def test_the_latest_photo_answer_still_wins(self):
        client = Client.objects.create(uid='Q-X', first_name='A', last_name='B')
        self.assertIsNone(client.photo_consent)
        now = timezone.now()
        for days, agreed in ((9, True), (1, False), (5, True)):
            Consent.objects.create(
                client=client, kind=ConsentKind.PHOTOS, agreed=agreed,
                signed_at=now - timedelta(days=days))
        self.assertIs(client.photo_consent, False)
        row = next(r for r in self.api.get('/api/clients/').data['results'] if r['id'] == client.pk)
        self.assertIs(row['photo_consent'], False)
