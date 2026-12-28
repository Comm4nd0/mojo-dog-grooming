import 'package:flutter/material.dart';

import '../../constants/app_colors.dart';
import '../../models/models.dart';
import '../../services/data_service.dart';
import '../../services/service_locator.dart';
import '../../widgets/common.dart';
import '../../widgets/duration_picker.dart';
import '../../widgets/service_picker.dart';

/// Every standing booking, and the way to change or stop one.
///
/// Setting one up has always been a switch on the booking form. There was
/// nowhere to see it again: a client who stopped coming had to be deleted out
/// of the diary one booking at a time.
class RepeatBookingsScreen extends StatefulWidget {
  const RepeatBookingsScreen({super.key});

  @override
  State<RepeatBookingsScreen> createState() => _RepeatBookingsScreenState();
}

class _RepeatBookingsScreenState extends State<RepeatBookingsScreen> {
  final _data = getIt<DataService>();
  List<RepeatBooking> _rows = const [];
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_rows.isEmpty) setState(() => _loading = true);
    try {
      final rows = await _data.getRepeatBookings();
      if (!mounted) return;
      setState(() {
        _rows = rows.where((row) => row.active).toList()
          ..sort((a, b) => a.dogName.toLowerCase().compareTo(b.dogName.toLowerCase()));
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Repeat bookings')),
        body: PageBody(child: _body()),
      );

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null && _rows.isEmpty) return ErrorRetry(error: _error!, onRetry: _load);
    if (_rows.isEmpty) {
      return const EmptyState(
        icon: Icons.event_repeat_outlined,
        title: 'Nothing repeats yet',
        message: 'Turn on “Repeat this booking” when you book a dog in.',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        itemCount: _rows.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final row = _rows[index];
          final time = TimeOfDay(hour: row.hour, minute: row.minute).format(context);
          return ListTile(
            title: Text(row.dogName),
            subtitle: Text([
              row.clientName,
              '${row.everyLabel} at $time',
              row.nextDate == null ? 'Nothing booked' : 'Next ${formatDate(row.nextDate!)}',
              if (row.endDate != null) 'Until ${formatDate(row.endDate!)}',
            ].where((part) => part.isNotEmpty).join(' · ')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              final changed = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => RepeatBookingFormScreen(seriesId: row.id)),
              );
              if (changed == true) _load();
            },
          );
        },
      ),
    );
  }
}

/// One standing booking. Pops `true` when the diary has changed.
class RepeatBookingFormScreen extends StatefulWidget {
  const RepeatBookingFormScreen({super.key, required this.seriesId});

  final int seriesId;

  @override
  State<RepeatBookingFormScreen> createState() => _RepeatBookingFormScreenState();
}

class _RepeatBookingFormScreenState extends State<RepeatBookingFormScreen> {
  final _data = getIt<DataService>();
  final _notes = TextEditingController();

  RepeatBooking? _row;
  List<ServiceItem> _services = const [];
  Object? _error;
  bool _busy = false;

  int _weeks = 6;
  TimeOfDay _time = const TimeOfDay(hour: 9, minute: 0);
  int? _minutes;
  Set<int> _picked = {};
  DateTime? _until;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _notes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final row = await _data.getRepeatBooking(widget.seriesId);
      final services = await _data.getServices();
      if (!mounted) return;
      setState(() {
        _row = row;
        _services = services;
        _weeks = row.intervalWeeks;
        _time = TimeOfDay(hour: row.hour, minute: row.minute);
        _minutes = row.durationMinutes;
        _picked = {...row.serviceIds};
        _until = row.endDate;
        _notes.text = row.notes;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  /// What is on the form now, in the server's own field names. Compared with
  /// [_saved] to send only what changed: a field sent back unchanged is not
  /// harmless here, because some of them replace every booking to come.
  Map<String, dynamic> get _form => {
        'interval_weeks': _weeks,
        'preferred_time': _clock(_time),
        'duration_minutes': _minutes,
        'services': _picked.toList()..sort(),
        'end_date': _day(_until),
        'notes': _notes.text.trim(),
      };

  Map<String, dynamic> _saved(RepeatBooking row) => {
        'interval_weeks': row.intervalWeeks,
        'preferred_time': _clock(TimeOfDay(hour: row.hour, minute: row.minute)),
        'duration_minutes': row.durationMinutes,
        'services': [...row.serviceIds]..sort(),
        'end_date': _day(row.endDate),
        'notes': row.notes,
      };

  static String _clock(TimeOfDay time) =>
      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
  static String? _day(DateTime? date) => date?.toIso8601String().split('T').first;

  Map<String, dynamic> get _changes {
    final row = _row;
    if (row == null) return const {};
    final before = _saved(row);
    return {
      for (final entry in _form.entries)
        if ('${entry.value}' != '${before[entry.key]}') entry.key: entry.value,
    };
  }

  static String _count(int n) => '$n booking${n == 1 ? '' : 's'}';

  Future<void> _save() async {
    final changes = _changes;
    if (changes.isEmpty) {
      Navigator.of(context).pop(false);
      return;
    }
    await _send(changes, (row) {
      if (row.removed == 0 && row.made == 0) return 'Saved.';
      if (row.made == 0) return 'Saved. ${_count(row.removed)} taken out of the diary.';
      if (row.removed == 0) return 'Saved. ${_count(row.made)} added to the diary.';
      return 'Saved. ${_count(row.removed)} replaced with ${row.made}.';
    });
  }

  Future<void> _stop() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Stop repeating ${_row!.dogName}?'),
        content: const Text(
          'Bookings still to come are taken out of the diary. Any you have '
          'changed, confirmed or put a note on are left for you to decide.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('KEEP IT'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('STOP'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _send({'active': false}, (row) {
      // Whatever is left is a booking somebody meant, so say it is there.
      final left = row.nextDate == null ? '' : ' One is still booked for ${formatDate(row.nextDate!)}.';
      return 'Stopped. ${_count(row.removed)} taken out of the diary.$left';
    });
  }

