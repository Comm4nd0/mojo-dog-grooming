"""API serializers.

The security-critical piece here is :class:`StaffOnlyFieldsMixin`. Several
fields on Client and Dog are Jess's private working notes — temperament,
whether an owner is chatty — and must never be serialised for a client. The
mixin removes them from the field set entirely rather than merely marking them
read-only, so they cannot leak through a response *or* be set by a crafted
request.

Field gating is only half the protection: the viewsets also scope querysets so
a client can never address another client's row at all. See ``api/views.py``.
"""

import re
from decimal import Decimal

from django.conf import settings
from django.contrib.auth.models import User
from django.contrib.auth.password_validation import validate_password
from django.core.exceptions import ValidationError as DjangoValidationError
from django.db import transaction
from django.utils import timezone
from djoser.serializers import UserCreateSerializer as DjoserUserCreateSerializer
from rest_framework import serializers

from .intake import existing_dog
from .models import (
    BlockedTime,
    BookingGroup,
    BookingType,
    AppSettings,
    Appointment,
    AppointmentChangeRequest,
    AppointmentStatus,
    BookingSeries,
    Breed,
    Client,
    ClientChangeRequest,
    ClientClaimRequest,
    CLIENT_SELF_SERVICE_FIELDS,
    ClosureDay,
    Consent,
    ConsentKind,
    Dog,
    DogChangeRequest,
    DogDocument,
    DogPhoto,
    Equipment,
    GroomSession,
    IntakeInvite,
    IntakeSubmission,
    Invoice,
    InvoiceLine,
    MedicalNote,
    OpeningHours,
    PasswordResetRequest,
    PasswordResetToken,
    Payment,
    PhaseTiming,
    ProblemArea,
    REQUIRED_CONSENTS,
    ReviewStatus,
    Service,
    ServiceType,
    TemperamentGrade,
    temperament_label,
    TodoItem,
    UserProfile,
)
from .invoicing import invoice_for_appointment
from .series import next_booking_date


class StaffOnlyFieldsMixin:
    """Drop ``staff_only_fields`` from the serializer for non-staff users.

    Removing the field (rather than setting ``read_only``) means the value is
    absent from output *and* silently ignored on input, so a client cannot
    read or write it by any route.

    The gating happens in ``get_fields`` rather than ``__init__`` because a
    serializer declared as a nested field — ``ClientSerializer(source='client')``
    inside ``DogSerializer`` — is constructed at class-definition time, long
    before it has a request in its context. ``get_fields`` is evaluated lazily
    on first field access, by which point the nested serializer is bound to its
    parent and ``self.context`` resolves to the root's. Gating in ``__init__``
    silently did nothing for nested serializers and leaked every staff-only
    field on the owner block of a dog profile.
    """

    staff_only_fields = ()

    def get_fields(self):
        fields = super().get_fields()
        request = self.context.get('request')
        # No request at all means an internal caller (shell, management
        # command, tests constructing directly) — leave the fields in place.
        if request is None:
            return fields
        user = getattr(request, 'user', None)
        if user is not None and user.is_staff:
            return fields
        for field_name in self.staff_only_fields:
            fields.pop(field_name, None)
        return fields


# ── Auth / profile ─────────────────────────────────────────────────────

def email_nobody_else_uses(value, user):
    """Refuse an address another login already has.

    Registration always did, and changing your address did not — but signing in
    by email refuses an address two accounts share, so taking somebody else's
    locked them out of signing in with it.
    """
    email = (value or '').strip()
    unchanged = user is not None and email.lower() == (user.email or '').lower()
    if not email or unchanged:
        return email
    others = User.objects.filter(email__iexact=email)
    if user is not None:
        others = others.exclude(pk=user.pk)
    if others.exists():
        raise serializers.ValidationError('Another login already uses that email address.')
    return email


class DjoserUserSerializer(serializers.ModelSerializer):
    """What ``/api/auth/users/me/`` returns — drives role routing in the app."""

    is_staff = serializers.BooleanField(read_only=True)
    # The app hides the account-management surface unless this is true, so it
    # has to come down with the rest of the identity rather than from a
    # separate call the login screen would have to wait on.
    is_superuser = serializers.BooleanField(read_only=True)
    client_id = serializers.SerializerMethodField()
    has_client_record = serializers.SerializerMethodField()

    class Meta:
        model = User
        fields = [
            'id', 'username', 'email', 'first_name', 'last_name',
            'is_staff', 'is_superuser', 'client_id', 'has_client_record',
        ]
        read_only_fields = ['id', 'username', 'is_staff', 'is_superuser']

    def get_client_id(self, obj):
        client = getattr(obj, 'client', None)
        return client.id if client else None

    def get_has_client_record(self, obj):
        return getattr(obj, 'client', None) is not None


    def validate_email(self, value):
        return email_nobody_else_uses(value, self.instance)


USERNAME_PATTERN = re.compile(r'^[\w.@+-]+$')


class MojoUserCreateSerializer(DjoserUserCreateSerializer):
    """Registration — the one endpoint where a stranger writes to the User table.

    Three things beyond djoser's defaults, each from a way the old form went
    wrong in practice:

    * **Email is required and unique.** It was optional, so accounts arrived
      with no address at all — and an account with no email cannot be matched
      to a client record, cannot be sent a reset link, and gives Jess nothing
      to recognise the person by when they ask for help getting back in.
    * **Names and emails are compared case-insensitively.** Django's uniqueness
      is exact, so "Jess" and "jess" are two accounts. Nobody remembers which
      capitalisation they used, and :mod:`api.auth_backends` has to refuse to
      sign either of them in once both exist. Refusing the second registration
      is far kinder than the login failure it would otherwise cause.
    * **Passwords are checked against the account's own details.** Django's
      validators do this via ``UserAttributeSimilarityValidator``, but only
      when they can see the username and email, which is why they are passed
      an unsaved User below rather than run bare.
    """

    class Meta(DjoserUserCreateSerializer.Meta):
        model = User
        fields = ['id', 'username', 'email', 'password', 'first_name', 'last_name']
        extra_kwargs = {
            'email': {'required': True, 'allow_blank': False},
            'first_name': {'required': False},
            'last_name': {'required': False},
        }

    def validate_username(self, value):
        username = value.strip()
        if len(username) < 3:
            raise serializers.ValidationError('Pick a username of at least 3 characters.')
        if not USERNAME_PATTERN.match(username):
            raise serializers.ValidationError(
                'Usernames can use letters, numbers and . @ + - _ only.'
            )
        if User.objects.filter(username__iexact=username).exists():
            raise serializers.ValidationError('That username is taken. Try another.')
        return username

    def validate_email(self, value):
        email = value.strip()
        if User.objects.filter(email__iexact=email).exists():
            raise serializers.ValidationError(
                'There is already an account with that email address. '
                'Sign in with it, or ask Mojo and Co to send you a reset link.'
            )
        return email

    def validate(self, attrs):
        # Deliberately not calling super().validate(): djoser runs Django's
        # password validators against a User built from the username alone, so
        # a password containing the email address sails through. Building the
        # candidate here gives UserAttributeSimilarityValidator both.
        password = attrs.get('password') or ''
        candidate = User(
            username=attrs.get('username', ''),
            email=attrs.get('email', ''),
            first_name=attrs.get('first_name', ''),
            last_name=attrs.get('last_name', ''),
        )
        try:
            validate_password(password, candidate)
        except DjangoValidationError as error:
            raise serializers.ValidationError({'password': list(error.messages)})
        return attrs


class UserProfileSerializer(serializers.ModelSerializer):
    username = serializers.CharField(source='user.username', read_only=True)
    email = serializers.EmailField(source='user.email', required=False)
    first_name = serializers.CharField(source='user.first_name', required=False, allow_blank=True)
    last_name = serializers.CharField(source='user.last_name', required=False, allow_blank=True)
    is_staff = serializers.BooleanField(source='user.is_staff', read_only=True)
    is_superuser = serializers.BooleanField(source='user.is_superuser', read_only=True)

    class Meta:
        model = UserProfile
        fields = [
            'username', 'email', 'first_name', 'last_name', 'phone', 'profile_photo',
            'is_staff', 'is_superuser',
            'can_manage_clients', 'can_manage_bookings', 'can_manage_invoices',
            'can_manage_equipment', 'can_manage_settings',
        ]
        # Capability flags are set only by a superuser in the admin. If they
        # were writable here any authenticated user could PATCH their own
        # profile and grant themselves manager rights.
        read_only_fields = [
            'can_manage_clients', 'can_manage_bookings', 'can_manage_invoices',
            'can_manage_equipment', 'can_manage_settings',
        ]

    def validate_email(self, value):
        return email_nobody_else_uses(value, self.instance.user if self.instance else None)

    def update(self, instance, validated_data):
        user_data = validated_data.pop('user', {})
        for attr, value in user_data.items():
            setattr(instance.user, attr, value)
        if user_data:
            instance.user.save()
        return super().update(instance, validated_data)


# ── Accounts and passwords ─────────────────────────────────────────────

