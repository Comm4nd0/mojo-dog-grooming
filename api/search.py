"""Finding a person or a dog by what somebody would actually type."""

import re

from django.db.models import F, Q, Value
from django.db.models.functions import Replace

PHONE_SHAPED = re.compile(r'^[\d\s()+\-.]+$')


def phone_digits(text):
    """The part of a phone number worth comparing.

    Numbers are typed by hand, so "07700 900001", "07700-900001" and
    "+44 7700 900001" are all on file for somebody. A whole number is compared
    on its last ten digits, which is what those have in common.
    """
    digits = re.sub(r'\D', '', text)
    return digits[-10:] if len(digits) >= 10 else digits


def match_people(queryset, search, fields, phone_field):
    """Rows where every word typed is somewhere in ``fields``.

    Word by word because a name is stored in two columns: "Alice Smith" is in
    neither of them, and used to find nobody.
    """
    words = Q()
    for word in search.split():
        anywhere = Q(**{f'{phone_field}__icontains': word})
        for field in fields:
            anywhere |= Q(**{f'{field}__icontains': word})
        words &= anywhere

    digits = phone_digits(search)
    if PHONE_SHAPED.match(search.strip()) and len(digits) >= 3:
        bare = F(phone_field)
        for mark in (' ', '-', '(', ')', '.', '+'):
            bare = Replace(bare, Value(mark), Value(''))
        queryset = queryset.annotate(phone_key=bare)
        words |= Q(phone_key__contains=digits)
    return queryset.filter(words)
