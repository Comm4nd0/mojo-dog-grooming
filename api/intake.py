"""Turning a reviewed intake form into records.

Two cases. A stranger's form makes a new client and their dogs. A form sent to
somebody already on file - which is the only kind the app can send, from their
profile - has to land on the record that is there. It used to be treated as the
first case with the client swapped in: the new phone, address and emergency
contact were dropped without a word, and every dog on the form was created a
second time.

The rule for a record that already exists:

* **Contact details are the owner's**, so what they typed replaces what was on
  file. A box they left empty changes nothing - blank on a form is "didn't
  say", not "I have no phone".
* **The dog's record is Jess's.** Gaps are filled in; anything already written
  stays as it is. Where the owner's answer differs, it is added to the dog's
  general notes under the date of the form, so a new allergy is never lost to
  an old "none" and nothing Jess wrote is ever overwritten.
"""

from datetime import date

from django.utils import timezone

from .models import Breed, Client, Consent, ConsentKind, Dog, ProblemArea

CONTACT_FIELDS = (
    'email', 'phone', 'address', 'postcode',
    'emergency_contact_name', 'emergency_contact_phone',
)

DOG_TEXT_FIELDS = (
    'sex', 'colour', 'microchip_number',
    'pref_body', 'pref_feet', 'pref_tail', 'pref_face', 'pref_ears', 'pref_skirt',
    'allergies', 'medications', 'medical_issues', 'vaccinations', 'medical_notes',
    'vet', 'last_vet_visit', 'owner_grooming', 'groom_expectations', 'general_notes',
)


def tristate(value):
    """Read a yes/no/didn't-say off a submission's JSON.

    Anything absent, null or empty stays ``None``. The intake page posts a
    real ``true``/``false``/``null`` for the neutered question, but the JSON
    is written by a browser we don't control, so strings are accepted too.
    """
    if value is None or value == '':
        return None
    if isinstance(value, bool):
        return value
    return str(value).strip().lower() in ('true', 'yes', '1', 'on')


def _text(entry, field):
    return str(entry.get(field) or '').strip()


def _parse_date(value):
    try:
        return date.fromisoformat(str(value or ''))
    except ValueError:
        return None


def existing_dog(client, entry, taken=()):
    """The dog on file this entry is about, or None for a new one.

    By name, ignoring case. A dog still being groomed is preferred over a
    retired one of the same name, and a retired one with a different date of
    birth is a different dog - people do name the puppy after the last one.
    ``taken`` holds dogs an earlier entry on the same form already claimed.
    """
    name = _text(entry, 'name').casefold()
    if client is None or not name:
        return None
    matches = [
        dog for dog in client.dogs.all()
        if dog.pk not in taken and dog.name.strip().casefold() == name
    ]
    active = [dog for dog in matches if dog.is_active]
    if active:
        return active[0]
    born = _parse_date(entry.get('date_of_birth'))
    for dog in matches:
        if born is None or dog.date_of_birth is None or dog.date_of_birth == born:
            return dog
    return None


def _breed(entry):
    """``(Breed or None, free text)`` - the second only when the first is not on the list."""
    name = _text(entry, 'breed')
    if not name:
        return None, ''
    breed = Breed.objects.filter(name__iexact=name).first()
    return breed, '' if breed else name


def _create_dog(client, entry):
    breed, breed_other = _breed(entry)
    return Dog.objects.create(
        client=client,
        name=_text(entry, 'name') or 'Unnamed',
        breed=breed,
        breed_other=breed_other,
        date_of_birth=entry.get('date_of_birth') or None,
        # Tri-state: an owner who skipped the question leaves it null. A plain
        # bool() here used to turn "didn't say" into "intact" on the way in.
        is_neutered=tristate(entry.get('is_neutered')),
        **{field: _text(entry, field) for field in DOG_TEXT_FIELDS},
    )


