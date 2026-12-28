import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../constants/app_colors.dart';
import '../../models/models.dart';
import '../../services/auth_service.dart';
import '../../services/data_service.dart';
import '../../services/groom_timer_service.dart';
import '../../services/service_locator.dart';
import '../../widgets/common.dart';
import '../../widgets/offline_status.dart';
import '../../widgets/contact_actions.dart';
import '../../widgets/dog_silhouette.dart';
import '../client/groom_report_screen.dart';
import 'booking_form_screen.dart';
import 'breed_detail_screen.dart';
import 'dog_bookings_screen.dart';
import 'client_profile_screen.dart';
import 'dog_form_screen.dart';
import 'document_viewer_screen.dart';
import 'dog_photos_screen.dart';
import 'groom_timer_screen.dart';
import 'problem_area_editor.dart';
import 'visit_record_screen.dart';

class DogProfileScreen extends StatefulWidget {
  const DogProfileScreen({super.key, required this.dogId});

  final int dogId;

  @override
  State<DogProfileScreen> createState() => _DogProfileScreenState();
}

class _DogProfileScreenState extends State<DogProfileScreen> {
  final _data = getIt<DataService>();
  final _timer = getIt<GroomTimerService>();
  final _isStaff = getIt<AuthService>().isStaff;

  Dog? _dog;
  List<DogPhoto> _photos = const [];
  List<DogDocument> _documents = const [];
  List<GroomSession> _visits = const [];

  /// The owner-visible slice of the visit records, for a client login only —
  /// staff read the full cards through [_visits] instead.
  List<GroomReport> _reports = const [];
  String? _nextGroomDue;

  /// The server's wording for how [_nextGroomDue] was arrived at — "8 weeks
  /// after 12 Jun 2026". Shown beside the date so the figure is never a
  /// mystery, the same reasoning as `_groomTimeBasis` below.
  String _nextGroomDueBasis = '';

  /// The dog's next booking in the diary, or null when nothing is booked.
  ///
  /// Kept apart from [_nextGroomDue] rather than folded into it: one is a
  /// slot Jess has actually put in the diary and the other is arithmetic on
  /// the grooming interval. They answer different questions and are wrong to
  /// show under one heading — see the Groom section for why.
  Appointment? _nextBooking;

