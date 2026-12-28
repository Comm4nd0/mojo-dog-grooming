import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/models.dart' as models;
import 'offline_store.dart';

/// One dog's timing: its phases, the phase running now, and where it came
/// from. Held by [GroomTimerService], which owns several of these at once.
///
/// Elapsed time is always derived from wall-clock stamps rather than counted
/// ticks. A backgrounded app stops getting timer callbacks; a `DateTime`
/// difference does not care.
class GroomTimerSession {
  GroomTimerSession({
    required this.dogId,
    required this.dogName,
    this.appointmentId,
    this.usualMinutes = 0,
    String? clientReference,
    DateTime? startedAt,
  }) : clientReference = clientReference ?? newGroomReference(),
       startedAt = startedAt ?? DateTime.now();

  final int dogId;
  final String clientReference;

  /// When this groom began: the first phase started, not the first time the
  /// timer was looked at. It is the date the visit is filed under, and what
  /// finds the booking it belongs to.
  DateTime startedAt;
  bool get isWalkIn => dogId < 0;
  String dogName;
  int? appointmentId;
  int usualMinutes;

  final Map<String, int> elapsed = {};
  final Set<String> manual = {};
  String? runningPhase;
  DateTime? runningSince;

  /// The groom card as it stands, filled in while the clock is still going.
  ///
  /// Jess: *"is there a way that I can 'fill out the groom card' whilst doing
  /// the groom, so bits found in health check I remember to put on"*. The
  /// card used to open only once the timer was settled, so a lump found in
  /// the health check had to be carried in her head through the wash, the
  /// dry and the clip. This is the card's own record map, exactly as the
  /// card would send it, kept with the timing so that it survives the same
  /// things the timing survives — leaving the screen, and the app being
  /// killed. It is spent with the session: written up or discarded, together.
  Map<String, dynamic> draft = {};

  /// The booking notes already put in front of Jess for this groom, as
  /// `bookingNotesKey` spells them. Kept with the session rather than the
  /// screen, because she leaves and reopens the timer all through a groom and
  /// a pop-up every time is one she would learn to dismiss unread.
  String notesSeen = '';

  bool get isRunning => runningPhase != null;

  /// Whether anything has been put on the card yet.
  bool get hasDraft => draft.isNotEmpty;

  int secondsFor(String phase) {
    final banked = elapsed[phase] ?? 0;
    if (runningPhase != phase || runningSince == null) return banked;
    return banked + DateTime.now().difference(runningSince!).inSeconds;
  }

  int get totalSeconds => models.PhaseTiming.phaseOrder
      .fold(0, (sum, phase) => sum + secondsFor(phase));

  int get totalMinutes => (totalSeconds / 60).round();

  /// The groom is happening now, so date it now if it was not already dated
  /// today. A session is made when the timer is opened, which can be weeks
  /// before the dog is groomed.
  void _beginNow() {
    final now = DateTime.now();
    if (!hasTime || !_isSameDay(startedAt, now)) startedAt = now;
  }

  static bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  bool wasEnteredManually(String phase) => manual.contains(phase);

  /// Whether there is anything worth going back to — time on the clock, or a
  /// phase still running.
  bool get hasTime => totalSeconds > 0 || isRunning;

  /// The phase that has been running implausibly long, if any. See
  /// [GroomTimerService.implausibleRun].
  String? get leftRunningPhase {
    final since = runningSince;
    if (runningPhase == null || since == null) return null;
    return DateTime.now().difference(since) > GroomTimerService.implausibleRun
        ? runningPhase
        : null;
  }

  /// Bank the running phase, if any.
  void bank() {
    final phase = runningPhase;
    final since = runningSince;
    if (phase == null || since == null) return;
    elapsed[phase] = (elapsed[phase] ?? 0) + DateTime.now().difference(since).inSeconds;
    runningPhase = null;
    runningSince = null;
  }

  Map<String, dynamic> toJson() => {
        'dogId': dogId,
        'clientReference': clientReference,
        'startedAt': startedAt.toIso8601String(),
        'dogName': dogName,
        'appointmentId': appointmentId,
        'usualMinutes': usualMinutes,
        'elapsed': elapsed,
        'manual': manual.toList(),
        'runningPhase': runningPhase,
        'runningSince': runningSince?.toIso8601String(),
        if (draft.isNotEmpty) 'draft': draft,
        if (notesSeen.isNotEmpty) 'notesSeen': notesSeen,
      };

