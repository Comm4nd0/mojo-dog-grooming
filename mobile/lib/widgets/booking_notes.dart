import 'package:flutter/material.dart';

import '../constants/app_colors.dart';
import '../models/models.dart';
import '../services/data_service.dart';

/// What was written on today's booking, put in front of Jess at the groom.
///
/// Jess: *"just added a note to check one of their groins. Obviously not today
/// or anything but will it come up and show me the notes? If not would we be
/// able to add a pop up for when the groom is"*. It did not: a booking's notes
/// were only ever shown in that booking's own edit form, which is not a screen
/// anybody opens with a dog on the table.

/// Today's bookings with something written on them, for [dogId] **and every
/// other dog in the same visit**, this dog's first.
///
/// The whole visit, because the note lives on one dog's booking and a
/// household is groomed interleaved: "check one of their groins" has to come
/// up whichever of them goes on the table first. A cancelled booking's note
/// is about a groom that is not happening, and a completed one's has been
/// dealt with, so neither is offered.
List<Appointment> notesForGroom(List<Appointment> today, int dogId) {
  final live = [
    for (final booking in today)
      if (!booking.isCancelled && booking.status != 'COMPLETED') booking,
  ];
  final visits = {
    for (final booking in live)
      if (booking.dogId == dogId && booking.groupId != null) booking.groupId,
  };
  final noted = live.where((booking) => booking.hasNotes);
  return [
    ...noted.where((booking) => booking.dogId == dogId),
    ...noted.where(
      (booking) => booking.dogId != dogId && visits.contains(booking.groupId),
    ),
  ];
}

/// [notesForGroom], off today's diary. Throws if the diary cannot be read:
/// "no notes" and "could not look" are different answers and the caller has
/// to be able to say which.
Future<List<Appointment>> loadNotesForGroom(DataService data, int dogId) async {
  final now = DateTime.now();
  return notesForGroom(await data.getAppointments(from: now, to: now), dogId);
}

/// Identifies exactly what was shown, so the pop-up comes back when a note is
/// added or reworded and not every time the timer is reopened.
String bookingNotesKey(List<Appointment> bookings) =>
    [for (final booking in bookings) '${booking.id}:${booking.notes.trim()}'].join('\n');

/// The pop-up. Closed by its button and not by a stray tap beside it, because
/// a note that can be brushed away unread is the problem it is here to fix.
Future<void> showBookingNotes(BuildContext context, List<Appointment> bookings) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: const Text('Before you start'),
      content: SingleChildScrollView(child: _NoteList(bookings)),
      actions: [
        ElevatedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('GOT IT'),
        ),
      ],
    ),
  );
}

/// The same words, staying on the screen once the pop-up has been closed.
class BookingNotesPanel extends StatelessWidget {
  const BookingNotesPanel(this.bookings, {super.key});

  final List<Appointment> bookings;

  @override
  Widget build(BuildContext context) {
    if (bookings.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.all(12),
      color: context.mojo.tintWash,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.sticky_note_2_outlined, size: 18, color: context.mojo.accent),
          const SizedBox(width: 10),
          Expanded(child: _NoteList(bookings)),
        ],
      ),
    );
  }
}

class _NoteList extends StatelessWidget {
  const _NoteList(this.bookings);

  final List<Appointment> bookings;

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (index, booking) in bookings.indexed) ...[
            if (index > 0) const SizedBox(height: 10),
            // Always named, even alone: which of them it is about is half of
            // what the note says.
            Text(booking.dogName, style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(booking.notes.trim()),
          ],
        ],
      );
}
