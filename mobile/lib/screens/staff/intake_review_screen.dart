import 'dart:async';

import 'package:flutter/material.dart';

import '../../constants/app_colors.dart';
import '../../models/models.dart';
import '../../services/data_service.dart';
import '../../services/service_locator.dart';
import '../../widgets/booking_request.dart';
import '../../widgets/common.dart';
import '../../widgets/contact_actions.dart';
import '../../widgets/dog_silhouette.dart';
import 'booking_form_screen.dart';
import 'calendar_screen.dart';
import 'dog_profile_screen.dart';

/// Review what comes in from the outside: intake forms and profile claims.
///
/// Neither creates anything by itself. An intake submission only becomes a
/// real client and dogs once Jess approves it and gives the client a UID, and
/// a claim only links a login to a client record once she confirms the match —
/// approving one grants access to that client's whole history.
class IntakeReviewScreen extends StatefulWidget {
  const IntakeReviewScreen({super.key});

  @override
  State<IntakeReviewScreen> createState() => _IntakeReviewScreenState();
}

class _IntakeReviewScreenState extends State<IntakeReviewScreen> {
  final _data = getIt<DataService>();

  List<IntakeSubmission> _submissions = const [];
  List<ClaimRequest> _claims = const [];
  List<ChangeRequest> _changes = const [];
  List<DogChangeRequest> _dogChanges = const [];
  List<AppointmentChangeRequest> _bookingChanges = const [];
  List<Appointment> _requests = const [];
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final submissions = await _data.getIntakeSubmissions();
      final claims = await _data.getClaimRequests();
      final changes = await _data.getChangeRequests(status: 'PENDING');
      final dogChanges = await _data.getDogChangeRequests(status: 'PENDING');
      final bookingChanges =
          await _data.getAppointmentChangeRequests(status: 'PENDING');
      // A client's booking request. This screen is what the More badge points
      // at, and PendingView has always counted these towards it — but there
      // was no tab for them, so a request showed as "2 waiting" against a
      // screen with nothing on it. They only ever surfaced as blocks in the
      // diary, which is exactly where a new one is easiest to miss.
      final requests = await _data.getAppointmentRequests();
      if (!mounted) return;
      setState(() {
        _submissions = submissions;
        _claims = claims;
        _changes = changes;
        _dogChanges = dogChanges;
        _bookingChanges = bookingChanges;
        _requests = requests;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pendingSubmissions =
        _submissions.where((s) => s.status == 'PENDING').toList();
    final pendingClaims = _claims.where((c) => c.status == 'PENDING').toList();

    return DefaultTabController(
      // Land on whatever is actually waiting, most time-critical first. A
      // booking request or a cancellation nobody has seen is a slot Jess could
      // have filled; an intake form keeps.
      initialIndex: _requests.isNotEmpty
          ? 0
          : _bookingChanges.isNotEmpty
              ? 1
              : pendingSubmissions.isNotEmpty
                  ? 2
                  : pendingClaims.isNotEmpty
                      ? 3
                      : 0,
      length: 6,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Waiting for you'),
          // Icons, not labels. Five worded tabs did not fit, so the bar
          // scrolled — and a tab you have to scroll to find is a tab you do
          // not know is there, which rather defeats a screen whose whole job
          // is telling Jess what is waiting. The count rides on the icon as a
          // badge, the tooltip carries the wording, and nothing is hidden.
          bottom: TabBar(
            tabs: [
              _tab(Icons.event_available_outlined, 'Requests', _requests.length),
              _tab(Icons.edit_calendar_outlined, 'Booking changes',
                  _bookingChanges.length),
              _tab(Icons.assignment_outlined, 'Intake forms',
                  pendingSubmissions.length),
              _tab(Icons.person_search_outlined, 'Profile claims',
                  pendingClaims.length),
              _tab(Icons.edit_note_outlined, 'Detail changes', _changes.length),
              _tab(Icons.pets_outlined, 'Dog updates', _dogChanges.length),
            ],
          ),
        ),
        body: PageBody(child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? ErrorRetry(error: _error!, onRetry: _load)
                : TabBarView(
                    children: [
                      _requestList(),
                      _bookingChangeList(),
                      _submissionList(pendingSubmissions),
                      _claimList(pendingClaims),
                      _changeList(),
                      _dogChangeList(),
                    ],
                  )),
      ),
    );
  }

  /// Clients asking Jess to correct their own details.
  Widget _changeList() {
    if (_changes.isEmpty) {
      return const EmptyState(
        icon: Icons.edit_note_outlined,
        title: 'Nothing to check',
        message: 'When a client edits their details it lands here first.',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        itemCount: _changes.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final change = _changes[index];
          return ListTile(
            isThreeLine: true,
            title: Text(change.clientName),
            subtitle: Text(change.summary),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Leave it as it is',
                  onPressed: () => _decideChange(change, approve: false),
                ),
                IconButton(
                  icon: Icon(Icons.check, color: context.mojo.accent),
                  tooltip: 'Apply it',
                  onPressed: () => _decideChange(change, approve: true),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Owners suggesting updates to their dogs' details.
  ///
  /// The message is prose, so approving applies nothing by itself — tapping
  /// the row opens the dog so Jess can make the edit, and the tick marks the
  /// suggestion dealt with once she has.
  Widget _dogChangeList() {
    if (_dogChanges.isEmpty) {
      return const EmptyState(
        icon: Icons.pets_outlined,
        title: 'Nothing to check',
        message: "When an owner suggests an update to their dog's details it lands here.",
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        itemCount: _dogChanges.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final change = _dogChanges[index];
          return ListTile(
            isThreeLine: true,
            leading: Icon(Icons.pets_outlined, color: context.mojo.accent),
            title: Text('${change.dogName} — ${change.clientName}'),
            subtitle: Text(
              '“${change.message}”',
              style: TextStyle(fontStyle: FontStyle.italic, color: context.mojo.muted),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Dismiss without changing anything',
                  onPressed: () => _decideDogChange(change, approve: false),
                ),
                IconButton(
                  icon: Icon(Icons.check, color: context.mojo.accent),
                  tooltip: 'Mark it dealt with',
                  onPressed: () => _decideDogChange(change, approve: true),
                ),
              ],
            ),
            // The dog itself, so the edit and the suggestion are side by side.
            onTap: () async {
              await Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => DogProfileScreen(dogId: change.dogId),
                ),
              );
              if (mounted) _load();
            },
          );
        },
      ),
    );
  }

  Future<void> _decideDogChange(DogChangeRequest change, {required bool approve}) async {
    try {
      if (approve) {
        await _data.approveDogChange(change.id);
      } else {
        await _data.rejectDogChange(change.id);
      }
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
      return;
    }
    if (mounted) {
      // "Marked done" rather than "updated": approving records that Jess has
      // dealt with it, and the dog record only changes when she edits it.
      showSnack(context, approve ? 'Marked as dealt with.' : 'Dismissed.');
    }
    _load();
    unawaited(_data.getPending());
  }

  /// One icon tab, with its outstanding count as a badge.
  ///
  /// The tooltip is what a worded tab used to say — long-press or a screen
  /// reader still gets it, so dropping the labels costs nothing but width.
  Tab _tab(IconData icon, String label, int count) {
    return Tab(
      // Height is set because a bare Icon in a Tab collapses tighter than a
      // text one, and the bar would jump between screens.
      height: 52,
      child: Tooltip(
        message: count == 0 ? label : '$label ($count)',
        child: Badge(
          label: Text('$count'),
          isLabelVisible: count > 0,
          child: Icon(icon),
        ),
      ),
    );
  }

  /// Bookings a client has asked for, still sitting at REQUESTED.
  ///
  /// These have always counted towards the More badge but had nowhere to be
  /// dealt with — the badge said "2 waiting" and this screen was empty, and the
  /// only place a request appeared was as a block in the diary.
  Widget _requestList() {
    if (_requests.isEmpty) {
      return const EmptyState(
        icon: Icons.event_available_outlined,
        title: 'No requests',
        message: 'When a client asks for an appointment it lands here.',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        itemCount: _requests.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final request = _requests[index];
          final past = request.startAt.isBefore(DateTime.now());
          return ListTile(
            isThreeLine: true,
            leading: Icon(Icons.hourglass_empty, color: AppColors.warning),
            title: Text('${request.dogName} — ${request.clientName}'),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${formatDate(request.startAt)} · ${request.timeRange}'),
                if (past)
                  Text(
                    'This time has already passed',
                    style: TextStyle(
                      color: AppColors.error, fontWeight: FontWeight.w600,
                    ),
                  ),
                if (request.notes.isNotEmpty)
                  Text(
                    '“${request.notes}”',
                    style: TextStyle(
                      fontStyle: FontStyle.italic, color: context.mojo.muted,
                    ),
                  ),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (request.clientPhone.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.phone_outlined),
                    tooltip: 'Ring ${request.clientName}',
                    onPressed: () => callNumber(context, request.clientPhone),
                  ),
                // Jess: "can there be an option to view the item in the
                // diary, then have the ability to approve/deny it from
                // there?" — this opens that day, and tapping the requested
                // block there offers the same book-in / turn-down choice.
                IconButton(
                  icon: const Icon(Icons.calendar_month_outlined),
                  tooltip: 'See it in the diary',
                  onPressed: () => _seeInDiary(request.startAt),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Turn it down',
                  onPressed: () => _declineRequest(request),
                ),
                IconButton(
                  icon: Icon(Icons.check, color: context.mojo.accent),
                  tooltip: 'Put it in the diary',
                  onPressed: () => _acceptRequest(request),
                ),
              ],
            ),
            // The buttons take the time as asked. Tapping the row offers the
            // rest — a different time, the edit form, ringing them — the same
            // sheet the diary opens on a requested block.
            onTap: () => _decideRequest(request),
          );
        },
      ),
    );
  }

  Future<void> _decideRequest(Appointment request) async {
    final choice = await showRequestDecisionSheet(context, request);
    if (!mounted || choice == null) return;
    switch (choice) {
      case RequestDecision.accept:
        await _acceptRequest(request);
      case RequestDecision.acceptElsewhen:
        await _acceptRequestElsewhen(request);
      case RequestDecision.decline:
        await _declineRequest(request);
      case RequestDecision.open:
        await _openRequest(request);
      case RequestDecision.ring:
        await callNumber(context, request.clientPhone);
    }
  }

  /// Book it at the time asked. The check-then-confirm shape lives in
  /// [bookRequestIn], shared with the diary.
  Future<void> _acceptRequest(Appointment request) async {
    if (!await bookRequestIn(context, _data, request)) return;
    if (!mounted) return;
    _load();
    unawaited(_data.getPending());
  }

  /// Book it at a time Jess picks instead. The slot keeps its length.
  Future<void> _acceptRequestElsewhen(Appointment request) async {
    final at = await pickDateAndTime(context, initial: request.startAt);
    if (at == null || !mounted) return;
    if (!await bookRequestIn(context, _data, request, at: at)) return;
    if (!mounted) return;
    _load();
    unawaited(_data.getPending());
  }

  Future<void> _declineRequest(Appointment request) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Turn down ${request.dogName}?'),
        content: const Text(
          'The booking is cancelled. Ring them if you want to offer another '
          'time — there are no notifications, so nothing tells them by itself.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('KEEP IT'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('TURN IT DOWN',
                style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await _data.updateAppointment(request.id, {'status': 'CANCELLED'});
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
      return;
    }
    if (!mounted) return;
    showSnack(context, 'Turned down.');
    _load();
    unawaited(_data.getPending());
  }

  /// Push the diary open on [day], and re-check the queue on the way back —
  /// a request can be answered from the diary itself now.
  Future<void> _seeInDiary(DateTime day) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => CalendarScreen(initialDate: day)),
    );
    if (!mounted) return;
    _load();
    unawaited(_data.getPending());
  }

  Future<void> _openRequest(Appointment request) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => BookingFormScreen(
          appointment: request,
          initialDate: request.startAt,
        ),
      ),
    );
    if (saved == true) {
      _load();
      unawaited(_data.getPending());
    }
  }

  /// Clients asking to cancel or move a booking.
  ///
  /// Approving a move applies it and shows the server's warnings rather than
  /// refusing — same rule as everywhere else in the diary. Jess can slide it
  /// in the day view afterwards if the warning matters.
  Widget _bookingChangeList() {
    if (_bookingChanges.isEmpty) {
      return const EmptyState(
        icon: Icons.event_available_outlined,
        title: 'Nothing to check',
        message: 'When a client asks to cancel or move a booking it lands here.',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        itemCount: _bookingChanges.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final change = _bookingChanges[index];
          final when = change.appointmentStartAt;
          final wanted = change.preferredStartAt;

          return ListTile(
            isThreeLine: true,
            // The tick moves it to the time they asked for. Tapping the row
            // offers the other answer — a time of Jess's choosing — which
            // the server has always accepted and the app never sent.
            onTap: change.isCancellation ? null : () => _decideMove(change),
            leading: Icon(
              change.isCancellation
                  ? Icons.event_busy_outlined
                  : Icons.edit_calendar_outlined,
              color: change.isCancellation ? AppColors.error : context.mojo.accent,
            ),
            title: Text('${change.kindLabel} — ${change.dogName}'),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(change.clientName),
                if (when != null)
                  Text('Booked ${formatDate(when)} · ${formatTime(when)}'),
                if (wanted != null)
                  Text(
                    'Would prefer ${formatDate(wanted)} · ${formatTime(wanted)}',
                    style: TextStyle(
                      color: context.mojo.accent, fontWeight: FontWeight.w600,
                    ),
                  ),
                if (change.note.isNotEmpty)
                  Text(
                    '“${change.note}”',
                    style: TextStyle(
                      fontStyle: FontStyle.italic, color: context.mojo.muted,
                    ),
                  ),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (change.clientPhone.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.phone_outlined),
                    tooltip: 'Ring ${change.clientName}',
                    onPressed: () => callNumber(context, change.clientPhone),
                  ),
                // The day they would rather have, or failing that the day
                // they are booked — so the gap they are asking about is
                // visible before deciding.
                if (wanted != null || when != null)
                  IconButton(
                    icon: const Icon(Icons.calendar_month_outlined),
                    tooltip: 'See it in the diary',
                    onPressed: () => _seeInDiary((wanted ?? when)!),
                  ),
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Leave the booking as it is',
                  onPressed: () => _decideBookingChange(change, approve: false),
                ),
                IconButton(
                  icon: Icon(Icons.check, color: context.mojo.accent),
                  tooltip: change.isCancellation ? 'Cancel it' : 'Move it',
                  onPressed: () => _decideBookingChange(change, approve: true),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// A move request, with the choice the tick button does not offer: put it
  /// somewhere other than where they asked. The common case — the client
  /// picks a slot that clashes and Jess puts them in the next real gap.
  Future<void> _decideMove(AppointmentChangeRequest change) async {
    final wanted = change.preferredStartAt;
    final choice = await showModalBottomSheet<String>(
      context: context,
      // Scrolls rather than overflowing on a short phone — a modal sheet gets
      // 9/16 of the screen and five rows with a header can be more than that.
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
                child: Text(
                  'Move ${change.dogName} — ${change.clientName}',
                  style: Theme.of(sheetContext).textTheme.titleMedium,
                ),
              ),
              if (wanted != null)
                ListTile(
                  leading: Icon(Icons.check, color: sheetContext.mojo.accent),
                  title: const Text('Move it'),
                  subtitle: Text(
                    'To ${formatDate(wanted)} · ${formatTime(wanted)}, as they asked',
                  ),
                  onTap: () => Navigator.pop(sheetContext, 'asked'),
                ),
              ListTile(
                leading: Icon(Icons.schedule, color: sheetContext.mojo.accent),
                title: const Text('Move it to a different time'),
                subtitle: const Text('Pick the date and time'),
                onTap: () => Navigator.pop(sheetContext, 'elsewhen'),
              ),
              ListTile(
                leading: const Icon(Icons.close, color: AppColors.error),
                title: const Text('Leave the booking as it is'),
                onTap: () => Navigator.pop(sheetContext, 'leave'),
              ),
              if (change.clientPhone.isNotEmpty)
                ListTile(
                  leading: Icon(Icons.phone_outlined, color: sheetContext.mojo.accent),
                  title: Text('Ring ${change.clientName}'),
                  onTap: () => Navigator.pop(sheetContext, 'ring'),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'asked':
        await _decideBookingChange(change, approve: true);
      case 'elsewhen':
        final at = await pickDateAndTime(
          context,
          initial: wanted ?? change.appointmentStartAt ?? DateTime.now(),
        );
        if (at == null || !mounted) return;
        await _decideBookingChange(change, approve: true, startAt: at);
      case 'leave':
        await _decideBookingChange(change, approve: false);
      case 'ring':
        await callNumber(context, change.clientPhone);
    }
  }

  /// [startAt] moves the booking to a time other than the one asked for.
  Future<void> _decideBookingChange(
    AppointmentChangeRequest change, {
    required bool approve,
    DateTime? startAt,
  }) async {
    List<String> warnings = const [];
    try {
      if (approve) {
        warnings = await _data.approveAppointmentChange(change.id, startAt: startAt);
      } else {
        await _data.rejectAppointmentChange(change.id);
      }
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
      return;
    }
    if (!mounted) return;

    if (warnings.isNotEmpty) {
      // Already applied — this is telling her what to look at, not asking.
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Moved, but worth a look'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [for (final warning in warnings) Text('• $warning')],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } else {
      showSnack(
        context,
        !approve
            ? 'Left as it was.'
            : change.isCancellation
                ? 'Booking cancelled.'
                : startAt == null
                    ? 'Booking moved.'
                    // Not the time they asked for, and nothing tells them
                    // by itself — so say so, as the prompt to ring.
                    : 'Booking moved to ${formatDate(startAt)} · '
                        '${formatTime(startAt)} — not the time they asked '
                        'for, so let them know.',
      );
    }

    _load();
    unawaited(_data.getPending());
  }

  Future<void> _decideChange(ChangeRequest change, {required bool approve}) async {
    try {
      if (approve) {
        await _data.approveChangeRequest(change.id);
      } else {
        await _data.rejectChangeRequest(change.id);
      }
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
      return;
    }
    if (mounted) {
      showSnack(context, approve ? 'Details updated.' : 'Left as they were.');
    }
    _load();
    // Keep the badge on More honest without waiting for a resume.
    unawaited(_data.getPending());
  }

  Widget _submissionList(List<IntakeSubmission> pending) {
    if (pending.isEmpty) {
      return const EmptyState(
        icon: Icons.assignment_turned_in_outlined,
        title: 'Nothing to review',
        message: 'Intake forms sent to new clients will land here.',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        itemCount: pending.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final submission = pending[index];
          return ExpansionTile(
            title: Text(submission.fullName),
            subtitle: Text(
              '${submission.dogs.length} dog${submission.dogs.length == 1 ? '' : 's'}'
              '${submission.createdAt == null ? '' : ' · ${formatDate(submission.createdAt!)}'}',
            ),
            children: [
              if (submission.isForExistingClient)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(
                    'Already a client. Approving updates ${submission.clientName}\'s '
                    'contact details and fills in blanks on their dogs. Anything you '
                    'have written stays, and answers that differ go in the dog\'s '
                    'general notes.',
                    style: TextStyle(fontSize: 12.5, color: context.mojo.muted),
                  ),
                ),
              DetailRow(label: 'Email', value: submission.email),
              DetailRow(label: 'Phone', value: submission.phone),
              if (submission.address.isNotEmpty)
                DetailRow(label: 'Address', value: submission.address),
              DetailRow(label: 'Postcode', value: submission.postcode),
              if (submission.emergencyContact.isNotEmpty)
                DetailRow(label: 'Emergency', value: submission.emergencyContact),
              for (final (index, dog) in submission.dogs.indexed)
                _submittedDog(
                  dog as Map<String, dynamic>,
                  onFile: submission.isForExistingClient ? submission.isOnFile(index) : null,
                ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _reject(submission),
                        child: const Text('REJECT'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () => _approve(submission),
                        child: const Text('APPROVE'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// [onFile] is whether the client already has this dog. Null when the
  /// question doesn't arise, because the client is new.
  Widget _submittedDog(Map<String, dynamic> dog, {bool? onFile}) {
    final areas = (dog['problem_areas'] as List?) ?? const [];
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.all(12),
      color: context.mojo.tintWash,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(dog['name']?.toString() ?? 'Unnamed',
              style: Theme.of(context).textTheme.titleMedium),
          if ((dog['breed']?.toString() ?? '').isNotEmpty)
            Text(dog['breed'].toString(),
                style: Theme.of(context).textTheme.bodySmall),
          if (onFile != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: InfoTag(
                label: onFile ? 'Already on file' : 'New dog',
                icon: onFile ? Icons.check : Icons.add,
              ),
            ),
          for (final key in [
            'allergies', 'medications', 'medical_issues', 'medical_notes', 'vet',
            'pref_body', 'pref_feet', 'pref_tail', 'pref_face', 'pref_ears', 'pref_skirt',
          ])
            if ((dog[key]?.toString() ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('${_prefLabel(key)}: ${dog[key]}',
                    style: const TextStyle(fontSize: 12.5)),
              ),
          if (areas.isNotEmpty) ...[
            const SizedBox(height: 8),
            const Text('Problem areas',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            for (final area in areas)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DogSilhouetteThumbnail(
                      cells: ((area as Map)['grid_cells'] as List?)
                              ?.map((c) => c.toString())
                              .toList() ??
                          const [],
                      size: 56,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(area['reason']?.toString() ?? '',
                          style: const TextStyle(fontSize: 12.5)),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  static String _prefLabel(String key) => switch (key) {
        'allergies' => 'Allergies',
        'medications' => 'Medication',
        'medical_issues' => 'Medical issues',
        'medical_notes' => 'Medical notes',
        'vet' => 'Vet',
        'pref_body' => 'Body',
        'pref_feet' => 'Feet',
        'pref_tail' => 'Tail',
        'pref_face' => 'Face',
        'pref_ears' => 'Ears',
        'pref_skirt' => 'Skirt',
        _ => key,
      };

  Future<void> _approve(IntakeSubmission submission) async {
    final existing = submission.isForExistingClient;
    String? uid;
    if (!existing) {
      uid = await promptForText(
        context,
        title: 'Give this client a UID',
        message: 'Approving creates ${submission.fullName} and their '
            '${submission.dogs.length} dog${submission.dogs.length == 1 ? '' : 's'}.',
        labelText: 'Client UID',
        hintText: 'MOJO-015',
        textCapitalization: TextCapitalization.characters,
        confirmLabel: 'APPROVE',
      );
      if (uid == null || !mounted) return;
      if (uid.trim().isEmpty) {
        showSnack(context, 'Not approved. A new client needs a UID.', isError: true);
        return;
      }
    }

    try {
      final applied = await _data.approveIntake(submission.id, clientUid: uid?.trim());
      if (!mounted) return;
      showSnack(
        context,
        applied.describe(
          existing ? submission.clientName : submission.fullName,
          existing: existing,
        ),
      );
      _load();
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
    }
  }

  Future<void> _reject(IntakeSubmission submission) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Reject the form from ${submission.fullName}?'),
        content: const Text(
          'Nothing on it is added to your records, and it leaves this list. '
          'Nobody is told, so ring them if they need to send another.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('KEEP IT'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('REJECT', style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _data.rejectIntake(submission.id);
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
      return;
    }
    if (!mounted) return;
    _load();
    unawaited(_data.getPending());
  }

  Future<void> _rejectClaim(ClaimRequest claim) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Turn down ${claim.claimedName}?'),
        content: const Text(
          'Their login stays, but it is not linked to anybody\'s dogs or bookings.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('KEEP IT'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('TURN DOWN', style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _data.rejectClaim(claim.id);
    } catch (error) {
      if (mounted) showSnack(context, error.toString(), isError: true);
      return;
    }
    if (!mounted) return;
    _load();
    unawaited(_data.getPending());
  }

  Future<void> _approveClaim(ClaimRequest claim) async {
    final choice = await showModalBottomSheet<ClaimApproval>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ClientPickerSheet(claim: claim),
    );
    if (choice == null || !mounted) return;

    if (choice.createNew) {
      await _approveAsNewClient(claim);
      return;
    }
    await _linkToExistingClient(claim, choice.client!);
  }

  /// Nobody on file matches, so make the record from what they gave us.
  Future<void> _approveAsNewClient(ClaimRequest claim) async {
    final uid = await promptForText(
      context,
      title: 'Create ${claim.claimedName}',
      message: 'Creates a new client record and links it to ${claim.username}. '
          'You can add their dogs afterwards.',
      labelText: 'Client UID',
      hintText: 'MOJO-015',
      helperText: 'Leave blank to use the next number',
      textCapitalization: TextCapitalization.characters,
      confirmLabel: 'CREATE',
    );
    // Only cancelling aborts. Blank means "you pick one" — the server assigns
    // the next UID in the series.
    if (uid == null) return;

    try {
      await _data.approveClaimAsNewClient(claim.id, uid: uid);
      if (!mounted) return;
      showSnack(context, 'Created ${claim.claimedName} and linked ${claim.username}.');
      _load();
    } catch (error) {
      if (!mounted) return;
      showSnack(context, error.toString(), isError: true);
    }
  }

  Future<void> _linkToExistingClient(ClaimRequest claim, ClientRecord client) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Link ${client.fullName}?'),
        content: Text(
          '${claim.username} will sign in and see this client\'s dogs, '
          'bookings and history.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('CANCEL'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('LINK'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await _data.approveClaim(claim.id, clientId: client.id);
      if (!mounted) return;
      showSnack(context, 'Linked ${claim.username} to ${client.fullName}.');
      _load();
    } catch (error) {
      if (!mounted) return;
      showSnack(context, error.toString(), isError: true);
    }
  }

  Widget _claimList(List<ClaimRequest> pending) {
    if (pending.isEmpty) {
      return const EmptyState(
        icon: Icons.person_search_outlined,
        title: 'No claims waiting',
        message: 'When a client signs up and asks to be linked to their record, it appears here.',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        itemCount: pending.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final claim = pending[index];
          final matched = claim.matchedClientName;
          return ListTile(
            isThreeLine: true,
            title: Text(claim.claimedName),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${claim.claimedEmail} · ${claim.claimedPostcode}'),
                const SizedBox(height: 6),
                if (matched != null)
                  InfoTag(label: 'Suggested match: $matched', icon: Icons.link)
                else
                  const InfoTag(
                    label: 'No match found',
                    icon: Icons.help_outline,
                    color: AppColors.warning,
                  ),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.close, color: AppColors.error),
                  tooltip: 'Turn down',
                  onPressed: () => _rejectClaim(claim),
                ),
                IconButton(
                  icon: const Icon(Icons.check, color: AppColors.success),
                  tooltip: 'Approve and link',
                  // Always live. The suggested match is only a hint and misses
                  // often enough that this used to be a dead button; approving
                  // now opens the client list so the record can be named.
                  onPressed: () => _approveClaim(claim),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// What staff chose to do with a claim.
///
/// Two outcomes, because two things happen in practice: the person is already
/// one of Jess's clients and needs linking, or they signed up without ever
/// having been entered and need a record making.
class ClaimApproval {
  const ClaimApproval.link(ClientRecord this.client) : createNew = false;
  const ClaimApproval.createNew()
      : client = null,
        createNew = true;

  final ClientRecord? client;
  final bool createNew;
}

/// Which client record a claim gets linked to.
///
/// The server suggests a match, but it is only a hint — it looks at email, or
/// surname plus postcode, and a client who signs up with a different address
/// to the one on file matches neither. Staff name the record instead.
///
/// Records that already have a login are left out: the server refuses to move
/// one to a second account, so offering them would only produce a 409.
class _ClientPickerSheet extends StatefulWidget {
  const _ClientPickerSheet({required this.claim});

  final ClaimRequest claim;

  @override
  State<_ClientPickerSheet> createState() => _ClientPickerSheetState();
}

class _ClientPickerSheetState extends State<_ClientPickerSheet> {
  final _data = getIt<DataService>();
  final _search = TextEditingController();

  List<ClientRecord> _clients = const [];
  int _hiddenBecauseLinked = 0;
  String _query = '';
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final clients = await _data.getClients();
      if (!mounted) return;
      final linkable = clients.where((client) => !client.hasLogin).toList();
      setState(() {
        _clients = linkable;
        _hiddenBecauseLinked = clients.length - linkable.length;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  /// Postcodes are typed by hand, so compare them with the spaces taken out —
  /// the same trap that broke the server's own matching.
  static String _squash(String value) => value.toLowerCase().replaceAll(' ', '');

  List<ClientRecord> get _visible {
    final query = _query.trim().toLowerCase();
    final matches = query.isEmpty
        ? _clients
        : [
            for (final client in _clients)
              if (client.fullName.toLowerCase().contains(query) ||
                  (client.uid?.toLowerCase().contains(query) ?? false) ||
                  _squash(client.postcode).contains(_squash(query)))
                client,
          ];

    // Float the server's suggestion to the top when it found one.
    final suggested = widget.claim.matchedClientId;
    if (suggested == null) return matches;
    return [
      for (final client in matches)
        if (client.id == suggested) client,
      for (final client in matches)
        if (client.id != suggested) client,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final claim = widget.claim;
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.85,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Approve this claim',
                      style: Theme.of(context).textTheme.headlineSmall),
                  const SizedBox(height: 6),
                  Text(
                    '${claim.username} claims to be ${claim.claimedName} — '
                    '${claim.claimedEmail} · ${claim.claimedPostcode}',
                    style: TextStyle(fontSize: 12.5, color: context.mojo.muted),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _search,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Name, UID or postcode',
                      isDense: true,
                    ),
                    onChanged: (value) => setState(() => _query = value),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            // Always offered, not just when the search comes up empty: someone
            // who was never entered as a client is an ordinary case, not a
            // failure of the list below.
            ListTile(
              leading: Icon(Icons.person_add_alt, color: context.mojo.accent),
              title: const Text('Create a new client'),
              subtitle: Text('Not one of yours yet — make a record from ${claim.claimedName}'),
              onTap: () => Navigator.pop(context, const ClaimApproval.createNew()),
            ),
            const Divider(height: 1),
            Expanded(child: _body()),
          ],
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return ErrorRetry(error: _error!, onRetry: _load);

    final visible = _visible;
    if (visible.isEmpty) {
      return EmptyState(
        icon: Icons.person_off_outlined,
        title: _clients.isEmpty ? 'No records to link' : 'Nothing matches',
        message: _clients.isEmpty
            ? 'Every client record already has a login attached. Use "Create a '
                'new client" above if this is a new customer.'
            : 'No client matches "$_query". If they are new, create a record '
                'for them above.',
      );
    }

    return ListView.separated(
      itemCount: visible.length + (_hiddenBecauseLinked > 0 ? 1 : 0),
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        if (index == visible.length) {
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              '$_hiddenBecauseLinked client${_hiddenBecauseLinked == 1 ? '' : 's'} '
              'hidden — already linked to a login.',
              style: TextStyle(fontSize: 12, color: context.mojo.muted),
            ),
          );
        }
        final client = visible[index];
        final isSuggested = client.id == widget.claim.matchedClientId;
        return ListTile(
          title: Text(client.fullName),
          subtitle: Text(
            '${client.uid} · ${client.postcode} · '
            '${client.dogCount} dog${client.dogCount == 1 ? '' : 's'}',
          ),
          trailing: isSuggested
              ? const InfoTag(label: 'Suggested', icon: Icons.link)
              : const Icon(Icons.chevron_right),
          onTap: () => Navigator.pop(context, ClaimApproval.link(client)),
        );
      },
    );
  }
}