class AccountSerializer(serializers.ModelSerializer):
    """A login, as a superuser sees it when choosing who to send a link to.

    Read-only, and superuser-only at the view. ``client_name`` is what makes
    the list usable: Jess thinks in "Alice with the two cockapoos", not in
    usernames, and a list of bare logins is unmatchable against her clients.
    """

    client_name = serializers.SerializerMethodField()
    client_uid = serializers.SerializerMethodField()
    full_name = serializers.SerializerMethodField()

    class Meta:
        model = User
        fields = [
            'id', 'username', 'email', 'full_name', 'is_staff', 'is_superuser',
            'is_active', 'last_login', 'date_joined', 'client_name', 'client_uid',
        ]

    def get_full_name(self, obj):
        return obj.get_full_name()

    def get_client_name(self, obj):
        client = getattr(obj, 'client', None)
        return client.full_name if client else None

    def get_client_uid(self, obj):
        client = getattr(obj, 'client', None)
        return client.uid if client else None


class PasswordResetTokenSerializer(serializers.ModelSerializer):
    """A reset link's *record*, never the link itself.

    The token is the whole credential, so it is returned exactly once — in the
    response to the call that creates it — and this serializer, which backs the
    history list, deliberately has no field for it.
    """

    username = serializers.CharField(source='user.username', read_only=True)
    issued_by = serializers.CharField(source='created_by.username', read_only=True, default=None)
    is_usable = serializers.BooleanField(read_only=True)

    class Meta:
        model = PasswordResetToken
        fields = ['id', 'username', 'issued_by', 'sent_to', 'expires_at', 'used_at', 'is_usable', 'created_at']


class PasswordResetRequestSerializer(serializers.ModelSerializer):
    """A "I've forgotten my password" note, as staff see it."""

    username = serializers.CharField(source='user.username', read_only=True, default=None)
    email = serializers.CharField(source='user.email', read_only=True, default=None)
    client_name = serializers.SerializerMethodField()

    class Meta:
        model = PasswordResetRequest
        fields = [
            'id', 'identifier', 'note', 'username', 'email', 'client_name',
            'status', 'handled_at', 'created_at',
        ]
        read_only_fields = fields

    def get_client_name(self, obj):
        client = getattr(obj.user, 'client', None) if obj.user_id else None
        return client.full_name if client else None


class PublicPasswordResetRequestSerializer(serializers.Serializer):
    """What a signed-out person submits. Never echoed back to them.

    There is no ``user`` field and no confirmation of whether the identifier
    matched: the view answers identically either way, so this cannot be used to
    discover who has an account.
    """

    identifier = serializers.CharField(max_length=254)
    note = serializers.CharField(max_length=300, required=False, allow_blank=True, default='')

    def validate_identifier(self, value):
        identifier = value.strip()
        if not identifier:
            raise serializers.ValidationError('Enter the username or email you sign in with.')
        return identifier


class SetPasswordSerializer(serializers.Serializer):
    """A new password, arriving with a reset token instead of the old one.

    ``user`` comes from the token, not the request body — the password is
    validated against the account it is actually for, so someone cannot set
    their own username as their password by resetting from a link.
    """

    password = serializers.CharField(write_only=True)

    def validate_password(self, value):
        try:
            validate_password(value, self.context.get('user'))
        except DjangoValidationError as error:
            raise serializers.ValidationError(list(error.messages))
        return value


# ── Reference data ─────────────────────────────────────────────────────

class MedicalNoteSerializer(serializers.ModelSerializer):
    kind_display = serializers.CharField(source='get_kind_display', read_only=True)
    breed_names = serializers.SerializerMethodField()

    class Meta:
        model = MedicalNote
        fields = [
            'id', 'title', 'kind', 'kind_display',
            'what_it_means', 'grooming_care', 'first_aid', 'source',
            'breeds', 'breed_names', 'created_at', 'updated_at',
        ]
        read_only_fields = ['id', 'created_at', 'updated_at']

    def get_breed_names(self, obj):
        return [breed.name for breed in obj.breeds.all()]


class BreedSerializer(serializers.ModelSerializer):
    coat_type_display = serializers.CharField(source='get_coat_type_display', read_only=True)
    size_band_display = serializers.CharField(source='get_size_band_display', read_only=True)
    kennel_club_group_display = serializers.CharField(
        source='get_kennel_club_group_display', read_only=True,
    )
    activity_level_display = serializers.CharField(source='get_activity_level_display', read_only=True)
    #: False for hairless, corded and silky — the three coats Jess's price list
    #: does not cover. The app says so rather than showing a figure nobody set.
    is_priced_by_the_grid = serializers.BooleanField(read_only=True)
    medical_notes = MedicalNoteSerializer(many=True, read_only=True)

    class Meta:
        model = Breed
        fields = [
            'id', 'name',
            'coat_type', 'coat_type_display', 'size_band', 'size_band_display',
            'is_priced_by_the_grid',
            'avg_groom_minutes', 'avg_price', 'avg_schedule_weeks',
            'kennel_club_group', 'kennel_club_group_display',
            'activity_level', 'activity_level_display',
            'life_span_min_years', 'life_span_max_years',
            'height_min_cm', 'height_max_cm',
            'weight_min_kg', 'weight_max_kg',
            'original_purpose', 'typical_temperament',
            'chest_shape', 'head_type', 'ear_shape', 'tail_shape', 'coat_colours',
            'grooming_technique',
            'groom_style_body', 'groom_style_head', 'groom_style_feet',
            'groom_style_tail', 'groom_style_ears',
            'common_ailments', 'medical_notes', 'notes',
        ]

    def validate(self, attrs):
        """Refuse a range that runs backwards.

        Cheap, and the alternative is a breed sheet quietly claiming a dog
        stands 40cm to 25cm tall.
        """
        pairs = [
            ('life_span_min_years', 'life_span_max_years', 'life span'),
            ('height_min_cm', 'height_max_cm', 'height'),
            ('weight_min_kg', 'weight_max_kg', 'weight'),
        ]
        for low_field, high_field, label in pairs:
            low = attrs.get(low_field, getattr(self.instance, low_field, None))
            high = attrs.get(high_field, getattr(self.instance, high_field, None))
            if low is not None and high is not None and low > high:
                raise serializers.ValidationError(
                    {high_field: f'The {label} range starts higher than it ends.'}
                )
        return attrs


class ServiceSerializer(serializers.ModelSerializer):
    """One thing Jess does. Clients read this; only staff write it.

    Price and length stay **null** until she fills them in — her price list of
    28 July covers full grooms only, and there is no figure anywhere for the
    other twelve. A blank on screen is a prompt; an invented number is a wrong
    invoice.
    """

    class Meta:
        model = Service
        fields = [
            'id', 'code', 'name', 'category', 'default_minutes', 'default_price',
            'takes_dog_defaults', 'is_active', 'sort_order',
        ]
        # The code is the seed's natural key — renaming a service must not
        # make the next boot re-create the old row, which is the bug Breed has.
        read_only_fields = ['code']


class TemperamentGradeSerializer(serializers.ModelSerializer):
    # Deprecated alias for `label`, kept because the TestFlight build in Jess's
    # hands reads `temperament_display` on this endpoint and a backend deploy
    # reaches her long before an App Store one does. Remove once the build
    # that uses `label` has shipped.
    temperament_display = serializers.CharField(source='label', read_only=True)

    class Meta:
        model = TemperamentGrade
        fields = [
            'id', 'temperament', 'label', 'temperament_display',
            'max_per_day', 'sort_order',
        ]
        # The code identifies the row and every dog in the database points at
        # it. Jess edits the label and the cap; she does not get to repoint a
        # grade at a different code from the settings screen.
        read_only_fields = ['temperament']

    def validate_label(self, value):
        label = value.strip()
        if not label:
            raise serializers.ValidationError('Give the grade a name.')
        return label


class OpeningHoursSerializer(serializers.ModelSerializer):
    weekday_display = serializers.CharField(source='get_weekday_display', read_only=True)

    class Meta:
        model = OpeningHours
        fields = ['id', 'weekday', 'weekday_display', 'open_time', 'close_time', 'is_closed']


class ClosureDaySerializer(serializers.ModelSerializer):
    class Meta:
        model = ClosureDay
        fields = ['id', 'date', 'reason']


class BlockedTimeSerializer(StaffOnlyFieldsMixin, serializers.ModelSerializer):
    """A span Jess has blocked out.

    A client sees *that* the time is taken — they need to, or the request
    sheet keeps offering it — and nothing about why. ``notes`` is gated the
    same way as every other private field in this file; the queryset is not
    scoped because the span is the same for everyone.
    """

    staff_only_fields = ('notes', 'category', 'created_by')

    class Meta:
        model = BlockedTime
        fields = ['id', 'start_at', 'end_at', 'notes', 'category', 'created_by', 'created_at', 'updated_at']
        read_only_fields = ['id', 'created_by', 'created_at', 'updated_at']

    def validate(self, data):
        start = data.get('start_at', getattr(self.instance, 'start_at', None))
        end = data.get('end_at', getattr(self.instance, 'end_at', None))
        if start and end and end <= start:
            raise serializers.ValidationError({'end_at': 'The end time must be after the start time.'})
        return data


