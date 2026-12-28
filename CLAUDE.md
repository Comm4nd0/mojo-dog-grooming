# CLAUDE.md — Mojo and Co

Dog grooming management for **Mojo and Co** (mojoandco.uk), a one-groomer business run by
Jess Croll. Two audiences from one codebase:

- **Staff (Jess)** — clients and dogs, the diary, groom timers, photos, invoicing, equipment.
- **Clients** — their own details, their own bookings (read-only), appointment requests, intake form.

## Stack

| Part | Choice |
|---|---|
| Backend | Django 5.2 + DRF 3.15 + djoser (token auth), Python 3.11 |
| Database | SQLite in dev, PostgreSQL 16 in production |
| Mobile | Flutter (Dart 3.11), iOS + Android |
| Deploy | Docker Compose behind Caddy on the Hetzner host, port 8010 |

This mirrors `/root/p4td` on the same host (Paws 4 Thought Dogs — Django + Flutter for a dog
daycare business). Conventions were taken from there deliberately; if you're unsure how
something should be done here, look at how p4td does it.

## Layout

```
api/                  Django app — models, serializers, views, scheduling, tests
  auth_backends.py    sign in with a username or an email, either case
  authentication.py   one token per device, so signing out signs out one phone
  intake.py           turning a reviewed intake form into records
  invoicing.py        the draft invoice a finished groom card prepares
  series.py           keeping a repeating booking's diary entries in step
  search.py           finding people by full name or phone, however it is typed
  signals.py          deleting the file when its record is deleted
  passwords.py        issuing, addressing and delivering reset links
mojo_backend/         settings, urls, wsgi
docs/
  paper-cards.md      Jess's three paper forms, transcribed — the spec for the online ones
templates/
  base.html           shared shell for every server-rendered page
  intake/             the new-client form, and the policies sheet it makes you agree to
  account/            the password reset page
mobile/lib/
  constants/          app_colors.dart — brand palette and theme
  models/             models.dart — API payload types
  services/           api_client, auth_service, biometric_service, data_service,
                      groom_timer_service, service_locator
  screens/            login_screen, lock_screen, account_switcher
  screens/staff/      doguments, dog/client profiles, calendar, timers, visit records,
                      invoices, services, equipment, to-dos, documents, logins,
                      medical_and_breeds (the reference shelf under More)
  screens/client/     my dogs, my bookings, my profile, claim profile
  widgets/            common.dart, dog_silhouette.dart, biometric_toggle.dart,
                      searchable_picker.dart, duration_picker.dart,
                      contact_actions.dart, temperament_picker.dart,
                      service_picker.dart, weekday_picker.dart
  widgets/calendar/   the time-axis diary — metrics, layout, painter,
                      day and week timelines
```

## Commands

Backend:
```bash
python manage.py migrate && python manage.py seed_breeds
python manage.py test api        # 566 tests
python manage.py runserver 0.0.0.0:8000
python manage.py accounts        # who can sign in — usernames live only in the DB
python manage.py reset_link jess # a way back in when the superuser is locked out
python manage.py orphaned_files  # uploads no record points at. Lists, never deletes
```

Mobile:
```bash
cd mobile && flutter pub get
flutter analyze && flutter test  # 392 tests
flutter run --dart-define=MOJO_API_BASE=http://192.168.1.20:8000/api
```

Deploy:
```bash
git push origin main             # backend — this is the deploy, see below
./deploy.sh --yes                # the same thing by hand, on the host
./tools/backup.sh                # db + private-media + media + .env, on the host
./tools/release.sh 1.0.0        # the app, to the App Store — see RELEASING.md
```

## Three rules that matter

**1. Staff-only fields must never reach a client.**
`Dog.temperament`, `Dog.temperament_notes`, `ProblemArea`, `Client.chatty`,
`Client.leaflet_received`, `Client.particular_about_standard` and `Client.notes` are Jess's
private working notes. `particular_about_standard` is her request and belongs here rather than
on the dog — it is a fact about the *owner*, it applies to every dog they bring, and it is
plainly not something to show them written down about themselves.

They are removed by `StaffOnlyFieldsMixin` in `api/serializers.py`, which gates in
**`get_fields()`, not `__init__`**. This is not stylistic: a serializer declared as a nested
field (`ClientSerializer(source='client')` inside `DogSerializer`) is constructed at
class-definition time, before it has a request in its context, so gating in `__init__`
silently does nothing for nested serializers and leaks every staff-only field on the owner
block of a dog profile. `get_fields()` is evaluated lazily after binding, when
`self.context` resolves to the root's. There is a test for exactly this
(`test_nested_client_detail_on_dog_also_hides_fields`) — it caught the bug once already.

On the Flutter side these fields are **nullable**, and null means "the server withheld it",
not "unset". Never render one without a null check, and never coerce a missing key to `false`.

**2. Queryset scoping is a separate layer from field gating.**
`ClientScopedMixin` in `api/views.py` narrows every list and detail lookup to the requesting
user's own client record, so a client cannot address another client's row at all. Field gating
alone is not enough. Both layers must stay.

**3. Read scoping is not write permission.**
`StaffWriteOnlyMixin` in `api/views.py` refuses `perform_update`/`perform_destroy` to non-staff
on `DogViewSet`, `ClientViewSet` and `DogPhotoViewSet`. This is a *third* layer, not a restating
of rule 2, and the reason is that rule 2 works against it: scoping deliberately puts a client's
**own** rows in their queryset — that is how they read them — so `get_object` finds them and any
unguarded `PATCH`/`DELETE` goes straight through.

Every one of these viewsets guarded `perform_create` and stopped, which is why the gap was
invisible: the surface looked covered. What it cost, until it was closed — a client could
`PATCH` their own dog to set `price` to `0.00`, repoint `client` at somebody else's record, or
`DELETE` the dog and cascade its appointments, photos, documents, problem areas and groom
sessions. On `Client` it bypassed the whole `ClientChangeRequest` review flow, which exists
precisely so those fields are *not* editable unreviewed.

`perform_create` stays per-viewset: what counts as a legitimate create differs by model (a
client may *request* an appointment but not add a dog). DRF routes PUT and PATCH both through
`perform_update`, so the two hooks cover all three verbs.

The tests are in `PrivilegeEscalationTests`, and the shape of the old gap is worth remembering:
it tested dog *creation* and appointment edit/delete, never dog or client edit/delete. A test
class that covers four of six verbs reads exactly like one that covers all six.

Related: `ClientClaimRequestSerializer` gates `matched_client`/`matched_client_name` as
staff-only. Registration is open, so echoing the suggested match back to the claimant would turn
that endpoint into a lookup for whether a given email or surname+postcode belongs to one of
Jess's clients — and hand back their full name. Same rule `PasswordResetRequestViewSet` already
follows by answering identically whether or not the identifier matched.

`UserRateThrottle` (`user: 600/min`) exists for the same family of reasons rather than for
brute-forcing: `claim-requests`, `client-change-requests` and `appointments` each put a row in
front of Jess, and every scoped rate before it was anonymous-only, so a signed-in account was
unlimited. It is an abuse ceiling, not a quota — the diary alone fires several calls a screen.

## Temperament: five grades, frozen codes, wording Jess owns

Jess asked for five handling grades rather than three — *"can all five different
temperament's be shown (may up bitey not hard etc.)"* — because the old middle grade,
"Fidgety / bitey", was doing two jobs. `WRIGGLY` and `BITEY` were added in `0007`;
`FIDGETY` kept its code and lost "/ bitey" from its wording.

**The five names we shipped are our reading of that one line, so they are not in the code.**
`TemperamentGrade` (was `TemperamentLimit`) carries `label`, `max_per_day` and `sort_order`,
and Jess renames grades in Settings → How dogs handle. Two consequences that are easy to get
wrong:

- **Never call `get_temperament_display()`.** It returns the frozen labels on the
  `Temperament` enum, which are seed defaults only, and will silently contradict whatever Jess
  has on screen. Use `temperament_label(code)`, or the serializers' `temperament_display`.
  Same on the Flutter side: `TemperamentGrade.label` or the server's `temperament_display`,
  never a hardcoded string.
- **The codes are permanent.** Every `Dog.temperament` and `GroomSession.temperament_observed`
  stores one, so a label is a word but a code is history. `TemperamentGradeSerializer` makes
  `temperament` read-only and the viewset refuses DELETE for exactly this reason — a deleted
  grade leaves every dog carrying its code with nothing to render.

Labels are cached (`TemperamentGrade.labels()`, 5 minutes) because a list of dogs renders one
per row. `save()`/`delete()` invalidate it; a queryset-level `.update()` would not, which is
what the short TTL is for.

The two new grades seeded with **no cap**. Interpolating between the old 2 and 1 would invent
a rule Jess never set, and an invented limit is indistinguishable from a real one once it is
in the table — the same reasoning as `nail_visit_price` and migration `0006`.

`0007` also makes `Dog.is_neutered` nullable, so the profile's intact/done tag can stay
silent. See the rule below.

## Null is not false

Several fields have three states, and coercing the third to `false` has caused a real bug
every time it has been done. `Dog.is_neutered` was the latest: it defaulted to `False`, so a
dog nobody had asked about was stored identically to one confirmed entire, and Jess's
"intact / done" tag would have labelled every one of them **Intact**.

The complete list, all nullable, all meaning "never asked" when null:
`Client.photo_consent`, `GroomSession.bathed_well_behaved`, `Dog.is_neutered`, and every
staff-only field withheld from a client.

On both sides of the wire:
- Django — nullable, and nothing coerces on the way in. `IntakeSubmissionViewSet.approve`
  reads through `tristate()` in `api/intake.py`; it used to do `bool(entry.get('is_neutered', False))`, which
  put "didn't say" straight back to "intact".
- `templates/intake/form.html` — a checkbox cannot express three states, so it is three
  radios, **none pre-selected**. A pre-ticked "Not sure" is as invented as a pre-ticked "No".
- Dart — `bool?`, never `json['x'] == true`. The form control is a three-way
  `SegmentedButton`, not a switch.

## Warnings never block

Jess's notes are explicit: *"warn when exceeding temperament booking limits, but don't prevent
booking."* The same applies to opening hours and overlaps. `POST /api/appointments/check/`
returns a `warnings` array; the app shows them in a confirm dialog with "BOOK ANYWAY" always
available. `api/scheduling.py` produces warnings and never raises.

Approving a client's reschedule request follows the same rule: the move is applied and the
warnings come back with it, so a clash is something Jess is *told about* and can slide in the
day view, never something that refuses her.

## Who is due, and asking about a booking

Two things that both come down to the same gap — nothing in this system tells anybody anything.
There is no push, no SMS, and email is on the dummy backend, so `PendingView` polling is the
only signal there has ever been.

**`GET /api/dogs/due/`** (`dogs_due()` in `scheduling.py`) is `suggested_next_groom` across the
whole book. That endpoint could only answer for a dog Jess had already thought to check, which
means a client who quietly stops coming is never noticed — and rebooking a lapsed client is the
cheapest work there is.

**A dog already in the diary is left off the list.** That is the property that makes it a call
list rather than a report, and it is worth defending: put the booked ones back in and the
handful worth ringing are buried. `include_booked=1` exists for the rare whole-book question.
A **cancelled** booking does not count as being in the diary — that is the exact moment a dog
most needs to be back on the list, and there is a test for it.

Never-groomed dogs are included and **marked**, with `due_date` and `days_overdue` both null.
Their due date is genuinely unknown rather than far away, and coercing that to `0` would file
them under "due today", which is a claim nobody made. Same rule as everywhere else here. They
sort last, because "40 days overdue" is a firmer statement than "never been in".

Jess found a dog on this list the evening of the day she groomed it — *"shes ad hock and was
in today, don't know what I've done wrong"* — and she hadn't. Three separate things put it
there, and all three are now closed:

- **"In the diary" starts at midnight this morning, not at this second.** It was
  `start_at >= now`, so a booking dropped out of the reckoning the moment it began. A groom is
  not marked completed until it's written up, which may be days later, and in between the dog
  looked like one nobody had booked.
