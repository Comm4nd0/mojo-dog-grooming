"""Keeping a repeating booking's diary entries in step with it.

A :class:`~api.models.BookingSeries` is a rule; the bookings it makes are
ordinary appointments that Jess then moves, notes and cancels one at a time. So
the rule can only ever take back what it made and nobody has touched since —
see :func:`untouched`. Everything else is hers and stays.
"""

import logging
from datetime import timedelta

from django.conf import settings
from django.db import transaction
from django.db.models import F, Q
from django.utils import timezone

from .models import Appointment, AppointmentStatus, BookingSeries, BookingType, ServiceType

logger = logging.getLogger(__name__)

#: Top a series up once it has less than the full run ahead of it by this much,
#: so it happens about monthly rather than on every look at the diary.
TOP_UP_WEEKS = 4


def horizon_for(series):
    horizon = timezone.localdate() + timedelta(weeks=settings.BOOKING_SERIES_HORIZON_WEEKS)
    return min(horizon, series.end_date) if series.end_date else horizon


def untouched(series, made_with_notes=None):
    """Bookings still to come that are exactly as the series made them.

    Anything edited since, confirmed, cancelled, joined to a household visit,
    asked about by the client, worked or billed is somebody's decision about
    that one day, and changing the rule does not unmake it.
    """
    return Appointment.objects.filter(
        Q(notes='') | Q(notes=series.notes if made_with_notes is None else made_with_notes),
        series=series, start_at__gt=timezone.now(), status=AppointmentStatus.BOOKED,
        group__isnull=True, change_requests__isnull=True, groom_sessions__isnull=True,
        invoice_lines__isnull=True, generated_invoices__isnull=True,
        # Making one saves it twice, a moment apart.
        updated_at__lt=F('created_at') + timedelta(minutes=1),
    )


def remove_untouched(series, after=None, made_with_notes=None):
    doomed = untouched(series, made_with_notes)
    if after is not None:
        doomed = doomed.filter(start_at__date__gt=after)
    # Two steps: the filter above joins, and a joined delete is not one query.
    ids = list(doomed.values_list('pk', flat=True))
    Appointment.objects.filter(pk__in=ids).delete()
    return len(ids)


@transaction.atomic
def fill(series):
    """Put the bookings this series implies in the diary, up to the horizon.

    Only dates past ``filled_until``. A booking Jess deleted or moved to
    another day would otherwise be put back where it was every time this ran.
    Only from today, because back-filling would invent grooms that never
    happened.
    """
    if not series.active:
        return 0
    today = timezone.localdate()
    half = timedelta(days=series.interval_weeks * 7) / 2
    taken = [
        timezone.localtime(start).date()
        for start in series.appointments.filter(start_at__date__gte=today)
        .values_list('start_at', flat=True)
    ]
    services = list(series.services.all()) or list(series.dog.default_services.all())
    nails = bool(services) and all(s.category == ServiceType.NAILS_FLEAS_TICKS for s in services)
    made = 0
    for date in series.occurrence_dates():
        if date < today or (series.filled_until and date <= series.filled_until):
            continue
        # This time round already has one, on this day or moved near it.
        if any(abs(day - date) < half for day in taken):
            continue
        start = timezone.make_aware(
            timezone.datetime.combine(date, series.preferred_time), timezone.get_current_timezone(),
        )
        appointment = Appointment(
            dog=series.dog, start_at=start, booking_type=BookingType.SCHEDULED,
            service_type=ServiceType.NAILS_FLEAS_TICKS if nails else ServiceType.GROOM,
            series=series, created_by=series.created_by, notes=series.notes,
        )
        if series.duration_minutes:
            appointment.end_at = start + timedelta(minutes=series.duration_minutes)
        appointment.save()
        # Through the resolver, not `effective_groom_minutes`: a standing nail
        # trim would otherwise block out three hours a fortnight, forever.
        if services:
            appointment.services.set(services)
            appointment.apply_service_defaults(
                force_end=not series.duration_minutes, force_price=True,
            )
        made += 1
    series.filled_until = horizon_for(series)
    BookingSeries.objects.filter(pk=series.pk).update(filled_until=series.filled_until)
    return made


#: Changing any of these means the bookings already made are the wrong ones.
SHAPE = ('interval_weeks', 'start_date', 'preferred_time', 'duration_minutes', 'notes')


def shape_of(series):
    return (
        *(getattr(series, field) for field in SHAPE),
        frozenset(series.services.values_list('pk', flat=True)),
    )


@transaction.atomic
def resync(series, was_shape, was_active):
    """Bring the diary into line after a series is edited."""
    removed = made = 0
    if not series.active:
        if was_active:
            removed = remove_untouched(series)
    elif shape_of(series) != was_shape or not was_active:
        removed = remove_untouched(series, made_with_notes=was_shape[SHAPE.index('notes')])
        series.filled_until = None
        made = fill(series)
    else:
        if series.end_date:
            removed = remove_untouched(series, after=series.end_date)
            if series.filled_until and series.filled_until > series.end_date:
                series.filled_until = series.end_date
        made = fill(series)
    series.removed, series.made = removed, made
    return series


def next_booking_date(series):
    """The next day this series has a booking on, if it has one."""
    start = series.appointments.filter(
        start_at__gt=timezone.now(), status__in=Appointment.ACTIVE_STATUSES,
    ).order_by('start_at').values_list('start_at', flat=True).first()
    return timezone.localtime(start).date() if start else None


def top_up():
    """Extend every series that is running short of diary.

    They were filled twenty-six weeks ahead when they were made and never
    again, so a standing booking simply stopped half a year later without a
    word. There is no scheduler on this box, so this runs when Jess opens the
    diary. It costs one query when there is nothing to do.
    """
    short = timezone.localdate() + timedelta(
        weeks=settings.BOOKING_SERIES_HORIZON_WEEKS - TOP_UP_WEEKS,
    )
    due = BookingSeries.objects.filter(
        Q(filled_until__isnull=True) | Q(filled_until__lt=short), active=True, dog__is_active=True,
    ).exclude(end_date__isnull=False, filled_until__gte=F('end_date'))
    for pk in list(due.values_list('pk', flat=True)):
        try:
            with transaction.atomic():
                # Two phones opening the diary at once must not both fill it.
                series = due.select_for_update(of=('self',), skip_locked=True).filter(pk=pk).first()
                if series is not None:
                    fill(series)
        except Exception:  # noqa: BLE001 - the diary must open whatever happens here
            logger.exception('Could not extend repeating booking %s', pk)