  Future<void> _send(
    Map<String, dynamic> changes,
    String Function(RepeatBooking) say,
  ) async {
    setState(() => _busy = true);
    try {
      final row = await _data.updateRepeatBooking(widget.seriesId, changes);
      if (!mounted) return;
      showSnack(context, say(row));
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      showSnack(context, error.toString(), isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = _row;
    return Scaffold(
      appBar: AppBar(title: Text(row == null ? 'Repeat booking' : '${row.dogName}, repeating')),
      body: PageBody(
        child: _error != null
            ? ErrorRetry(error: _error!, onRetry: _load)
            : row == null
                ? const Center(child: CircularProgressIndicator())
                : _fields(row),
      ),
    );
  }

  Widget _fields(RepeatBooking row) => ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          if (!row.active)
            Text('This one has been stopped.', style: TextStyle(color: context.mojo.muted)),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(_weeks == 1 ? 'Every week' : 'Every $_weeks weeks'),
            subtitle: Text(
              row.nextDate == null ? 'Nothing booked' : 'Next ${formatDate(row.nextDate!)}',
            ),
          ),
          Slider(
            value: _weeks.toDouble().clamp(1, 16),
            min: 1,
            max: 16,
            divisions: 15,
            label: '$_weeks weeks',
            onChanged: (value) => setState(() => _weeks = value.round()),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.schedule),
            title: Text(_time.format(context)),
            subtitle: const Text('Start'),
            onTap: () async {
              final picked = await showTimePicker(context: context, initialTime: _time);
              if (picked != null && mounted) setState(() => _time = picked);
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.timelapse),
            title: Text(_minutes == null ? 'The dog’s usual time' : formatDuration(_minutes!)),
            subtitle: const Text('Length'),
            trailing: _minutes == null
                ? null
                : IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Go back to the usual time',
                    onPressed: () => setState(() => _minutes = null),
                  ),
            onTap: () async {
              final picked = await showDurationPicker(context, initialMinutes: _minutes ?? 90);
              if (picked != null && mounted) setState(() => _minutes = picked);
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event_busy_outlined),
            title: Text(_until == null ? 'Carries on until you stop it' : formatDate(_until!)),
            subtitle: const Text('Last one on or before'),
            trailing: _until == null
                ? null
                : IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'No end date',
                    onPressed: () => setState(() => _until = null),
                  ),
            onTap: () async {
              final today = DateUtils.dateOnly(DateTime.now());
              final picked = await showDatePicker(
                context: context,
                initialDate: _until == null || _until!.isBefore(today) ? today : _until,
                firstDate: today,
                lastDate: today.add(const Duration(days: 365 * 5)),
              );
              if (picked != null && mounted) setState(() => _until = picked);
            },
          ),
          if (_services.isNotEmpty) ...[
            const SectionHeader(title: 'What is being done'),
            if (_picked.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'Nothing chosen, so what the dog usually has.',
                  style: TextStyle(fontSize: 13, color: context.mojo.muted),
                ),
              ),
            ServicePicker(
              services: _services,
              selected: _picked,
              onChanged: (next) => setState(() => _picked = next),
            ),
          ],
          const SizedBox(height: 16),
          MojoTextField(
            controller: _notes,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'Notes on every booking'),
          ),
          const SizedBox(height: 24),
          ElevatedButton(
            onPressed: _busy ? null : _save,
            child: Text(_busy ? 'SAVING…' : 'SAVE CHANGES'),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Bookings already changed, confirmed or with their own note stay as they are.',
              style: TextStyle(fontSize: 12, color: context.mojo.muted),
            ),
          ),
          if (row.active) ...[
            const SizedBox(height: 16),
            TextButton(
              onPressed: _busy ? null : _stop,
              style: TextButton.styleFrom(foregroundColor: AppColors.error),
              child: const Text('STOP REPEATING'),
            ),
          ],
        ],
      );
}