  /// Null when the blob has no usable dog in it.
  static GroomTimerSession? fromJson(Map<String, dynamic> data) {
    final dogId = (data['dogId'] as num?)?.toInt();
    if (dogId == null) return null;
    final session = GroomTimerSession(
      dogId: dogId,
      clientReference: data['clientReference']?.toString(),
      startedAt: DateTime.tryParse(data['startedAt']?.toString() ?? ''),
      dogName: data['dogName']?.toString() ?? '',
      appointmentId: (data['appointmentId'] as num?)?.toInt(),
      usualMinutes: (data['usualMinutes'] as num?)?.toInt() ?? 0,
    );
    session.elapsed.addAll({
      for (final entry in ((data['elapsed'] as Map?) ?? const {}).entries)
        if (entry.value is num) entry.key.toString(): (entry.value as num).toInt(),
    });
    session.manual
        .addAll(((data['manual'] as List?) ?? const []).map((e) => e.toString()));
    session.runningPhase = data['runningPhase']?.toString();
    session.runningSince = DateTime.tryParse(data['runningSince']?.toString() ?? '');
    if (data['draft'] is Map) {
      session.draft = Map<String, dynamic>.from(data['draft'] as Map);
    }
    session.notesSeen = data['notesSeen']?.toString() ?? '';
    if (session.runningPhase == null || session.runningSince == null) {
      // Half a record is no record — a phase without its start stamp would
      // count from zero and read as though it had only just begun.
      session.runningPhase = null;
      session.runningSince = null;
    }
    return session;
  }
}

/// The groom timers, held outside the screens that draw them.
///
/// Jess: *"is it not possible to have the timer running in the background,
/// mostly whilst prep, clipping or stripping just need to be able to check
/// notes as I figured out today whilst doing bunny"*. It could not: every
/// count lived in `_GroomTimerScreenState`, so backing out to read the dog's
/// handling notes threw the whole groom away with no warning. A timer you
/// cannot leave is a timer that has to be right first time.
///
/// **Timers, plural.** Her follow-up: *"can it be 'paused' so once all the
/// 'prep' done on one, the 'prep' for the other can be added? Like I will
/// bath one and they can 'dry' in the crate for a bit and I will get on with
/// 'bathing' the other dog"*. Dogs from one household are groomed
/// interleaved, so the service holds one session per dog, each with at most
/// one phase running — Bunny's dry counts on while Teddy is in the bath. What
/// it must never do is merge them: a phase belongs to exactly one dog.
///
/// Two things make this survive:
///
/// * it is a singleton, so navigating away only disposes the *view*;
/// * it writes itself to disk on every change, so an OS that kills the app
///   mid-groom — which iOS will do while the camera is open — does not take
///   two hours of timing with it.
///
/// Elapsed time is always derived from wall-clock stamps rather than counted
/// ticks. Storage is [FlutterSecureStorage] because it is already a
/// dependency, not because a running timer is a secret.
class GroomTimerService extends ChangeNotifier {
  GroomTimerService({FlutterSecureStorage? storage, this.accountScoped = false})
      : _storage = storage ?? const FlutterSecureStorage() {
    // Started here rather than awaited: listeners are notified if anything was
    // found, and the app is usable in the meantime either way. The future is
    // kept so a caller that *does* care can wait — see [ready].
    _restoring = accountScoped ? Future.value() : restore();
  }

  String _storageKey = 'mojo_groom_timer';
  final bool accountScoped;
  int _accountEpoch = 0;
  String? _scope;
  Future<void> _writes = Future.value();

  /// Past this, a running phase is far more likely to have been left on than
  /// to be real work. Nothing is discarded or capped on the strength of it —
  /// the screen says so and Jess types the real figure in, because a number
  /// this code invented would be indistinguishable from one she measured.
  static const implausibleRun = Duration(hours: 4);

  final FlutterSecureStorage _storage;

  Future<void>? _restoring;

  /// Completes once the sessions on disk have been read back, if there were
  /// any.
  ///
  /// Anything that decides *which dogs* the timer is on has to wait for this.
  /// The read is a keystore round trip and the constructor does not block on
  /// it, so without this a screen could open the timer for the dog in front of
  /// Jess and have the restore land a moment later and put the previous dog
  /// back — the timer showing Teddy on Bunny's groom.
  Future<void> get ready => _restoring ?? Future<void>.value();

  final List<GroomTimerSession> _sessions = [];
  Timer? _ticker;

  /// Every open session, in the order the dogs were opened.
  List<GroomTimerSession> get sessions => List.unmodifiable(_sessions);

  Future<void> activateAccount(String? scope) async {
    if (!accountScoped || scope == _scope) return;
    await _persist();
    await _writes.catchError((Object _) {});
    _accountEpoch++;
    _scope = scope;
    _sessions.clear();
    _syncTicker();
    _pendingPersist?.cancel();
    notifyListeners();
    if (scope == null) return;
    _storageKey = 'mojo_groom_timer_$scope';
    // Adopt the pre-account timers exactly once, on the first staff login.
    final existing = await _storage.read(key: _storageKey);
    if (existing == null) {
      final legacy = await _storage.read(key: 'mojo_groom_timer');
      if (legacy != null) {
        await _storage.write(key: _storageKey, value: legacy);
        await _storage.delete(key: 'mojo_groom_timer');
      }
    }
    _restoring = restore();
    await _restoring;
  }