class AppSettingsSerializer(serializers.ModelSerializer):
    class Meta:
        model = AppSettings
        fields = [
            'business_name', 'contact_phone', 'contact_email',
            'invoicing_visible_to_clients', 'booking_slot_buffer_minutes',
            'nail_visit_minutes', 'nail_visit_price', 'groom_time_buffer_minutes',
            'flea_aftercare', 'tick_aftercare',
            'updated_at',
        ]
        read_only_fields = ['updated_at']


# ── Clients ────────────────────────────────────────────────────────────

class ConsentSerializer(serializers.ModelSerializer):
    kind_display = serializers.CharField(source='get_kind_display', read_only=True)

    class Meta:
        model = Consent
        fields = ['id', 'kind', 'kind_display', 'agreed', 'signed_name', 'signed_at', 'wording']
        read_only_fields = ['id']


class ConsentWriteSerializer(serializers.ModelSerializer):
    """Recording a disclaimer against a client Jess set up by hand.

    Until this existed, ``Consent`` rows could be created exactly one way —
    inside intake approval — so a walk-in had no consent record at all and no
    way to get one. Six disclaimers modelled with a wording snapshot and an
    append-only trail, reachable only through the electronic form.

    Two things are deliberately not the caller's to set:

    * **``wording`` is stamped server-side** from the enum. The whole point of
      storing it is that a later rewording cannot rewrite what somebody
      actually agreed to; a caller-supplied string would make the audit trail
      worth nothing, because it could say anything.
    * **There is no update and no delete.** Withdrawing agreement is a *new
      row*, which is what the model and the admin inline already assume.
    """

    kind_display = serializers.CharField(source='get_kind_display', read_only=True)
    client_name = serializers.CharField(source='client.full_name', read_only=True)

    class Meta:
        model = Consent
        fields = [
            'id', 'client', 'client_name', 'kind', 'kind_display',
            'agreed', 'signed_name', 'signed_at', 'wording',
        ]
        read_only_fields = ['id', 'wording']

    def validate_signed_at(self, value):
        # Backdating is the normal case here — Jess is typing up a card signed
        # across the counter, possibly days ago. Forward-dating is not: a
        # consent that starts applying next week is not a thing.
        if value and value > timezone.now():
            raise serializers.ValidationError('A disclaimer cannot be signed in the future.')
        return value

    def validate_signed_name(self, value):
        name = (value or '').strip()
        if not name:
            raise serializers.ValidationError('Who signed it?')
        return name

    def create(self, validated_data):
        validated_data['wording'] = ConsentKind(validated_data['kind']).label
        return super().create(validated_data)


class ClientSerializer(StaffOnlyFieldsMixin, serializers.ModelSerializer):
    # `uid` is Jess's filing reference off the paper cards, not a secret —
    # it is printed on the client's own booking card. Hiding it is a
    # presentation choice, not the same rule as the notes beside it, and
    # conflating the two would weaken the rule that actually matters.
    #
    # It reaches a client by four separate routes, so gating it here alone
    # would be cosmetic. See DogListSerializer and InvoiceSerializer.
    staff_only_fields = (
        'uid', 'chatty', 'leaflet_received', 'particular_about_standard', 'notes',
    )

    full_name = serializers.CharField(read_only=True)
    dog_count = serializers.SerializerMethodField()
    has_login = serializers.SerializerMethodField()
    # Null means nobody has asked yet, which is not the same as "no".
    photo_consent = serializers.BooleanField(read_only=True, allow_null=True)
    consents = ConsentSerializer(many=True, read_only=True)

    class Meta:
        model = Client
        fields = [
            'id', 'uid', 'first_name', 'last_name', 'full_name', 'email', 'phone',
            'address', 'postcode', 'emergency_contact_name', 'emergency_contact_phone',
            'chatty', 'leaflet_received', 'particular_about_standard', 'notes',
            'photo_consent', 'consents', 'dog_count', 'has_login', 'created_at', 'updated_at',
        ]
        read_only_fields = ['id', 'created_at', 'updated_at']

    def get_dog_count(self, obj):
        if 'dogs' in getattr(obj, '_prefetched_objects_cache', {}):
            return sum(dog.is_active for dog in obj.dogs.all())
        return obj.dogs.filter(is_active=True).count()

    def get_has_login(self, obj):
        return obj.user_id is not None


class ClientClaimRequestSerializer(StaffOnlyFieldsMixin, serializers.ModelSerializer):
    # The suggested match is a *staff* hint and must not come back to the
    # claimant. Registration is open, so echoing it would turn this endpoint
    # into a lookup: submit any email or surname+postcode, read back whether
    # that person is one of Jess's clients and what they are called.
    #
    # This is the same rule PasswordResetRequestViewSet already follows by
    # answering identically whether or not the identifier matched. The claimant
    # still sees `status`, which is what the app polls to know it was approved.
    staff_only_fields = ('matched_client', 'matched_client_name')

    username = serializers.CharField(source='user.username', read_only=True)
    matched_client_name = serializers.CharField(source='matched_client.full_name', read_only=True, default=None)

    class Meta:
        model = ClientClaimRequest
        fields = [
            'id', 'user', 'username', 'claimed_name', 'claimed_email', 'claimed_postcode',
            'matched_client', 'matched_client_name', 'status', 'review_notes',
            'reviewed_at', 'created_at',
        ]
        # A claimant supplies only their own details; everything about the
        # outcome is decided server-side or by staff review.
        read_only_fields = ['id', 'user', 'matched_client', 'status', 'reviewed_at', 'created_at']


class ClientChangeRequestSerializer(serializers.ModelSerializer):
    client_name = serializers.CharField(source='client.full_name', read_only=True)
    requested_by_username = serializers.CharField(
        source='requested_by.username', read_only=True,
    )

    class Meta:
        model = ClientChangeRequest
        fields = [
            'id', 'client', 'client_name', 'requested_by', 'requested_by_username',
            'changes', 'status', 'review_notes', 'reviewed_at', 'created_at',
        ]
        # `client` and `requested_by` come from the session, never the body:
        # accepting them would let any signed-in user lodge a request against
        # any client. `status` is decided by staff review.
        read_only_fields = [
            'id', 'client', 'requested_by', 'status', 'reviewed_at', 'created_at',
        ]

    def validate_changes(self, value):
        """Fence the blob before it is ever stored.

        Approval applies these with ``setattr``, so an unfenced key is an
        arbitrary write onto the client record — including Jess's staff-only
        notes, the UID her paper filing runs on, and the FK to the login. The
        model re-checks on the way out too; this is the layer that stops a bad
        request even existing.
        """
        if not isinstance(value, dict) or not value:
            raise serializers.ValidationError('Say what you would like changed.')

        unknown = sorted(set(value) - set(CLIENT_SELF_SERVICE_FIELDS))
        if unknown:
            raise serializers.ValidationError(
                f'These are not yours to change: {", ".join(unknown)}.'
            )

        cleaned = {}
        for field, raw in value.items():
            text = '' if raw is None else str(raw).strip()
            if field in ('first_name', 'last_name') and not text:
                raise serializers.ValidationError('A name cannot be blank.')
            # Approval writes these straight onto the record, so anything too
            # long for its column has to be refused here, while the person who
            # typed it is still looking at it.
            longest = Client._meta.get_field(field).max_length
            if longest and len(text) > longest:
                raise serializers.ValidationError(
                    f'That {field.replace("_", " ")} is too long — keep it under {longest} characters.'
                )
            cleaned[field] = text
        return cleaned


class AppointmentChangeRequestSerializer(serializers.ModelSerializer):
    dog_name = serializers.CharField(source='appointment.dog.name', read_only=True)
    client_name = serializers.CharField(source='appointment.dog.client.full_name', read_only=True)
    client_phone = serializers.CharField(source='appointment.dog.client.phone', read_only=True)
    appointment_start_at = serializers.DateTimeField(source='appointment.start_at', read_only=True)
    appointment_status = serializers.CharField(source='appointment.status', read_only=True)
    requested_by_username = serializers.CharField(source='requested_by.username', read_only=True)

    class Meta:
        model = AppointmentChangeRequest
        fields = [
            'id', 'appointment', 'appointment_start_at', 'appointment_status',
            'dog_name', 'client_name', 'client_phone',
            'requested_by', 'requested_by_username',
            'kind', 'preferred_start_at', 'note',
            'status', 'review_notes', 'reviewed_at', 'created_at',
        ]
        # `requested_by` comes from the session and `status` from staff review.
        # `appointment` IS accepted from the body — a client has to say which
        # booking they mean — but the viewset checks it belongs to them before
        # saving. Ownership is not something a serializer can settle.
        read_only_fields = [
            'id', 'requested_by', 'status', 'reviewed_at', 'created_at',
        ]

    def validate(self, attrs):
        kind = attrs.get('kind')
        preferred = attrs.get('preferred_start_at')

        if kind == AppointmentChangeRequest.Kind.RESCHEDULE and preferred is None:
            raise serializers.ValidationError(
                {'preferred_start_at': 'Say roughly when you would like to come instead.'}
            )
        if preferred is not None and preferred <= timezone.now():
            # Not a warning, unlike the booking rules in scheduling.py: those
            # warn because Jess is the one deciding and she books outside her
            # own hours all the time. This is a client naming a date, and a
            # request to move to last Tuesday is a mistake, not a preference.
            raise serializers.ValidationError(
                {'preferred_start_at': 'Pick a time in the future.'}
            )

        appointment = attrs.get('appointment')
        if appointment is not None:
            if appointment.status in (AppointmentStatus.CANCELLED, AppointmentStatus.COMPLETED):
                raise serializers.ValidationError(
                    {'appointment': 'That booking is already finished or cancelled.'}
                )
            if appointment.start_at <= timezone.now():
                raise serializers.ValidationError(
                    {'appointment': 'That booking has already started. Please ring us instead.'}
                )
        return attrs


