"""List uploads left on disk by deletes that happened before api/signals.py.

Until then, deleting a photo - or a whole dog - took the row and left the file:
photos still on their public ``/media/`` link, signed intake forms still in
private-media. New deletes clean up after themselves; this shows what is
already there.

It only lists. Removing somebody's signed paperwork is a decision for a person
with the list in front of them and a backup taken, not a flag on a command.
"""

from pathlib import Path

from django.core.management.base import BaseCommand

from api.signals import UPLOADS


class Command(BaseCommand):
    help = 'List uploaded files no record points at. Changes nothing.'

    def handle(self, *args, **options):
        found = 0
        for model, field_name in UPLOADS:
            field = model._meta.get_field(field_name)
            # Only the folder this field writes to. Anything else under the
            # media root is not this command's to have an opinion about.
            folder = 'dog_documents' if callable(field.upload_to) else field.upload_to.strip('/')
            root = Path(field.storage.location)
            if not (root / folder).is_dir():
                continue
            kept = set(model._base_manager.values_list(field_name, flat=True))
            for path in sorted((root / folder).rglob('*')):
                if path.is_file() and path.relative_to(root).as_posix() not in kept:
                    found += 1
                    self.stdout.write(f'{path}  ({path.stat().st_size:,} bytes)')

        self.stdout.write(
            f'{found} left behind. Nothing has been removed.' if found
            else 'Every uploaded file belongs to a record.'
        )
