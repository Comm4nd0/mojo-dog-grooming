"""Invoices and repeating bookings: the second half of the December 2026 review."""

from datetime import timedelta
from decimal import Decimal
from importlib import import_module
from unittest import mock
from uuid import uuid4

from django.apps import apps
from django.test import override_settings
from django.utils import timezone

from .models import (
    AppSettings, Appointment, AppointmentStatus, BookingGroup, BookingSeries, Dog, Invoice, Service,
)
from .series import top_up
from .tests import BaseAPITestCase


class InvoiceWordingAndVisitTests(BaseAPITestCase):
    def setUp(self):
        super().setUp()
        self.start = timezone.now() - timedelta(hours=2)
        self.brother = Dog.objects.create(client=self.alice, name='Brother', price=Decimal('40'))

    def book(self, dog, price, services=(), group=None, **extra):
        booking = Appointment.objects.create(
            dog=dog, start_at=self.start, price_quoted=price, group=group, **extra,
        )
        booking.services.set(services)
        return booking

    def finish(self, dog, booking=None, **extra):
        response = self.staff_client.post('/api/groom-sessions/', {
            'dog': dog.pk, 'appointment': booking.pk if booking else None,
            'started_at': self.start.isoformat(), 'finished_at': timezone.now().isoformat(),
            'client_reference': str(uuid4()), 'complete_card': True, 'recorded_minutes': 30, **extra,
        }, format='json')
        self.assertEqual(response.status_code, 201, response.data)
        return response.data

    def test_a_tidy_up_is_not_billed_as_a_full_groom(self):
        tidy = Service.objects.create(code='tidy-t', name='Tidy Up')
        self.finish(self.alice_dog, self.book(self.alice_dog, Decimal('20'), [tidy]))
        self.assertTrue(Invoice.objects.get().lines.get().description.startswith('Tidy Up — '))

    def test_a_household_visit_is_one_invoice(self):
        group = BookingGroup.objects.create()
        first = self.finish(self.alice_dog, self.book(self.alice_dog, Decimal('50'), group=group))
        second = self.finish(self.brother, self.book(self.brother, Decimal('40'), group=group))
        invoice = Invoice.objects.get()
        self.assertEqual(first['invoice'], second['invoice'])
        self.assertEqual(invoice.total, Decimal('90'))
        self.assertEqual(invoice.lines.count(), 2)

    def test_a_visit_already_sent_or_not_linked_is_left_alone(self):
        group = BookingGroup.objects.create()
        self.finish(self.alice_dog, self.book(self.alice_dog, Decimal('50'), group=group))
        Invoice.objects.update(status=Invoice.Status.SENT)
        self.finish(self.brother, self.book(self.brother, Decimal('40'), group=group))
        self.finish(self.alice_dog, self.book(self.alice_dog, Decimal('10')))
        self.assertEqual(sorted(i.total for i in Invoice.objects.all()), [10, 40, 50])

    def test_two_owners_in_one_visit_are_two_invoices(self):
        group = BookingGroup.objects.create()
        self.finish(self.alice_dog, self.book(self.alice_dog, Decimal('50'), group=group))
        self.finish(self.bob_dog, self.book(self.bob_dog, Decimal('40'), group=group))
        self.assertEqual({i.client for i in Invoice.objects.all()}, {self.alice, self.bob})

    def test_one_waiting_for_a_price_stays_on_its_own(self):
        group = BookingGroup.objects.create()
        booking = self.book(self.alice_dog, Decimal('1'), group=group)
        Appointment.objects.filter(pk=booking.pk).update(price_quoted=None)
        self.finish(self.alice_dog, booking)
        self.finish(self.brother, self.book(self.brother, Decimal('40'), group=group))
        self.assertEqual(sorted(i.lines.count() for i in Invoice.objects.all()), [0, 1])

    def test_a_nails_visit_is_billed_at_jess_own_figure_or_left_blank(self):
        nails = {'visit_type': 'NAILS', 'nails_done': True, 'recorded_minutes': None}
        self.finish(self.alice_dog, **nails)
        blank = Invoice.objects.get()
        self.assertFalse(blank.lines.exists())
        self.assertIn('Price needed: Nails', blank.notes)
        settings = AppSettings.get()
        settings.nail_visit_price = Decimal('12')
        settings.save()
        self.finish(self.alice_dog, ticks_removed=True, **nails)
        line = Invoice.objects.exclude(pk=blank.pk).get().lines.get()
        self.assertEqual(line.unit_price, Decimal('12'))
        self.assertTrue(line.description.startswith('Nails, Tick removal — '))

    def test_a_booking_cannot_be_billed_twice(self):
        booking = self.book(self.alice_dog, Decimal('50'), status=AppointmentStatus.COMPLETED)
        self.finish(self.alice_dog, booking)
        invoice = Invoice.objects.get()
        listed = self.staff_client.get('/api/appointments/').data['results']
        self.assertEqual([row['invoice_number'] for row in listed], [invoice.number])
        self.assertNotIn('invoice_number', self.alice_client.get('/api/appointments/').data['results'][0])
        line = {'appointment': booking.pk, 'description': 'Groom', 'quantity': '1', 'unit_price': '50'}
        body = {'client': self.alice.pk, 'lines': [line]}
        refused = self.staff_client.post('/api/invoices/', body, format='json')
        self.assertEqual(refused.status_code, 400)
        self.assertIn(invoice.number, str(refused.data))
        # Editing the invoice it is on, or billing it again once that is void.
        same = self.staff_client.patch(f'/api/invoices/{invoice.pk}/', {'lines': [line]}, format='json')
        self.assertEqual(same.status_code, 200, same.data)
        Invoice.objects.update(status=Invoice.Status.VOID)
        self.assertEqual(self.staff_client.post('/api/invoices/', body, format='json').status_code, 201)

    def test_grooms_with_no_invoice_can_be_listed(self):
        saved = self.finish(self.alice_dog, complete_card=False)
        untimed = self.finish(self.alice_dog, recorded_minutes=None)
        self.finish(self.brother)
        rows = self.staff_client.get('/api/groom-sessions/', {'uninvoiced': '1'}).data['results']
        self.assertEqual({row['id'] for row in rows}, {saved['id'], untimed['id']})