class DogChangeRequestSerializer(serializers.ModelSerializer):
    dog_name = serializers.CharField(source='dog.name', read_only=True)
    client_name = serializers.CharField(source='dog.client.full_name', read_only=True)
    client_phone = serializers.CharField(source='dog.client.phone', read_only=True)
    requested_by_username = serializers.CharField(source='requested_by.username', read_only=True)

    class Meta:
        model = DogChangeRequest
        fields = [
            'id', 'dog', 'dog_name', 'client_name', 'client_phone',
            'requested_by', 'requested_by_username',
            'message', 'status', 'review_notes', 'reviewed_at', 'created_at',
        ]
        # `requested_by` comes from the session and `status` from staff review.
        # `dog` IS accepted from the body — an owner has to say which dog they
        # mean — and the viewset checks it is theirs before saving, same as
        # `appointment` above. Ownership is not something a serializer can
        # settle.
        read_only_fields = ['id', 'requested_by', 'status', 'reviewed_at', 'created_at']

    def validate_message(self, value):
        text = (value or '').strip()
        if not text:
            raise serializers.ValidationError('Say what you would like changed.')
        return text


# ── Dogs ───────────────────────────────────────────────────────────────

class ProblemAreaSerializer(serializers.ModelSerializer):
    class Meta:
        model = ProblemArea
        fields = ['id', 'dog', 'grid_cells', 'reason', 'source', 'created_at', 'updated_at']
        read_only_fields = ['id', 'source', 'created_at', 'updated_at']

    def validate_grid_cells(self, value):
        return validate_grid_cells(value)


def validate_grid_cells(value):
    """Check cell references look like ``r{row}c{col}`` and sit on the grid."""
    if not isinstance(value, list):
        raise serializers.ValidationError('Expected a list of cell references.')
    cleaned = []
    for cell in value:
        if not isinstance(cell, str):
            raise serializers.ValidationError(f'Cell reference must be a string, got {type(cell).__name__}.')
        try:
            row_part, col_part = cell.lower().split('c')
            row = int(row_part.lstrip('r'))
            col = int(col_part)
        except (ValueError, AttributeError):
            raise serializers.ValidationError(f'Malformed cell reference "{cell}"; expected r{{row}}c{{col}}.')
        if not (0 <= row < ProblemArea.GRID_ROWS and 0 <= col < ProblemArea.GRID_COLUMNS):
            raise serializers.ValidationError(
                f'Cell "{cell}" is outside the {ProblemArea.GRID_COLUMNS}x{ProblemArea.GRID_ROWS} grid.'
            )
        cleaned.append(f'r{row}c{col}')
    return cleaned


class DogPhotoSerializer(serializers.ModelSerializer):
    class Meta:
        model = DogPhoto
        fields = ['id', 'dog', 'image', 'taken_at', 'caption', 'appointment', 'created_at']
        read_only_fields = ['id', 'created_at']


#: Extensions a scanned document may have. HEIC is real — Jess will
#: photograph the paper form on an iPhone.
ALLOWED_DOCUMENT_EXTENSIONS = ('pdf', 'jpg', 'jpeg', 'png', 'heic')

#: First bytes of a HEIC/HEIF file, at offset 4.
_HEIF_BRANDS = (b'ftypheic', b'ftypheix', b'ftyphevc', b'ftypmif1', b'ftypmsf1')


class AbsentMeansDefaultBooleanField(serializers.BooleanField):
    """A boolean whose *absence* means "use the default", even in form data.

    DRF's ``BooleanField.get_value`` deliberately returns ``False`` rather than
    ``empty`` for a missing key in an HTML form, because an unticked checkbox
    sends nothing. That is right for a browser form and wrong here: this
    endpoint is only multipart because it carries a file, and the app omits
    fields it isn't setting.

    Left alone, ``visible_to_client`` arrived as ``False`` on every upload —
    so every document Jess filed would have been invisible to the client,
    silently, which is the exact opposite of what the feature is for.
    """

    def get_value(self, dictionary):
        if self.field_name not in dictionary:
            return serializers.empty
        return super().get_value(dictionary)


class DogDocumentSerializer(serializers.ModelSerializer):
    download_url = serializers.SerializerMethodField()
    kind_display = serializers.CharField(source='get_kind_display', read_only=True)
    visible_to_client = AbsentMeansDefaultBooleanField(required=False, default=True)

    class Meta:
        model = DogDocument
        fields = [
            'id', 'dog', 'file', 'title', 'kind', 'kind_display', 'visible_to_client',
            'original_filename', 'content_type', 'size_bytes', 'download_url', 'created_at',
        ]
        read_only_fields = [
            'id', 'original_filename', 'content_type', 'size_bytes', 'created_at',
        ]
        # Write-only: a FileField serialises to a MEDIA_URL path, which would
        # 404 through Caddy (the file is not under MEDIA_ROOT) but still
        # disclose the storage layout. The gated download URL is the only way
        # out.
        extra_kwargs = {'file': {'write_only': True}}

    def get_download_url(self, obj):
        request = self.context.get('request')
        path = f'/api/dog-documents/{obj.pk}/download/'
        return request.build_absolute_uri(path) if request else path

    def validate_file(self, upload):
        """Check the bytes, not what the client claims they are.

        A browser's `Content-Type` is whatever the uploader's OS guessed, and
        an attacker sets it to anything. The magic bytes are the only thing
        that says what a file actually is.
        """
        if upload.size > settings.MAX_DOCUMENT_BYTES:
            megabytes = settings.MAX_DOCUMENT_BYTES // (1024 * 1024)
            raise serializers.ValidationError(
                f'That file is too big — {megabytes} MB is the limit.'
            )

        extension = (upload.name or '').rsplit('.', 1)[-1].lower()
        if extension not in ALLOWED_DOCUMENT_EXTENSIONS:
            raise serializers.ValidationError(
                'Attach a PDF or a photo (PDF, JPG, PNG or HEIC).'
            )

        head = upload.read(32)
        upload.seek(0)

        # SVG is refused by name *and* would fail the sniff below anyway. It is
        # called out because it is the dangerous one: it is scriptable, and a
        # browser rendering it inline from the download view would be stored
        # XSS on the API's own origin.
        if head.lstrip()[:5] in (b'<?xml', b'<svg '):
            raise serializers.ValidationError('SVG files are not accepted.')

        if extension == 'pdf':
            if not head.startswith(b'%PDF-'):
                raise serializers.ValidationError(
                    "That does not look like a PDF inside, whatever it is called."
                )
        elif extension == 'heic':
            if head[4:12] not in _HEIF_BRANDS:
                raise serializers.ValidationError(
                    'That does not look like a HEIC photo inside.'
                )
        else:
            from PIL import Image, UnidentifiedImageError

            try:
                # verify() only checks the header, and leaves the file unusable
                # afterwards — hence the seek back.
                Image.open(upload).verify()
            except (UnidentifiedImageError, OSError, ValueError):
                raise serializers.ValidationError(
                    'That does not look like an image inside, whatever it is called.'
                )
            finally:
                upload.seek(0)

        return upload

    def create(self, validated_data):
        upload = validated_data['file']
        validated_data['original_filename'] = (upload.name or '')[:255]
        validated_data['content_type'] = (getattr(upload, 'content_type', '') or '')[:100]
        validated_data['size_bytes'] = upload.size
        return super().create(validated_data)