  /// Whether the diary was actually read. A failed fetch must not render as
  /// "nothing booked" — that is the one wrong answer on this row, because it
  /// is the answer Jess would act on by booking the dog in twice.
  bool _nextBookingChecked = false;
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final dog = await _data.getDog(widget.dogId);
      final photos = await _data.getDogPhotos(widget.dogId);
      // Clients see only what Jess has marked visible; the server filters
      // that in the queryset, so this call is safe either way.
      var documents = const <DogDocument>[];
      try {
        documents = await _data.getDogDocuments(widget.dogId);
      } catch (_) {
        // Paperwork is a nice-to-have on this screen, not the point of it.
      }
      String? due;
      var dueBasis = '';
      Appointment? nextBooking;
      var nextBookingChecked = false;
      var visits = const <GroomSession>[];
      var reports = const <GroomReport>[];
      if (!_isStaff) {
        try {
          reports = await _data.getGroomReports(widget.dogId);
        } catch (_) {
          // The reports are history, not the profile — same as the visit
          // cards on the staff side.
        }
      }
      if (_isStaff) {
        try {
          final suggestion = await _data.getSuggestedNextGroom(widget.dogId);
          due = suggestion.dueDate;
          dueBasis = suggestion.basis;
        } catch (_) {
          // A missing suggestion is not worth failing the whole screen for.
        }
        try {
          nextBooking = await _loadNextBooking();
          nextBookingChecked = true;
        } catch (_) {
          // Same again. The row says "not checked" rather than "nothing
          // booked" when this fails — see `_groomingSection`.
        }
        try {
          visits = await _data.getGroomSessions(widget.dogId);
        } catch (_) {
          // Same again — the record cards are history, not the profile.
        }
      }
      if (!mounted) return;
      setState(() {
        _dog = dog;
        _photos = photos;
        _documents = documents;
        _visits = visits;
        _reports = reports;
        _nextGroomDue = due;
        _nextGroomDueBasis = dueBasis;
        _nextBooking = nextBooking;
        _nextBookingChecked = nextBookingChecked;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  /// The soonest booking this dog still has ahead of it.
  ///
  /// From midnight this morning rather than from now, matching `dogs_due` on
  /// the server: a groom is not written up until it is written up, so a
  /// booking that has already started this morning is still this dog's next
  /// one as far as anybody standing in the salon is concerned.
  ///
  /// Cancellations and no-shows are skipped. A cancelled slot is precisely
  /// when a dog needs booking again, so reporting it as "next booking" would
  /// be the app arguing that the work is in hand.
  Future<Appointment?> _loadNextBooking() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final bookings = await _data.getAppointments(dogId: widget.dogId, from: today);
    final upcoming = bookings.where((b) => !b.isCancelled).toList()
      ..sort((a, b) => a.startAt.compareTo(b.startAt));
    return upcoming.isEmpty ? null : upcoming.first;
  }

  @override
  Widget build(BuildContext context) {
    final dog = _dog;
    return Scaffold(
      appBar: AppBar(
        title: Text(dog?.name ?? 'Dog'),
        actions: [
          if (_isStaff && dog != null) ...[
            IconButton(
              icon: const Icon(Icons.edit_outlined),
              tooltip: 'Edit',
              onPressed: () async {
                final saved = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(builder: (_) => DogFormScreen(dog: dog)),
                );
                if (saved == true) _load();
              },
            ),
            // Jess: "there is no way to delete a dog". There was an Active
            // switch inside the edit form and a DELETE the server accepted
            // that nothing in the app called. Two ways off the list, both
            // here where the dog is: retiring keeps everything and is one
            // tap to undo; deleting is for a dog entered by mistake, and
            // takes its whole history with it, so the dialog says what.
            PopupMenuButton<_DogAction>(
              tooltip: 'More',
              onSelected: (action) => switch (action) {
                _DogAction.retire => _setActive(dog, false),
                _DogAction.restore => _setActive(dog, true),
                _DogAction.delete => _deleteDog(dog),
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: dog.isActive ? _DogAction.retire : _DogAction.restore,
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      dog.isActive ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                    ),
                    title: Text(dog.isActive ? 'Remove from Doguments' : 'Put back on Doguments'),
                    subtitle: Text(
                      dog.isActive
                          ? 'Keeps everything. Found again under "Show retired dogs".'
                          : 'Back on the main list.',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: _DogAction.delete,
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.delete_outline, color: AppColors.error),
                    title: const Text('Delete for good', style: TextStyle(color: AppColors.error)),
                    subtitle: const Text(
                      'Bookings, visit records, photos and paperwork go with it.',
                      style: TextStyle(fontSize: 11.5),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
      // Booking the next groom and timing this one sit together along the
      // foot of the page — Jess: *"can you move Time a groom to the bottom
      // next to book a groom?"*. The timer was a floating button over the
      // bottom-right, which is where it fought the bar and covered the last
      // line of whatever section was open. Booking is the thing she reaches
      // for straight off a dog's profile, and it used to mean backing out to
      // the diary and searching for the dog again.
      //
      // A client gets the suggestion bar in the same spot instead — their
      // side of "can the owner have an option to suggest changes / update
      // details about the dog?".
      bottomNavigationBar: dog == null
          ? null
          : _isStaff
              ? _bookBar(dog)
              : _suggestBar(dog),
      body: PageBody(child: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? ErrorRetry(error: _error!, onRetry: _load)
              : _content(dog!)),
    );
  }

  Widget _content(Dog dog) {
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 100),
        children: [
          const OfflineStatus(),
          _header(dog),
          if (_isStaff) _temperamentSection(dog),
          _groomingSection(dog),
          _preferencesSection(dog),
          _healthSection(dog),
          if (_isStaff) _problemAreasSection(dog),
          _photosSection(dog),
          _documentsSection(dog),
          if (_isStaff) _visitsSection(dog),
          if (!_isStaff) _reportsSection(),
          if (dog.client != null) _ownerSection(dog.client!),
          _notesSection(dog),
        ],
      ),
    );
  }

  /// The bar under the profile carrying "book a groom".
  ///
  /// Left-aligned with a wide gap on the right: the timer FAB floats over that
  /// corner, and a button underneath it can't be tapped.
  Widget _bookBar(Dog dog) {
    return SafeArea(
      child: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: context.mojo.hairline)),
          color: Theme.of(context).colorScheme.surface,
        ),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        // A Row, not an Align. `Align` without a heightFactor expands to its
        // incoming constraints, and Scaffold measures bottomNavigationBar with
        // the whole screen height available — so the bar grew to fill the
        // screen and left the profile itself zero pixels tall. The dog's
        // details vanished, silently: no exception, no overflow stripe, just
        // this button and an empty page. A Row takes its height from its child.
        //
        // PageBody so the buttons sit under the profile's own column on a
        // tablet rather than in the far corners of the screen.
        child: PageBody(child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () async {
                  final saved = await Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => BookingFormScreen(
                        initialDate: DateTime.now(),
                        initialDogId: dog.id,
                      ),
                    ),
                  );
                  if (saved == true && mounted) {
                    showSnack(context, 'Booked in.');
                  }
                },
                child: _barLabel(Icons.event_available_outlined, 'BOOK A GROOM'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(child: _timerButton(dog)),
          ],
        )),
      ),
    );
  }

  /// The timer's half of the bar. It says what the clock is on rather than
  /// just "time a groom" — the notes are on this screen and the timer is what
  /// Jess leaves to read them, so a running clock has to be visible from
  /// here, and it fills in bright green when it is.
  Widget _timerButton(Dog dog) {
    return ListenableBuilder(
      listenable: _timer,
      builder: (context, _) {
        // This dog's own clock, not whichever dog happens to be running —
        // the service holds one session per dog.
        final session = _timer.sessionFor(dog.id);
        final timing = session != null && session.hasTime;
        Future<void> open() async {
          await Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => GroomTimerScreen.forDog(dog)),
          );
          if (mounted) _load();
        }

        if (timing) {
          return ElevatedButton(
            onPressed: open,
            child: _barLabel(Icons.timer, 'TIMING · ${formatClock(session.totalSeconds)}'),
          );
        }
        return OutlinedButton(
          onPressed: open,
          child: _barLabel(Icons.timer_outlined, 'TIME A GROOM'),
        );
      },
    );
  }

  /// Icon and label, shrunk together rather than wrapped or clipped when two
  /// of them share a phone's width — a clock reading "TIMING · 1:23" cut to
  /// "TIMING · 1…" is worse than a slightly smaller one.
  Widget _barLabel(IconData icon, String text) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 8),
          Text(text),
        ],
      ),
    );
  }

  /// The owner's counterpart of [_bookBar]: ask for the record to be updated.
  ///
  /// A suggestion, not an edit — the dog stays read-only to them, and nothing
  /// changes until Jess has read it and made the edit herself. Same review
  /// rule as everything else a client sends in.
  Widget _suggestBar(Dog dog) {
    return SafeArea(
      child: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: context.mojo.hairline)),
          color: Theme.of(context).colorScheme.surface,
        ),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: PageBody(child: Row(
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.edit_note_outlined, size: 18),
              label: const Text('SUGGEST AN UPDATE'),
              onPressed: () => _suggestUpdate(dog),
            ),
          ],
        )),
      ),
    );
  }

  Future<void> _suggestUpdate(Dog dog) async {
    final message = TextEditingController();
    final send = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          left: 16, right: 16, top: 16,
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Update ${dog.name}\'s details',
                style: Theme.of(sheetContext).textTheme.headlineSmall),
            const SizedBox(height: 6),
            Text(
              'Tell Mojo and Co what has changed — a new vet, neutered since, '
              'how you would like the groom. They will update the record.',
              style: TextStyle(fontSize: 12.5, color: sheetContext.mojo.muted),
            ),
            const SizedBox(height: 16),
            MojoTextField(
              controller: message,
              decoration: const InputDecoration(labelText: 'What should change?'),
              maxLines: 4,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: () => Navigator.pop(sheetContext, true),
              child: const Text('SEND SUGGESTION'),
            ),
          ],
        ),
      ),
    );

    final text = message.text.trim();
    message.dispose();
    if (send != true || !mounted) return;
    if (text.isEmpty) {
      showSnack(context, 'Say what you would like changed.', isError: true);
      return;
    }
    try {
      await _data.suggestDogChange(dogId: dog.id, message: text);
      if (!mounted) return;
      // "Sent", never "changed" — nothing moves until Jess reviews it, and
      // saying otherwise is how somebody believes the record already reads
      // the way they asked.
      showSnack(context, 'Sent. Mojo and Co will update ${dog.name}\'s record.');
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
    }
  }

  Widget _header(Dog dog) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
      color: context.mojo.tintWash,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 76,
            height: 76,
            color: context.mojo.tint,
            alignment: Alignment.center,
            child: dog.profileImage != null && dog.profileImage!.isNotEmpty
                ? MojoNetworkImage(url: dog.profileImage!, width: 76, height: 76)
                : Text(
                    dog.name.isEmpty ? '?' : dog.name.characters.first.toUpperCase(),
                    style: AppColors.display(32, color: context.mojo.onTint),
                  ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(dog.name, style: AppColors.display(28)),
                const SizedBox(height: 4),
                if (_isStaff && dog.breedId != null)
                  InkWell(
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => BreedDetailScreen(breedId: dog.breedId!),
                    )),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(children: [
                        Flexible(child: Text(dog.breedLabel,
                          style: TextStyle(color: context.mojo.accent, decoration: TextDecoration.underline))),
                        const SizedBox(width: 4),
                        const Icon(Icons.chevron_right, size: 18),
                      ]),
                    ),
                  )
                else
                  Text(dog.breedLabel, style: Theme.of(context).textTheme.bodyMedium),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (dog.ageLabel != null)
                      InfoTag(
                        // Age and the birthday together — an owner asking
                        // "when's her birthday?" shouldn't need the edit form.
                        label: '${dog.ageLabel!} · ${formatDate(dog.dateOfBirth!)}',
                        icon: Icons.cake_outlined,
                      ),
                    if (dog.sex.isNotEmpty)
                      InfoTag(label: dog.sex == 'M' ? 'Male' : 'Female'),
                    // Jess's "intact / done" tag, up by the age. Null means
                    // nobody has asked — which shows as neither, because
                    // guessing "Intact" is how a wrong answer gets written
                    // down as a fact.
                    if (dog.isNeutered == true)
                      const InfoTag(label: 'Done', icon: Icons.check),
                    if (dog.isNeutered == false)
                      InfoTag(label: 'Intact', color: AppColors.warning),
                    if (dog.colour.isNotEmpty) InfoTag(label: dog.colour),
                    // Both are why a dog is or isn't on the overdue list, so
                    // they belong where Jess can see them without opening the
                    // form to find out.
                    if (dog.isAdHoc)
                      InfoTag(label: 'Ad hoc', icon: Icons.event_available_outlined),
                    if (dog.isDaycare)
                      InfoTag(
                        label: dog.daycareDaysLabel.isEmpty
                            ? 'Daycare'
                            : 'Daycare · ${dog.daycareDaysLabel}',
                        icon: Icons.home_outlined,
                      ),
                    // Jess: "Can we add the 'unique client I'd' to this?" —
                    // her filing reference, up with the tags so it is on
                    // screen without scrolling to the owner block. The server
                    // withholds it from a client login (null), so it is a
                    // staff-only tag by construction, not by a check here.
                    if (dog.client?.uid case final uid? when uid.isNotEmpty)
                      InfoTag(
                        key: const Key('client-uid-tag'),
                        label: uid,
                        icon: Icons.badge_outlined,
                      ),
                    if (!dog.isActive)
                      InfoTag(label: 'Inactive', color: context.mojo.muted),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _temperamentSection(Dog dog) {
    // Belt and braces: the server strips these for a client login, so a null
    // here means "not visible to me" and the section shouldn't render at all.
    if (dog.temperament == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Temperament'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              TemperamentChip(
                temperament: dog.temperament,
                label: dog.temperamentDisplay,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Not visible to the client',
                  style: TextStyle(fontSize: 11.5, color: context.mojo.muted),
                ),
              ),
            ],
          ),
        ),
        // Only when it is true. An absent or false flag says nothing worth a
        // row, and a "Restraints: no" line on a dog nobody has assessed reads
        // as an assurance nobody gave.
        if (dog.requiresRestraint == true)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              children: [
                const Icon(Icons.pan_tool_outlined, size: 18, color: AppColors.warning),
                const SizedBox(width: 8),
                Text(
                  'Restraints required',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.warning,
                  ),
                ),
              ],
            ),
          ),
        if ((dog.temperamentNotes ?? '').isNotEmpty)
          DetailRow(label: 'Handling', value: dog.temperamentNotes),
        if (dog.temperament!.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              'Add a handling assessment in Edit once you have met this dog.',
              style: TextStyle(fontSize: 12, color: context.mojo.muted),
            ),
          ),
      ],
    );
  }

  /// Where the groom time came from, so the number is never a mystery.
  ///
  /// It has three possible sources now — something Jess typed, what this dog's
  /// last few grooms actually took, or the breed grid's estimate — and a bare
  /// figure that quietly changed after a couple of sessions would be alarming
  /// rather than helpful.
  String _groomTimeBasis(Dog dog) {
    if (dog.groomMinutesOverride != null) return '';
    if (dog.averageGroomMinutes != null) return ' (average of recent grooms)';
    return ' (breed default)';
  }

  Widget _groomingSection(Dog dog) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Groom'),
        DetailRow(
          label: 'Time',
          value: '${formatDuration(dog.groomMinutes)}${_groomTimeBasis(dog)}',
        ),
        DetailRow(
          label: 'Price',
          value: dog.isPricedPerHour
              ? '${dog.priceLabel} · ${formatMoney(dog.groomPrice)} a groom'
              : '${formatMoney(dog.price)}'
                  '${dog.priceOverride == null ? ' (breed default)' : ''}',
        ),
        DetailRow(
          label: 'Schedule',
          value: 'Every ${dog.scheduleWeeks} weeks'
              '${dog.scheduleWeeksOverride == null ? ' (breed default)' : ''}',
        ),
        // Jess asked for "Next due" to read **Next booking**, and the honest
        // way to give her that is for the row to answer the question the words
        // ask. It used to show `suggested_next_groom` — last groom plus the
        // interval — which is a due *date*, not a booking, and calling
        // arithmetic a booking is how somebody stops chasing a dog that has
        // nothing in the diary at all.
        //
        // So the diary answers this row, and the sum keeps its own beneath it.
        if (_nextBookingChecked || _nextBooking != null)
          InkWell(
            onTap: () async {
              await Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => DogBookingsScreen(dogId: dog.id, dogName: dog.name),
              ));
              if (mounted) _load();
            },
            child: Row(children: [
              Expanded(child: DetailRow(label: 'Next booking', value: _nextBookingValue)),
              const Padding(padding: EdgeInsets.only(right: 16), child: Icon(Icons.chevron_right)),
            ]),
          ),
        if (_nextGroomDue != null)
          DetailRow(
            label: 'Due',
            value: [
              formatDate(DateTime.parse(_nextGroomDue!)),
              if (_nextGroomDueBasis.isNotEmpty) '($_nextGroomDueBasis)',
            ].join(' '),
          ),
        DetailRow(label: 'Microchip', value: dog.microchipNumber),
      ],
    );
  }

  /// What the "Next booking" row says.
  ///
  /// "Nothing booked" is a real answer and worth stating plainly — it is the
  /// prompt to ring the owner. It is only ever said when the diary was
  /// actually read; see [_nextBookingChecked].
  String get _nextBookingValue {
    final booking = _nextBooking;
    if (booking == null) return 'Nothing booked';
    final when = '${formatDate(booking.startAt)}, ${booking.timeRange}';
    // The status only when it is not the ordinary one — a booking that is
    // merely booked needs no adjective, but a request Jess has not confirmed
    // is not the same as a slot she has kept.
    return booking.status == 'BOOKED' ? when : '$when · ${booking.statusLabel}';
  }

  Widget _preferencesSection(Dog dog) {
    final filled = dog.preferences.where((p) => p.value.trim().isNotEmpty).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Grooming preferences'),
        if (filled.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'Nothing recorded yet.',
              style: TextStyle(color: context.mojo.muted, fontSize: 13),
            ),
          )
        else
          for (final pref in filled) DetailRow(label: pref.label, value: pref.value),
      ],
    );
  }

  Widget _problemAreasSection(Dog dog) {
    final areas = dog.problemAreas ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Problem areas',
          action: TextButton.icon(
            onPressed: () async {
              final changed = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => ProblemAreaEditor.forDog(dog: dog)),
              );
              if (changed == true) _load();
            },
            icon: const Icon(Icons.add, size: 18),
            label: const Text('ADD'),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            'Not visible to the client',
            style: TextStyle(fontSize: 11.5, color: context.mojo.muted),
          ),
        ),
        const SizedBox(height: 8),
        if (areas.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              'None marked.',
              style: TextStyle(color: context.mojo.muted, fontSize: 13),
            ),
          )
        else
          for (final area in areas)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DogSilhouetteThumbnail(cells: area.gridCells),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(area.reason, style: Theme.of(context).textTheme.bodyMedium),
                        if (area.source == 'INTAKE')
                          const Padding(
                            padding: EdgeInsets.only(top: 4),
                            child: InfoTag(label: 'From intake form'),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, size: 20),
                    onPressed: () async {
                      await trySave(context, () => _data.deleteProblemArea(area.id));
                      _load();
                    },
                  ),
                ],
              ),
            ),
      ],
    );
  }

  /// Scanned paperwork — the original intake form, vaccination cards.
  ///
  /// Shown to the owner as well, which is what Jess asked for. Anything she
  /// has marked private is filtered out server-side, so a client never even
  /// sees the row.
  Widget _documentsSection(Dog dog) {
    if (!_isStaff && _documents.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Paperwork',
          action: _isStaff
              ? TextButton(onPressed: () => _addDocument(dog), child: const Text('ADD'))
              : null,
        ),
        if (_documents.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'Nothing filed yet. Photograph the paper form and it lives here.',
              style: TextStyle(fontSize: 12.5, color: context.mojo.muted),
            ),
          ),
        for (final document in _documents)
          ListTile(
            leading: Icon(
              document.contentType.contains('pdf')
                  ? Icons.picture_as_pdf_outlined
                  : Icons.image_outlined,
              color: context.mojo.accent,
            ),
            title: Text(document.title),
            subtitle: Text(
              [
                document.kindDisplay,
                document.sizeLabel,
                if (_isStaff && !document.visibleToClient) 'Not shown to the owner',
              ].join(' · '),
            ),
            trailing: _isStaff
                ? IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Delete',
                    onPressed: () => _deleteDocument(document),
                  )
                : const Icon(Icons.download_outlined),
            onTap: () => openDocument(context, document),
          ),
      ],
    );
  }

  /// File a scanned document against the dog.
  ///
  /// This used to take a camera shot and send it with the service's defaults —
  /// which meant every document was filed as an intake form and shown to the
  /// owner, and the "Not shown to the owner" subtitle above could never be
  /// produced by anything. What Jess files for herself (a vet letter, a note
  /// about a bite) is not the same as the form the owner signed and should be
  /// able to read back.
  Future<void> _addDocument(Dog dog) async {
    // No camera on macOS — the picker there is a file dialog, and a sheet
    // whose only live option is "choose a file" is a question with one
    // answer. Asked of the plugin, not the platform, same as the photo
    // screen.
    final source = !ImagePicker().supportsImageSource(ImageSource.camera)
        ? ImageSource.gallery
        : await showModalBottomSheet<ImageSource>(
            context: context,
            builder: (sheetContext) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: Icon(Icons.photo_camera_outlined, color: sheetContext.mojo.accent),
                    title: const Text('Photograph it'),
                    onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
                  ),
                  ListTile(
                    leading: Icon(Icons.photo_library_outlined, color: sheetContext.mojo.accent),
                    title: const Text('Choose from photos'),
                    subtitle: const Text('A scan already on the phone'),
                    onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
                  ),
                ],
              ),
            ),
          );
    if (source == null || !mounted) return;

    final picked = await ImagePicker().pickImage(source: source, imageQuality: 85);
    if (picked == null || !mounted) return;

    final details = await _askDocumentDetails();
    if (details == null || !mounted) return;

    try {
      await _data.uploadDogDocument(
        dogId: dog.id,
        filePath: picked.path,
        title: details.title,
        kind: details.kind,
        visibleToClient: details.visibleToClient,
      );
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
      return;
    }
    _load();
  }

  /// Title, kind and who can see it — asked together, because the last two
  /// were previously never asked at all.
  Future<_DocumentDetails?> _askDocumentDetails() async {
    var kind = 'INTAKE_FORM';
    // Matches the server's default and the point of the feature: the owner
    // seeing their own form. Turning it off is the deliberate act.
    var visible = true;
    final title = TextEditingController(text: 'Signed intake form');

    const kinds = <String, String>{
      'INTAKE_FORM': 'Intake form',
      'VACCINATION': 'Vaccination record',
      'VET': 'Vet letter',
      'OTHER': 'Other',
    };

    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => Padding(
          padding: EdgeInsets.only(
            left: 16, right: 16, top: 16,
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 24,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('File it', style: Theme.of(sheetContext).textTheme.headlineSmall),
              const SizedBox(height: 14),
              TextField(
                controller: title,
                decoration: const InputDecoration(labelText: 'What is it?'),
                textCapitalization: TextCapitalization.sentences,
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: kind,
                decoration: const InputDecoration(labelText: 'Kind'),
                items: [
                  for (final entry in kinds.entries)
                    DropdownMenuItem(value: entry.key, child: Text(entry.value)),
                ],
                onChanged: (value) => setSheetState(() => kind = value ?? kind),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: visible,
                title: const Text('The owner can see this'),
                subtitle: Text(
                  visible
                      ? 'They can open and download it from their app.'
                      : 'Kept for you only.',
                  style: TextStyle(fontSize: 12, color: sheetContext.mojo.muted),
                ),
                onChanged: (value) => setSheetState(() => visible = value),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () => Navigator.pop(sheetContext, true),
                child: const Text('FILE IT'),
              ),
            ],
          ),
        ),
      ),
    );

    final text = title.text.trim();
    title.dispose();
    if (saved != true || text.isEmpty) return null;
    return _DocumentDetails(title: text, kind: kind, visibleToClient: visible);
  }

  /// Retire a dog from the list, or put one back. Nothing is lost either
  /// way: the profile stays reachable through Doguments' "Show retired dogs".
  Future<void> _setActive(Dog dog, bool active) async {
    try {
      await _data.updateDog(dog.id, {'is_active': active});
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
      return;
    }
    if (!mounted) return;
    showSnack(
      context,
      active
          ? '${dog.name} is back on Doguments.'
          : '${dog.name} removed from Doguments. Still here under "Show retired dogs".',
    );
    _load();
  }

  /// The permanent one. The server cascades — every booking, visit record,
  /// photo, document and problem area on this dog goes with it — so the
  /// dialog names all of that, and the dog, and offers retiring instead.
  Future<void> _deleteDog(Dog dog) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Delete ${dog.name} for good?'),
        content: Text(
          "Every booking, visit record, photo and piece of paperwork for "
          "${dog.name} goes with it. This cannot be undone.\n\n"
          'If ${dog.name} has just stopped coming, "Remove from Doguments" '
          'keeps the history.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('KEEP'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('DELETE FOR GOOD'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    // Held before the pop: the snack belongs to the screen underneath.
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _data.deleteDog(dog.id);
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
      return;
    }
    if (!mounted) return;
    messenger.showSnackBar(SnackBar(content: Text('${dog.name} deleted.')));
    Navigator.of(context).pop(true);
  }

  Future<void> _deleteDocument(DogDocument document) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Delete ${document.title}?'),
        content: const Text('The file goes with it. This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('KEEP IT'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('DELETE'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _data.deleteDogDocument(document.id);
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
      return;
    }
    _load();
  }

  Widget _photosSection(Dog dog) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Photos',
          action: TextButton(
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => DogPhotosScreen(dog: dog)),
              );
              if (mounted) _load();
            },
            child: const Text('SEE ALL'),
          ),
        ),
        if (_photos.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'No photos yet.',
              style: TextStyle(color: context.mojo.muted, fontSize: 13),
            ),
          )
        else
          SizedBox(
            height: 110,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _photos.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final photo = _photos[index];
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 90,
                      height: 90,
                      child: MojoNetworkImage(url: photo.imageUrl),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      formatDate(photo.takenAt),
                      style: TextStyle(fontSize: 10.5, color: context.mojo.muted),
                    ),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _ownerSection(ClientRecord client) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Owner',
          action: _isStaff
              ? TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ClientProfileScreen(clientId: client.id),
                    ),
                  ),
                  child: const Text('FULL PROFILE'),
                )
              : null,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Text(client.fullName, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(width: 8),
              // Staff-only: chatty is null for a client login.
              if (client.chatty == true)
                const InfoTag(label: 'Chatty', icon: Icons.chat_bubble_outline),
              if (client.particularAboutStandard == true) ...[
                const SizedBox(width: 6),
                const InfoTag(label: 'Particular', icon: Icons.fact_check_outlined),
              ],
            ],
          ),
        ),
        // The UID is Jess's filing reference off the paper cards. It means
        // nothing to an owner looking at their own dog, so it stays on the
        // staff side of the screen.
        if (_isStaff) DetailRow(label: 'Client UID', value: client.uid),
        ContactRow(
          label: 'Phone',
          value: client.phone,
          icon: Icons.call_outlined,
          tooltip: 'Ring ${client.fullName}',
          onTap: () => callNumber(context, client.phone),
        ),
        ContactRow(
          label: 'Email',
          value: client.email,
          icon: Icons.mail_outlined,
          tooltip: 'Email ${client.fullName}',
          onTap: () => emailAddress(context, client.email),
        ),
        DetailRow(label: 'Postcode', value: client.postcode),
      ],
    );
  }

  /// Jess's ongoing record cards for this dog, newest first.
  ///
  /// Staff-only — the whole endpoint is, and a client reads the report slice
  /// through [_reportsSection] instead.
  Widget _visitsSection(Dog dog) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Visit records',
          // One button and one card for every visit — Jess: "I don't think it
          // needs to be a separate thing for nails/fleas/ticks really". The
          // null visitType is the card's cue to ask what kind this was, which
          // it still must: a nail trim filed as a groom would feed twenty
          // minutes into the dog's groom-time average.
          action: TextButton(
            onPressed: () async {
              final saved = await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => VisitRecordScreen(
                    dogId: dog.id,
                    dogName: dog.name,
                    visitType: null,
                  ),
                ),
              );
              if (saved == true) _load();
            },
            child: const Text('+ ADD VISIT'),
          ),
        ),
        if (_visits.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'Nothing recorded yet.',
              style: TextStyle(fontSize: 12.5, color: context.mojo.muted),
            ),
          )
        else
          for (final visit in _visits) _visitTile(dog, visit),
      ],
    );
  }

  Widget _visitTile(Dog dog, GroomSession visit) {
    final parts = <String>[
      if (visit.pendingSync) 'Waiting to upload',
      // How long the groom took, which is the figure that sizes the next
      // booking — and beside it what the stopwatch actually measured, when
      // they differ. Jess: "it doesn't come up with the individual times for
      // the groom". Tapping through opens the phase breakdown.
      formatDuration(visit.bookableMinutes),
      if (visit.wasTimed && visit.timedMinutes != visit.bookableMinutes)
        '${formatDuration(visit.timedMinutes)} timed',
      if (!visit.isGroom && visit.nailsSummary.isNotEmpty) visit.nailsSummary,
      // Only what she marked *not* done. A checklist she worked straight down
      // says nothing worth a summary line; the one job she had to leave does.
      if (visit.checklistSkipped.isNotEmpty)
        'not done: ${visit.checklistSkipped.join(', ')}',
      if (visit.mattingPlaces.isNotEmpty) 'matting: ${visit.mattingPlaces.join(', ')}',
      if (visit.temperamentObservedDisplay.isNotEmpty) visit.temperamentObservedDisplay,
    ];
    return ListTile(
      dense: true,
      leading: Icon(
        visit.isGroom ? Icons.content_cut : Icons.pets_outlined,
        size: 20,
        color: context.mojo.accent,
      ),
      title: Text(
        '${visit.isGroom ? 'Groom' : 'Nails, fleas or ticks'} · ${formatDate(visit.startedAt)}',
        style: const TextStyle(fontSize: 13.5),
      ),
      subtitle: Text(
        parts.join(' · '),
        style: TextStyle(fontSize: 11.5, color: context.mojo.muted),
      ),
      trailing: const Icon(Icons.chevron_right, size: 18),
      onTap: () async {
        if (visit.pendingSync) {
          showSnack(context, 'Saved on this device. Connect to upload before editing this visit.');
          return;
        }
        final saved = await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => VisitRecordScreen(
              dogId: dog.id,
              dogName: dog.name,
              visitType: visit.visitType,
              session: visit,
            ),
          ),
        );
        if (saved == true) _load();
      },
    );
  }

  /// The groom reports, for the owner — Jess: *"The owner should be able to
  /// see this"*.
  ///
  /// The report endpoint serves the checklist, the reason box, how the dog
  /// was and the visit note, and nothing else; everything else on the record
  /// card stays on the staff side. Shown only when there is something to
  /// show — an owner whose dog has no written-up visits doesn't need an
  /// empty section explaining itself.
  Widget _reportsSection() {
    if (_reports.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Groom reports'),
        for (final report in _reports) _reportTile(report),
      ],
    );
  }

  Widget _reportTile(GroomReport report) {
    final parts = <String>[
      // Only what was marked not done — a null is "not recorded", and
      // telling an owner the health check was skipped when nobody said so
      // is exactly the coercion the tristate exists to prevent.
      if (report.checklistSkipped.isNotEmpty)
        'not done: ${report.checklistSkipped.join(', ')}',
      if (!report.isGroom && report.treatmentsSummary.isNotEmpty)
        report.treatmentsSummary,
      if (report.temperamentDisplay.isNotEmpty) report.temperamentDisplay,
    ];
    return ListTile(
      dense: true,
      leading: Icon(
        report.isGroom ? Icons.content_cut : Icons.pets_outlined,
        size: 20,
        color: context.mojo.accent,
      ),
      title: Text(
        '${report.isGroom ? 'Groom' : 'Nails, fleas or ticks'} · ${formatDate(report.startedAt)}',
        style: const TextStyle(fontSize: 13.5),
      ),
      subtitle: parts.isEmpty
          ? null
          : Text(
              parts.join(' · '),
              style: TextStyle(fontSize: 11.5, color: context.mojo.muted),
            ),
      trailing: const Icon(Icons.chevron_right, size: 18),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => GroomReportScreen(report: report)),
      ),
    );
  }

  /// The health questions off the booking card, each on its own row.
  ///
  /// Separate rows rather than one "Medical" paragraph because an allergy has
  /// to be findable at a glance, which is how the paper card asks it too.
  Widget _healthSection(Dog dog) {
    final notes = dog.healthNotes;
    if (notes.isEmpty && dog.vet.isEmpty && dog.lastVetVisit.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Health'),
        for (final note in notes) DetailRow(label: note.label, value: note.value),
        DetailRow(label: 'Vet', value: dog.vet),
        DetailRow(label: 'Last vet trip', value: dog.lastVetVisit),
      ],
    );
  }

  Widget _notesSection(Dog dog) {
    final hasAny = dog.generalNotes.isNotEmpty || dog.ownerGrooming.isNotEmpty || dog.groomExpectations.isNotEmpty;
    if (!hasAny) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Notes'),
        DetailRow(label: 'What Grooming Owners Carry Out Themselves', value: dog.ownerGrooming),
        DetailRow(label: 'What Owners Expect of a Groom', value: dog.groomExpectations),
        DetailRow(label: 'General', value: dog.generalNotes),
      ],
    );
  }
}

/// What `_askDocumentDetails` collects. Kind and visibility were previously
/// never asked for at all — the service's defaults went out on every upload.
class _DocumentDetails {
  final String title;
  final String kind;
  final bool visibleToClient;

  const _DocumentDetails({
    required this.title,
    required this.kind,
    required this.visibleToClient,
  });
}

/// What the profile's overflow menu can do to the dog.
enum _DogAction { retire, restore, delete }