@override_settings(BOOKING_SERIES_HORIZON_WEEKS=26)
class RepeatBookingTests(BaseAPITestCase):
    def setUp(self):
        super().setUp()
        self.today = timezone.localdate()

    def create(self, **extra):
        response = self.staff_client.post('/api/booking-series/', {
            'dog': self.alice_dog.pk, 'interval_weeks': 6, 'preferred_time': '10:00',
            'start_date': (self.today + timedelta(days=7)).isoformat(), **extra,
        }, format='json')
        self.assertEqual(response.status_code, 201, response.data)
        return BookingSeries.objects.get(pk=response.data['id'])

    def edit(self, series, **changes):
        response = self.staff_client.patch(f'/api/booking-series/{series.pk}/', changes, format='json')
        self.assertEqual(response.status_code, 200, response.data)
        series.refresh_from_db()
        return response.data

    def days(self, series):
        return [
            (timezone.localtime(b.start_at).date() - self.today).days
            for b in series.appointments.order_by('start_at')
        ]

    def later(self, weeks):
        """Everything as it will be in ``weeks`` weeks: only "today" moves."""
        return mock.patch('api.series.timezone.localdate', return_value=self.today + timedelta(weeks=weeks)), \
            mock.patch('api.models.timezone.localdate', return_value=self.today + timedelta(weeks=weeks))

    def test_the_length_and_services_chosen_are_used(self):
        tidy = Service.objects.create(code='tidy-r', name='Tidy Up', default_price=Decimal('15'), default_minutes=30)
        series = self.create(duration_minutes=45, services=[tidy.pk], notes='Check left ear')
        for booking in series.appointments.all():
            self.assertEqual(booking.duration_minutes, 45)
            self.assertEqual(list(booking.services.all()), [tidy])
            self.assertEqual(booking.price_quoted, Decimal('15'))
            self.assertEqual(booking.notes, 'Check left ear')

    def test_it_carries_on_past_the_first_half_year(self):
        series = self.create()
        self.assertEqual(self.days(series), [7, 49, 91, 133, 175])
        deleted, moved = series.appointments.order_by('start_at')[1:3]
        deleted.delete()
        moved.start_at += timedelta(days=2)
        moved.end_at += timedelta(days=2)
        moved.save()
        with self.assertNumQueries(1):
            top_up()
        one, two = self.later(12)
        with one, two:
            self.staff_client.get('/api/appointments/')
        self.assertEqual(
            self.days(series), [7, 93, 133, 175, 217, 259],
            'extended, and neither the deleted nor the moved one put back',
        )

    def test_a_retired_dog_and_a_finished_series_are_not_extended(self):
        for change in ('retired', 'ended'):
            series = self.create(**({'end_date': (self.today + timedelta(days=60)).isoformat()} if change == 'ended' else {}))
            before = self.days(series)
            Dog.objects.filter(pk=self.alice_dog.pk).update(is_active=change != 'retired')
            one, two = self.later(12)
            with one, two:
                top_up()
            self.assertEqual(self.days(series), before, change)
            Dog.objects.filter(pk=self.alice_dog.pk).update(is_active=True)

    def test_a_new_interval_replaces_the_old_bookings(self):
        series = self.create()
        result = self.edit(series, interval_weeks=8)
        self.assertEqual(self.days(series), [7, 63, 119, 175])
        self.assertEqual((result['removed'], result['made']), (5, 4))

    def test_what_somebody_has_touched_stays(self):
        series = self.create()
        bookings = list(series.appointments.order_by('start_at'))
        bookings[1].status = AppointmentStatus.CONFIRMED
        bookings[1].save()
        bookings[2].status = AppointmentStatus.CANCELLED
        bookings[2].save()
        Appointment.objects.filter(pk=bookings[3].pk).update(notes='Owner on holiday, ring first')
        self.edit(series, preferred_time='14:00')
        kept = {b.pk for b in series.appointments.all()} & {b.pk for b in bookings}
        self.assertEqual(kept, {b.pk for b in bookings[1:4]})
        self.assertEqual(self.days(series), [7, 49, 91, 133, 175], 'no second one beside any of them')

    def test_new_notes_reach_the_bookings_made_with_the_old_ones(self):
        series = self.create(notes='Check left ear')
        self.edit(series, notes='Check right ear')
        self.assertEqual({b.notes for b in series.appointments.all()}, {'Check right ear'})
        self.assertEqual(series.appointments.count(), 5)

    def test_stopping_clears_what_was_still_to_come(self):
        series = self.create()
        past = Appointment.objects.create(
            dog=self.alice_dog, series=series, start_at=timezone.now() - timedelta(days=30),
        )
        result = self.edit(series, active=False)
        self.assertEqual(list(series.appointments.all()), [past])
        self.assertEqual(result['removed'], 5)
        self.assertIsNone(result['next_date'])
        one, two = self.later(12)
        with one, two:
            top_up()
        self.assertEqual(series.appointments.count(), 1)

    def test_an_end_date_can_be_brought_in_and_taken_off(self):
        series = self.create()
        self.edit(series, end_date=(self.today + timedelta(days=60)).isoformat())
        self.assertEqual(self.days(series), [7, 49])
        self.edit(series, end_date=None)
        self.assertEqual(self.days(series), [7, 49, 91, 133, 175])

    def test_series_made_before_this_are_not_refilled_from_scratch(self):
        series = self.create()
        series.appointments.order_by('start_at').first().delete()
        BookingSeries.objects.update(filled_until=None)
        migration = import_module('api.migrations.0030_repeat_bookings')
        migration.note_how_far_each_was_filled(apps, None)
        top_up()
        self.assertEqual(self.days(series), [49, 91, 133, 175])

    def test_clients_cannot_reach_it(self):
        self.assertEqual(self.alice_client.get('/api/booking-series/').status_code, 403)