class DogListSerializer(StaffOnlyFieldsMixin, serializers.ModelSerializer):
    """The Doguments row: a whole-profile summary at a glance.

    Carries the denormalised owner fields the list needs so the app renders
    without a second request per dog.
    """

    staff_only_fields = ('temperament', 'temperament_display', 'client_uid')

    client_uid = serializers.CharField(source='client.uid', read_only=True)
    client_first_name = serializers.CharField(source='client.first_name', read_only=True)
    client_full_name = serializers.CharField(source='client.full_name', read_only=True)
    client_phone = serializers.CharField(source='client.phone', read_only=True)
    breed_label = serializers.CharField(read_only=True)
    # Jess's own wording for the grade, not the frozen enum label — she
    # renames these in Settings. See models.temperament_label.
    temperament_display = serializers.SerializerMethodField()
    groom_minutes_effective = serializers.IntegerField(source='effective_groom_minutes', read_only=True)
    price_effective = serializers.DecimalField(
        source='effective_price', max_digits=7, decimal_places=2, read_only=True,
    )
    # `price_effective` is per hour for an hourly dog; this is what a groom of
    # its usual length comes to, so nothing has to redo the sum.
    groom_price = serializers.DecimalField(max_digits=7, decimal_places=2, read_only=True)
    # Said outright: the list row has no raw `price` to tell a real hourly
    # rate from "per hour" left on a blank one.
    price_per_hour = serializers.BooleanField(source='is_priced_per_hour', read_only=True)
    schedule_weeks_effective = serializers.IntegerField(source='effective_schedule_weeks', read_only=True)

    class Meta:
        model = Dog
        fields = [
            'id', 'name', 'profile_image', 'is_active',
            'client', 'client_uid', 'client_first_name', 'client_full_name', 'client_phone',
            'breed', 'breed_label',
            'temperament', 'temperament_display',
            'price_basis', 'groom_minutes_effective', 'price_effective', 'groom_price', 'price_per_hour',
            'schedule_weeks_effective',
        ]

    def get_temperament_display(self, obj):
        return temperament_label(obj.temperament) or 'Not assessed'


class DogSerializer(StaffOnlyFieldsMixin, serializers.ModelSerializer):
    # `requires_restraint` joins the handling notes, not the consent of the
    # same name: the RESTRAINT consent is the owner permitting a muzzle, this
    # is Jess recording that this dog needs one. A client must not be shown it.
    staff_only_fields = (
        'temperament', 'temperament_display', 'temperament_notes',
        'requires_restraint', 'problem_areas',
    )

    client_detail = ClientSerializer(source='client', read_only=True)
    requires_restraint = AbsentMeansDefaultBooleanField(
        required=False, allow_null=True,
    )
    breed_label = serializers.CharField(read_only=True)
    # Jess's own wording for the grade, not the frozen enum label — she
    # renames these in Settings. See models.temperament_label.
    temperament_display = serializers.SerializerMethodField()
    problem_areas = ProblemAreaSerializer(many=True, read_only=True)
    # What this dog usually has. Not staff-only — it is what the owner asked
    # for, and a client needs it to request the right kind of booking.
    default_services_detail = ServiceSerializer(
        source='default_services', many=True, read_only=True,
    )
    groom_minutes_effective = serializers.IntegerField(source='effective_groom_minutes', read_only=True)
    price_effective = serializers.DecimalField(
        source='effective_price', max_digits=7, decimal_places=2, read_only=True,
    )
    # `price_effective` is per hour for an hourly dog; this is what a groom of
    # its usual length comes to, so nothing has to redo the sum.
    groom_price = serializers.DecimalField(max_digits=7, decimal_places=2, read_only=True)
    # Said outright: the list row has no raw `price` to tell a real hourly
    # rate from "per hour" left on a blank one.
    price_per_hour = serializers.BooleanField(source='is_priced_per_hour', read_only=True)
    schedule_weeks_effective = serializers.IntegerField(source='effective_schedule_weeks', read_only=True)
    #: "Mon, Wed, Fri" — so the app and the admin agree on the wording without
    #: each keeping their own copy of the weekday names.
    daycare_days_label = serializers.CharField(read_only=True)

    class Meta:
        model = Dog
        fields = [
            'id', 'client', 'client_detail', 'name', 'breed', 'breed_other', 'breed_label',
            'date_of_birth', 'sex', 'is_neutered', 'colour', 'microchip_number', 'profile_image',
            'temperament', 'temperament_display', 'temperament_notes',
            'requires_restraint',
            'groom_minutes', 'price', 'price_basis', 'schedule_weeks', 'is_ad_hoc',
            'average_groom_minutes',
            'groom_minutes_effective', 'price_effective', 'groom_price', 'price_per_hour',
            'schedule_weeks_effective',
            'is_daycare', 'daycare_days', 'daycare_days_label',
            'pref_body', 'pref_feet', 'pref_tail', 'pref_face', 'pref_ears', 'pref_skirt',
            'default_services', 'default_services_detail',
            'allergies', 'medications', 'medical_issues', 'vaccinations',
            'medical_notes', 'vet', 'last_vet_visit', 'owner_grooming', 'groom_expectations',
            'general_notes', 'is_active',
            'problem_areas', 'created_at', 'updated_at',
        ]
        read_only_fields = ['id', 'created_at', 'updated_at']

    def get_temperament_display(self, obj):
        return temperament_label(obj.temperament) or 'Not assessed'


# ── Scheduling ─────────────────────────────────────────────────────────

class AppointmentSerializer(StaffOnlyFieldsMixin, serializers.ModelSerializer):
    # A client seeing their own booking has no business seeing the handling
    # notes Jess keeps about their dog. The companions' names are gated too:
    # a household can in principle span two client records, and one owner's
    # dogs are not the other's to read.
    staff_only_fields = (
        'dog_temperament', 'dog_temperament_display', 'group_dog_names', 'invoice_number',
    )

    dog_name = serializers.CharField(source='dog.name', read_only=True)
    dog_temperament = serializers.CharField(source='dog.temperament', read_only=True)
    # The code alone left the diary's badges showing the seed wording after
    # Jess renamed a grade — the calendar had nothing else to draw with.
    dog_temperament_display = serializers.SerializerMethodField()
    services_detail = ServiceSerializer(source='services', many=True, read_only=True)
    client_id = serializers.IntegerField(source='dog.client_id', read_only=True)
    client_name = serializers.CharField(source='dog.client.full_name', read_only=True)
    client_phone = serializers.CharField(source='dog.client.phone', read_only=True)
    duration_minutes = serializers.IntegerField(read_only=True)
    group = serializers.PrimaryKeyRelatedField(
        queryset=BookingGroup.objects.all(), required=False, allow_null=True,
    )
    # The other dogs in the same visit, so the diary can draw one band with
    # every name on it and the edit form can say "and the other three".
    group_dog_names = serializers.SerializerMethodField()
    # The bill this booking is already on, so the invoice form does not offer
    # it again. Worked out by the viewset's queryset; null anywhere else.
    invoice_number = serializers.SerializerMethodField()

    class Meta:
        model = Appointment
        fields = [
            'id', 'dog', 'dog_name', 'dog_temperament', 'dog_temperament_display',
            'client_id', 'client_name', 'client_phone',
            'start_at', 'end_at', 'duration_minutes', 'booking_type', 'service_type', 'status',
            'services', 'services_detail',
            'price_quoted', 'notes', 'series', 'group', 'group_dog_names', 'invoice_number',
            'created_at', 'updated_at',
        ]
        # end_at is optional on input — the model fills it from the dog's groom
        # time when omitted.
        extra_kwargs = {'end_at': {'required': False}}

    def get_dog_temperament_display(self, obj):
        return temperament_label(obj.dog.temperament) or 'Not assessed'

    def get_invoice_number(self, obj):
        return getattr(obj, 'on_invoice', None)

    def get_group_dog_names(self, obj):
        if obj.group_id is None:
            return []
        # Off the prefetched relation when the viewset supplied one, so a
        # diary of grouped bookings is not a query per block.
        return [
            member.dog.name
            for member in obj.group.appointments.all()
            if member.pk != obj.pk and member.status in Appointment.ACTIVE_STATUSES
        ]

    def create(self, validated_data):
        """Save, attach the services, then re-derive from them.

        The order matters and is not negotiable: `Appointment.save()` cannot
        read `self.services` on a create — there is no pk yet — so the length
        and quote it works out come from an empty list. They are recomputed
        once the relation exists.

        `force_*` is False for anything the caller actually sent, so a start
        and end time Jess typed, or a price she overrode, is never replaced by
        a computed one.
        """
        sent_end = 'end_at' in validated_data
        sent_price = 'price_quoted' in validated_data
        appointment = super().create(validated_data)
        if appointment.services.exists():
            appointment.apply_service_defaults(
                force_end=not sent_end, force_price=not sent_price,
            )
        return appointment

    def update(self, instance, validated_data):
        sent_end = 'end_at' in validated_data
        sent_price = 'price_quoted' in validated_data
        # Whether what is being done actually changed. Being *sent* is not the
        # same thing: the app's form posts the services with every save, so
        # adding a note re-priced the booking at whatever the breed costs
        # today, and the figure the owner had agreed to was gone.
        touched_services = 'services' in validated_data
        changed = touched_services and (
            {service.pk for service in validated_data['services']}
            != set(instance.services.values_list('pk', flat=True))
            or validated_data.get('dog', instance.dog) != instance.dog
            or validated_data.get('service_type', instance.service_type) != instance.service_type
        )
        appointment = super().update(instance, validated_data)
        if touched_services:
            # Unchanged, this still fills a quote that was blank because
            # nothing on the booking had a price yet. It replaces nothing.
            appointment.apply_service_defaults(
                force_end=changed and not sent_end, force_price=changed and not sent_price,
            )
        return appointment

    def validate(self, data):
        start = data.get('start_at', getattr(self.instance, 'start_at', None))
        end = data.get('end_at', getattr(self.instance, 'end_at', None))
        if start and end and end <= start:
            raise serializers.ValidationError({'end_at': 'The end time must be after the start time.'})
        return data