  GroomTimerSession openWalkIn(String name) {
    var id = -DateTime.now().microsecondsSinceEpoch;
    while (sessionFor(id) != null) { id--; }
    return openFor(dogId: id, dogName: name);
  }

  GroomTimerSession? sessionFor(int dogId) {
    for (final session in _sessions) {
      if (session.dogId == dogId) return session;
    }
    return null;
  }

  /// The sessions worth showing — time on the clock, or a phase running.
  List<GroomTimerSession> get liveSessions =>
      [for (final session in _sessions) if (session.hasTime || session.hasDraft || session.isWalkIn) session];

  /// Whether anything at all is worth going back to.
  bool get hasAnySession => liveSessions.isNotEmpty;

  /// Point the timer at a dog, keeping anything already recorded for it —
  /// and keeping every *other* dog's session running untouched.
  ///
  /// Re-opening the screen mid-groom lands here, which is the whole point —
  /// a matching [dogId] leaves every count alone. A dog not yet timed gets a
  /// fresh session alongside the others; nothing is cleared, because
  /// switching dogs mid-morning is how Jess works a shared visit.
  GroomTimerSession openFor({
    required int dogId,
    required String dogName,
    int? appointmentId,
    int usualMinutes = 0,
  }) {
    var session = sessionFor(dogId);
    if (session == null) {
      session = GroomTimerSession(dogId: dogId, dogName: dogName);
      _sessions.add(session);
    } else if (!session.hasTime && !session.hasDraft) {
      // Opened before and never used, so nothing has begun yet.
      session.startedAt = DateTime.now();
    }
    session.dogName = dogName;
    if (usualMinutes > 0) session.usualMinutes = usualMinutes;
    // Only ever fill a blank: the server resolves the booking when nothing is
    // named, and a null arriving later must not wipe an id that was.
    session.appointmentId ??= appointmentId;
    _persist();
    notifyListeners();
    return session;
  }

  /// Start a phase for [dogId], or pause it if it is the one running.
  ///
  /// One phase at a time *per dog* — starting another banks the current one.
  /// Other dogs' phases keep counting: a dog drying in the crate is genuinely
  /// drying while Jess baths the next one, and that is the request this
  /// carries.
  void toggle(int dogId, String phase) {
    final session = sessionFor(dogId);
    if (session == null) return;
    if (session.runningPhase == phase) {
      session.bank();
    } else {
      session.bank();
      session._beginNow();
      session.runningPhase = phase;
      session.runningSince = DateTime.now();
      session.manual.remove(phase);
    }
    _syncTicker();
    _persist();
    notifyListeners();
  }

  /// Pause every running phase, across every dog.
  void pauseAll() {
    for (final session in _sessions) {
      session.bank();
    }
    _syncTicker();
    _persist();
    notifyListeners();
  }

  /// Type a phase in, for a groom that was not timed live.
  void setMinutes(int dogId, String phase, int minutes) {
    final session = sessionFor(dogId);
    if (session == null) return;
    if (session.runningPhase == phase) session.bank();
    // Typed in with nothing timed yet: this is the groom's first figure. On
    // an existing one it is a correction, which moves no dates.
    if (!session.hasTime && !session.hasDraft) session.startedAt = DateTime.now();
    session.elapsed[phase] = minutes * 60;
    if (minutes > 0) {
      session.manual.add(phase);
    } else {
      session.manual.remove(phase);
      session.elapsed.remove(phase);
    }
    _syncTicker();
    _persist();
    notifyListeners();
  }

  /// The phases that were actually used for [dogId]. Empty when nothing has
  /// been timed. Banks the running phase first, so the figure handed to the
  /// record card is settled.
  List<models.PhaseTiming> timingsNow(int dogId) {
    final session = sessionFor(dogId);
    if (session == null) return const [];
    session.bank();
    _syncTicker();
    _persist();
    notifyListeners();
    return _timingsOf(session);
  }

  /// The same phases as they stand this second, **without stopping
  /// anything**. For a card being filled in mid-groom, which shows the time
  /// so far and must not pause the phase Jess is in the middle of.
  List<models.PhaseTiming> timingsSnapshot(int dogId) {
    final session = sessionFor(dogId);
    if (session == null) return const [];
    return _timingsOf(session);
  }