def _update_dog(dog, entry, submitted_on):
    """Fill the gaps and note the differences. Returns how many differed."""
    differs = []

    def settle(field, label, new, same=None):
        if new in (None, ''):
            return
        current = getattr(dog, field)
        if current in (None, ''):
            setattr(dog, field, new)
        elif not (same(current, new) if same else current == new):
            if isinstance(new, bool):
                new = 'Yes' if new else 'No'
            elif isinstance(new, date):
                new = f'{new:%d %b %Y}'
            differs.append(f'{label}: {new}')

    def same_words(a, b):
        return ' '.join(str(a).split()).casefold() == ' '.join(str(b).split()).casefold()

    breed, breed_other = _breed(entry)
    if breed or breed_other:
        if dog.breed_id is None and not dog.breed_other:
            dog.breed, dog.breed_other = breed, breed_other
        elif not same_words(dog.breed.name if dog.breed_id else dog.breed_other,
                            breed.name if breed else breed_other):
            differs.append(f'Breed: {breed.name if breed else breed_other}')

    settle('date_of_birth', 'Date of birth', _parse_date(entry.get('date_of_birth')))
    settle('is_neutered', 'Neutered', tristate(entry.get('is_neutered')))
    for field in DOG_TEXT_FIELDS:
        label = Dog._meta.get_field(field).verbose_name
        settle(field, label[:1].upper() + label[1:], _text(entry, field), same_words)

    if differs:
        heading = f'From the intake form, {submitted_on:%d %b %Y}:'
        dog.general_notes = '\n'.join(
            part for part in (dog.general_notes.strip(), heading, *differs) if part
        )
    # An owner who fills a form in for a retired dog is bringing it back.
    dog.is_active = True
    dog.save()
    return len(differs)


def _add_problem_areas(dog, entry):
    already = {
        (frozenset(area.grid_cells), area.reason.strip().casefold())
        for area in dog.problem_areas.all()
    }
    for area in entry.get('problem_areas') or []:
        cells = area.get('grid_cells') or []
        reason = str(area.get('reason') or '').strip()
        if (frozenset(cells), reason.casefold()) in already:
            continue
        ProblemArea.objects.create(
            dog=dog, grid_cells=cells, reason=reason, source=ProblemArea.Source.INTAKE,
        )


def apply_submission(submission, *, uid=''):
    """Write a submission to the live records. Call inside a transaction.

    Returns ``(client, summary)``, the summary being what the app tells Jess:
    dogs added, dogs updated, and how many answers differed from what was on
    file and went to the notes.
    """
    client = submission.invite.client if submission.invite_id else None
    if client is None:
        client = Client.objects.create(
            uid=uid,
            first_name=submission.first_name,
            last_name=submission.last_name,
            **{field: getattr(submission, field) for field in CONTACT_FIELDS},
        )
    else:
        changed = []
        for field in CONTACT_FIELDS:
            value = getattr(submission, field).strip()
            if value and value != getattr(client, field):
                setattr(client, field, value)
                changed.append(field)
        if not client.last_name and submission.last_name.strip():
            client.last_name = submission.last_name.strip()
            changed.append('last_name')
        if changed:
            client.save(update_fields=[*changed, 'updated_at'])

    # The consents were agreed when the form was sent, not when Jess got round
    # to approving it, so they keep the submission's date.
    for kind, agreed in (submission.consents or {}).items():
        if kind not in ConsentKind.values:
            continue
        Consent.objects.create(
            client=client,
            kind=kind,
            agreed=bool(agreed),
            signed_name=submission.signature,
            signed_at=submission.created_at,
            wording=ConsentKind(kind).label,
        )

    summary = {'dogs_added': [], 'dogs_updated': [], 'answers_in_notes': 0}
    submitted_on = timezone.localtime(submission.created_at)
    taken = set()
    for entry in submission.dogs:
        dog = existing_dog(client, entry, taken)
        if dog is None:
            dog = _create_dog(client, entry)
            summary['dogs_added'].append(dog.name)
        else:
            summary['answers_in_notes'] += _update_dog(dog, entry, submitted_on)
            summary['dogs_updated'].append(dog.name)
        taken.add(dog.pk)
        _add_problem_areas(dog, entry)
    return client, summary