class BookingSeriesSerializer(serializers.ModelSerializer):
    dog_name = serializers.CharField(source='dog.name', read_only=True)
    client_name = serializers.CharField(source='dog.client.full_name', read_only=True)
    services_detail = ServiceSerializer(source='services', many=True, read_only=True)
    next_date = serializers.SerializerMethodField()
    # What an edit just did to the diary, so the app can say so. Bookings
    # somebody had already moved, noted or confirmed are not in either figure:
    # they are left alone.
    removed = serializers.IntegerField(read_only=True, default=0)
    made = serializers.IntegerField(read_only=True, default=0)

    class Meta:
        model = BookingSeries
        fields = [
            'id', 'dog', 'dog_name', 'client_name', 'interval_weeks', 'start_date', 'end_date',
            'preferred_time', 'duration_minutes', 'services', 'services_detail', 'active', 'notes',
            'next_date', 'removed', 'made', 'created_at', 'updated_at',
        ]
        read_only_fields = ['id', 'created_at', 'updated_at']

    def get_next_date(self, obj):
        return next_booking_date(obj)

    def validate_dog(self, value):
        if self.instance and value != self.instance.dog:
            raise serializers.ValidationError('Stop this one and set up a new one for the other dog.')
        return value


class AppointmentCheckSerializer(serializers.Serializer):
    """Input for the pre-booking warning check."""

    dog = serializers.PrimaryKeyRelatedField(queryset=Dog.objects.all())
    start_at = serializers.DateTimeField()
    end_at = serializers.DateTimeField(required=False, allow_null=True)
    exclude_appointment = serializers.PrimaryKeyRelatedField(
        queryset=Appointment.objects.all(), required=False, allow_null=True,
        help_text='Ignore this appointment when checking — used when editing an existing booking.',
    )
    service_type = serializers.ChoiceField(
        choices=ServiceType.choices, required=False, default=ServiceType.GROOM,
    )
    services = serializers.PrimaryKeyRelatedField(
        queryset=Service.objects.all(), many=True, required=False,
        help_text='What is being done. Drives the suggested length and price.',
    )
    exclude_group = serializers.PrimaryKeyRelatedField(
        queryset=BookingGroup.objects.all(), required=False, allow_null=True,
        help_text='Ignore every booking in this visit — they overlap on purpose.',
    )


class BookingGroupMemberSerializer(serializers.Serializer):
    """One dog in a book-together request."""

    dog = serializers.PrimaryKeyRelatedField(queryset=Dog.objects.all())
    services = serializers.PrimaryKeyRelatedField(
        queryset=Service.objects.all(), many=True, required=False,
    )


class BookingGroupCreateSerializer(serializers.Serializer):
    """Book a household in as one visit, or group bookings already made.

    Exactly one of ``bookings`` (new appointments, all sharing the start and
    end) or ``appointments`` (existing ones to link) is given.
    """

    bookings = BookingGroupMemberSerializer(many=True, required=False)
    appointments = serializers.PrimaryKeyRelatedField(
        queryset=Appointment.objects.all(), many=True, required=False,
    )
    start_at = serializers.DateTimeField(required=False)
    end_at = serializers.DateTimeField(required=False)
    booking_type = serializers.ChoiceField(choices=BookingType.choices, required=False)
    service_type = serializers.ChoiceField(
        choices=ServiceType.choices, required=False, default=ServiceType.GROOM,
    )
    notes = serializers.CharField(required=False, allow_blank=True, default='')

    def validate(self, data):
        bookings = data.get('bookings') or []
        existing = data.get('appointments') or []
        if bool(bookings) == bool(existing):
            raise serializers.ValidationError(
                'Give either bookings to make or appointments to group, not both and not neither.'
            )
        if bookings:
            if 'start_at' not in data or 'end_at' not in data:
                raise serializers.ValidationError(
                    {'end_at': 'A visit needs a start and an end.'}
                )
            if data['end_at'] <= data['start_at']:
                raise serializers.ValidationError(
                    {'end_at': 'The end time must be after the start time.'}
                )
            dogs = [entry['dog'].pk for entry in bookings]
            if len(dogs) != len(set(dogs)):
                raise serializers.ValidationError({'bookings': 'A dog is listed twice.'})
        else:
            for appointment in existing:
                if appointment.group_id is not None:
                    raise serializers.ValidationError(
                        {'appointments': f'{appointment.dog.name} is already in a visit.'}
                    )
        return data


class BookingGroupReshapeSerializer(serializers.Serializer):
    """A new start and/or end for every dog in the visit."""

    start_at = serializers.DateTimeField(required=False)
    end_at = serializers.DateTimeField(required=False)
    anchor = serializers.PrimaryKeyRelatedField(
        queryset=Appointment.objects.all(), required=False, allow_null=True,
        help_text='The booking the new start is for. Blank = the earliest in the visit.',
    )
    align = serializers.BooleanField(
        required=False, default=False,
        help_text='Give every dog exactly this start and end, rather than moving each by the same amount.',
    )

    def validate_anchor(self, value):
        if value is not None and value.group_id != self.context['group'].pk:
            raise serializers.ValidationError('That booking is not part of this visit.')
        return value

    def validate(self, data):
        if 'start_at' not in data and 'end_at' not in data:
            raise serializers.ValidationError('Give a new start, a new end, or both.')
        if data.get('align') and not ('start_at' in data and 'end_at' in data):
            raise serializers.ValidationError('Lining a visit up needs a start and an end.')
        if 'start_at' in data and 'end_at' in data and data['end_at'] <= data['start_at']:
            raise serializers.ValidationError(
                {'end_at': 'The end time must be after the start time.'}
            )
        return data


class BookingGroupSerializer(serializers.ModelSerializer):
    appointments = AppointmentSerializer(many=True, read_only=True)

    class Meta:
        model = BookingGroup
        fields = ['id', 'appointments', 'created_by', 'created_at']
        read_only_fields = fields


# ── Groom timing ───────────────────────────────────────────────────────

class EquipmentSerializer(serializers.ModelSerializer):
    class Meta:
        model = Equipment
        fields = [
            'id', 'name', 'uid', 'last_sharpened', 'pat_tested', 'pat_tested_date',
            'notes', 'is_active', 'created_at', 'updated_at',
        ]
        read_only_fields = ['id', 'created_at', 'updated_at']


class PhaseTimingSerializer(serializers.ModelSerializer):
    phase_display = serializers.CharField(source='get_phase_display', read_only=True)

    class Meta:
        model = PhaseTiming
        fields = ['id', 'phase', 'phase_display', 'duration_seconds', 'started_at', 'ended_at', 'entered_manually']