- **A visit written up marks its booking done.** `GroomSession.link_to_appointment()` — see
  the visit-record section below. Until that existed, `dogs_due` counted *completed*
  appointments and nothing in the app ever completed one.
- **`Dog.is_ad_hoc` takes a dog off the list altogether.** The sum is "last groom + interval",
  and every dog has an interval whether or not one was ever agreed, so a dog that comes when
  the owner rings is permanently about to be late. It does **not** change
  `effective_schedule_weeks`: `suggested_next_groom` still answers for that dog when asked
  directly, which is a fair question about any dog. What changes is that nothing volunteers
  it. `include_ad_hoc=1` for the whole-book question, same as `include_booked`.

**The dog profile answers "next booking" from the diary, not from the sum.** That row used to
be labelled "Next due" and showed `suggested_next_groom` — last groom plus the interval. Jess
asked for it to read **Next booking**, so it now reads the diary and says what is actually in
it, including **"Nothing booked"**, which is the prompt to ring the owner. Calling arithmetic a
booking is how somebody stops chasing a dog that has nothing in the diary at all. The sum keeps
its own row underneath, labelled **Due**, carrying the server's `basis` wording ("8 weeks after
12 Jun 2026") so the figure is never a mystery.

Two things it has to get right, both the same shape as `dogs_due`: the window starts at
**midnight this morning**, not at this second, because a groom is not written up until it is
written up; and a **cancelled** booking is not a booking, because that is the moment a dog most
needs booking again. A failed fetch renders as nothing at all rather than "Nothing booked" —
that is the one wrong answer on this row, because it is the one Jess would act on by booking
the dog in twice.

**`Dog.is_daycare` and `Dog.daycare_days`** are Jess's *"can there be a daycare dog tickbox and
be able to put what days they're in?"*. Weekday numbers in a `JSONField`, **0 = Monday**,
matching `WEEKDAY_CHOICES` and Python's `date.weekday()` — Dart's `DateTime.weekday` is 1-based,
so never pass one straight through. `validate_weekdays` is the only thing between that column
and a string, a `7`, or a `True` that would quietly mean Tuesday; `Dog.save()` sorts. The flag
and the days are separate fields on purpose — a dog can be signed up before the days are
settled, and a tickbox that unticks itself when you clear the days is a tickbox that argues.
**Neither is staff-only**: it is the arrangement the owner made and already knows about, the
same call as `default_services`.

**`AppointmentChangeRequest`** is a client asking to cancel or move. Before it, a client who
could not make it had *no in-app path at all* — ring the salon, or don't turn up. A no-show
costs Jess the slot; a cancellation she hears about is a slot she can refill.

It is a request, not a write, and the same shape as `ClientChangeRequest` and
`ClientClaimRequest` for the same reason: everything a client sends in is reviewed. Bookings
stay read-only to them — `AppointmentViewSet` still refuses their PATCH and DELETE, and this
does not go round it.

- `approve` takes an optional `start_at`, so Jess can move it to a time other than the one
  asked for. That is the common case, not the exception: the client picks something that
  clashes and she puts them in the next real gap. Mirrors claim approval taking a `client_id`.
- `apply()` **carries the duration over rather than recomputing it.** The length was resolved
  from the booking's services when it was made, and re-running `resolve_slot` would silently
  re-price a slot Jess may have adjusted by hand.
- The app says "request sent", never "cancelled" or "moved". Nothing has changed until she
  approves it, and saying otherwise is how somebody doesn't turn up to a groom that is still on.

**`DogChangeRequest`** is the same review shape for the dog record — Jess's *"Can the owner
have an option to 'suggest changes / update details' about the dog?"*. One deliberate
difference from `ClientChangeRequest`: **`message` is free text and approval applies
nothing**. There is no safe whitelist of dog fields to `setattr` — breed drives pricing and
the preferences carry Jess's own wording — so approving records "dealt with" and she makes
the edit herself; the queue row opens the dog so the suggestion and the form sit side by
side. Ownership of `dog` is checked in the viewset with the same single 403 as
`AppointmentChangeRequest`, so the endpoint cannot probe which dog ids exist. It counts into
`PendingView` and has its own tab on Waiting for you. The client's button is on the dog
profile, in the spot the staff book-bar occupies.

**A client asking for an out-of-hours slot is told so before they send** — Jess: *"if it's
'out of hours' can it come up with a message letting them know"*. The request sheet and the
reschedule flow read `/opening-hours/` and `/closures/` (both already client-readable) and
show her message — likely to be moved or turned down — inline. It warns and never blocks,
same as every rule in `scheduling.py`; a fetch failure or **no hours configured at all**
warns about nothing, because a salon with no hours set must not tell every client they are
out of hours.

## A list arrives whole, or it lies

`MojoPagination` (`api/pagination.py`) is the paginator, and the reason it exists is that
DRF's own ignores `?page_size=` unless `page_size_query_param` names it. The app had asked
for 200 breeds a page since the breed list existed and got 100 back — no error, no `next`
followed, just the first hundred names alphabetically and nothing after. Jess: *"Not all the
breeds are showing on the breed list… I've updated it on the database but not showing on the
app"*. `PaginationTests` pins the parameter. On the Dart side `ApiClient.getAll` walks
`page=` until the server says there is no next, and the reference lists (breeds, medical
notes) go through it, so the server's count is the only figure that decides how much comes
back. It asks by page number rather than following `next`: that URL is built from whatever
host header reached gunicorn, and behind the proxy it is not always one the phone can reach.

## Blocked-out time is a warning for Jess and a refusal for a client

`BlockedTime` (`/api/blocked-times/`, migration `0022`) is a span Jess has taken off the
table — lunch, a vet run, a week away. It is not a `ClosureDay`: it is a *span* rather than
a day, and it is the **one rule in the booking flow that refuses**. Every check in
`scheduling.py` warns because Jess is the one deciding; a client asking for a time she has
blocked out is asking for something that is not on offer, and telling them at the sheet
beats a request that sits in her queue only to be turned down.

- **Staff booking into one get a warning** (`blocked_time_warning`, code `blocked_time`,
  in `booking_warnings`), so she can book over her own lunch without deleting it. The
  diary draws the band **under** the bookings for the same reason — a booking she has put
  there anyway is the thing she needs to reach, and the tap must land on it.
