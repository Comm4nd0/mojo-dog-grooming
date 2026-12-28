"""Prepare one reviewable invoice after a groom card is finished."""
from decimal import Decimal

from django.db import transaction
from django.db.models import Q
from django.utils import timezone

from .models import (
    AppSettings, Appointment, BookingGroup, GroomSession, Invoice, InvoiceLine, ServiceType,
)


def invoice_for_appointment(appointment):
    """Include manually raised invoices, even those predating the source link."""
    return Invoice.objects.filter(
        Q(source_appointment=appointment) | Q(lines__appointment=appointment),
    ).exclude(status=Invoice.Status.VOID).distinct().order_by('id').first()


def what_was_done(session, appointment):
    """What to call it on the bill.

    Every line used to say "Full groom", a twenty-five minute Tidy Up included,
    and the owner is the one reading it.
    """
    names = [service.name for service in appointment.services.all()] if appointment else []
    if names:
        return ', '.join(names)
    if session.visit_type == ServiceType.GROOM:
        return 'Full groom'
    done = [
        label for ticked, label in (
            (session.nails_done, 'Nails'),
            (session.fleas_treated, 'Flea treatment'),
            (session.ticks_removed, 'Tick removal'),
        ) if ticked
    ]
    return ', '.join(done) or ServiceType(session.visit_type).label


def draft_for_the_same_visit(appointment, client):
    """The draft already started for another dog in this household visit.

    Dogs booked in together are one trip and one payment, and used to be one
    invoice each. Only a draft this code made and nobody has sent, only for the
    same owner, and only a visit Jess linked herself: two bookings on one day
    is not enough to go on. One still waiting for a price stays on its own,
    because "price needed" describes the whole invoice.
    """
    if appointment is None or appointment.group_id is None:
        return None
    # Two cards from one visit, saved together, must not each start their own.
    BookingGroup.objects.select_for_update().get(pk=appointment.group_id)
    draft = Invoice.objects.filter(
        lines__appointment__group_id=appointment.group_id, client=client,
        auto_generated=True, status=Invoice.Status.DRAFT,
    ).order_by('id').first()
    return Invoice.objects.select_for_update().get(pk=draft.pk) if draft else None


@transaction.atomic
def prepare_groom_invoice(session, *, complete_card=False):
    # Lock only the session: nullable joins cannot be locked on PostgreSQL.
    current = GroomSession.objects.select_for_update().get(pk=session.pk)
    if complete_card and current.invoice_state == GroomSession.InvoiceState.AWAITING_CARD:
        current.invoice_state = GroomSession.InvoiceState.READY
        GroomSession.objects.filter(pk=current.pk).update(invoice_state=current.invoice_state)
    if (current.invoice_state == GroomSession.InvoiceState.READY
            and current.dog_id is not None and current.finished_at is not None
            # A nail trim runs no timer, so having no time on it says nothing.
            and (current.visit_type == ServiceType.NAILS_FLEAS_TICKS
                 or current.total_seconds > 0 or (current.recorded_minutes or 0) > 0)):
        dog = current.dog
        appointment = None
        invoice = None
        if current.appointment_id:
            # Also serializes two cards for the same booking and manual
            # from_appointment creation. A retry must not create another bill.
            appointment = Appointment.objects.select_for_update().get(pk=current.appointment_id)
            invoice = invoice_for_appointment(appointment)
        if invoice is None:
            if appointment is not None:
                # The quote is a historical agreement, possibly adjusted by
                # Jess. Today's service or breed price must not replace it.
                price = appointment.price_quoted
            elif current.visit_type == ServiceType.NAILS_FLEAS_TICKS:
                # Hers from Settings, and blank until she sets one.
                price = AppSettings.get().nail_visit_price
            elif dog.is_priced_per_hour:
                # No booking to have quoted it, so an hourly dog is billed on
                # how long the groom took — the card's whole-groom figure,
                # the one Jess named "how long the groom took".
                price = dog.price_for_minutes(current.bookable_minutes)
            elif dog.price is not None or dog.breed_id:
                price = dog.effective_price
            else:
                price = None
            date = timezone.localtime(current.started_at).date()
            description = f'{what_was_done(current, appointment)} — {dog.name}, {date:%d %b %Y}'
            if (appointment is None and dog.is_priced_per_hour
                    and current.visit_type == ServiceType.GROOM):
                description += (
                    f' ({current.bookable_minutes} min at £{dog.price}/hour)'
                )
            if price is not None:
                invoice = draft_for_the_same_visit(appointment, dog.client)
            if invoice is None:
                invoice = Invoice.objects.create(
                    client=dog.client, source_appointment=appointment, auto_generated=True,
                    created_by=current.created_by, issue_date=timezone.localdate(),
                    notes=f'Price needed: {description}.' if price is None else '',
                )
            if price is not None:
                InvoiceLine.objects.create(
                    invoice=invoice, appointment=appointment, description=description[:200],
                    quantity=Decimal('1.00'), unit_price=price,
                )
        current.invoice = invoice
        current.invoice_state = GroomSession.InvoiceState.DONE
        # DONE survives deleting a draft, so an intentional deletion is not
        # undone by the next card edit or an offline replay.
        GroomSession.objects.filter(pk=current.pk).update(
            invoice=invoice, invoice_state=current.invoice_state,
        )
    session.invoice_id = current.invoice_id
    session.invoice_state = current.invoice_state
    session._state.fields_cache.pop('invoice', None)
    return session