class GroomSessionSerializer(serializers.ModelSerializer):
    timings = PhaseTimingSerializer(many=True, required=False)
    dog_name = serializers.SerializerMethodField()
    client_reference = serializers.UUIDField(required=False, allow_null=True)
    apply_to_dog = serializers.BooleanField(write_only=True, required=False, default=False)
    complete_card = serializers.BooleanField(write_only=True, required=False, default=False)
    invoice_number = serializers.CharField(source='invoice.number', read_only=True, default=None)
    total_seconds = serializers.IntegerField(read_only=True)
    total_minutes = serializers.IntegerField(read_only=True)
    # What this visit says to book next time, which is not what it timed — see
    # GroomSession.bookable_minutes. Sent so the app can say which figure it
    # wrote to the dog rather than quoting the stopwatch back at Jess.
    bookable_minutes = serializers.SerializerMethodField()

    visit_type_display = serializers.CharField(source='get_visit_type_display', read_only=True)
    # Jess's own wording for the grade, not the frozen enum label — she renames
    # these in Settings. This used `get_temperament_observed_display()`, which
    # is exactly the call models.temperament_label warns against: the visit
    # tiles kept the seed wording after a rename while every other screen
    # followed her.
    temperament_observed_display = serializers.SerializerMethodField()
    matting_found = serializers.BooleanField(read_only=True)
    equipment_used_detail = EquipmentSerializer(source='equipment_used', many=True, read_only=True)
    # So the app can say *which* booking a session was matched to, and that it
    # has been marked off. A create that resolved the appointment by itself is
    # otherwise indistinguishable from one that found nothing.
    #
    # Method fields rather than `source='appointment.status'`: DRF walks a
    # dotted source with getattr, and a null appointment makes that raise —
    # after which the key is dropped from the payload altogether rather than
    # coming back null. A missing key and a null read the same here, but only
    # by luck, and this is the endpoint where "no booking matched" is a real
    # answer worth stating.
    appointment_start_at = serializers.SerializerMethodField()
    appointment_status = serializers.SerializerMethodField()
    # What the booking's status was before this visit closed it, so the app can
    # offer to put it back. Null unless this save is what changed it — marking
    # a booking done off the back of writing a visit up is a fair inference,
    # and one tap from being undone is what makes it fair to do unasked.
    appointment_status_before = serializers.SerializerMethodField()

    class Meta:
        model = GroomSession
        fields = [
            'id', 'dog', 'dog_name', 'walk_in_name', 'client_reference', 'apply_to_dog',
            'complete_card', 'invoice_state', 'invoice', 'invoice_number',
            'appointment', 'visit_type', 'visit_type_display',
            'appointment_start_at', 'appointment_status', 'appointment_status_before',
            'started_at', 'finished_at', 'recorded_minutes',
            'health_check_notes',
            'matting_paws', 'matting_armpits', 'matting_ears', 'matting_elsewhere',
            'matting_notes', 'matting_found',
            'bathed_well_behaved', 'high_velocity_dryer',
            'bathing_notes', 'drying_notes', 'shampoo_used',
            'equipment_used', 'equipment_used_detail',
            'final_body', 'final_feet', 'final_tail', 'final_face',
            'nails_done', 'hygiene_area_done', 'health_check_done', 'ears_cleaned',
            'feet_clipped_out', 'bathed', 'blow_dried', 'usual_groom_done',
            'checklist_notes',
            'fleas_treated', 'ticks_removed',
            'notes', 'sensitive_notes',
            'temperament_observed', 'temperament_observed_display',
            'timings', 'total_seconds', 'total_minutes', 'bookable_minutes',
            'applied_to_dog_at', 'created_at',
        ]
        read_only_fields = ['id', 'applied_to_dog_at', 'created_at', 'invoice_state', 'invoice']

    def get_dog_name(self, obj):
        return obj.dog.name if obj.dog_id else obj.walk_in_name

    def get_bookable_minutes(self, obj):
        if 'booking_buffer' in self.context:
            return obj.bookable_minutes_with(self.context['booking_buffer'])
        return obj.bookable_minutes

    def get_appointment_start_at(self, obj):
        return obj.appointment.start_at if obj.appointment_id else None

    def get_appointment_status(self, obj):
        return obj.appointment.status if obj.appointment_id else None

    def get_appointment_status_before(self, obj):
        return obj.appointment_status_before

    def get_temperament_observed_display(self, obj):
        return temperament_label(obj.temperament_observed)

    def validate(self, attrs):
        """A nails visit has to say which of the three it was for, and the
        checklist cannot contradict the bathing and drying answers beside it.

        The contradictions matter because ``GroomSession.save()`` fills the
        checklist's ``bathed`` and ``blow_dried`` in by entailment — an answer
        about how the bath went means a bath went. Letting "not bathed" through
        next to a bath-behaviour answer would store both halves of an argument.
        """

        def value(name, default=None):
            return attrs.get(name, getattr(self.instance, name, default))

        dog = value('dog')
        if dog is None and not str(value('walk_in_name', '')).strip():
            raise serializers.ValidationError({'walk_in_name': 'Give this walk-in a name.'})
        appointment = value('appointment')
        if appointment and (dog is None or appointment.dog_id != dog.pk):
            raise serializers.ValidationError({'appointment': 'Choose a booking for this dog.'})
        if self.instance:
            if 'client_reference' in attrs and attrs['client_reference'] != self.instance.client_reference:
                raise serializers.ValidationError({'client_reference': 'The upload reference cannot change.'})
            if 'dog' in attrs and attrs['dog'] != self.instance.dog:
                raise serializers.ValidationError({'dog': 'Use Assign to dog to file a walk-in.'})
        if value('finished_at') and value('started_at') and value('finished_at') < value('started_at'):
            raise serializers.ValidationError({'finished_at': 'Finish must be after the start.'})

        if value('bathed') is False and (
            value('bathed_well_behaved') is not None
            or str(value('bathing_notes', '') or '').strip()
        ):
            raise serializers.ValidationError(
                {'bathed': 'The bathing answer above says a bath happened — clear that first.'},
            )
        if value('blow_dried') is False and value('high_velocity_dryer') is True:
            raise serializers.ValidationError(
                {'blow_dried': 'The dryer is recorded as used — clear that first.'},
            )

        visit_type = attrs.get(
            'visit_type', getattr(self.instance, 'visit_type', ServiceType.GROOM),
        )
        if visit_type != ServiceType.NAILS_FLEAS_TICKS:
            return attrs

        if not any(value(name, False) for name in ('nails_done', 'fleas_treated', 'ticks_removed')):
            raise serializers.ValidationError(
                {'nails_done': 'Say whether this was nails, fleas or ticks.'},
            )
        return attrs

    @transaction.atomic
    def create(self, validated_data):
        from .invoicing import prepare_groom_invoice
        complete_card = validated_data.pop('complete_card', False)
        apply = validated_data.pop('apply_to_dog', False)
        timings = validated_data.pop('timings', [])
        equipment = validated_data.pop('equipment_used', None)
        session = GroomSession.objects.create(
            **validated_data, invoice_state=GroomSession.InvoiceState.AWAITING_CARD,
        )
        if equipment is not None:
            session.equipment_used.set(equipment)
        for timing in timings:
            PhaseTiming.objects.create(session=session, **timing)
        # After the timings, not before: `total_seconds` sums them, so the
        # average GroomSession.save() worked out a moment ago was computed
        # against a session that had none yet.
        if session.dog_id is not None:
            session.dog.recalculate_average_groom_minutes()
        # Find the booking this was worked against, if the caller didn't say,
        # and mark it done. See GroomSession.link_to_appointment — a groom that
        # is never marked off is a dog that turns up on the overdue list the
        # same evening.
        session.link_to_appointment()
        # A part-groom or a nails visit cannot set the dog's usual time, and
        # `apply_to_dog` leaves it alone. It must not refuse the visit as well:
        # "Save & set as default" on a Tidy Up lost the whole groom.
        # `applied_to_dog_at` tells the app which happened. With no dog at all
        # there is nothing the request could have meant.
        if apply and not session.apply_to_dog() and session.dog_id is None:
            raise serializers.ValidationError({'apply_to_dog': 'Assign this walk-in to a dog first.'})
        return prepare_groom_invoice(session, complete_card=complete_card)

    @transaction.atomic
    def update(self, instance, validated_data):
        from .invoicing import prepare_groom_invoice
        instance = GroomSession.objects.select_for_update().get(pk=instance.pk)
        complete_card = validated_data.pop('complete_card', False)
        validated_data.pop('apply_to_dog', None)
        timings = validated_data.pop('timings', None)
        equipment = validated_data.pop('equipment_used', None)
        for attr, value in validated_data.items():
            setattr(instance, attr, value)
        instance.save()
        if equipment is not None:
            instance.equipment_used.set(equipment)
        if timings is not None:
            # Phases are a small fixed set; replacing them wholesale keeps the
            # client free to send whichever subset was actually used.
            #
            # Note this is a *queryset* delete, so PhaseTiming's model hooks do
            # not run — which is exactly why the average is refreshed here
            # rather than left to them.
            instance.timings.all().delete()
            for timing in timings:
                PhaseTiming.objects.create(session=instance, **timing)
        if instance.dog_id is not None:
            instance.dog.recalculate_average_groom_minutes()
        return prepare_groom_invoice(instance, complete_card=complete_card)


class GroomReportSerializer(serializers.ModelSerializer):
    """The owner's view of a visit — Jess's groom report card.

    Her words, listing exactly what it carries: the tick boxes, *"a text box
    below saying - notes from any of the above, why it was not carried out.
    The owner should be able to see this. Then the temperament of the dog and
    an anything to note text box."*

    A **whitelist over the same model**, not a gated copy of the visit
    serializer: everything else on the card — the health check findings, the
    matting, the sensitive notes, the timings, what writing it back did to the
    dog's booking length — is Jess's working record and stays behind the
    staff-only ``/groom-sessions/`` endpoint. Read-only by construction: the
    viewset serving this accepts no writes, so nothing here needs to be
    writable.
    """

    dog_name = serializers.CharField(source='dog.name', read_only=True)
    visit_type_display = serializers.CharField(source='get_visit_type_display', read_only=True)
    # Jess's wording for the grade, renameable in Settings — and about to be
    # read by the person it describes, which is one more reason the frozen
    # seed labels would be wrong here.
    temperament_display = serializers.SerializerMethodField()
    # Aftercare from Settings, only for a visit it applies to — the report
    # should not tell somebody to treat their house for fleas nobody found.
    flea_aftercare = serializers.SerializerMethodField()
    tick_aftercare = serializers.SerializerMethodField()

    class Meta:
        model = GroomSession
        fields = [
            'id', 'dog', 'dog_name', 'visit_type', 'visit_type_display', 'started_at',
            # The checklist, in the order Jess wrote it.
            'health_check_done', 'nails_done', 'ears_cleaned', 'hygiene_area_done',
            'feet_clipped_out', 'bathed', 'blow_dried', 'usual_groom_done',
            'checklist_notes',
            # Admitted at Jess's request — "can the health check ... and where
            # matting found be added" — under her disclaimer that these are a
            # groomer's observations, not a vet's. Everything else on the card
            # (sensitive notes, timings, equipment) stays staff-only.
            'health_check_notes',
            'matting_paws', 'matting_armpits', 'matting_ears', 'matting_elsewhere',
            'matting_notes',
            'fleas_treated', 'ticks_removed', 'flea_aftercare', 'tick_aftercare',
            'temperament_display', 'notes',
        ]

    def get_temperament_display(self, obj):
        return temperament_label(obj.temperament_observed)

    def _settings(self):
        # One read per response, not one per report in a list.
        if not hasattr(self, '_settings_row'):
            self._settings_row = AppSettings.get()
        return self._settings_row

    def get_flea_aftercare(self, obj):
        return self._settings().flea_aftercare if obj.fleas_treated else ''

    def get_tick_aftercare(self, obj):
        return self._settings().tick_aftercare if obj.ticks_removed else ''