  List<models.PhaseTiming> _timingsOf(GroomTimerSession session) => [
        for (final phase in models.PhaseTiming.phaseOrder)
          if (session.secondsFor(phase) > 0)
            models.PhaseTiming(
              phase: phase,
              durationSeconds: session.secondsFor(phase),
              enteredManually: session.manual.contains(phase),
            ),
      ];

  /// Keep the groom card as it stands for [dogId] — see
  /// [GroomTimerSession.draft]. Called on every change to the card, so the
  /// write to disk is coalesced rather than made per keystroke.
  void setDraft(int dogId, Map<String, dynamic> draft) {
    final session = sessionFor(dogId);
    if (session == null) return;
    session.draft = Map<String, dynamic>.from(draft);
    _persistSoon();
    notifyListeners();
  }

  /// Remember that these booking notes have been read for [dogId]'s groom —
  /// see [GroomTimerSession.notesSeen].
  void markNotesSeen(int dogId, String key) {
    final session = sessionFor(dogId);
    if (session == null || session.notesSeen == key) return;
    session.notesSeen = key;
    _persist();
  }

  /// Throw one dog's session away — after saving it, or when Jess says so.
  /// Every other dog's clock is untouched.
  Future<void> clearSession(int dogId) async {
    _pendingPersist?.cancel();
    _pendingPersist = null;
    _sessions.removeWhere((session) => session.dogId == dogId);
    _syncTicker();
    await _persist();
    notifyListeners();
  }

  /// Finish pending card writes before backgrounding or testing a restart.
  Future<void> flush() async {
    _pendingPersist?.cancel();
    _pendingPersist = null;
    await _persist();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _pendingPersist?.cancel();
    super.dispose();
  }

  void _syncTicker() {
    final anyRunning = _sessions.any((session) => session.isRunning);
    if (anyRunning && _ticker == null) {
      // Only so the clocks on screen move. The figures themselves come from
      // `runningSince`, so a missed tick costs nothing.
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) => notifyListeners());
    } else if (!anyRunning) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  // ── Disk ─────────────────────────────────────────────────────────────

  Timer? _pendingPersist;

  /// A write shortly, folding a burst of changes into one. Typing on the
  /// groom card changes the draft on every keystroke, and a keystore write
  /// per letter is more than the keystore deserves. Anything that persists
  /// directly in the meantime carries the draft with it anyway.
  void _persistSoon() {
    _pendingPersist?.cancel();
    _pendingPersist = Timer(const Duration(milliseconds: 300), () {
      _pendingPersist = null;
      _persist();
    });
  }

  Future<void> _persist() async {
    if (accountScoped && _scope == null) return;
    final key = _storageKey;
    final empty = _sessions.isEmpty;
    final raw = jsonEncode({'sessions': [for (final session in _sessions) session.toJson()]});
    _writes = _writes.catchError((Object _) {}).then((_) => empty
        ? _storage.delete(key: key) : _storage.write(key: key, value: raw));
    try { await _writes; } catch (_) {
      // Keep the live timer usable; finishing still requires durable storage.
    }
  }

  /// Read back the grooms that were in progress when the app last stopped.
  ///
  /// A phase left running keeps running — the stamp is absolute, so the count
  /// carries on from when it started rather than from now. If that turns out
  /// to be implausibly long, [GroomTimerSession.leftRunningPhase] says so and
  /// the screen warns rather than this quietly deciding what the real figure
  /// was.
  ///
  /// Understands both the multi-session blob and the single-session shape
  /// written before this build — the phone updates with a groom on the clock,
  /// and losing it to a format change would be exactly the loss persistence
  /// exists to prevent.
  Future<void> restore() async {
    final epoch = _accountEpoch;
    String? raw;
    try {
      raw = await _storage.read(key: _storageKey);
    } catch (_) {
      // A locked or wiped keystore is not worth failing to start over.
      return;
    }
    if (epoch != _accountEpoch || raw == null || raw.isEmpty) return;

    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;

      // Something opened the timer while this read was in flight. Memory is
      // the live state and disk is a snapshot of an older one, so disk
      // loses — restoring over the top is how the previous dog's name and
      // clock end up on the groom Jess is standing over.
      if (_sessions.isNotEmpty) return;

      final rows = data['sessions'] is List
          ? (data['sessions'] as List).whereType<Map>().toList()
          // The pre-multi-dog format: one session's fields at the top level.
          : [data];
      for (final row in rows) {
        final session =
            GroomTimerSession.fromJson(Map<String, dynamic>.from(row));
        if (session != null && sessionFor(session.dogId) == null) {
          _sessions.add(session);
        }
      }
      _syncTicker();
      notifyListeners();
    } catch (_) {
      // Unreadable is the same as absent, and a corrupt blob must not wedge
      // the timer for good.
      await _storage.delete(key: _storageKey);
    }
  }
}
