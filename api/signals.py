"""Take a file off the disk when the row that owned it goes.

Django stopped doing this itself years ago, and the gap is easy to miss: the
photo vanishes from the app, and the file stays. Here that was two separate
problems. A dog photo lives under ``MEDIA_ROOT``, which Caddy serves with no
login, so a "deleted" photo was still on its public link. And "Delete for good"
on a dog cascaded its scanned intake form out of the database while the signed
page itself stayed in ``PRIVATE_MEDIA_ROOT``.

A signal rather than a ``delete()`` override because a cascade never calls
``delete()`` on the rows it takes with it, and the cascade is the case that
matters most.

After commit, not before: a delete that rolls back must still have its file.
"""

import logging

from django.db import transaction
from django.db.models.signals import post_delete

from .models import Dog, DogDocument, DogPhoto, UserProfile

logger = logging.getLogger(__name__)

#: Every model with an upload on it, and the field that holds it.
UPLOADS = (
    (Dog, 'profile_image'),
    (DogDocument, 'file'),
    (DogPhoto, 'image'),
    (UserProfile, 'profile_photo'),
)


def _remove(storage, name):
    try:
        storage.delete(name)
    except OSError:
        # The row is already gone and that is what was asked for. Say so in
        # the log rather than turning a finished delete into an error.
        logger.exception('Could not remove %s from disk', name)


def _delete_uploads(sender, instance, **kwargs):
    for model, field in UPLOADS:
        if not issubclass(sender, model):
            continue
        upload = getattr(instance, field)
        if upload:
            storage, name = upload.storage, upload.name
            transaction.on_commit(lambda: _remove(storage, name))


def connect():
    for model, field in UPLOADS:
        post_delete.connect(
            _delete_uploads, sender=model, dispatch_uid=f'delete-upload-{model.__name__}-{field}',
        )