- **A client's request into one is refused** — `blocked_time_refusal()` in both
  `AppointmentViewSet.perform_create` and `AppointmentChangeRequestViewSet.perform_create`
  (a move request, sized to the booking's own length exactly as `apply()` will carry it).
  The refusal names no reason and no duration. The app checks first
  (`_isBlocked` in `my_bookings_screen.dart`) and disables SEND rather than hiding it,
  but the server is the check; the sheet only tests the start instant because the slot's
  length is the server's to resolve.
- **`notes` are staff-only** through `StaffOnlyFieldsMixin` — a client can read *that* the
  time is taken (they need to, or the request sheet keeps offering it) and never why. The
  queryset is deliberately not scoped: every client sees the same span. On the Dart side
  `BlockedTime.notes` is nullable and **null means withheld**, same as every other gated
  field; the band labels itself "Blocked" with nothing after it.
- **Overlap is half-open** (`BlockedTime.overlapping`): a groom ending at 13:00 does not
  clash with a lunch starting at 13:00, or back-to-back slots would refuse.
- **The date filter is by overlap, not start** — a block from Friday 15:00 to Monday 09:00
  is on Saturday's diary. `next_available_slots` clips a block to each day it touches
  (`_clip_to_days`), and the app groups it under every day it covers (`_groupBlocks`),
  with `BlockedTime.minutesOn(day)` doing the clipping in wall-clock minutes so a
  clock-change day draws where the clock says.
- **A blocked-out day gets a red mark on the month grid and the date strip**, and a
  household booked as one visit gets **one** mark, not one per dog — Jess: *"when a Block
  is on a day can it have a little red dot? Also when it's a 'grouped booking' should it
  just show as one dot? So more like clients than dogs"*. `dayMarks()` in
  `timeline_layout.dart` is the rule and both views draw from it, so they cannot disagree.
  A member Jess has given its own length still counts into its visit here: the timeline
  draws it separately so the axis does not lie, but a dot has no axis and the door still
  opened once. Red is the one colour on the diary that never means a dog.
- The form is `blocked_time_form_screen.dart`, reached from the diary's app-bar button —
  its own button rather than a second thing behind the +, which had only just gone back to
  meaning one thing. The band is `widgets/calendar/blocked_band.dart`: hatched grey, not
  a temperament colour, because the left edge of everything else on that axis means a
  handling grade and this is not a dog. `test/blocked_time_test.dart` holds all of it.

## The breed record is a reference sheet that also prices

`Breed` began as three numbers and is now Jess's breed standards record — *"a little snippet of
the whole dog"*: KC group, life span, activity, size, height, weight, what it was bred for,
chest/head/ear/tail shape, colours, typical temperament, technique, and five groom styles.

**`tail_shape` was `head_shape`** until Jess asked for the swap — `head_type` was already
covering the head and the tail had nowhere to go.

`0017` does it in two steps because both one-step versions are wrong. Drop-and-add throws away
what she has typed. A bare rename keeps it and files it under the wrong heading, and a breed
sheet reading *"Tail shape: broad, blocky skull"* is worse than an empty one — the empty one is
honest, and that one is a confident answer to a question nobody asked. Same rule as
`nail_visit_price`. So the `RenameField` carries the column across and `rehome_head_shape` then
moves each value to the field that does mean the head — `head_type` where it is free, `notes`
under its own heading where it is not — leaving `tail_shape` **blank** for her to fill in. That
half does not reverse, and says so.

**`typical_temperament` is free text and nothing seeds it.** Her words off the UK Kennel
Club's pages, and the same rule as `MedicalNote`: this is somebody else's description of a
breed, and text that merely reads plausibly is worse than the blank, because the blank is
honest. There is a test asserting `seed_breeds` writes none. It is about the *breed* — never
read it as a stand-in for `Dog.temperament`, which is the dog in front of you and drives the
booking limits.

**Two of those fields are not decoration.** `size_band` and `coat_type` are the two axes of
`PRICING` in `seed_breeds`. The band was in `BREEDS` all along and was never stored, so the
grid knew it and the model did not; `0016` backfills it for the 224 seeded rows. That is a
one-off in the shape of `0006` and for the same reason — `seed_breeds --overwrite` would fill
it in too, but it also resets price, time and interval, discarding every figure Jess has
edited. Never reach for `--overwrite` to add a column.

**Three of the eight coats are not on the grid.** Hairless, corded and silky/drop are Jess's
additions; her price list covers the other five. They price at whatever she sets and nothing is
guessed — `is_priced_by_the_grid` is false for them and the app says so on the record rather
than showing a figure nobody worked out. Same rule as `nail_visit_price`: an invented price is
indistinguishable from a real one once it is in the table.

Everything descriptive is **free text on purpose**. She is still working out what belongs on
this record, and a fixed option list would be something to work around. The four she did
enumerate — group, activity, size, coat — are choices.

`groom_style_*` pre-fills a new dog's `pref_*` in the dog form via `preference_defaults()`.
**Head maps to face** — the breed record says head, a dog's preferences say face, and a groomer
means the same area; `pref_skirt` has no breed counterpart. It only ever fills *blanks*: picking
a breed must not wipe what a client actually asked for, and a mis-tap on the picker must not
rewrite it. The form says what it filled in, so the words are never mysterious.

## Medical notes are Jess's, not ours

`MedicalNote` is the reference she looks a condition up in — what it means, what to watch for
when grooming, what to do if it happens in the salon. Her idea: *"if medical issue with the dog
you can look up what it means or if you need to take care when grooming"*.

**Nothing is seeded and nothing is written by this codebase, deliberately.** This is veterinary
information, and text that merely sounds right is worse than an empty table because somebody
would act on it. There is a test asserting the table is empty after `seed_breeds`. Every entry
carries a `source`, and one without a source is shown as unattributed rather than as fact —
`isAttributed` in `models.dart`, flagged in amber on the screen and in the admin's list display.

Not on `Dog`: a particular dog's conditions are `Dog.medical_issues` and `Dog.medical_notes`,
staff-gated with the rest of that profile. This is the dictionary, not the record.
`IsStaffOrReadOnly`, because a client reading a general reference harms nothing.

In the app it lives under **More → Medical and Breed Standards**
(`medical_and_breeds_screen.dart`), beside the breed list — both used to close out Settings,
and Jess asked for the move: neither is a setting, they are what she looks things up in
mid-groom.

## Breeds price off a grid, not per breed

Jess sent her real price list on 28 July 2026 (email "Fwd: Data input", three PDFs attached).
She prices by **size band × coat type**, not per breed: five bands (Colossal 45kg+, Large,
Medium, Small, Toy) × five coats (smooth, short double, long double, curly, wire). That grid is
`PRICING` in `api/management/commands/seed_breeds.py`; the 224 rows in `BREEDS` each just name
a cell. Change a price in the grid and every breed in that band follows.

Two things in there are still estimates, and the docstring says which:

- **Which cell a breed sits in.** Her list gives each breed's size band but only *implies* the
  coat by the order she typed them in, and the order breaks down in places — so the coat is our
  reading of the breed. Wrong cell means wrong price.
- **`avg_schedule_weeks`.** Her list has no intervals at all; `SCHEDULE_WEEKS` derives one from
  the coat.

Breeds she didn't list — the poodle crosses, Pug, Jack Russell, Dachshunds, Border Collie,
Golden Retriever — are marked `# not on Jess's list` and their band is a guess.

One breed is deliberately **not** where her list put it: she had **German Spitz** in Colossal
(45kg+, £140), but the Klein is 5-8kg, the Mittel 10-11kg, and the giant variety is the
Keeshond, which she lists separately in Medium. It sits in Medium here, at £70. That is the only
band overridden, and the comment beside it says why.

**`entrypoint.sh` runs `seed_breeds` without `--overwrite` on every boot**, so a price change
in the grid reaches new breeds only. Moving the ones already in the database onto it takes a
one-off `docker compose exec web python manage.py seed_breeds --overwrite` on the host — and
that also discards any edit Jess has made in the app, which is the whole reason it isn't the
default.

Dogs inherit from their breed unless overridden — always read `dog.effective_groom_minutes`,
`effective_price`, `effective_schedule_weeks`, never the bare field, which is null in the
common case.

### A dog's own price can be per hour

Jess: *"can we add a drop down of 'Per Groom' or 'Per Hour' please?"* — `Dog.price_basis`
(`0027`), `GROOM` or `HOUR`, a dropdown beside the price on the dog form. **Every price stored
before it was a whole-groom price**, so `GROOM` is the default and nothing was backfilled.

- **It qualifies `Dog.price` only.** The breed grid is per groom by construction, so a dog with
  no price of its own is per groom whatever the basis says (`is_priced_per_hour`). The form
  says so when "Per hour" is picked over a blank box rather than let it look set.
- **`effective_price` is now the figure on the record, not what a groom costs.** For an hourly
  dog it is the rate. Charge `groom_price` (rate × `effective_groom_minutes`, to the penny) or
  `price_for_minutes(m)` — `resolve_slot`, the Full Groom service line and invoicing from a
  booking all do. Reading `effective_price` as a groom price quotes the hourly rate for a
  four-hour groom, which is the bug this exists to prevent.
- **A groom with no booking is invoiced on the card's `bookable_minutes`** — how long it took,
  Jess's own definition — and the line says "150 min at £30.00/hour". A booked groom still
  bills its `price_quoted`, which was worked out from the rate when it was made; the quote is
  the agreement, same as before.
- `price_per_hour` is sent outright on both dog serializers because the Doguments row never
  sees the raw `price` and so cannot apply the blank-price rule itself. In Dart, `priceLabel`
  is the one place "£30.00 an hour" is spelled.

## Brand

Sampled from the live site, not invented:

- `#01821B` deep green (headings, icons), `#02D42C` bright green (CTAs, **black** label only —
  white fails contrast), `#D2FFD4` pale green (chips, selected cells), `#151515` ink.
- **Playfair Display** for display text, **Montserrat** for UI.
- **The logo is the designer's, not ours.** `assets/logo_dark_green.png` and
  `logo_light_green.png` are the lockup (dog, MOJO & CO, EST. 2025) cropped from the brand
  pack at `~/Projects/mojo-and-co` — see `assets/ATTRIBUTION.md`. Render it through
  `BrandLogo` in `widgets/common.dart`, never a bare `Image.asset`: it swaps colourway with
  the theme (dark green on light, the pale wash on dark — the same swap as the `accent`
  role; the dark green is ~3.5:1 on #121212 and the pale version exists for dark grounds).
  It carries the login and lock screens and the More footer. The app icons on all three
  platforms are the dog mark from the same artwork on white — iOS opaque (Apple refuses
  alpha), Android adaptive (foreground in the 66/108 safe zone) plus legacy, macOS on the
  824/1024 rounded plate. The pack also has SVG, Black and Grey colourways unused so far.
- Buttons: uppercase, weight 700, letter-spacing 3.0, **square corners** — the site rounds
  nothing, and softening it reads as a different brand.

### Light and dark are both first-class

The palette above is the *light* half. Anything whose correct value depends on the background
it lands on is a **role**, not a constant, and lives on `MojoPalette` — a `ThemeExtension` in
`app_colors.dart` read through `context.mojo`:

| Role | Use | Light | Dark |
|---|---|---|---|
| `muted` | captions, inactive icons | `#5E5E5E` | `#B0B0B0` |
| `accent` | brand green for text/icons on the page | `#01821B` | `#02D42C` |
| `tint` | solid pale-green block (avatars, today's cell) | `#D2FFD4` | `#015412` |
| `onTint` | text/icons drawn on a `tint` block | `#01821B` | `#02D42C` |
| `tintWash` | faint band behind a profile header | `#EDFFEE` | `#16301A` |
| `hairline` | borders, dividers, input outlines | `#E2E2E2` | `#2E2E2E` |

Do not reach for `AppColors.inkSecondary`, `surfaceTint`, `hairline`, or bare `primary` as a
foreground in a widget — those are the light values, and using them directly is what made the
app unreadable in dark mode. The deep green in particular is about 2:1 on `#121212`.

**The five temperament colours are a role too**, for the same reason: the badge draws the
grade's name *as text* in its colour on a 12%-alpha wash of itself, and the original three
were only ever checked on white — on the dark scaffold they came out between 3.1:1 and 3.9:1.
Read them through `context.temperamentColour(code)`, never `AppColors.temperamentColor`
directly, which defaults to the light set. An unknown code returns **grey, not the easy
green**: a phone on an older build talking to a newer server would otherwise paint a bitey
dog reassuringly green, and that is how somebody gets bitten.

`AppColors.display()` deliberately leaves its colour **null** so `Text` inherits `onSurface`
from the theme. It used to default to `ink`, which is why the login wordmark and every screen
title were invisible in dark mode — near-black on near-black. Never give it a default again.

`templates/base.html` mirrors the same roles as CSS variables, and its
`prefers-color-scheme: dark` block must override `--green`, `--tint` and `--error` as well as
the neutrals, for exactly the same reason. Every server-rendered page extends it — the intake
form and the password-reset pages both — so a role fixed there is fixed for all of them.

**A selected chip must state its own colours.** `ChipThemeData` set a label colour and no
`selectedColor`, so Material fell back to `colorScheme.secondaryContainer` — a role this scheme
never sets, whose getter then returns `secondary`, i.e. `primaryBright`. In dark mode `onTint`
*is* `primaryBright`, so the label was drawn in exactly the colour of the background behind it:
a contrast ratio of **1.0**, and Jess's *"you can't see the text because the background changes
to the same colour as the text"*. Light mode was 2.5:1, no better. Both states are now stated
outright — unselected is an outline, selected is a filled `tint` block, one label colour reads
on both — and the checkmark stays on, because colour alone should not be what tells you a chip
is selected. The lesson generalises: an unset M3 colour role does not fall back to nothing, it
falls back to *another role*, and that is how two perfectly good palette values end up on top
of each other.

### Big screens are real screens

The iOS build targets iPad (`TARGETED_DEVICE_FAMILY = "1,2"`, all orientations), so every
screen has to survive 1,300 logical pixels, not just a phone. Two rules carry it:

- **`PageBody` in `widgets/common.dart` caps page content at a readable width** (720dp;
  the silhouette editor uses 640 so grid cells stay finger-sized). Every list and form
  screen's `body:` is wrapped in it — and both dog-profile bottom bars, so their buttons
  sit under the content column. It is a **no-op below the cap**: phones and goldens are
  byte-identical. Internally it is `Padding`, deliberately not `Align` + `ConstrainedBox`
  — `Align` without a heightFactor expands to its incoming constraints, and Scaffold
  measures `bottomNavigationBar` against the whole screen height, so the Align version
  grew the book bar to 3,000pt and squeezed the profile body to zero. That is the same
  trap `_bookBar`'s own comment documents; this widget wraps bars as well as bodies, so
  it must add width margins and change nothing else.
- **At `kRailBreakpoint` (840dp, in `staff_shell.dart`) both shells swap the bottom tabs
  for a `NavigationRail`** — in tablet landscape a bottom bar spends the scarcest
  dimension on navigation. The staff timer strips move to the foot of the content area:
  the rail replaces the tabs, not the "a running clock is always visible" rule.

Deliberately **not** capped: the diary (a time axis is the one screen that gets better
with width — week view exists for exactly that), the document viewer, and the fullscreen
photo. The photo grid uses `SliverGridDelegateWithMaxCrossAxisExtent` (140dp) rather than
a fixed 3 columns, so an iPad gets more thumbnails instead of enormous ones. The
server-rendered pages were always fine — `base.html` caps `.wrap` at 680px.
`test/large_screen_test.dart` holds all of this.

`test/theme_test.dart` holds the line: display text must resolve to the theme's colour, and
every role must clear WCAG AA against the surface it is used on. The chip checks resolve
Material's fallbacks rather than asserting the fields are non-null — the bug was a green chip,
not a missing config value, and a null check would have failed with "null" instead of the
ratio that explains it.

### The admin wears the same palette

`api/static/mojo/admin.css`, pulled in by `templates/admin/base_site.html`, which **shadows**
the file of that name inside `django.contrib.admin`. It is almost entirely a redefinition of
Django's own custom properties, because the admin already drives every surface off them.

- **The three-block structure is copied from Django and has to stay.**
  `html[data-theme="light"], :root` / `@media (prefers-color-scheme: dark) { :root }` /
  `html[data-theme="dark"]`. The admin's theme toggle writes `data-theme` on `<html>`, and
  `html[data-theme="dark"]` outranks a bare `:root`, so a light value written only as `:root`
  loses to `dark_mode.css` for anyone who has picked a theme. Every variable `dark_mode.css`
  sets must be set again in **both** dark blocks or its Django-blue value survives.
- **Several variables do two unrelated jobs, and that constrains the value.** `--header-bg` is
  not just the page header, it is the caption bar on every module and inline group, which is
  why the admin keeps a green bar where the web pages use a white one. `--breadcrumbs-fg` is
  reused as a foreground *on* `--primary` by the filter widget, so it cannot be the deep green.
  `--accent` is the wordmark colour **and** the calendar caption's background under text Django
  hardcodes to `#333`, so it has to be the pale tint in dark mode too. Changing one of these to
  suit the surface you are looking at will break the other one somewhere you are not.
- Square corners are one `* { border-radius: 0 !important }`. Django sets a radius in seven
  stylesheets plus a vendored select2, several above any sane specificity — this is a
  deliberate `!important`, not a lazy one.
- `ApiConfig.verbose_name` is what stops the index and every breadcrumb reading **"API"**.

`AdminSkinTests` in `api/tests.py` is the guard, and what it guards is the shadow going stale:
a Django upgrade that restructures the `branding` or `extrastyle` blocks would silently drop
the branding and leave the default blue, with nothing failing until Jess opened it. It also
asserts the stylesheet is somewhere `collectstatic` will find it — `{% static %}` renders a
link to a missing file quite happily, and production has manifest storage and no `runserver`
fallback to cover for it.

## Getting back in is a separate problem from getting in

There is no SMTP configured on the box and there never has been — intake links
have always been pasted into a message by hand. Password recovery follows the same
shape rather than inventing a second one:

- A **superuser** issues a single-use link (More → Logins). The response carries the
  link so it can be sent however suits, and emails it as well when `EMAIL_HOST` is
  set. `EMAIL_ENABLED` is reported to the app so it can say "copy this and send it"
  instead of claiming an email is on its way that nobody will receive.
- The link is returned **exactly once**, in the response that creates it.
  `PasswordResetTokenSerializer` has no field for the token and the admin excludes
  it. A link readable back out of the API is a link a stolen staff session can read.
- A locked-out client asks from the login screen. That creates a
  `PasswordResetRequest` for Jess — **not** an automatic email — and the public
  endpoint answers identically whether or not the identifier matched. Confirming
  "no such account" would make it a way to find out who Jess's clients are.
- Issuing voids the account's outstanding links; using one signs the account out
  everywhere (`sign_out_everywhere()`), because a reset is usually "someone else has my password" and changing
  it alone leaves their session working.
- `IsSuperUser`, not `IsAdminUser`. `is_staff` opens the management surface; handing
  out a reset link takes over an account, so it sits with the `UserProfile`
  capability flags on the superuser side.

**A sign-in is a `DeviceToken`, one per phone.** DRF's own `Token` is one row per *account*, so
signing out on the iPad signed Jess out of the phone in her hand mid-groom. Old shared tokens
still work until their account signs out everywhere, so no update has signed anyone out.
`mojo_backend/urls.py` names the five djoser routes the app uses and nothing else: including
`djoser.urls` whole also publishes account deletion, username changes and an emailed reset that
goes round everything above.

Two traps met on the way:

- **`ScopedRateThrottle` reads its scope off the view on every request**, so a scope
  assigned to a throttle instance in `get_throttles()` is silently discarded and the
  limit never applies. `ForgottenPasswordThrottle` is a subclass with a fixed scope
  instead — putting `throttle_scope` on the viewset would have applied 5/hour to the
  superuser reading the queue as well.
- **Loading the reset page and submitting it use separate throttle scopes**, exactly
  as intake does, and for the same reason.

Usernames exist only in the database — from `createsuperuser` or
`DJANGO_SUPERUSER_USERNAME`. `manage.py accounts` lists them; `manage.py reset_link`
covers the one case the in-app flow cannot, the superuser being the one locked out.

## Biometric unlock is a local gate, not authentication

`local_auth` guards the app, not the API. The token is already in the Keychain /
EncryptedSharedPreferences and is what actually authenticates; a fingerprint prompt
does not re-authenticate against Mojo and Co and cannot revoke anything. What it
buys is that an unlocked phone handed across the salon counter does not show a
client list. Say that plainly rather than implying more.

The preference is **per account**, on `SavedAccount`, so Jess can lock her staff
login while the test client login she flips into all day stays open.

Four things that have to stay true:

- `AuthService.restore()` sets the lock **before** the `/users/me` call and returns a
  placeholder identity built from stored data. Fetching records and then hiding them
  is not a lock.
- `_rememberActive()` carries `biometricsEnabled` across. It runs after every
  successful `/users/me`, including the one right after unlocking, so rebuilding the
  entry without the flag makes the lock work exactly once and then stop silently.
  There is a test for this.
- `switchTo()` prompts for an account that asked for it — otherwise the account
  switcher walks straight past the lock.
- `LockScreen` always offers "Use a password instead". An account behind a check
  that cannot pass, with no escape, is an account nobody can reach again. Turning
  biometrics *on* prompts first for the same reason.

**It locks again after five minutes in the background** (`relockAfter`), not only when the app
is opened cold. The lock is drawn *over* the navigator rather than replacing it, so a half
filled-in form is still there afterwards. Shorter would ask for a finger every time she
answered the phone.

Android needs `FlutterFragmentActivity` (the plugin's prompt is a fragment; on a
plain `FlutterActivity` it builds fine and fails at the first unlock) and iOS needs
`NSFaceIDUsageDescription`.

## The intake form is a web page, not an app screen

`/intake/<token>/` is server-rendered HTML (`templates/intake/`), not a Flutter screen. That is
deliberate: the recipient is a brand-new client who has not signed up for anything and has no
app installed, so a link into the app would be useless to them. The page posts JSON to
`/api/intake/<token>/`, so validation, single-use and expiry all stay in the tested API.

The page inlines `mobile/assets/dog_silhouette.svg` read straight off disk, so the web form and
the app can never drift onto different-shaped dogs. `describe()` in `form.html` and
`describeCell()` in `dog_silhouette.dart` label the same grid and must stay in step.

`/reset/<token>/` is a web page for the same reason, and shares `templates/base.html` with it.

Two things that bite on this page specifically:
- The grid `<rect>`s share the artwork's 2605-unit viewBox, so `stroke-width: 1` renders at
  about **0.12 CSS px** — invisible. They need `vector-effect: non-scaling-stroke`.
- Loading the page and submitting it use **separate throttle scopes**. Sharing one would let
  ordinary reloading exhaust the budget and lock a client out of sending their details.

**A form from somebody already on file updates them; it does not make them twice.** That is the
only kind the app can send, and approving one used to drop the new phone number and duplicate
every dog. `api/intake.py` has the rule: contact details are the owner's, so theirs replace
hers and a blank changes nothing; the dog's record is Jess's, so gaps are filled and anything
that differs is added to the dog's notes under the form's date.

The page is written against Jess's paper Grooming Booking Card, transcribed in
`docs/paper-cards.md` along with the two ongoing record cards. That file is the spec — read it
before changing what the form asks.

## Consent is a row, not a boolean

The paper card carries six disclaimers, "each signed and dated". They are `Consent` rows
against the client (`ConsentKind` in `api/models.py`), not flags on `Client`, for two reasons:
what somebody agreed to **on the day** is the record, and policy wording changes — a boolean
would quietly claim they had agreed to whatever the current text says. Each row stores the
wording it was signed against. Withdrawing agreement is a *new row*; nothing is edited or
deleted, and the admin inline is deliberately read-only.

**A walk-in can have consent recorded too.** For a long time `Consent` rows had exactly one
creation path — intake approval — so a client Jess set up across the counter had no consent
record and no way to get one. `ConsentViewSet` (`/api/consents/`) is that route: staff only,
create-and-read only, `POST`/`GET` and nothing else, so the append-only rule is the HTTP method
list rather than a convention. `signed_at` may be backdated to the date on the paper card but
never forward-dated. **`wording` is stamped server-side from the enum** and ignored on input —
the point of storing it is that a later rewording cannot rewrite what somebody agreed to, and a
caller-supplied string could say anything.

`GET /api/consents/kinds/` serves the six and which are required, rather than the app carrying
its own copy. Same reasoning as the temperament labels: two copies of a string drift, and here
the copy that matters is the one stored against a signature. The app also needs the list
*before* any consent exists — precisely the walk-in case — so it cannot read them off rows.

- **Five of the six are required, `PHOTOS` is not.** It is the only one the card phrases as a
  question, and declining it must still let the form through. `REQUIRED_CONSENTS` is the list.
- **`Client.photo_consent` is nullable and null means "never asked"** — not "no". Anything
  about to publish a photo must treat null as don't. Same rule as the staff-only fields above,
  and `photoConsent` in `models.dart` deliberately does not coerce a missing key to `false`.
  There are tests on both sides.
- **The required set is enforced in `PublicIntakeSubmissionSerializer`, not just in the page's
  JavaScript.** The intake endpoint is public; a disclaimer only the browser checks is not a
  disclaimer.
- Consents ride on the submission as JSON and only become rows at approval, exactly like the
  dogs do — and they keep the *submission's* timestamp, not the approval's.

`templates/intake/policies.html` is page 2 of the card reproduced verbatim, typos and all. It
is a policy document; do not tidy the wording.

On the client profile the **Agreed terms** block sits last, at Jess's request. It is a signed
record rather than something she works from, and in the middle of the page it was pushing the
dogs — the reason she opens a client at all — below the fold.

## One visit record, one card

Jess keeps two paper record cards — "Ongoing Record for Dogs" and "Ongoing Record for Nails /
Flee / Ticks" (`docs/paper-cards.md`). Both land on **`GroomSession`**, told apart by
`visit_type`. One model rather than two because the cards are the same shape and hers are filed
per dog: splitting them would split a dog's history in half. The screen is
`visit_record_screen.dart` — and since her *"I don't think it needs to be a separate thing for
nails/fleas/ticks really"*, it is **one card for every visit**: the type no longer changes what
the screen shows, fleas and ticks are two plain checkboxes on it, and the profile's two add
buttons became one.

**`visit_type` outlives the unified card, on purpose.** It is not presentation: it is what
keeps a twenty-minute nail trim out of `recalculate_average_groom_minutes()` and out of
`apply_to_dog()`. So the card still has to know, and the way it knows matters — a visit
arriving from the timer is a groom by construction and is never asked; editing keeps the
record's own answer; the profile's ADD VISIT passes **null**, which makes the card ask "What
kind of visit" with nothing pre-picked and refuse to save unanswered. Same rule as the intake
form's radios: a pre-picked answer is an answer nobody gave, and here the wrong guess would
quietly shrink the dog's booking length.

The card is not client-facing — `GroomSessionViewSet` is `IsAdminUser` for the whole endpoint,
that is the gate, not field-level masking — **with one deliberate exception**: the groom
report, below.

Things worth knowing:

- **`recorded_minutes` overrides the phase total.** A nails visit runs no timer, and Jess
  sometimes forgets to start one on a groom. `total_minutes` prefers it when set.
- **`apply_to_dog()` refuses a nails visit.** Twenty minutes is how long a nail trim takes;
  writing it to `Dog.groom_minutes` would book the next full groom into a twenty-minute slot.
- **`temperament_observed` deliberately does not write back to `Dog.temperament`.** That field
  drives the per-day booking limits, and one rough afternoon should not silently change how
  many dogs Jess can take.
- **`bathed_well_behaved` is nullable.** "Not bathed" and "bathed and hated it" are different
  things. Same rule as everywhere else here: null is not false, on both sides.
- **`high_velocity_dryer` is nullable too**, at Jess's request — *"can we change to well
  behaved like the bathed"*. It was a switch defaulting to off, so a groom nobody wrote it down
  for was stored identically to one where the dryer was deliberately kept away from the dog,
  and on a dog that will not tolerate one that is the fact worth having. `0017` clears the
  existing `False` values to null, exactly as `0007` did for `is_neutered` and for the same
  reason: not one of them can be told apart from a switch nobody touched.
- **`bathing_notes` and `drying_notes` superseded the yes/no pair on the card** — her next
  message once she had used it: *"Can the bathing and high velocity dryer be option to type as
  not quite as simple as yes or no well behaved"*. Free text (`0021`), blank meaning "not
  recorded". The booleans **stay**: every old card stores its answer there, the app renders an
  old boolean as words ("Well behaved") rather than losing it, and older builds still write
  them. A bathing note entails `bathed` exactly as the boolean did; a drying note deliberately
  entails nothing — "dried off in the crate" is drying without a blow dry. Neither note is on
  the groom report. `shampoo_used` was retired from the card at the same time (*"the shampoo
  used is a bit irrelevant so just get rid of it"*) — the column stays so nothing typed is
  lost, the app no longer shows or sends it.
- **A saved visit finds its booking and marks it done** — `link_to_appointment()`. Jess: *"did
  a 'groom for teddy', set an appointment and then did the timer and managed to add the session
  but wasn't automatically assigned to the appointment?"* It wasn't: `GroomTimerScreen` took an
  `appointmentId` and the only place that opened it never passed one. The match is deliberately
  narrow — it fills a **blank** appointment only (an id she sent is an answer, this is a
  guess), same **local day** only (a groom written up Thursday must not close Tuesday's slot),
  a booking with **no session on it already** (so a nails visit and a groom on the same day
  don't both claim it), an **active** one only, and it marks it completed only once it has
  actually **started**. The app says which booking it landed on rather than leaving her to
  open the diary and check.
- **Closing a booking is offered back.** Marking one off the back of a *different* action is a
  fair inference and a poor thing to do silently, so `link_to_appointment()` leaves the status
  it replaced on `appointment_status_before` — not a column, true of one save — and the app's
  snack carries an UNDO that puts exactly that back. Not a sensible-looking guess: undoing a
  `CONFIRMED` booking as `BOOKED` would quietly lose the confirmation. It is null unless *this*
  save changed something, so a booking that was already done offers no undo for a status
  nobody set. One tap from reversible is what makes it reasonable to do unasked.
- **A health check finding can be marked on the dog from the card.** Jess: *"Is there an easy
  way to add what was found in the health check on grooms to problem areas?"* — MARK AS A
  PROBLEM AREA under the health check opens `ProblemAreaEditor.forDogId` with her notes as the
  reason. It saves there and then rather than waiting for the card's SAVE: a problem area
  belongs to the dog, not the visit. Not offered on a walk-in (`dogId` 0), which has no dog.
- **`final_body` / `final_feet` / `final_tail` are what was *done*.** The `pref_*` fields on the
  dog are what the owner asked for at intake. Do not conflate them.

### A timed groom is not a bookable slot

Jess: *"the 'groom time' is nowhere near the appointment time (which would be how long to book
them in for)"*. It never could be. The timer counts five phases — prep, wash, dry, clip, strip
— and a booking also has to cover the nails, the ears, the hygiene area, the health check and
handing the dog over at both ends. Writing the stopwatch figure straight to `Dog.groom_minutes`
is what booked a 55-minute slot for a 90-minute job, and the *average* did it again by a second
route.

`AppSettings.groom_time_buffer_minutes` is the distance between the two figures, and
`GroomSession.bookable_minutes` is where it lands. **Describe it as "drop-off, collection and
anything done off the clock", never "nails, ears, the health check"** — the first wording
shipped said that, and Jess corrected it: she does the nails and ears inside the timed
phases, so the timer does see them. What the phases genuinely never cover is the handover at
both ends.

- **Null until Jess sets it, and nothing is guessed.** Same call as `nail_visit_price` and for
  the same reason — a buffer this codebase invented would be indistinguishable from one she
  measured, and every booking in the diary would be the wrong length on the strength of it.
  Until she fills it in, behaviour is **byte-identical to before**, which is the property that
  let this ship without moving a single figure already in her diary.
- **Applied at both places a timed total becomes a booking length**: `apply_to_dog()` and
  `recalculate_average_groom_minutes()`. Buffering one and not the other is the same bug behind
  a different door — the override is what she sets deliberately, the average is what creeps up
  on her.
- **Never applied to `recorded_minutes`.** That is her own figure for how long the whole visit
  took, typed in when the timer was not used, so it already includes everything the buffer
  stands for. Adding to it double-counts. `total_minutes` still reports what was *timed* — the
  record card is a record, not a booking estimate.
- **Changing it re-derives every dog's average**, in `AppSettings.save()`, because the averages
  are stored with the buffer already in them. Doing it at read time instead would put a
  settings lookup inside `effective_groom_minutes`, which renders once per row on `Doguments` —
  the N+1 that `average_groom_minutes` was denormalised to avoid in the first place. The
  recompute only fires when the figure actually moved.
- **One figure for the business, not one per dog.** The overhead it covers is handling, not
  coat, so it barely moves between a toy and a colossal. A dog that genuinely differs gets its
  groom time set by hand, which overrides all of this anyway.
- **The phases are shown back.** Every timed groom stored its phase breakdown and displayed
  none of it — the card kept one total and the timer screen was gone by the time Jess looked.
  Her framing is the right one: *"can the 'appointment time' be the 'how long the groom took'
  but the timer is 'actual grooming time' so I can click on it and see the timer?"*. The record
  card now carries both, the timed one opening into Prep / Wash / Dry / Clip / Strip, and the
  dog's visit list leads with the whole-groom figure and names the timed one beside it when
  they differ. The breakdown is read-only: the phases are a measurement, and the figure she can
  change is the one above, which is the one that does anything.
- **`total_minutes` is neither of the two figures she named** and is not what to render. It is
  `recorded_minutes` or the phase sum, with no buffer. Use `bookable_minutes` for how long the
  groom took and `timedSeconds` (Dart, off the timings) for what the stopwatch measured.
- `formatClock` lives in `models.dart` beside `formatDuration`, not in the timer screen. It
  stopped being only the timer's the moment a saved visit showed the same figures back, and
  importing that screen from the record card would be a cycle.
- The timer screen quotes the **bookable** figure on its save button and spells out the sum
  underneath, and the snack afterwards reads `session.bookable_minutes` rather than the
  stopwatch. Saying the wrong one is how the number on the dog becomes a surprise. With no
  buffer set it says so, and names the parts the timer does not count.

### The finishing checklist

Jess: *"can we add a little 'check list' “Nails Clipped, Hygiene Area, Health Check, Ears
Cleaned” with a little box under to fill in why something not done"* — and then, once she had
used it: *"Can it just have tick boxes. 'Health Checked, Nails Clipped, Ears Cleaned, Hygiene
Area, Feet Clipped Out, Bathed, Blow Dried, Usual Groom Carried Out'"*. **Eight flags** (the
second four in `0020`) and `checklist_notes`, in her second message's order — which is also why
the tiles lead with the health check, not the nails. It goes **beyond the paper card**, like
`final_face` before it — the card is the spec for everything else, so the difference is
deliberate.

- **All eight are nullable, and null means the list was never worked down.** Same rule as
  `bathed_well_behaved` and `high_velocity_dryer`, arrived at the same way: a box that starts
  unticked cannot tell "I left the hygiene area" from "I have not been down this list yet", and
  here the first one is the fact worth having — it is exactly what the reason box explains.
- **`nails_done` is one column across both paper cards.** It already existed on the
  nails/fleas/ticks card, and whether this dog's nails were clipped at this visit is one fact.
  Two columns would disagree the first time Jess clipped nails during a groom, and "when were
  Bunny's nails last done" would miss every groom-card answer. `0018` widens it to nullable and
  clears the unasked `False`s on GROOM rows only — on a nails visit a `False` was a real
  answer, so that half does not reverse, and says so.
- **`bathed` and `blow_dried` are filled in by entailment, never guessed.** They sit beside
  `bathed_well_behaved` and `high_velocity_dryer` without repeating them — those record how the
  dog *took* it, these whether it *happened* — and an answer about how the bath went means a
  bath went. `GroomSession.save()` fills a null `bathed` from a non-null behaviour answer and a
  null `blow_dried` from a dryer recorded as *used* (only those directions hold; "dryer not
  used" says nothing about drying), `0020` backfills the same way, the serializer refuses the
  outright contradictions, and the card ticks the pair together in the UI so Jess sees the
  entailment before the server applies it. An explicit answer of hers is never overwritten.
- **The list is uniform tristate on the one card.** The old nails card coerced `nails_done` to
  two-state; the unified card sends the third state for every visit, and the serializer still
  refuses a NAILS visit that names none of nails, fleas or ticks. `fleas_treated` and
  `ticks_removed` stay two-state like the matting flags — the card asks whether it happened, so
  an unticked box is an answer.
- The tile ignores the value Flutter's tristate `Checkbox` hands back and sets its own order:
  not recorded → **done** → not done → not recorded. Flutter's own cycle puts "not done" under
  the first tap, and the common case is the opposite. The subtitle names the state in words,
  because a dash is only obvious once somebody has told you what it means.
- The visit list on a dog's profile summarises **only what was marked not done**. A checklist
  worked straight down says nothing worth a line; the one job she had to leave does.

### The groom report is the owner's window, and a whitelist

Jess: *"The owner should be able to see this"* — the checklist, *"notes from any of the above,
why it was not carried out"*, *"then the temperament of the dog and an anything to note text
box"*. That is `GET /api/groom-reports/`: a **second route over `GroomSession`**, read-only
(`ReadOnlyModelViewSet`, so the write surface is the HTTP method list, same shape as
`ConsentViewSet`), scoped `ClientScopedMixin(client_lookup='dog__client')`, serving the
whitelist in `GroomReportSerializer` — the eight ticks, `checklist_notes`, `fleas_treated` /
`ticks_removed`, the temperament **label** (through `temperament_label()`, never the frozen
enum — the person it describes is reading it), and `notes`. Since 3 Nov 2026 also
`health_check_notes` and the matting flags and `matting_notes` — Jess: *"can the health check
... and where matting found be added"* — and `flea_aftercare` / `tick_aftercare`. Everything
else on the card — sensitive notes, timings, shampoo, equipment — stays behind the staff-only
endpoint, and `test_the_report_is_a_whitelist` pins the exact key set so a new model field has
to be admitted deliberately.

Four things worth keeping true:

- **The staff card marks what the owner can read.** The checklist header, the visit note and
  the temperament caption each say so, and `sensitive_notes` — sitting between two shared
  fields — says "Staff only" outright. Jess writes with a reader now; the boundary belongs on
  the card, not in her memory.
- **The owner's report shows every checklist item, and a blank says "N/A".** It used to show
  answered items only, on the reasoning that "Not recorded" eight times over reads as eight
  worries. Jess asked for the opposite: *"can anything not been ticked off still be shown and
  if left blank just say N/A… reminds clients more on offer"*. "N/A" and not "not done" — a
  blank is a box nobody ticked, and the null-is-not-false rule still holds on this screen.
- **The health check is shown under Jess's disclaimer, verbatim** (`healthCheckDisclaimer` in
  `groom_report_screen.dart`: *"…we are not trained vets and these are simple observations…"*).
  Never render the findings without it. Like `notes` before it, this became owner-visible
  **retroactively**: anything typed in the health check box on an older card is now readable
  by that dog's owner. The staff card now marks the health check and matting as owner-visible.
- **Flea and tick aftercare is Jess's wording, in Settings** (`AppSettings.flea_aftercare` /
  `tick_aftercare`, `0028`), seeded from her draft (*"Ticks, need to keep an eye on bite
  area / Flees, need another flee bath in two weeks…"*) because she said she would write it
  up. The report carries it only when that visit treated fleas or removed ticks — a report
  must not tell somebody to treat their house for fleas nobody found. Blank shows nothing.
- **`notes` ("Anything to note") became owner-visible retroactively.** It had always been on
  the card; anything typed in it before the report existed is now readable by that dog's
  owner. `sensitive_notes` is the box that was always meant for what the owner must not see,
  and it stays staff-only.
- The client sees reports on the dog profile (`_reportsSection`, the client-side counterpart
  of the staff `_visitsSection`), opening into `screens/client/groom_report_screen.dart`.

## Services are a catalogue; ServiceType is still the category

Jess listed thirteen things she does — Full Groom, Nail Clipping, Hand Stripping and the
rest. They are `Service` rows, seeded by `seed_breeds`. A dog carries `default_services`
(what it usually has); an appointment carries `services` (what is being done), and that
drives the length and the quote through `resolve_slot()`.

**`ServiceType` was not replaced by it**, and must not be. It stays as the coarse category
for three reasons: `GroomSession.visit_type` is a *paper-card discriminator* and one model
exists precisely so a dog's history isn't split; `apply_to_dog()` needs something to hang a
guard off; and keeping it makes the whole thing additive — **an appointment with no services
resolves byte-identically to one from before the catalogue existed**, which is the property
that let it deploy ahead of the app build.

Four things that are easy to get wrong:

- **`Appointment.save()` cannot read `self.services`.** On a create there is no pk yet, and
  DRF sets many-to-manys *after* `.save()`. Resolution happens in `apply_service_defaults()`,
  called once the relation exists — from the serializer, from `fill()` in `api/series.py`
  and from the admin's `save_related()`. Miss `fill()` and a standing nail-trim series
  blocks out three hours a fortnight forever.
- **`save()` only defaults on insert.** It used to default on every save, so
  `apply_service_defaults` would carefully work out "no price" and `save()` would immediately
  replace it with the dog's groom price — quoting £50 for an unpriced service.
- **`apply_to_dog()` guards on more than the visit type now.** Before the catalogue a GROOM
  visit was always a whole groom; a 25-minute Tidy Up is one too, and letting that overwrite
  a 105-minute `Dog.groom_minutes` is the old bug in a new coat.
- **Every price and duration seeds blank** except Full Groom, which takes the dog's. Her price
  list covers full grooms only. `get_or_create(code=...)` means a price she sets survives a
  redeploy, and unlike breeds, **`--overwrite` must not touch price or duration** — for breeds
  the grid is her source of truth, for services she is.

`Dog.default_services` is **not** staff-only: it is what the owner asked for, and a client
needs it to request the right kind of booking.

**A booking is re-priced only when the dog or the services change.** Moving it, noting it or
changing its length leaves the quote alone: the quote is what the owner was told.

## A repeating booking is a rule, and only takes back what it made

`BookingSeries` makes ordinary appointments, which Jess then moves, notes and cancels one at a
time. `api/series.py` keeps the two in step. It used to fill 26 weeks once and stop, so a
standing client quietly dropped out of the diary after six months, and editing or stopping one
left every old booking behind.

- **`untouched()` is the whole rule.** An edit or a stop replaces only future bookings still
  exactly as the series made them. One that has been confirmed, cancelled, moved, noted, put in
  a visit, asked about or billed is somebody's decision about that day and stays.
- **`top_up()` runs when staff list the diary**, so nothing has to be scheduled on the host.
  `filled_until` is how far a series has been filled, not the date of its last booking: a
  booking Jess deleted must not be put back.
- **`duration_minutes` null means worked out from the dog and services each time.** The app
  sends it only when she set a length herself.
- The screen is More → Repeat bookings, and a booking that came from one links to it. It sends
  only the fields that changed, and says how many bookings were replaced.

## The groom timer outlives its screen

Jess: *"is it not possible to have the timer running in the background, mostly whilst prep,
clipping or stripping just need to be able to check notes as I figured out today whilst doing
bunny"*. It could not. Every count lived in `_GroomTimerScreenState`, so backing out to read
the dog's handling notes threw the whole groom away without a word — and the notes are on the
screen directly underneath.

`GroomTimerService` (`services/groom_timer_service.dart`) holds it instead, registered as a
singleton in `service_locator`. `GroomTimerScreen` is a view over it, and closing that screen
pauses nothing.

**It holds one session per dog now, and two can run at once.** Jess: *"can it be 'paused' so
once all the 'prep' done on one, the 'prep' for the other can be added? Like I will bath one
and they can 'dry' in the crate for a bit and I will get on with 'bathing' the other dog?"*.
Dogs from one household are groomed interleaved, so `openFor` a second dog **adds** a session
rather than asking what to do with the first — the old held-dog dialog is gone, and with it
the trap where the only button that moved things on threw an hour of timing away. One phase
runs at a time *per dog*; another dog's phase keeps counting. The shell bar shows a strip per
live session and the timer screen offers the other dogs as one-tap switches. Saving or
discarding clears **only that dog's** session (`clearSession`). The persisted blob is now
`{sessions: [...]}` but `restore()` still reads the old single-session shape — the format
changed under phones that may have a groom on the clock, and there is a test for it. The
"disk loses to memory" rule is unchanged and now guards the whole list.

- **Elapsed time is always a wall-clock difference, never a tick count.** A backgrounded app
  stops getting `Timer.periodic` callbacks; `DateTime.now().difference(since)` does not care.
  The ticker exists only to repaint.
- **It persists on every change**, to `FlutterSecureStorage` — already a dependency, and not
  because a running timer is a secret. iOS will kill the app mid-groom while the camera is
  open, and two hours of timing is not something to lose to that. A write that fails is
  swallowed: the in-memory half is what she actually asked for.
- **A phase restored without its start stamp is dropped, not restarted.** Counting it from now
  would read as a phase that had only just begun.
- **A phase running longer than `implausibleRun` (4h) is flagged and never adjusted.** The
  screen says which one and Jess types the real figure in. A number this code invented would
  be indistinguishable from one she measured — the same rule as `nail_visit_price`.
- **Another dog's session is never merged in.** `holdsAnotherDog()`, and the screen asks
  before discarding.
- **A restore landing late must not overwrite a session already opened.** Jess: the timer was
  *"stuck on teddy instead of the actual dog it's meant for"*. Reading the session back off the
  keystore is a round trip the constructor deliberately does not block on, so a screen could
  open the timer for the dog in front of her and have the restore land a moment later and put
  the previous dog back — name, clock and all. Memory is the live session and disk is a
  snapshot of an older one, so **disk loses**, and `GroomTimerService.ready` lets anything that
  decides *which dog* wait for the read first. There is a test that fails without the guard.
- **Switching dogs must not cost a groom.** The way out of "Teddy is still being timed" used to
  be discard or nothing, which is the other half of the same complaint: the only button that
  moved things on threw an hour of timing away, so the honest answer was to back out — and then
  the timer said Teddy for good. The dialog now offers **WRITE UP TEDDY**, which hands that
  session to its own record card, and only clears the timer if the card was actually saved.
- **The groom card opens at any point in the groom, and what is on it stays with the timer.**
  Jess: *"is there a way that I can 'fill out the groom card' whilst doing the groom, so bits
  found in health check I remember to put on"*. It used to open only once there was time on
  the clock, and opening it settled the clock. `GroomTimerSession.draft` is the card's own
  record map, persisted with the timing; `VisitRecordScreen` takes a `LiveGroom` — two
  readings of the phases (`phases` stops nothing, `settle` banks) and a callback every change
  goes through — and knows nothing about the service. Saving from the card finishes the
  groom; the two SAVE buttons on the timer that skip the card carry the draft with them, so
  skipping it never loses it. A card pushed identical content is not a change
  (`_lastSent`), and drafts persist coalesced (`_persistSoon`) rather than per keystroke.
  `test/groom_card_on_the_clock_test.dart` holds it.
- **A note on today's booking pops up when the timer is opened.** Jess: *"just added a note to
  check one of their groins … will it come up and show me the notes? If not would we be able to
  add a pop up for when the groom is"*. It did not: `Appointment.notes` was only ever drawn in
  that booking's own edit form. `widgets/booking_notes.dart` is the rule — **the whole visit's
  notes, not just this dog's**, because the note lives on one dog's booking and a household is
  groomed interleaved; cancelled and completed bookings are left out. It shows once per groom
  (`GroomTimerSession.notesSeen`, persisted, marked only after it is closed) and again if the
  wording changes, and closes by its button rather than a stray tap. The words then stay on the
  timer and on the groom card opened off it — shown there, **never copied onto the card**, whose
  own notes the owner reads. A diary that could not be read says so rather than looking like "no
  notes". The diary marks a booking that has one, and a visit's band is marked if *any* dog in
  it does. It comes up when the timer is opened and at no other time: there is no push in this
  app, so nothing reaches a locked phone.
- Two places show a running timer, because a timer you can walk away from is one that gets
  left on: a bar above the tabs in `StaffShell`, and the timer button in the dog profile's
  book bar, which fills bright green and reads `TIMING · 12:34`. It was a floating button
  until Jess asked for it *"at the bottom next to book a groom"*; the bar's two labels sit in
  a `FittedBox` so a running clock fits an iPhone SE beside BOOK A GROOM rather than
  clipping. The profile matters most — it is the screen she leaves the timer *for*, and a
  pushed route sits over the shell.

## The diary is a time axis, not a list

Jess: *"have it blocked out, as booking in multiple dogs it's a bit hard to continue booking
without seeing the blocked out time for the clash, if you could hold to 'slide' a blocked out
groom up and down"*. `widgets/calendar/` is that, built rather than pulled in.

No package, deliberately. Every candidate imposes its own rounded-corner theming on an app
whose brand rule is square, and — decisively — they expose `onDragEnd(newTime)` as
accept-or-revert, which cannot express *show the server's warnings and move it anyway*.

- `timeline_metrics.dart` — one `scale` drives every dimension. **72dp an hour** at scale 1.0;
  a 20-minute nail visit clamps to `minBlockHeight` (26dp) so it stays tappable, a lie of
  under two minutes of axis. Drags snap to **5** minutes, not 15 — she books 09:10.
- `timeline_layout.dart` — pure, and the part worth testing directly. Overlapping bookings
  form clusters and take lanes by **greedy first-fit**: each takes the lowest-numbered lane
  free by the time it starts. Get that wrong and 09:00–10:00 / 09:30–10:30 / 10:15–11:00 looks
  three deep when it is only ever two. ≤3 lanes cascade at 18dp so the earlier block's leading
  edge stays visible (Jess's "still able to overlap a bit"); beyond that they split evenly.
- **Every child of the day's `Stack` must be `Positioned`.** A `Stack` sizes itself to its
  non-positioned children and only falls back to `constraints.biggest` when it has none — and
  the width arrives *loose*, because a `Column` gives its children loose cross-axis constraints
  unless told to stretch. `_nowLine` used to return a `SizedBox.shrink()` when the time fell
  outside the drawn window; that one 0x0 child took the Stack to **zero width**, so the grid,
  the shading and every hour line painted into nothing. The window ends at 19:00, so this was
  the whole day view going blank on **today only, every evening** — every other date rendered,
  which is exactly what made it read as bad data rather than layout. `week_timeline.dart` had
  already worked this out and says so in its own `_nowLine`; the day view now returns a list
  the same way, and `SizedBox(width: double.infinity)` makes the Stack's width tight so no
  future stray child can do it again.
- **`DayTimeline` takes an injectable `now`, for tests only.** The failing case only existed
  after closing time, and a test that can only fail in the evening passes all morning while the
  bug is still there. `timeline_layout.dart` stays clock-free — the widget is where the clock
  gets in, so that is where the seam is.
- **Today is marked on the date strip with a red border**, Jess's request. A border and not a
  fill, because the fill already means "the day you are looking at" and those are two different
  questions; red because that is what the now-line uses and nothing else on the screen does.
- Dragging is **not** `LongPressDraggable` — its feedback follows the finger in two dimensions
  and cannot snap, so the block floats free then teleports. `Positioned.top` is driven from
  state instead.
- **The day view is a pager, one page per calendar day, and the week view one per
  Monday** — Jess: *"can swiping left and right allow swiping smoothly through the days?"*
  and *"should be able to swipe on the week view too"*. A week turn keeps the selected
  weekday, so swiping on from a Wednesday lands on the next Wednesday. The strip, the chevrons, Today and the
  month grid all go through `_selectDay`, which slides the pager to match (a jump when it
  is more than three days away, so a week is one hop rather than a flick-book). The
  `PageController` is created when the day view is shown and disposed when it is left: a
  re-attached controller goes back to its `initialPage`, not to where it was. **Page
  arithmetic is in UTC** — a local-time day difference from January into summer is an
  hour short and `inDays` truncates it, which put every summer page one day early. Two
  fingers down switches the pager to `NeverScrollableScrollPhysics` so a pinch scales the
  axis instead of half-turning a page. `test/calendar_swipe_test.dart` holds it.
- **Week view is read-only.** At ~49dp columns a two-axis drag is a coin flip between "move to
  Tuesday" and "move 30 minutes", and Jess's own framing splits them: week to see, day to
  slide.

`next_available_slots()` in `scheduling.py` is her "next available appointment". It is the
first code ever to read `AppSettings.booking_slot_buffer_minutes` — that setting existed from
the start with no screen and no reader, which is exactly how it stayed dead; Settings now has
a row for it. It returns `reason: 'no_opening_hours'` when the table is empty, because an
empty list would read as "fully booked" when the real answer is "set your hours up".

**A REQUESTED block in the day view opens a decision sheet, not the edit form** — book it in
(with the same advisory check the queue runs), turn it down, open the booking, or ring. Jess:
*"view the item in the diary, then have the ability to approve/deny it from there?"* — the
diary is where the clash is visible, so the answer is one tap away there. Waiting for you
gained "See it in the diary" buttons that push `CalendarScreen(initialDate:)`, which is why
that screen takes an optional date at all: pushed it shows a back button and lands on the day
in question; as a shell tab nothing passes one.

**A dog leaves the list from its profile, two ways.** Jess: *"there is no way to delete a
dog"*. There was an Active switch inside the edit form and a `DELETE` the server accepted
that nothing in the app called. The profile's overflow menu now offers **Remove from
Doguments** (`is_active` off, one tap to undo, found again under "Show retired dogs") and
**Delete for good**, which cascades bookings, visit records, photos, paperwork and problem
areas — so the dialog names all of that and offers retiring instead. Retiring is the default
answer for a dog that stopped coming; deleting is for one entered by mistake. **The
`is_active` filter in `DogViewSet.get_queryset` applies to the list action only**: the
profile, the photos action and the PATCH that puts a dog back all look it up through the same
queryset, and filtering those too made every retired dog open to "Something went wrong" with no
way back on.

**The booking form carries a paw to the dog's profile** — Jess: *"I thought there was a dog
paw that I could click on individual bookings that took me to the dogs profile?"*. There was,
as the trailing icon on the month view's list rows only; the day and week timelines open the
form, which had no way through. A block on the time axis is too small for a second target
(26dp at a nail trim, and long-press is the drag), so the paw sits in the form's app bar when
editing, one tap on from any block rather than on it.

**Booking a request in at a different time is its own row on that sheet**, not a trip through
the edit form. Jess: *"when a request for a booking comes I want to be able to change the date
and time if needed"*. The sheet, the date-then-time picker and the check-then-book step all
live in `widgets/booking_request.dart` and are shared by the diary and the Waiting for you
queue (tapping a request row there opens the same sheet), so the two places she meets a
request cannot offer different answers. Three things it has to get right:

- **The slot keeps its length.** `Appointment.endIfStartedAt` moves the end with the start
  by the *booked* length (`endAt - startAt`), never `durationMinutes` and never a
  re-resolve — the same rule `AppointmentChangeRequest.apply()` follows on the server, and
  for the same reason: the length may have been adjusted by hand.
- **The check runs against the new time**, not the asked one, and the snack names both when
  they differ. Nothing tells the client, so that line is the prompt to ring them.
- **The edit form still has to be told.** Opening a request there and saving a new time
  leaves it REQUESTED unless the status dropdown moves too, which is a request with a new
  time on it and nothing in the diary. The dropdown now says so under itself. It is not
  auto-promoted: opening a request to fix a note must not book it.

The same gap existed for **move requests**: `approveAppointmentChange` had taken a `start_at`
since the endpoint was written and no screen ever passed one. Tapping a move row in Waiting
for you now offers "Move it to a different time" through the same picker.

**Booking a household together is one visit with one length** — *"usually people book
all their dogs together for a groom"*. Jess grooms a family's dogs interleaved (one in the
bath while another dries in the crate), so the time they are in is neither any one dog's
groom time nor the sum of them; it is a figure of its own. Her ask, once she had used the
first version, was *"if I increase the length of the first dog's booking, increase all the
others by the same"* — the symptom of each dog being sized to its own groom time and the
diary saying the family left at noon when they were there till four. That literal feature
was **not** built: "same owner, same day" is a guess (two separate trips would be stretched
together), it cuts both ways (shortening one to a nail trim would shrink the rest), and it
is a silent side effect of an edit. What was built instead:

- **`BookingGroup`** (`0023`) — identity only, no times of its own — with `Appointment.group`.
  `POST /api/booking-groups/` books every dog from one start to one end **atomically**
  (`bookings: [{dog, services?}]`), or links existing bookings (`appointments: [ids]`).
  Each dog still gets its own booking and its own price: the companions carry no services
  and `apply_service_defaults(force_end=False, force_price=True)` prices them exactly as a
  booking made alone. `PATCH` on the group is `reshape()`: a new `start_at` **shifts every
  active member by the same delta, keeping its own length**; a new `end_at` sets every
  member's end. Cancelled and no-show members are left where they are. Leaving a visit is
  an ordinary `PATCH` of `group: null` on the appointment, not a group operation.
- **The form asks once.** With a companion ticked, the duration field becomes "Visit
  length", starting at the dogs' usual times added up — a starting point, not an answer,
  and `_durationTouched` stops it being overwritten once she has set one. The services
  resize (`_resizeFromServices`) stands down for a visit for the same reason.
- **Propagation is a switch, not a side effect.** Editing one dog of a visit shows "Also
  change the other N dogs in this visit", on by default, and only what actually moved is
  sent (`startMoved` / `endMoved`) — a new end alone must not re-anchor every start.
  Dragging one in the diary asks **MOVE ALL / JUST {dog} / PUT IT BACK** before the check
  runs, and undo reverses whichever she chose.
- **The check leaves the visit out of its own overlap warning** — `exclude_group` on
  `/appointments/check/` and in `booking_warnings`. Dogs booked together overlap on purpose,
  and "Biscuit clashes with Biscuit's brother" is noise that hides the clash that matters.
  The group `PATCH` returns per-dog warnings the same way, prefixed with the name.
- **The diary draws a visit as one band with every name on it** — but only for members with
  exactly the same start and end (`_mergeVisits` in `timeline_layout.dart`, led by the lowest
  id so the choice is stable). A member Jess has made a different length keeps its own block:
  folding a twenty-minute nail trim into a four-hour band would be the diary lying about the
  trim. The block carries a group icon, and **tapping it asks which dog** (`onOpenVisit`,
  a sheet in `calendar_screen.dart`) rather than opening the leading one — the visit is a
  link between bookings and nothing more, each dog keeps its own notes, services, price,
  status and timer, so "open the visit" has to mean one dog's booking and the diary must
  not guess which.
- `group_dog_names` is **staff-only** on the appointment serializer. A household can in
  principle span two client records, and one owner's dogs are not the other's to read.
  Dart: `groupDogNames` nullable, null meaning withheld; read `companionNames`.

- **Bookings made before visits existed are put right in place, never by a migration.** A
  household booked one dog at a time is exactly what "same owner, same day" *looks* like,
  but it is also what two separate trips look like, so nothing links them unasked. Two
  offers instead: the day view shows a banner for any owner with two or more loose
  bookings that day (`householdsBookedSeparately` in `timeline_layout.dart` — `BOOKED`,
  `CONFIRMED` or `IN_PROGRESS` only, not requests and not finished ones) whose LINK AS ONE
  VISIT links them and opens the leading booking's form so the length is one edit away;
  and the edit form of any loose booking lists the owner's other loose bookings that day
  under "Link into one visit", with a switch, on by default, to give them all this
  booking's start and end. Linking by itself moves nothing.

`BookingGroupTests` and `test/booking_group_test.dart` hold all of this.

## Scanned paperwork is not a photo

`DogDocument` is a separate model from `DogPhoto`, and its files live in
`PRIVATE_MEDIA_ROOT` — a **sibling** of `MEDIA_ROOT`, never a child.

Caddy serves `/media/*` with `file_server` and no authentication whatsoever. A dog photo is
low stakes; a scanned intake form carries the client's name, address, postcode, phone,
emergency contact, vet and **signature**, and obscurity fails the moment a URL lands in a
browser history or a screenshot. They go out through a gated download view instead, and the
serializer never emits `file` — a `FileField` would serialise a `MEDIA_URL` path that 404s but
still discloses the layout.

Uploads are checked by **magic bytes, not the browser's content type**, SVG is refused
outright (scriptable, and inline rendering would be stored XSS on the API's own origin), and
`upload_to` produces a random token so the filename cannot leak a client's name into a log.

Three deployment facts:

- `docker-compose.prod.yml` mounts `./private-media` and Caddy must **not**.
- `.dockerignore` excludes it, and that is load-bearing. `Dockerfile` ends in `COPY . .`, and on
  the host the build context *is* the directory the compose file bind-mounts out of — so without
  it every image layer carries the scanned forms, which is the same disclosure the sibling
  directory, the gated view and the random `upload_to` token all exist to prevent.
- `tools/backup.sh` covers it. It used to be backed up by nothing at all: the pre-deploy dump was
  database only. The same script covers `media/` and `.env` — a good SQL dump cannot bring the
  app back without the secret key and database password.

`.dockerignore` excludes `mobile/build|.dart_tool|ios|android|test` but **not `mobile/assets/`**,
because `load_silhouette_svg` reads `dog_silhouette.svg` off disk **at runtime**. Excluding
`mobile/` wholesale fails silently — the loader catches `OSError` and returns `''`, so the intake
page renders with no dog and nothing in the log. Listed as individual subdirectories rather than
`mobile/` plus a `!` re-inclusion for exactly that reason.

**Deleting the record deletes the file** (`api/signals.py`), after the transaction commits.
Django does not do this, so a deleted photo stayed on its public link and a deleted scan stayed
in `private-media`. What was left from before is listed by `manage.py orphaned_files`, which has
no delete option on purpose.

One trap found by its own test: **DRF turns a missing boolean into `False` for multipart form
data.** `visible_to_client` arrived `False` on every upload, so every document Jess filed would
have been invisible to the client — silently, and the opposite of the point.
`AbsentMeansDefaultBooleanField` exists for that.

## Invoice numbers are the server's, and the app has a timeout

**`Invoice.number` blank means "allocate the next one"** — `Invoice.next_number()`, MAX+1 over
`INV-####`. The app used to send `INV-${millisecondsSinceEpoch % 100000}`: sequential-*looking*
and nothing more. It did not sort, could not be read down a phone, told a client nothing, and
modulo a timestamp it could collide with an existing number and fail the unique constraint in
front of Jess. A number she types herself is still honoured, and only `INV-`-shaped ones count
towards the sequence, so a one-off written on a paper receipt ("2026-04-CASH") sits alongside
without shifting the counter.

Deleting a *draft* frees its number again, and that is correct rather than a gap: only a draft
can be deleted at all (`perform_destroy`), and a draft has never been sent, so nobody has been
quoted it. Anything sent or paid must be voided instead, precisely so its number stays used up.
`save()` retries on `IntegrityError` because read-then-write races, and the unique index is the
real guarantee.

**A finished groom card prepares one draft** (`api/invoicing.py`). One household visit for one
owner is one invoice with a line a dog. The line names the services, not always "Full groom". A
nails visit is billed at `nail_visit_price`, or says "Price needed" when that is not set.
**One booking is on one live invoice**: `InvoiceSerializer` refuses a second, and voiding the
first frees it. Grooms nothing was prepared for are `?uninvoiced=1`, listed on the Invoices
screen.

**`ApiClient` now has a timeout** (20s, 90s for uploads and downloads). There was none, and the
failure it left open is the likeliest one here: a phone that has drifted out of range of the
salon wifi holds the socket open rather than refusing, so the future never completed — and every
screen is `_loading = true` until its fetch returns. A spinner that never resolves, with no way
out but force-quitting. A timeout surfaces as `NoConnectionException`, the same as an outright
refusal, because from the user's side they are the same thing.

`MojoNetworkImage` in `widgets/common.dart` wraps `cached_network_image`, which had been in
`pubspec.yaml` the whole time and was imported by nothing. **Only for `MEDIA_URL` images** —
dog photos, served by Caddy directly. Scanned paperwork goes through the gated download view and
`ApiClient.getBytes`, and must never be pointed at it.

## A nails visit is not priced off the breed grid

`ServiceType` on `Appointment` splits `GROOM` from `NAILS`. The grid in `seed_breeds.py` prices
full grooms only, and **Jess's price list has nothing for a nail trim at all** —
`AppSettings.nail_visit_minutes` and `nail_visit_price` carry it instead.

**Both are null until she sets them in Settings → Nails, fleas and ticks, deliberately.** A
made-up default is indistinguishable from a real figure once it is in the database, and a wrong
price on an invoice is worse than a blank to fill in. So:

- `price_quoted` stays **null** on a nails booking until she has set one; nothing invents it.
- `unpriced_service_warning()` in `scheduling.py` warns that it isn't set. It is a *warning* —
  the booking still goes through, same as every other rule in that file.
- `FALLBACK_NAIL_VISIT_MINUTES` (20) exists only so an unset slot has *some* length; a
  zero-minute block would be invisible in the diary. It is never used as a price.
- On the Flutter side both are `int?`/`num?` and the screen shows "Not set". Never render a
  null as a price.

`Appointment.save()`, `booking_warnings()` and `/api/appointments/check/` all branch on the
service type. Miss one and a nail trim blocks out three hours and quotes £80.

## The silhouette grid

Problem areas are stored as cell references over a fixed **12 × 8** grid on a side-profile dog
silhouette (`r{row}c{col}`, zero-indexed from the top-left). The dog is `mobile/assets/
dog_silhouette.svg`, rendered with `flutter_svg` and tinted at render time, so swapping it for
a different outline means replacing the file rather than regenerating code — see
`mobile/assets/ATTRIBUTION.md`.

`kGridColumns`/`kGridRows` in `mobile/lib/widgets/dog_silhouette.dart` **must** stay in step
with `ProblemArea.GRID_COLUMNS` / `GRID_ROWS` in `api/models.py`, which validates incoming
references. Changing either invalidates every problem area already stored.

The frame uses the artwork's own aspect (`kSilhouetteAspect`, 2605:1661.7) rather than 3:2, so
the dog fills the width instead of sitting letterboxed. Cells come out at about 1.05:1.

Unit tests can pass while the artwork fails to load or sits misaligned, so
`test/silhouette_golden_test.dart` renders it and compares pixels, in light and dark. After
deliberately changing the artwork or the grid:

```bash
cd mobile && flutter test --update-goldens
```

Then **look at** `test/goldens/*.png` before committing — that is the only check that the dog
still reads as a dog and the grid still lands on the right anatomy. Never run
`--update-goldens` to make a red test go green: a missing asset renders as a bare grid with no
error, and regenerating would bake the dogless version in permanently. The
`the artwork is actually painted` test is a golden-independent backstop against exactly that.

Cells come out around 26 x 25dp on a phone, under the 44-48dp both platforms recommend for a
touch target, so **dragging paints** across cells rather than requiring a separate accurate tap
each. The gesture uses `DragStartBehavior.down`; the default reports the position *after* the
~18dp touch slop, which skips the cell the user actually pressed. Cells accumulate in the
widget's own state during a drag, because several pointer moves can land in one frame and
reading the parent's selection each time would drop all but the last.

## A push to main is the backend deploy

`.github/workflows/deploy.yml` SSHes into the Hetzner host and runs `./deploy.sh --yes`
after the `Tests` workflow goes green. Same shape as `luma-tech-solutions` on the same
box, deliberately — one pattern to learn rather than two. `./deploy.sh` by hand still
works and is still the first-deploy path.

**CI runs on Postgres 16 with `requirements-prod.txt`**, because SQLite accepts things Postgres
refuses. To do the same locally, set `DATABASE_URL`. The pins no longer match p4td: the shared
versions had over a hundred published advisories, and p4td still needs the same update.

Four things about it that are not obvious:

- **The gate is `workflow_run` on the whole `Tests` workflow**, not a copy of its backend
  job. A second copy of the test setup is a second thing to keep in step. The price is
  that a red *mobile* job blocks a backend deploy too, because `workflow_run` cannot wait
  on one job — `workflow_dispatch` is the escape hatch when you need to ship past a
  failing golden test.
- **`deploy.sh` must never `read` from a stdin it doesn't own.** CI pipes the remote
  script in over SSH, so the low-memory prompt's `read` would have swallowed the next
  line of the deploy and carried on with a mangled one. It now takes `--yes`, and
  refuses outright when stdin is not a terminal rather than reading anyway.
- **The health check needs `X-Forwarded-Proto: https` to mean anything.**
  `DJANGO_SECURE_HTTPS` turns on `SECURE_SSL_REDIRECT`, and `curl -f` does *not* fail on
  a 3xx, so the old check passed on the redirect alone — true of a container that boots
  and then 500s on every request. It now matches the `{"status": "ok"}` body. The smoke
  test also runs `migrate --check` in the web container, because neither `/api/health/`
  nor the admin login page touches the database and both would pass with Postgres down.
- **Rollback restores the code, not the database.** It `git reset --hard`s to the
  recorded SHA and redeploys — `reset`, not `checkout`, so the clone stays *on* main and
  the next push fast-forwards instead of merging into a detached HEAD. `entrypoint.sh`
  runs `migrate --noinput` on every start, so a failed deploy can leave a new schema
  under old code. `tools/backup.sh` runs into `/root/backups/mojo-dog-grooming` before
  every deploy (30 of each artefact kept) and has to be restored by hand.
- **`docker compose exec -T` will eat the deploy script.** The remote half is piped into
  `bash -se` over SSH, so stdin *is* the rest of the script — and `exec -T` hands the
  container that same stream. Both call sites (`pg_dump` in `tools/backup.sh`, `migrate
  --check` in the workflow) redirect `< /dev/null`. Without it the deploy half-runs, which
  is the same trap `deploy.sh` already documents for `read`.
- **The deploy is pinned to the tested commit.** `deploy.sh --ref <sha>` is passed
  `workflow_run.head_sha`; a bare `git pull origin main` takes whatever main is *now*, so
  two pushes in quick succession deploy the second, untested commit while reporting the
  first one's test result. Without `--ref` (by hand, or `workflow_dispatch`) it still pulls.

**Backups: two things that are still not true.** They live on the same disk as the live
Postgres volume, so one disk failure takes the data and every backup together — off-site
needs a destination and is deliberately not invented. And **no restore has ever been
rehearsed**, which means this is an untested backup. The procedure is at the foot of
`tools/backup.sh`. Backing up only on deploy also leaves a quiet fortnight a fortnight
behind, which is what the nightly cron in that header is for.

**Nothing was watching production before `SENTRY_DSN`.** A push to main deploys unattended,
so an unhandled 500 went to gunicorn's stdout, sat in `docker logs`, and surfaced when Jess
phoned. `sentry-sdk` is in `requirements-prod.txt`, not `requirements.txt`, because nothing in
dev needs it, and settings.py never imports it without a DSN. `send_default_pii` is **off and must stay off**: this app is almost
entirely personal data, and attaching request bodies and user details to every event would
copy Jess's client list to a third party by a different route.

## A tag is the release

Pushing to `main` goes to TestFlight. Pushing a `v1.0.0` tag goes to customers —
Xcode Cloud builds it, `.github/workflows/release.yml` waits for the upload to finish
processing, writes "What's New" from `CHANGELOG.md`, and submits for review with
`releaseType: AFTER_APPROVAL`. Cut one with `./tools/release.sh`; the full setup is in
`RELEASING.md`.

Three things about this that are not obvious:

- **The version users see comes from `pubspec.yaml`**, through `$(FLUTTER_BUILD_NAME)`
  in `Info.plist`. `MARKETING_VERSION` in the Xcode project is on the *test* target and
  ships nothing, so changing it there looks right and does nothing. Nothing has been
  released to the App Store yet; whatever `pubspec.yaml` says when the first tag is cut
  is what customers see for good, because App Store Connect will not take a version
  string below one already out.
- **Build numbers are minutes since 2026-01-01, not `CI_BUILD_NUMBER`.** That variable
  counts per Xcode Cloud workflow, so the TestFlight and Release workflows each start at
  1 and collide, and Apple rejects a build number it has seen before for a version.
- **Submission runs on a Linux runner, not in Xcode Cloud.** A fresh upload sits in
  PROCESSING for minutes to half an hour and nothing can be attached to a version until
  it finishes. Xcode Cloud bills that wait and times out.

The tag, `pubspec.yaml` and the `CHANGELOG.md` heading must agree — both CI scripts stop
rather than ship a binary whose version contradicts its tag.

**Android ships to Play internal testing on every push to main that touches the app**, through the Android release bundle workflow, signed with an upload key whose original lives outside the repo — see RELEASING.md → Google Play. The package is `uk.co.mojoandco.app`, permanent on Play; `build.gradle.kts` falls back to the debug key when there is no `key.properties`, and the workflow refuses to hand over a bundle signed that way.

**Store screenshots are a workflow, not an afternoon.** `.github/workflows/
store-screenshots.yml` (manually triggered) drives the real app on an iPhone 17 Pro Max
sim, an iPad Pro 13" sim and a Pixel 7 emulator, signed in as a demo **client** account,
and shoots the client screens — see `mobile/SCREENSHOTS.md` for the secrets it needs and
`mobile/integration_test/screenshots_test.dart` for the walkthrough. Copied from p4td's
pipeline deliberately, hard-won quirks included (the purge-before-deliver, the duplicate
reconcile, `SCREENSHOT_OUT` as step-level env). Three things that must stay true: the demo
login is a client and **never staff** — the credentials sit in GitHub secrets and will go
to App Review, and a staff login is Jess's whole client book; `manage.py seed_demo_data`
is idempotent and touches nothing outside the `MOJO-DEMO` client; and the `upload` input
defaults to **false** — until the ASC/Play secrets exist the PNGs land as workflow
artifacts and nothing else is attempted. `mobile/.flutter-version` pins the same 3.41.9 as
ci.yml, and `pubspec.lock` was regenerated on exactly that version when `integration_test`
was added.

**macOS builds exist but have never been compiled.** `mobile/macos/` was scaffolded so the
app can run as a real desktop app (same bundle id as iOS, window opens at 1100×800 so the
rail layout shows, minimum 400×600). Three things worth knowing:

- **The sandbox entitlements are load-bearing and live in both files.**
  `network.client` (no sockets at all without it, and the failure is a silent connection
  error), `files.user-selected.read-only` (image_picker on macOS is an open panel, and the
  powerbox grants nothing undeclared), and the keychain group for `flutter_secure_storage`.
  An entitlement present only in `DebugProfile.entitlements` is a release build that cannot
  reach the API, so both it and `Release.entitlements` carry all three.
- **There is no camera on macOS**, so the two "photograph it / choose from photos" sheets
  ask `ImagePicker().supportsImageSource(ImageSource.camera)` and skip straight to the file
  dialog when it says no — asked of the plugin, not the platform. `mapUris` treats macOS
  like iOS (Apple Maps first; macOS has no `geo:` handler either), pinned in
  `test/contact_actions_test.dart`.
- **Nothing distributes it.** Xcode Cloud builds iOS only; there is no signing, notarising
  or Mac App Store setup, and none is invented — running it on a Mac is
  `flutter run -d macos` from the repo, which also happens to be the first machine that
  can *compile* it: the target was scaffolded and configured on Linux, where `flutter build
  macos` cannot run. Verify there before claiming it works.

## Typing is not thrown away

`UnsavedChangesGuard` in `widgets/common.dart` asks before a form with changes on it is left. It
compares the form's own save body with what it opened as, so opening a record to look at it
never costs a question. The dog, client, breed and visit forms have it; a card on the clock does
not, because the timer keeps that one. `trySave()` beside it is for a switch or one-box prompt
with no form to stay on: a failure there used to say nothing.

**Offline grooms upload past a stuck one.** One the server refuses is marked with why and waits
for RETRY or DELETE in Saved grooms; the rest carry on.

**Lists are pinned on query count** (`api/test_review_speed.py`): a longer list must not cost
more queries. A new serializer field that reads a relation needs the matching prefetch.

## Host constraints

The Hetzner box runs eleven projects in under 4 GB. `docker-compose.prod.yml` sets `mem_limit`
on both containers and gunicorn runs 2 workers for that reason. `deploy.sh` refuses to build
below 500 MB free. Don't raise these without checking `free -m` first.