# ── Money ──────────────────────────────────────────────────────────────

class InvoiceLineSerializer(serializers.ModelSerializer):
    line_total = serializers.DecimalField(max_digits=9, decimal_places=2, read_only=True)

    class Meta:
        model = InvoiceLine
        fields = ['id', 'appointment', 'description', 'quantity', 'unit_price', 'line_total']


class PaymentSerializer(serializers.ModelSerializer):
    class Meta:
        model = Payment
        fields = ['id', 'invoice', 'amount', 'paid_at', 'method', 'reference', 'created_at']
        read_only_fields = ['id', 'created_at']


class InvoiceSerializer(StaffOnlyFieldsMixin, serializers.ModelSerializer):
    # Reachable by a client once `invoicing_visible_to_clients` is on, so the
    # UID has to be gated on this route too.
    staff_only_fields = ('client_uid', 'auto_generated', 'source_appointment')

    lines = InvoiceLineSerializer(many=True, required=False)
    payments = PaymentSerializer(many=True, read_only=True)
    client_name = serializers.CharField(source='client.full_name', read_only=True)
    client_uid = serializers.CharField(source='client.uid', read_only=True)
    total = serializers.DecimalField(max_digits=9, decimal_places=2, read_only=True)
    amount_paid = serializers.DecimalField(max_digits=9, decimal_places=2, read_only=True)
    balance = serializers.DecimalField(max_digits=9, decimal_places=2, read_only=True)

    class Meta:
        model = Invoice
        fields = [
            'id', 'client', 'client_name', 'client_uid', 'number', 'issue_date', 'due_date',
            'status', 'sent_at', 'paid_at', 'notes', 'lines', 'payments',
            'auto_generated', 'source_appointment',
            'total', 'amount_paid', 'balance', 'created_at', 'updated_at',
        ]
        read_only_fields = ['id', 'created_at', 'updated_at', 'auto_generated', 'source_appointment']
        extra_kwargs = {
            # Blank means "allocate the next one" — see Invoice.next_number.
            # Still writable, because Jess occasionally needs to match a number
            # she has already written on a paper receipt.
            'number': {'required': False, 'allow_blank': True},
        }

    def validate_status(self, value):
        """Refuse a move the lifecycle does not allow.

        Here as well as on the actions, because `status` is a plain writable
        field and the app has always PATCHed it directly — enforcing the rule
        only inside `mark_sent`/`mark_paid` would leave the front door open.
        """
        if self.instance is None:
            return value
        if not self.instance.can_transition_to(value):
            current = self.instance.get_status_display().lower()
            raise serializers.ValidationError(
                f'This invoice is {current}. It cannot go back to '
                f'{Invoice.Status(value).label.lower()} from there.'
            )
        return value

    def validate_lines(self, lines):
        """One booking, one bill. The form lists completed grooms to add with a
        tap, and never knew which of them had already been invoiced."""
        for line in lines:
            booking = line.get('appointment')
            other = invoice_for_appointment(booking) if booking else None
            if other is not None and other != self.instance:
                raise serializers.ValidationError(
                    f'{booking.dog.name}, {timezone.localtime(booking.start_at):%d %b %Y}, '
                    f'is already on {other.number}.'
                )
        return lines

    def validate(self, attrs):
        if self.instance and self.instance.auto_generated:
            state = attrs.get('status', self.instance.status)
            lines = attrs.get('lines', None)
            has_lines = bool(lines) if lines is not None else self.instance.lines.exists()
            if state in (Invoice.Status.SENT, Invoice.Status.PAID) and not has_lines:
                raise serializers.ValidationError({'lines': 'Add the groom price before marking this invoice sent or paid.'})
        return attrs

    @transaction.atomic
    def create(self, validated_data):
        lines = validated_data.pop('lines', [])
        invoice = Invoice.objects.create(**validated_data)
        for line in lines:
            InvoiceLine.objects.create(invoice=invoice, **line)
        return invoice

    @transaction.atomic
    def update(self, instance, validated_data):
        lines = validated_data.pop('lines', None)
        for attr, value in validated_data.items():
            setattr(instance, attr, value)
        instance.save()
        if lines is not None:
            instance.lines.all().delete()
            for line in lines:
                InvoiceLine.objects.create(invoice=instance, **line)
        return instance


# ── Equipment / to-dos ─────────────────────────────────────────────────

class TodoItemSerializer(serializers.ModelSerializer):
    class Meta:
        model = TodoItem
        fields = ['id', 'text', 'is_done', 'due_date', 'sort_order', 'created_at', 'completed_at']
        read_only_fields = ['id', 'created_at', 'completed_at']


# ── Intake ─────────────────────────────────────────────────────────────

class IntakeInviteSerializer(serializers.ModelSerializer):
    is_usable = serializers.BooleanField(read_only=True)

    class Meta:
        model = IntakeInvite
        fields = ['id', 'client', 'email', 'token', 'expires_at', 'used_at', 'is_usable', 'created_at']
        read_only_fields = ['id', 'token', 'used_at', 'created_at']
        extra_kwargs = {'expires_at': {'required': False}}


class IntakeSubmissionSerializer(serializers.ModelSerializer):
    """Staff-facing view of a submitted intake form."""

    # Who the form was sent to, when it was sent from a client's profile, and
    # which dogs on it are already on file. Jess is deciding whether to let it
    # change records she keeps, so the screen has to say which.
    client = serializers.IntegerField(source='invite.client_id', read_only=True, default=None)
    client_name = serializers.CharField(
        source='invite.client.full_name', read_only=True, default=None,
    )
    dogs_on_file = serializers.SerializerMethodField()

    def get_dogs_on_file(self, obj):
        """One entry per dog on the form: is that dog already on the record?"""
        if obj.status != ReviewStatus.PENDING:
            return []
        client = obj.invite.client if obj.invite_id else None
        return [existing_dog(client, entry) is not None for entry in obj.dogs]

    class Meta:
        model = IntakeSubmission
        fields = [
            'id', 'invite', 'client', 'client_name', 'dogs_on_file', 'first_name', 'last_name', 'email', 'phone', 'address', 'postcode',
            'emergency_contact_name', 'emergency_contact_phone',
            'dogs', 'consents', 'signature',
            'status', 'review_notes', 'reviewed_at', 'created_client', 'created_at',
        ]
        read_only_fields = ['id', 'invite', 'status', 'reviewed_at', 'created_client', 'created_at']


class PublicIntakeSubmissionSerializer(serializers.ModelSerializer):
    """What an unauthenticated visitor may submit through an invite link.

    Deliberately narrow: no status, no review fields, no client link. Whoever
    holds the token can only lodge details for review, never touch live records.
    """

    class Meta:
        model = IntakeSubmission
        fields = [
            'first_name', 'last_name', 'email', 'phone', 'address', 'postcode',
            'emergency_contact_name', 'emergency_contact_phone',
            'dogs', 'consents', 'signature',
        ]

    def validate_consents(self, value):
        """Every disclaimer bar the photo one has to be agreed to.

        Enforced here rather than only in the page's JavaScript, because the
        endpoint is public and the page is not the only thing that can post to
        it. The photo question is deliberately absent from the check — it is
        optional on the paper card too, and declining it must still let the
        form through.
        """
        if not isinstance(value, dict):
            raise serializers.ValidationError('Malformed consents.')
        missing = [kind for kind in REQUIRED_CONSENTS if value.get(kind) is not True]
        if missing:
            labels = ', '.join(ConsentKind(kind).label for kind in missing)
            raise serializers.ValidationError(f'Please agree to: {labels}')
        return value

    def validate(self, attrs):
        # The signature only means anything next to the consents, so it is
        # checked here rather than as a field-level requirement.
        if not str(attrs.get('signature', '')).strip():
            raise serializers.ValidationError(
                {'signature': 'Please type your name to sign the form.'},
            )
        if not attrs.get('consents'):
            raise serializers.ValidationError(
                {'consents': 'Please read and agree to the terms before sending.'},
            )
        return attrs

    def validate_dogs(self, value):
        if not isinstance(value, list) or not value:
            raise serializers.ValidationError('Please tell us about at least one dog.')
        for index, dog in enumerate(value):
            if not isinstance(dog, dict):
                raise serializers.ValidationError(f'Dog {index + 1} is malformed.')
            if not str(dog.get('name', '')).strip():
                raise serializers.ValidationError(f'Dog {index + 1} needs a name.')
            for area in dog.get('problem_areas', []) or []:
                if not isinstance(area, dict):
                    raise serializers.ValidationError(f'Dog {index + 1} has a malformed problem area.')
                validate_grid_cells(area.get('grid_cells', []))
        return value
