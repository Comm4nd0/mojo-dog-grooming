/// Data models mirroring the API payloads.
///
/// Staff-only fields (temperament, chatty, private notes) are nullable here on
/// purpose: the server strips them for client logins, so a null means "not
/// visible to me", not "not set". Never render one without a null check, and
/// never assume the field arrived.
library;

import 'package:intl/intl.dart';

final _dateFormat = DateFormat('d MMM yyyy');
final _timeFormat = DateFormat('HH:mm');
final _currency = NumberFormat.currency(locale: 'en_GB', symbol: '£', decimalDigits: 2);

String formatDate(DateTime value) => _dateFormat.format(value);
String formatTime(DateTime value) => _timeFormat.format(value);
String formatMoney(num value) => _currency.format(value);

String formatDuration(int minutes) {
  if (minutes < 60) return '${minutes}m';
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  return rest == 0 ? '${hours}h' : '${hours}h ${rest}m';
}

/// `1:04:09`, or `04:09` under the hour.
///
/// Beside [formatDuration] rather than in the timer screen because it is not
/// only the timer's any more: a saved visit shows the same phase figures back,
/// and importing the screen to read them would be a cycle.
String formatClock(int seconds) {
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

num _num(dynamic value) {
  if (value == null) return 0;
  if (value is num) return value;
  return num.tryParse(value.toString()) ?? 0;
}

DateTime? _dateTime(dynamic value) =>
    value == null ? null : DateTime.tryParse(value.toString())?.toLocal();

/// A three-state boolean off the wire, where null means "the server has no
/// answer" rather than "no".
///
/// Deliberately not `value == true`: that coerces both a missing key and an
/// explicit null to false, which is the bug this file keeps having to undo.
bool? _tristate(dynamic value) => value is bool ? value : null;

class CurrentUser {
  final int id;
  final String username;
  final String email;
  final String firstName;
  final String lastName;
  final bool isStaff;

  /// Gates the account-management screen. Handing out a password reset link is
  /// a step past ordinary staff access, so the server checks it too — this
  /// only decides whether the tile is worth showing.
  final bool isSuperuser;
  final int? clientId;

  /// Rebuilt from what this phone remembered, because the server could not be
  /// asked. [clientId] is null here when it was never written down, which is
  /// not the same as there being no record.
  final bool isFromThisDevice;

  const CurrentUser({
    required this.id,
    required this.username,
    required this.email,
    required this.isStaff,
    this.firstName = '',
    this.lastName = '',
    this.isSuperuser = false,
    this.clientId,
    this.isFromThisDevice = false,
  });

  factory CurrentUser.fromJson(Map<String, dynamic> json) => CurrentUser(
        id: json['id'] as int,
        username: json['username']?.toString() ?? '',
        email: json['email']?.toString() ?? '',
        firstName: json['first_name']?.toString() ?? '',
        lastName: json['last_name']?.toString() ?? '',
        isStaff: json['is_staff'] == true,
        isSuperuser: json['is_superuser'] == true,
        clientId: json['client_id'] as int?,
      );

  /// What to call this person on screen.
  ///
  /// Jess asked to be "Jessica Croll" rather than "jess" — which was her
  /// *username* showing, because that was all this had. The username is still
  /// what she signs in with and is not something to change lightly; her name
  /// is a separate thing, and this is it.
  String get displayName {
    final full = [firstName, lastName].where((part) => part.isNotEmpty).join(' ');
    return full.isEmpty ? username : full;
  }

  /// A client login with no linked record can't see anything yet — the app
  /// routes these to the "claim your profile" flow.
  ///
  /// Only when the server said so. Opening the app with no signal is not a
  /// reason to ask somebody who has been a client for years to prove it.
  bool get needsToClaimProfile => !isStaff && clientId == null && !isFromThisDevice;
}

/// A reference entry: what an ailment means, and what it means for a groom.
///
/// **Nothing here is written by the app.** It is veterinary information, and
/// [source] exists so an entry is attributable to whoever said it — one with
/// no source is one to be wary of.
class MedicalNote {
  final int id;
  final String title;
  final String kind;
  final String kindDisplay;
  final String whatItMeans;
  final String groomingCare;
  final String firstAid;
  final String source;
  final List<int> breedIds;
  final List<String> breedNames;

  const MedicalNote({
    required this.id,
    required this.title,
    this.kind = 'AILMENT',
    this.kindDisplay = '',
    this.whatItMeans = '',
    this.groomingCare = '',
    this.firstAid = '',
    this.source = '',
    this.breedIds = const [],
    this.breedNames = const [],
  });

  factory MedicalNote.fromJson(Map<String, dynamic> json) => MedicalNote(
        id: json['id'] as int,
        title: json['title']?.toString() ?? '',
        kind: json['kind']?.toString() ?? 'AILMENT',
        kindDisplay: json['kind_display']?.toString() ?? '',
        whatItMeans: json['what_it_means']?.toString() ?? '',
        groomingCare: json['grooming_care']?.toString() ?? '',
        firstAid: json['first_aid']?.toString() ?? '',
        source: json['source']?.toString() ?? '',
        breedIds: ((json['breeds'] as List?) ?? const [])
            .map((b) => (b as num).toInt())
            .toList(),
        breedNames: ((json['breed_names'] as List?) ?? const [])
            .map((b) => b.toString())
            .toList(),
      );

  bool get isAttributed => source.trim().isNotEmpty;
}

/// Jess's breed standards record — "a little snippet of the whole dog".
///
/// Started as three numbers (time, price, interval) and is now the reference
/// sheet she looks a breed up in. Everything descriptive is free text: she is
/// still working out what belongs here, and a fixed option list would be
/// something to work around rather than with.
///
/// [sizeBand] and [coatType] are the two axes of the price grid, so they are
/// the two that are not merely descriptive.
class Breed {
  final int id;
  final String name;
  final String coatType;
  final String coatTypeDisplay;
  final String sizeBand;
  final String sizeBandDisplay;

  /// False for hairless, corded and silky — the three coats Jess's price list
  /// does not cover. Say "not on the price list" rather than showing a figure
  /// nobody set.
  final bool isPricedByTheGrid;

  final int avgGroomMinutes;
  final num avgPrice;
  final int avgScheduleWeeks;

  final String kennelClubGroup;
  final String kennelClubGroupDisplay;
  final String activityLevel;
  final String activityLevelDisplay;
  final int? lifeSpanMinYears;
  final int? lifeSpanMaxYears;
  final int? heightMinCm;
  final int? heightMaxCm;
  final num? weightMinKg;
  final num? weightMaxKg;
  final String originalPurpose;

  /// What the breed is generally like, in Jess's words off the Kennel Club's
  /// pages. Nothing seeds it and nothing here writes it — see the model.
  ///
  /// Not a substitute for [Dog.temperament], which is the dog in front of you
  /// and drives the booking limits.
  final String typicalTemperament;

  final String chestShape;
  final String headType;
  final String earShape;
  /// Renamed from `headShape` at Jess's request — `headType` already covered
  /// the head, and the tail had nowhere to go.
  final String tailShape;
  final String coatColours;

  final String groomingTechnique;
  final String groomStyleBody;
  final String groomStyleHead;
  final String groomStyleFeet;
  final String groomStyleTail;
  final String groomStyleEars;

  final String commonAilments;
  final String notes;
  final List<MedicalNote> medicalNotes;

  const Breed({
    required this.id,
    required this.name,
    required this.coatType,
    required this.avgGroomMinutes,
    required this.avgPrice,
    required this.avgScheduleWeeks,
    this.coatTypeDisplay = '',
    this.sizeBand = '',
    this.sizeBandDisplay = '',
    this.isPricedByTheGrid = true,
    this.kennelClubGroup = '',
    this.kennelClubGroupDisplay = '',
    this.activityLevel = '',
    this.activityLevelDisplay = '',
    this.lifeSpanMinYears,
    this.lifeSpanMaxYears,
    this.heightMinCm,
    this.heightMaxCm,
    this.weightMinKg,
    this.weightMaxKg,
    this.originalPurpose = '',
    this.typicalTemperament = '',
    this.chestShape = '',
    this.headType = '',
    this.earShape = '',
    this.tailShape = '',
    this.coatColours = '',
    this.groomingTechnique = '',
    this.groomStyleBody = '',
    this.groomStyleHead = '',
    this.groomStyleFeet = '',
    this.groomStyleTail = '',
    this.groomStyleEars = '',
    this.commonAilments = '',
    this.notes = '',
    this.medicalNotes = const [],
  });

  factory Breed.fromJson(Map<String, dynamic> json) => Breed(
        id: json['id'] as int,
        name: json['name']?.toString() ?? '',
        coatType: json['coat_type']?.toString() ?? '',
        coatTypeDisplay: json['coat_type_display']?.toString() ?? '',
        sizeBand: json['size_band']?.toString() ?? '',
        sizeBandDisplay: json['size_band_display']?.toString() ?? '',
        isPricedByTheGrid: json['is_priced_by_the_grid'] != false,
        avgGroomMinutes: (json['avg_groom_minutes'] as num?)?.toInt() ?? 0,
        avgPrice: _num(json['avg_price']),
        avgScheduleWeeks: (json['avg_schedule_weeks'] as num?)?.toInt() ?? 0,
        kennelClubGroup: json['kennel_club_group']?.toString() ?? '',
        kennelClubGroupDisplay: json['kennel_club_group_display']?.toString() ?? '',
        activityLevel: json['activity_level']?.toString() ?? '',
        activityLevelDisplay: json['activity_level_display']?.toString() ?? '',
        lifeSpanMinYears: (json['life_span_min_years'] as num?)?.toInt(),
        lifeSpanMaxYears: (json['life_span_max_years'] as num?)?.toInt(),
        heightMinCm: (json['height_min_cm'] as num?)?.toInt(),
        heightMaxCm: (json['height_max_cm'] as num?)?.toInt(),
        weightMinKg: json['weight_min_kg'] == null ? null : _num(json['weight_min_kg']),
        weightMaxKg: json['weight_max_kg'] == null ? null : _num(json['weight_max_kg']),
        originalPurpose: json['original_purpose']?.toString() ?? '',
        typicalTemperament: json['typical_temperament']?.toString() ?? '',
        chestShape: json['chest_shape']?.toString() ?? '',
        headType: json['head_type']?.toString() ?? '',
        earShape: json['ear_shape']?.toString() ?? '',
        tailShape: json['tail_shape']?.toString() ?? '',
        coatColours: json['coat_colours']?.toString() ?? '',
        groomingTechnique: json['grooming_technique']?.toString() ?? '',
        groomStyleBody: json['groom_style_body']?.toString() ?? '',
        groomStyleHead: json['groom_style_head']?.toString() ?? '',
        groomStyleFeet: json['groom_style_feet']?.toString() ?? '',
        groomStyleTail: json['groom_style_tail']?.toString() ?? '',
        groomStyleEars: json['groom_style_ears']?.toString() ?? '',
        commonAilments: json['common_ailments']?.toString() ?? '',
        notes: json['notes']?.toString() ?? '',
        medicalNotes: ((json['medical_notes'] as List?) ?? const [])
            .map((n) => MedicalNote.fromJson(n as Map<String, dynamic>))
            .toList(),
      );

  /// "12–15 years", "from 12 years", or blank. Never a half-written range.
  String get lifeSpanLabel => _range(lifeSpanMinYears, lifeSpanMaxYears, 'years');
  String get heightLabel => _range(heightMinCm, heightMaxCm, 'cm');
  String get weightLabel => _range(weightMinKg, weightMaxKg, 'kg');

  static String _range(num? low, num? high, String unit) {
    String n(num value) =>
        value == value.roundToDouble() ? value.toStringAsFixed(0) : '$value';
    if (low != null && high != null) {
      return low == high ? '${n(low)} $unit' : '${n(low)}–${n(high)} $unit';
    }
    if (low != null) return 'from ${n(low)} $unit';
    if (high != null) return 'up to ${n(high)} $unit';
    return '';
  }

  /// What this breed suggests a new dog's preferences should start as.
  ///
  /// Head maps to the dog's *face*: the breed record says head, a dog's
  /// preferences say face, and a groomer means the same area. Skirt has no
  /// breed counterpart. Blank styles are left out, so nothing is overwritten
  /// with emptiness.
  Map<String, String> get preferenceDefaults => {
        if (groomStyleBody.isNotEmpty) 'pref_body': groomStyleBody,
        if (groomStyleHead.isNotEmpty) 'pref_face': groomStyleHead,
        if (groomStyleFeet.isNotEmpty) 'pref_feet': groomStyleFeet,
        if (groomStyleTail.isNotEmpty) 'pref_tail': groomStyleTail,
        if (groomStyleEars.isNotEmpty) 'pref_ears': groomStyleEars,
      };

  /// Whether anyone has filled in the descriptive half yet.
  bool get hasStandardsRecord =>
      kennelClubGroupDisplay.isNotEmpty ||
      originalPurpose.isNotEmpty ||
      typicalTemperament.isNotEmpty ||
      groomingTechnique.isNotEmpty ||
      coatColours.isNotEmpty;
}

/// One thing Jess does — Full Groom, Nail Clipping, Hand Stripping.
///
/// [minutes] and [price] are **nullable and often null**: her price list
/// covers full grooms only, so everything else is blank until she fills it in.
/// Never render a null as a price. A service with [takesDogDefaults] is priced
/// off the dog instead, i.e. off the breed grid.
/// A standing booking: the rule, not the bookings it has made.
class RepeatBooking {
  final int id;
  final int dogId;
  final String dogName;
  final String clientName;
  final int intervalWeeks;
  final int hour;
  final int minute;

  /// Null means worked out from what is being done, not zero.
  final int? durationMinutes;
  final List<int> serviceIds;
  final List<String> serviceNames;
  final DateTime? endDate;
  final DateTime? nextDate;
  final bool active;
  final String notes;

  /// What the last edit did to the diary.
  final int removed;
  final int made;

  const RepeatBooking({
    required this.id,
    required this.dogId,
    required this.dogName,
    required this.clientName,
    required this.intervalWeeks,
    required this.hour,
    required this.minute,
    required this.active,
    this.durationMinutes,
    this.serviceIds = const [],
    this.serviceNames = const [],
    this.endDate,
    this.nextDate,
    this.notes = '',
    this.removed = 0,
    this.made = 0,
  });

  factory RepeatBooking.fromJson(Map<String, dynamic> json) {
    final time = (json['preferred_time']?.toString() ?? '').split(':');
    return RepeatBooking(
      id: json['id'] as int,
      dogId: (json['dog'] as num?)?.toInt() ?? 0,
      dogName: json['dog_name']?.toString() ?? '',
      clientName: json['client_name']?.toString() ?? '',
      intervalWeeks: (json['interval_weeks'] as num?)?.toInt() ?? 1,
      hour: time.isNotEmpty ? int.tryParse(time[0]) ?? 9 : 9,
      minute: time.length > 1 ? int.tryParse(time[1]) ?? 0 : 0,
      durationMinutes: (json['duration_minutes'] as num?)?.toInt(),
      serviceIds: [for (final id in (json['services'] as List?) ?? const []) (id as num).toInt()],
      serviceNames: [
        for (final row in (json['services_detail'] as List?) ?? const [])
          (row as Map)['name']?.toString() ?? '',
      ],
      endDate: DateTime.tryParse(json['end_date']?.toString() ?? ''),
      nextDate: DateTime.tryParse(json['next_date']?.toString() ?? ''),
      active: json['active'] == true,
      notes: json['notes']?.toString() ?? '',
      removed: (json['removed'] as num?)?.toInt() ?? 0,
      made: (json['made'] as num?)?.toInt() ?? 0,
    );
  }

  String get everyLabel => intervalWeeks == 1 ? 'Every week' : 'Every $intervalWeeks weeks';
}

class ServiceItem {
  final int id;
  final String code;
  final String name;

  /// GROOM or NAILS — which record card this belongs to.
  final String category;
  final int? minutes;
  final num? price;
  final bool takesDogDefaults;
  final int sortOrder;

  const ServiceItem({
    required this.id,
    required this.code,
    required this.name,
    required this.category,
    required this.minutes,
    required this.price,
    required this.takesDogDefaults,
    required this.sortOrder,
  });

  factory ServiceItem.fromJson(Map<String, dynamic> json) => ServiceItem(
        id: json['id'] as int,
        code: json['code']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        category: json['category']?.toString() ?? ServiceType.groom,
        minutes: (json['default_minutes'] as num?)?.toInt(),
        price: json['default_price'] == null ? null : _num(json['default_price']),
        takesDogDefaults: json['takes_dog_defaults'] == true,
        sortOrder: (json['sort_order'] as num?)?.toInt() ?? 0,
      );

  /// What to show under the name. "Not set" rather than a made-up figure.
  String get summary {
    if (takesDogDefaults) return "The dog's own time and price";
    final length = minutes == null ? 'Length not set' : formatDuration(minutes!);
    final cost = price == null ? 'price not set' : formatMoney(price!);
    return '$length · $cost';
  }

  bool get isPriced => takesDogDefaults || price != null;
}

/// A client's request to have their own details corrected.
class ChangeRequest {
  final int id;
  final int clientId;
  final String clientName;
  final String requestedByUsername;
  final Map<String, dynamic> changes;
  final String status;
  final DateTime? createdAt;

  const ChangeRequest({
    required this.id,
    required this.clientId,
    required this.clientName,
    required this.requestedByUsername,
    required this.changes,
    required this.status,
    this.createdAt,
  });

  factory ChangeRequest.fromJson(Map<String, dynamic> json) => ChangeRequest(
        id: json['id'] as int,
        clientId: (json['client'] as num?)?.toInt() ?? 0,
        clientName: json['client_name']?.toString() ?? '',
        requestedByUsername: json['requested_by_username']?.toString() ?? '',
        changes: Map<String, dynamic>.from(json['changes'] as Map? ?? const {}),
        status: json['status']?.toString() ?? 'PENDING',
        createdAt: _dateTime(json['created_at']),
      );

  static const _labels = {
    'first_name': 'First name',
    'last_name': 'Last name',
    'phone': 'Phone',
    'email': 'Email',
    'address': 'Address',
    'postcode': 'Postcode',
    'emergency_contact_name': 'Emergency contact',
    'emergency_contact_phone': 'Their number',
  };

  static String labelFor(String field) => _labels[field] ?? field;

  String get summary =>
      changes.entries.map((e) => '${labelFor(e.key)}: ${e.value}').join('\n');
}

/// A scanned document filed against a dog.
///
/// [downloadUrl] is the only way to reach the file: it lives outside the
/// publicly served media directory, because a scanned intake form carries the
/// client's address, phone and signature.
class DogDocument {
  final int id;
  final int dogId;
  final String title;
  final String kind;
  final String kindDisplay;
  final bool visibleToClient;
  final String originalFilename;
  final String contentType;
  final int sizeBytes;
  final String downloadUrl;
  final DateTime? createdAt;

  const DogDocument({
    required this.id,
    required this.dogId,
    required this.title,
    required this.kind,
    required this.kindDisplay,
    required this.visibleToClient,
    required this.originalFilename,
    required this.contentType,
    required this.sizeBytes,
    required this.downloadUrl,
    this.createdAt,
  });

  factory DogDocument.fromJson(Map<String, dynamic> json) => DogDocument(
        id: json['id'] as int,
        dogId: (json['dog'] as num?)?.toInt() ?? 0,
        title: json['title']?.toString() ?? '',
        kind: json['kind']?.toString() ?? 'OTHER',
        kindDisplay: json['kind_display']?.toString() ?? '',
        visibleToClient: json['visible_to_client'] == true,
        originalFilename: json['original_filename']?.toString() ?? '',
        contentType: json['content_type']?.toString() ?? '',
        sizeBytes: (json['size_bytes'] as num?)?.toInt() ?? 0,
        downloadUrl: json['download_url']?.toString() ?? '',
        createdAt: _dateTime(json['created_at']),
      );

  String get sizeLabel {
    if (sizeBytes >= 1024 * 1024) {
      return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(sizeBytes / 1024).round()} KB';
  }
}

/// How much is waiting for Jess. Drives the badge on the More tab.
class PendingCounts {
  final int appointmentRequests;
  final int intakeSubmissions;
  final int claimRequests;
  final int changeRequests;
  final int dogChangeRequests;
  final int passwordResetRequests;
  final int total;

  const PendingCounts({
    this.appointmentRequests = 0,
    this.intakeSubmissions = 0,
    this.claimRequests = 0,
    this.changeRequests = 0,
    this.dogChangeRequests = 0,
    this.passwordResetRequests = 0,
    this.total = 0,
  });

  factory PendingCounts.fromJson(Map<String, dynamic> json) => PendingCounts(
        appointmentRequests: (json['appointment_requests'] as num?)?.toInt() ?? 0,
        intakeSubmissions: (json['intake_submissions'] as num?)?.toInt() ?? 0,
        claimRequests: (json['claim_requests'] as num?)?.toInt() ?? 0,
        changeRequests: (json['change_requests'] as num?)?.toInt() ?? 0,
        dogChangeRequests: (json['dog_change_requests'] as num?)?.toInt() ?? 0,
        // Absent unless the signed-in user is a superuser.
        passwordResetRequests: (json['password_reset_requests'] as num?)?.toInt() ?? 0,
        total: (json['total'] as num?)?.toInt() ?? 0,
      );
}

/// One handling grade: what Jess calls it, and how many she'll take a day.
///
/// The five [code]s are fixed — every dog stores one — but the [label] is
/// hers to change in Settings, so nothing in the app should hardcode wording.
/// Anywhere a grade is named, the name comes from here or from the server's
/// `temperament_display`.
class TemperamentGrade {
  final int id;
  final String code;
  final String label;

  /// Blank means no limit, not zero.
  final int? maxPerDay;
  final int sortOrder;

  const TemperamentGrade({
    required this.id,
    required this.code,
    required this.label,
    required this.maxPerDay,
    required this.sortOrder,
  });

  factory TemperamentGrade.fromJson(Map<String, dynamic> json) => TemperamentGrade(
        id: json['id'] as int,
        code: json['temperament']?.toString() ?? '',
        label: json['label']?.toString() ?? '',
        maxPerDay: (json['max_per_day'] as num?)?.toInt(),
        sortOrder: (json['sort_order'] as num?)?.toInt() ?? 0,
      );

  String get capLabel => maxPerDay == null ? 'No limit' : '$maxPerDay a day';
}

/// One of the six disclaimers off the paper booking card, as answered.
class Consent {
  final int id;
  final String kind;
  final String kindDisplay;
  final bool agreed;
  final String signedName;
  final DateTime? signedAt;

  const Consent({
    required this.id,
    required this.kind,
    required this.kindDisplay,
    required this.agreed,
    required this.signedName,
    this.signedAt,
  });

  factory Consent.fromJson(Map<String, dynamic> json) => Consent(
        id: (json['id'] as num?)?.toInt() ?? 0,
        kind: json['kind']?.toString() ?? '',
        kindDisplay: json['kind_display']?.toString() ?? '',
        agreed: json['agreed'] == true,
        signedName: json['signed_name']?.toString() ?? '',
        signedAt: _dateTime(json['signed_at']),
      );
}

/// One of the six disclaimers, with the wording as the server currently has it.
///
/// Served rather than hardcoded here: two copies of a string drift, and the
/// copy that matters is the one stored against a signature. The app also needs
/// the list *before* any consent exists — the walk-in case — so it cannot read
/// them off existing rows.
class ConsentKindOption {
  final String kind;
  final String label;
  final bool required;

  const ConsentKindOption({
    required this.kind,
    required this.label,
    required this.required,
  });

  factory ConsentKindOption.fromJson(Map<String, dynamic> json) => ConsentKindOption(
        kind: json['kind']?.toString() ?? '',
        label: json['label']?.toString() ?? '',
        required: json['required'] == true,
      );
}

class ClientRecord {
  final int id;

  /// Jess's filing reference, e.g. MOJO-001.
  ///
  /// Null for a client login — she asked for it to be hidden from them. Null
  /// means "the server withheld it", the same as every other gated field, so
  /// it must not be coerced to an empty string.
  final String? uid;
  final String firstName;
  final String lastName;
  final String fullName;
  final String email;
  final String phone;
  final String address;
  final String postcode;
  final String emergencyContactName;
  final String emergencyContactPhone;
  final int dogCount;
  final bool hasLogin;
  final List<Consent> consents;

  /// Whether photos of this client's dogs may be used publicly.
  ///
  /// Null means nobody has ever asked, which is **not** the same as "no".
  /// Anything about to publish a photo must treat null as "don't".
  final bool? photoConsent;

  /// Staff-only. Null when the current login is a client.
  final bool? chatty;
  final bool? leafletReceived;
  /// Jess's reading of an owner, not a fact about them — staff-only with the
  /// rest of this block, and nullable for the same reason: null means the
  /// server withheld it, never "no".
  final bool? particularAboutStandard;
  final String? notes;

  const ClientRecord({
    required this.id,
    required this.uid,
    required this.firstName,
    required this.lastName,
    required this.fullName,
    required this.email,
    required this.phone,
    required this.address,
    required this.postcode,
    required this.dogCount,
    required this.hasLogin,
    this.emergencyContactName = '',
    this.emergencyContactPhone = '',
    this.consents = const [],
    this.photoConsent,
    this.chatty,
    this.leafletReceived,
    this.particularAboutStandard,
    this.notes,
  });

  factory ClientRecord.fromJson(Map<String, dynamic> json) => ClientRecord(
        id: json['id'] as int,
        uid: json['uid']?.toString(),
        firstName: json['first_name']?.toString() ?? '',
        lastName: json['last_name']?.toString() ?? '',
        fullName: json['full_name']?.toString() ?? '',
        email: json['email']?.toString() ?? '',
        phone: json['phone']?.toString() ?? '',
        address: json['address']?.toString() ?? '',
        postcode: json['postcode']?.toString() ?? '',
        emergencyContactName: json['emergency_contact_name']?.toString() ?? '',
        emergencyContactPhone: json['emergency_contact_phone']?.toString() ?? '',
        dogCount: (json['dog_count'] as num?)?.toInt() ?? 0,
        hasLogin: json['has_login'] == true,
        consents: ((json['consents'] as List?) ?? const [])
            .map((entry) => Consent.fromJson(entry as Map<String, dynamic>))
            .toList(),
        // Deliberately not coerced to false: a missing key means never asked.
        photoConsent: json['photo_consent'] is bool ? json['photo_consent'] as bool : null,
        // Absent (not merely false) when the viewer isn't staff.
        chatty: json.containsKey('chatty') ? json['chatty'] == true : null,
        leafletReceived:
            json.containsKey('leaflet_received') ? json['leaflet_received'] == true : null,
        particularAboutStandard: json.containsKey('particular_about_standard')
            ? json['particular_about_standard'] == true
            : null,
        notes: json['notes']?.toString(),
      );

  Map<String, dynamic> toJson() => {
        'uid': uid,
        'first_name': firstName,
        'last_name': lastName,
        'email': email,
        'phone': phone,
        'address': address,
        'postcode': postcode,
        'emergency_contact_name': emergencyContactName,
        'emergency_contact_phone': emergencyContactPhone,
        if (chatty != null) 'chatty': chatty,
        if (leafletReceived != null) 'leaflet_received': leafletReceived,
        if (particularAboutStandard != null)
          'particular_about_standard': particularAboutStandard,
        if (notes != null) 'notes': notes,
      };
}

/// A row in the Doguments list — a summary of the whole profile.
class DogSummary {
  final int id;
  final String name;
  final String? profileImage;
  final int clientId;
  /// Null for a client login — see [ClientRecord.uid].
  final String? clientUid;
  final String clientFirstName;
  final String clientFullName;
  final String clientPhone;
  final String breedLabel;
  final int groomMinutes;

  /// The figure on the record: an hourly rate when [isPricedPerHour].
  final num price;

  /// The list row never sees the dog's own price, only the effective one,
  /// so it cannot tell "per hour" on a real price from "per hour" left on a
  /// blank one. The server says outright (`price_per_hour`).
  final bool isPricedPerHour;
  final int scheduleWeeks;

  /// "£30.00 an hour" or "£55.00" — for anywhere a dog's price is a label.
  String get priceLabel =>
      isPricedPerHour ? '${formatMoney(price)} an hour' : formatMoney(price);
  final bool isActive;

  /// Staff-only. Empty means unassessed; null means withheld by the server.
  final String? temperament;
  final String? temperamentDisplay;

  const DogSummary({
    required this.id,
    required this.name,
    required this.clientId,
    this.clientUid,
    required this.clientFirstName,
    required this.clientFullName,
    required this.clientPhone,
    required this.breedLabel,
    required this.groomMinutes,
    required this.price,
    this.isPricedPerHour = false,
    required this.scheduleWeeks,
    required this.isActive,
    this.profileImage,
    this.temperament,
    this.temperamentDisplay,
  });

  factory DogSummary.fromJson(Map<String, dynamic> json) => DogSummary(
        id: json['id'] as int,
        name: json['name']?.toString() ?? '',
        profileImage: json['profile_image']?.toString(),
        clientId: (json['client'] as num?)?.toInt() ?? 0,
        clientUid: json['client_uid']?.toString(),
        clientFirstName: json['client_first_name']?.toString() ?? '',
        clientFullName: json['client_full_name']?.toString() ?? '',
        clientPhone: json['client_phone']?.toString() ?? '',
        breedLabel: json['breed_label']?.toString() ?? '',
        groomMinutes: (json['groom_minutes_effective'] as num?)?.toInt() ?? 0,
        price: _num(json['price_effective']),
        isPricedPerHour: json['price_per_hour'] == true,
        scheduleWeeks: (json['schedule_weeks_effective'] as num?)?.toInt() ?? 0,
        isActive: json['is_active'] != false,
        temperament: json['temperament']?.toString(),
        temperamentDisplay: json['temperament_display']?.toString(),
      );

  /// Everything the Doguments row shows after the name, in one line.
  ///
  /// The UID is dropped when absent rather than rendered as a gap — a client
  /// login would otherwise get 'Alice ·  · 1h 45m'.
  String get summaryLine => [
        clientFirstName,
        ?clientUid,
        formatDuration(groomMinutes),
        priceLabel,
        'every ${scheduleWeeks}w',
      ].join(' · ');

  bool matchesSearch(String query) =>
      matchesPerson(query, [name, clientFullName, clientUid], phone: clientPhone);
}

/// Whether what somebody typed finds this row. The server's rule, in
/// `api/search.py`: every word has to be somewhere, so "Alice Smith" and
/// "Bunny Smith" both work, and a phone number matches however it was spaced.
/// The two have to agree, or the app hides rows the server just found.
bool matchesPerson(String query, List<String?> fields, {String? phone}) {
  final text = query.trim().toLowerCase();
  if (text.isEmpty) return true;
  final digits = _phoneDigits(text);
  if (digits.length >= 3 && RegExp(r'^[\d\s()+\-.]+$').hasMatch(text)) {
    if ((phone ?? '').replaceAll(RegExp(r'\D'), '').contains(digits)) return true;
  }
  final haystack = [...fields, phone].map((f) => (f ?? '').toLowerCase()).toList();
  return text.split(RegExp(r'\s+')).every((word) => haystack.any((f) => f.contains(word)));
}

/// "+44 7700 900001" and "07700 900001" share their last ten digits.
String _phoneDigits(String text) {
  final digits = text.replaceAll(RegExp(r'\D'), '');
  return digits.length >= 10 ? digits.substring(digits.length - 10) : digits;
}

/// A client asking to cancel or move one of their own bookings.
///
/// Asking is not doing: the booking stands, unchanged, until Jess approves.
/// Nothing here should be rendered as though the change has happened.
class AppointmentChangeRequest {
  final int id;
  final int appointmentId;
  final DateTime? appointmentStartAt;
  final String dogName;
  final String clientName;
  final String clientPhone;
  final String kind;
  final DateTime? preferredStartAt;
  final String note;
  final String status;
  final String requestedByUsername;

  const AppointmentChangeRequest({
    required this.id,
    required this.appointmentId,
    required this.dogName,
    required this.clientName,
    required this.clientPhone,
    required this.kind,
    required this.note,
    required this.status,
    required this.requestedByUsername,
    this.appointmentStartAt,
    this.preferredStartAt,
  });

  factory AppointmentChangeRequest.fromJson(Map<String, dynamic> json) =>
      AppointmentChangeRequest(
        id: (json['id'] as num).toInt(),
        appointmentId: (json['appointment'] as num).toInt(),
        appointmentStartAt: _parseDate(json['appointment_start_at']),
        dogName: json['dog_name']?.toString() ?? '',
        clientName: json['client_name']?.toString() ?? '',
        clientPhone: json['client_phone']?.toString() ?? '',
        kind: json['kind']?.toString() ?? 'CANCEL',
        preferredStartAt: _parseDate(json['preferred_start_at']),
        note: json['note']?.toString() ?? '',
        status: json['status']?.toString() ?? 'PENDING',
        requestedByUsername: json['requested_by_username']?.toString() ?? '',
      );

  static DateTime? _parseDate(Object? raw) =>
      raw == null ? null : DateTime.tryParse(raw.toString())?.toLocal();

  bool get isCancellation => kind == 'CANCEL';
  bool get isPending => status == 'PENDING';
  String get kindLabel => isCancellation ? 'Cancel' : 'Move';
}

/// An owner suggesting an update to their dog's details — free text, reviewed
/// by staff. Approving it applies nothing by itself; Jess edits the dog with
/// the message in front of her.
class DogChangeRequest {
  final int id;
  final int dogId;
  final String dogName;
  final String clientName;
  final String clientPhone;
  final String message;
  final String status;
  final DateTime? createdAt;

  const DogChangeRequest({
    required this.id,
    required this.dogId,
    required this.dogName,
    required this.clientName,
    required this.clientPhone,
    required this.message,
    required this.status,
    this.createdAt,
  });

  factory DogChangeRequest.fromJson(Map<String, dynamic> json) => DogChangeRequest(
        id: (json['id'] as num).toInt(),
        dogId: (json['dog'] as num).toInt(),
        dogName: json['dog_name']?.toString() ?? '',
        clientName: json['client_name']?.toString() ?? '',
        clientPhone: json['client_phone']?.toString() ?? '',
        message: json['message']?.toString() ?? '',
        status: json['status']?.toString() ?? 'PENDING',
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '')?.toLocal(),
      );

  bool get isPending => status == 'PENDING';
}

/// One row of "who needs booking in" — `GET /api/dogs/due/`.
///
/// [dueDate] and [daysOverdue] are **nullable and mean "never groomed"**, not
/// "not due". The server deliberately does not invent a date for a dog with no
/// completed groom behind it, so neither may be coerced to a number here — the
/// same rule as everywhere else in this file.
class DueDog {
  final int dogId;
  final String dogName;
  final String breedLabel;
  final int clientId;
  final String clientName;
  final String clientPhone;
  final String? lastGroomDate;
  final String? dueDate;
  final int? daysOverdue;
  final int scheduleWeeks;
  final String basis;

  const DueDog({
    required this.dogId,
    required this.dogName,
    required this.breedLabel,
    required this.clientId,
    required this.clientName,
    required this.clientPhone,
    required this.scheduleWeeks,
    required this.basis,
    this.lastGroomDate,
    this.dueDate,
    this.daysOverdue,
  });

  factory DueDog.fromJson(Map<String, dynamic> json) => DueDog(
        dogId: (json['dog_id'] as num).toInt(),
        dogName: json['dog_name']?.toString() ?? '',
        breedLabel: json['breed_label']?.toString() ?? '',
        clientId: (json['client_id'] as num).toInt(),
        clientName: json['client_name']?.toString() ?? '',
        clientPhone: json['client_phone']?.toString() ?? '',
        lastGroomDate: json['last_groom_date']?.toString(),
        dueDate: json['due_date']?.toString(),
        daysOverdue: (json['days_overdue'] as num?)?.toInt(),
        scheduleWeeks: (json['schedule_weeks'] as num?)?.toInt() ?? 8,
        basis: json['basis']?.toString() ?? '',
      );

  bool get neverGroomed => daysOverdue == null;
  bool get isOverdue => (daysOverdue ?? 0) > 0;

  /// "28 days overdue" / "due in 5 days" / "never been in".
  String get whenLabel {
    final days = daysOverdue;
    if (days == null) return 'Never been in';
    if (days > 0) return '$days ${days == 1 ? 'day' : 'days'} overdue';
    if (days == 0) return 'Due today';
    final ahead = -days;
    return 'Due in $ahead ${ahead == 1 ? 'day' : 'days'}';
  }
}

class ProblemArea {
  final int id;
  final List<String> gridCells;
  final String reason;
  final String source;

  const ProblemArea({
    required this.id,
    required this.gridCells,
    required this.reason,
    required this.source,
  });

  factory ProblemArea.fromJson(Map<String, dynamic> json) => ProblemArea(
        id: (json['id'] as num?)?.toInt() ?? 0,
        gridCells:
            (json['grid_cells'] as List?)?.map((cell) => cell.toString()).toList() ?? const [],
        reason: json['reason']?.toString() ?? '',
        source: json['source']?.toString() ?? 'STAFF',
      );

  Map<String, dynamic> toJson() => {'grid_cells': gridCells, 'reason': reason};
}

class Dog {
  final int id;
  final int clientId;
  final ClientRecord? client;
  final String name;
  final int? breedId;
  final String breedOther;
  final String breedLabel;
  final DateTime? dateOfBirth;
  final String sex;
  /// Yes, no, or **null for "nobody asked"**.
  ///
  /// Not a plain bool. It used to be `json['is_neutered'] == true`, which
  /// turned an unanswered question into a confident "intact" — the same
  /// coercion CLAUDE.md forbids for every other withheld or unset field.
  final bool? isNeutered;
  final String colour;
  final String microchipNumber;
  final String? profileImage;

  /// Overrides — null means "inherit from the breed".
  final int? groomMinutesOverride;
  final num? priceOverride;
  final int? scheduleWeeksOverride;

  final int groomMinutes;

  /// The figure on the record: an hourly rate when [isPricedPerHour].
  /// What a groom costs is [groomPrice] — never charge this directly.
  final num price;

  /// `GROOM` or `HOUR`, qualifying [priceOverride] only. Jess: *"can we add
  /// a drop down of 'Per Groom' or 'Per Hour' please?"*. The breed grid is
  /// always per groom, so with no price of its own the dog is per groom
  /// whatever this says — the server applies the same rule.
  final String priceBasis;

  /// A groom of this dog's usual length at its price, worked out by the
  /// server. Falls back to [price], which is right for every per-groom dog.
  final num groomPrice;
  final int scheduleWeeks;

  bool get isPricedPerHour => priceOverride != null && priceBasis == 'HOUR';

  /// "£30.00 an hour" or "£55.00" — for anywhere a dog's price is a label.
  String get priceLabel =>
      isPricedPerHour ? '${formatMoney(price)} an hour' : formatMoney(price);

  /// No agreed interval — this one comes when the owner rings.
  ///
  /// It does not change [scheduleWeeks]; what it changes is that the "who is
  /// due" list stops volunteering this dog, because "last groom + interval" is
  /// a deadline nobody set for it.
  final bool isAdHoc;

  /// Daycare, and which days. Not staff-only: it is the arrangement the owner
  /// made, the same call as [defaultServices].
  ///
  /// [daycareDays] holds weekday numbers, 0 = Monday, sorted by the server.
  /// [daycareDaysLabel] is the server's wording of them ("Mon, Wed, Fri"), so
  /// the app and the admin cannot drift onto different names for a Tuesday.
  final bool isDaycare;
  final List<int> daycareDays;
  final String daycareDaysLabel;

  final String prefBody;
  final String prefFeet;
  final String prefTail;
  final String prefFace;
  final String prefEars;
  final String prefSkirt;

  /// Ids of what this dog usually has done. Not staff-only — it is what the
  /// owner asked for, and a client needs it to request the right booking.
  final List<int> defaultServices;

  /// The paper booking card asks these separately rather than as one
  /// "anything medical?" box, so they are separate here too.
  final String allergies;
  final String medications;
  final String medicalIssues;
  final String vaccinations;
  final String medicalNotes;
  final String vet;
  final String lastVetVisit;
  final String ownerGrooming;
  final String groomExpectations;
  final String generalNotes;
  final bool isActive;

  /// Staff-only. Empty means unassessed; null means withheld by the server.
  final String? temperament;
  final String? temperamentDisplay;
  final String? temperamentNotes;

  /// Staff-only and tristate: null means unassessed or withheld, never that
  /// no restraint is needed. Never render it as "no" without a null check —
  /// telling a groomer a bitey dog needs nothing is how somebody gets bitten.
  final bool? requiresRestraint;

  /// What this dog's grooms have actually taken, once there are enough of
  /// them. Null means not enough history yet, and the breed estimate stands.
  final int? averageGroomMinutes;
  final List<ProblemArea>? problemAreas;

  const Dog({
    required this.id,
    required this.clientId,
    required this.name,
    required this.breedLabel,
    required this.breedOther,
    required this.sex,
    required this.isNeutered,
    required this.groomMinutes,
    required this.price,
    this.priceBasis = 'GROOM',
    num? groomPrice,
    required this.scheduleWeeks,
    this.isAdHoc = false,
    this.isDaycare = false,
    this.daycareDays = const [],
    this.daycareDaysLabel = '',
    required this.prefBody,
    required this.prefFeet,
    required this.prefTail,
    required this.prefFace,
    required this.prefEars,
    required this.prefSkirt,
    this.defaultServices = const [],
    required this.allergies,
    required this.medications,
    required this.medicalIssues,
    required this.vaccinations,
    required this.medicalNotes,
    required this.vet,
    required this.lastVetVisit,
    required this.ownerGrooming,
    this.groomExpectations = '',
    required this.generalNotes,
    required this.isActive,
    required this.colour,
    required this.microchipNumber,
    this.client,
    this.breedId,
    this.dateOfBirth,
    this.profileImage,
    this.groomMinutesOverride,
    this.priceOverride,
    this.scheduleWeeksOverride,
    this.temperament,
    this.temperamentDisplay,
    this.temperamentNotes,
    this.requiresRestraint,
    this.averageGroomMinutes,
    this.problemAreas,
  }) : groomPrice = groomPrice ?? price;

  factory Dog.fromJson(Map<String, dynamic> json) => Dog(
        id: json['id'] as int,
        clientId: (json['client'] as num?)?.toInt() ?? 0,
        client: json['client_detail'] is Map<String, dynamic>
            ? ClientRecord.fromJson(json['client_detail'] as Map<String, dynamic>)
            : null,
        name: json['name']?.toString() ?? '',
        breedId: (json['breed'] as num?)?.toInt(),
        breedOther: json['breed_other']?.toString() ?? '',
        breedLabel: json['breed_label']?.toString() ?? '',
        dateOfBirth: _dateTime(json['date_of_birth']),
        sex: json['sex']?.toString() ?? '',
        isNeutered: json['is_neutered'] as bool?,
        colour: json['colour']?.toString() ?? '',
        microchipNumber: json['microchip_number']?.toString() ?? '',
        profileImage: json['profile_image']?.toString(),
        groomMinutesOverride: (json['groom_minutes'] as num?)?.toInt(),
        priceOverride: json['price'] == null ? null : _num(json['price']),
        scheduleWeeksOverride: (json['schedule_weeks'] as num?)?.toInt(),
        groomMinutes: (json['groom_minutes_effective'] as num?)?.toInt() ?? 0,
        price: _num(json['price_effective']),
        priceBasis: json['price_basis']?.toString() == 'HOUR' ? 'HOUR' : 'GROOM',
        groomPrice: json['groom_price'] == null ? null : _num(json['groom_price']),
        scheduleWeeks: (json['schedule_weeks_effective'] as num?)?.toInt() ?? 0,
        isAdHoc: json['is_ad_hoc'] == true,
        isDaycare: json['is_daycare'] == true,
        daycareDays: ((json['daycare_days'] as List?) ?? const [])
            .whereType<num>()
            .map((day) => day.toInt())
            .toList(),
        daycareDaysLabel: json['daycare_days_label']?.toString() ?? '',
        prefBody: json['pref_body']?.toString() ?? '',
        prefFeet: json['pref_feet']?.toString() ?? '',
        prefTail: json['pref_tail']?.toString() ?? '',
        prefFace: json['pref_face']?.toString() ?? '',
        prefEars: json['pref_ears']?.toString() ?? '',
        prefSkirt: json['pref_skirt']?.toString() ?? '',
        defaultServices: ((json['default_services'] as List?) ?? const [])
            .map((id) => (id as num).toInt())
            .toList(),
        allergies: json['allergies']?.toString() ?? '',
        medications: json['medications']?.toString() ?? '',
        medicalIssues: json['medical_issues']?.toString() ?? '',
        vaccinations: json['vaccinations']?.toString() ?? '',
        medicalNotes: json['medical_notes']?.toString() ?? '',
        vet: json['vet']?.toString() ?? '',
        lastVetVisit: json['last_vet_visit']?.toString() ?? '',
        ownerGrooming: json['owner_grooming']?.toString() ?? '',
        groomExpectations: json['groom_expectations']?.toString() ?? '',
        generalNotes: json['general_notes']?.toString() ?? '',
        isActive: json['is_active'] != false,
        temperament: json['temperament']?.toString(),
        temperamentDisplay: json['temperament_display']?.toString(),
        temperamentNotes: json['temperament_notes']?.toString(),
        // `== true` would turn a withheld field into a confident "no".
        requiresRestraint: json['requires_restraint'] as bool?,
        averageGroomMinutes: (json['average_groom_minutes'] as num?)?.toInt(),
        problemAreas: json.containsKey('problem_areas')
            ? ((json['problem_areas'] as List?) ?? const [])
                .map((area) => ProblemArea.fromJson(area as Map<String, dynamic>))
                .toList()
            : null,
      );

  /// The six grooming preference areas, in the order Jess lists them.
  List<({String label, String value})> get preferences => [
        (label: 'Body', value: prefBody),
        (label: 'Feet shape', value: prefFeet),
        (label: 'Tail', value: prefTail),
        (label: 'Face', value: prefFace),
        (label: 'Ears', value: prefEars),
        (label: 'Skirt', value: prefSkirt),
      ];

  /// The health questions off the paper card, blank ones dropped.
  List<({String label, String value})> get healthNotes => [
        (label: 'Allergies', value: allergies),
        (label: 'Medication', value: medications),
        (label: 'Known medical issues', value: medicalIssues),
        (label: 'Vaccinations', value: vaccinations),
        (label: 'Other', value: medicalNotes),
      ].where((entry) => entry.value.trim().isNotEmpty).toList();

  String? get ageLabel {
    if (dateOfBirth == null) return null;
    final years = DateTime.now().difference(dateOfBirth!).inDays ~/ 365;
    if (years < 1) {
      final months = DateTime.now().difference(dateOfBirth!).inDays ~/ 30;
      return '$months month${months == 1 ? '' : 's'}';
    }
    return '$years year${years == 1 ? '' : 's'}';
  }
}

class DogPhoto {
  final int id;
  final int dogId;
  final String imageUrl;
  final DateTime takenAt;
  final String caption;

  const DogPhoto({
    required this.id,
    required this.dogId,
    required this.imageUrl,
    required this.takenAt,
    required this.caption,
  });

  factory DogPhoto.fromJson(Map<String, dynamic> json) => DogPhoto(
        id: json['id'] as int,
        dogId: (json['dog'] as num?)?.toInt() ?? 0,
        imageUrl: json['image']?.toString() ?? '',
        takenAt: _dateTime(json['taken_at']) ?? DateTime.now(),
        caption: json['caption']?.toString() ?? '',
      );
}

class Appointment {
  final int id;
  final int dogId;
  final String dogName;
  final int clientId;
  final String clientName;
  final String clientPhone;
  final DateTime startAt;
  final DateTime endAt;
  final int durationMinutes;
  final String bookingType;
  final String serviceType;
  final String status;
  final num? priceQuoted;
  final String notes;

  /// Staff-only.
  final String? dogTemperament;

  /// Jess's own name for that grade. Null for a client login, and null on an
  /// older server — the chip falls back to the seed wording rather than
  /// rendering blank.
  final String? dogTemperamentDisplay;

  /// What is being done. Empty on a booking made before the catalogue, in
  /// which case the length and quote come from the dog as they always did.
  final List<int> serviceIds;

  /// The household visit this booking is part of, if any.
  final int? groupId;

  /// The other dogs in the same visit. Staff-only: **null means withheld**,
  /// an empty list means booked alone. Read [companionNames] to render.
  final List<String>? groupDogNames;

  /// The repeating booking this came from, if any.
  final int? seriesId;

  /// The invoice it is already on. Staff-only, and null as well on anything
  /// but a list from the server, so null is not proof that it is unbilled.
  final String? invoiceNumber;

  const Appointment({
    required this.id,
    required this.dogId,
    required this.dogName,
    required this.clientId,
    required this.clientName,
    required this.clientPhone,
    required this.startAt,
    required this.endAt,
    required this.durationMinutes,
    required this.bookingType,
    this.serviceType = ServiceType.groom,
    required this.status,
    required this.notes,
    this.priceQuoted,
    this.dogTemperament,
    this.dogTemperamentDisplay,
    this.serviceIds = const [],
    this.groupId,
    this.groupDogNames,
    this.seriesId,
    this.invoiceNumber,
  });

  factory Appointment.fromJson(Map<String, dynamic> json) => Appointment(
        id: json['id'] as int,
        dogId: (json['dog'] as num?)?.toInt() ?? 0,
        dogName: json['dog_name']?.toString() ?? '',
        clientId: (json['client_id'] as num?)?.toInt() ?? 0,
        clientName: json['client_name']?.toString() ?? '',
        clientPhone: json['client_phone']?.toString() ?? '',
        startAt: _dateTime(json['start_at']) ?? DateTime.now(),
        endAt: _dateTime(json['end_at']) ?? DateTime.now(),
        durationMinutes: (json['duration_minutes'] as num?)?.toInt() ?? 0,
        bookingType: json['booking_type']?.toString() ?? 'ADHOC',
        serviceType: json['service_type']?.toString() ?? ServiceType.groom,
        status: json['status']?.toString() ?? 'BOOKED',
        priceQuoted: json['price_quoted'] == null ? null : _num(json['price_quoted']),
        notes: json['notes']?.toString() ?? '',
        dogTemperament: json['dog_temperament']?.toString(),
        dogTemperamentDisplay: json['dog_temperament_display']?.toString(),
        serviceIds: ((json['services'] as List?) ?? const [])
            .map((id) => (id as num).toInt())
            .toList(),
        groupId: (json['group'] as num?)?.toInt(),
        groupDogNames: json['group_dog_names'] is List
            ? [for (final name in json['group_dog_names'] as List) name.toString()]
            : null,
        seriesId: (json['series'] as num?)?.toInt(),
        invoiceNumber: json['invoice_number']?.toString(),
      );

  String get timeRange => '${formatTime(startAt)} – ${formatTime(endAt)}';

  /// The other dogs booked in with this one, or none.
  List<String> get companionNames => groupDogNames ?? const [];

  /// Part of a household visit with at least one other dog still in it.
  bool get isSharedVisit => groupId != null && companionNames.isNotEmpty;

  /// Whether anything was written on this booking.
  bool get hasNotes => notes.trim().isNotEmpty;

  /// How long the slot is, as booked.
  ///
  /// Read this rather than `durationMinutes` when moving a booking: the
  /// length was resolved from the dog and the services when the slot was
  /// made, and may since have been adjusted by hand, so a moved booking
  /// carries it across rather than working it out again — the same rule
  /// `AppointmentChangeRequest.apply()` follows on the server.
  Duration get length => endAt.difference(startAt);

  /// When this slot would end if it started at [start] instead — the same
  /// length, somewhere else in the diary.
  DateTime endIfStartedAt(DateTime start) => start.add(length);

  String get bookingTypeLabel => switch (bookingType) {
        'FIRST_GROOM' => 'First groom',
        'SCHEDULED' => 'Scheduled',
        _ => 'Ad hoc',
      };

  String get statusLabel => switch (status) {
        'REQUESTED' => 'Requested',
        'CONFIRMED' => 'Confirmed',
        'IN_PROGRESS' => 'In progress',
        'COMPLETED' => 'Completed',
        'CANCELLED' => 'Cancelled',
        'NO_SHOW' => 'No show',
        _ => 'Booked',
      };

  bool get isCancelled => status == 'CANCELLED' || status == 'NO_SHOW';
}

/// A stretch of the diary Jess has taken off the table.
///
/// For staff it draws as a hatched band and warns; for a client it is the one
/// thing in the booking flow that *refuses* — their request sheet says the
/// time is not available before they send, and the server turns it away if
/// they send anyway.
class BlockedTime {
  final int id;
  final DateTime startAt;
  final DateTime endAt;

  /// Staff-only. **Null means the server withheld it**, not "no note" — a
  /// client login never gets the key. Empty means Jess left it blank.
  final String? notes;
  final String? category;

  const BlockedTime({
    required this.id,
    required this.startAt,
    required this.endAt,
    this.notes,
    this.category,
  });

  factory BlockedTime.fromJson(Map<String, dynamic> json) => BlockedTime(
        id: json['id'] as int,
        startAt: _dateTime(json['start_at']) ?? DateTime.now(),
        endAt: _dateTime(json['end_at']) ?? DateTime.now(),
        notes: json.containsKey('notes') ? (json['notes']?.toString() ?? '') : null,
        category: json['category']?.toString(),
      );

  Duration get length => endAt.difference(startAt);

  /// First line of the note, for a label that has one line to spend.
  String get headline {
    final text = notes?.trim() ?? '';
    if (text.isEmpty) return '';
    return text.split('\n').first.trim();
  }

  /// Whether any of this block falls on the local calendar day of [day].
  bool coversDay(DateTime day) {
    final dayStart = DateTime(day.year, day.month, day.day);
    final dayEnd = dayStart.add(const Duration(days: 1));
    return startAt.isBefore(dayEnd) && endAt.isAfter(dayStart);
  }

  /// The part of this block that lands on [day], as minutes past midnight
  /// `(from, to)`, or null when none of it does.
  ///
  /// A block from Friday 15:00 to Monday 09:00 answers `(0, 1440)` for
  /// Saturday — the whole day — which is what the diary should draw.
  (int, int)? minutesOn(DateTime day) {
    if (!coversDay(day)) return null;
    final dayStart = DateTime(day.year, day.month, day.day);
    final dayEnd = dayStart.add(const Duration(days: 1));
    // Wall-clock minutes, not a difference from midnight: on a clock-change
    // day the two disagree by an hour, and the axis is drawn in wall-clock.
    final from = startAt.isBefore(dayStart) ? 0 : startAt.hour * 60 + startAt.minute;
    final to = endAt.isBefore(dayEnd) ? endAt.hour * 60 + endAt.minute : 24 * 60;
    return to > from ? (from, to) : null;
  }

  /// Whether [when] falls inside this block. Half-open, so a block ending at
  /// 13:00 does not cover 13:00 — the same rule the server applies.
  bool covers(DateTime when) => !when.isBefore(startAt) && when.isBefore(endAt);

  /// Whether a slot from [start] to [end] shares any instant with this block.
  bool overlaps(DateTime start, DateTime end) =>
      start.isBefore(endAt) && end.isAfter(startAt);
}

/// One advisory warning from the pre-booking check. Never blocking.
class BookingWarning {
  final String code;
  final String message;

  const BookingWarning({required this.code, required this.message});

  factory BookingWarning.fromJson(Map<String, dynamic> json) => BookingWarning(
        code: json['code']?.toString() ?? '',
        message: json['message']?.toString() ?? '',
      );
}

class BookingCheck {
  final List<BookingWarning> warnings;
  final DateTime? suggestedEndAt;
  final num? suggestedPrice;

  const BookingCheck({required this.warnings, this.suggestedEndAt, this.suggestedPrice});

  factory BookingCheck.fromJson(Map<String, dynamic> json) => BookingCheck(
        warnings: ((json['warnings'] as List?) ?? const [])
            .map((w) => BookingWarning.fromJson(w as Map<String, dynamic>))
            .toList(),
        suggestedEndAt: _dateTime(json['suggested_end_at']),
        suggestedPrice: json['suggested_price'] == null ? null : _num(json['suggested_price']),
      );

  bool get hasWarnings => warnings.isNotEmpty;
}

class PhaseTiming {
  final String phase;
  final int durationSeconds;
  final bool enteredManually;

  const PhaseTiming({
    required this.phase,
    required this.durationSeconds,
    this.enteredManually = false,
  });

  factory PhaseTiming.fromJson(Map<String, dynamic> json) => PhaseTiming(
        phase: json['phase']?.toString() ?? '',
        durationSeconds: (json['duration_seconds'] as num?)?.toInt() ?? 0,
        enteredManually: json['entered_manually'] == true,
      );

  Map<String, dynamic> toJson() => {
        'phase': phase,
        'duration_seconds': durationSeconds,
        'entered_manually': enteredManually,
      };

  static const phaseOrder = ['PREP', 'WASH', 'DRY', 'CLIP', 'STRIP'];

  static String labelFor(String phase) => switch (phase) {
        'PREP' => 'Prep',
        'WASH' => 'Wash',
        'DRY' => 'Dry',
        'CLIP' => 'Clip',
        'STRIP' => 'Strip',
        _ => phase,
      };
}

/// What a visit or booking is for. Matches ServiceType on the server.
class ServiceType {
  static const groom = 'GROOM';
  static const nailsFleasTicks = 'NAILS';

  static String label(String value) =>
      value == nailsFleasTicks ? 'Nails, fleas or ticks' : 'Groom';
}

/// Alias kept for the record cards, which talk about visits rather than
/// bookings. Same two values.
typedef VisitType = ServiceType;

/// One worked visit — Jess's "Ongoing Record" card.
///
/// One card for every visit, at her request — *"I don't think it needs to be
/// a separate thing for nails/fleas/ticks really"*. [visitType] still says
/// what the visit was for, because the server keeps nails visits out of the
/// groom-time average and refuses to write their minutes to the dog.
class GroomSession {
  final int? invoiceId;
  final String? invoiceNumber;
  final String invoiceState;
  final int id;
  final bool pendingSync;
  final String? pendingError;
  final String? pendingTrouble;
  final String? clientReference;
  bool get isWalkIn => dogId <= 0;
  final int dogId;
  final String dogName;
  final String visitType;
  final String visitTypeDisplay;
  final DateTime startedAt;
  final List<PhaseTiming> timings;
  final int totalMinutes;

  /// How long to book this dog in for next time, which is **not**
  /// [totalMinutes].
  ///
  /// The timer counts five phases; a booking also covers the nails, the ears,
  /// the hygiene area, the health check and handing the dog over at both ends.
  /// The server adds `AppSettings.groom_time_buffer_minutes` — Jess's own
  /// figure, blank until she sets it — and this is the result. Falls back to
  /// [totalMinutes] on an older server that doesn't send it, which is exactly
  /// what that server would have written to the dog.
  final int bookableMinutes;

  final int? recordedMinutes;
  final DateTime? appliedToDogAt;

  /// The booking this visit belongs to, which the server resolves from the
  /// diary when the app doesn't name one — and marks off once it has.
  ///
  /// Null means nothing matched: no booking for this dog today. That is not an
  /// error, it is a groom done without one in the diary.
  final int? appointmentId;
  final DateTime? appointmentStartAt;
  final String appointmentStatus;

  /// The status the booking held before saving this visit closed it, or null
  /// if this save did not change one.
  ///
  /// Non-null is the app's cue to offer an undo. Marking a booking done off
  /// the back of writing a visit up is a fair inference and a poor thing to do
  /// silently — being one tap from reversible is what makes it fair to do
  /// without asking first.
  final String? appointmentStatusBefore;

  /// Whether saving this visit is what closed the booking.
  bool get closedTheBookingNow => appointmentStatusBefore != null;

  /// Whether the booking has been marked off.
  bool get closedTheBooking => appointmentStatus == 'COMPLETED';

  /// What to tell Jess about the booking this visit landed on.
  ///
  /// Her question was *"managed to add the session but wasn't automatically
  /// assigned to the appointment? Unless I'm doing it wrong?"* — she wasn't,
  /// and now that the server matches it, saying so on screen is what makes the
  /// difference visible without opening the diary to check.
  ///
  /// Null when there was nothing to match, which is not a failure: plenty of
  /// grooms happen with nothing in the diary.
  String? get bookingNote {
    if (appointmentId == null) return null;
    final when =
        appointmentStartAt == null ? "the day's booking" : formatTime(appointmentStartAt!);
    return closedTheBooking
        ? 'Marked $when as done in the diary.'
        : 'Filed against $when in the diary.';
  }

  final String healthCheckNotes;
  final bool mattingPaws;
  final bool mattingArmpits;
  final bool mattingEars;
  final bool mattingElsewhere;
  final String mattingNotes;
  final bool mattingFound;

  /// Null means bathing wasn't recorded — not that the dog behaved badly.
  final bool? bathedWellBehaved;
  /// Null means nobody wrote it down — not that the dryer went unused. It was
  /// a plain bool until Jess asked for it "like the bathed", and on a dog that
  /// will not tolerate one, which of the two it was is the point.
  final bool? highVelocityDryer;

  /// The typed answers Jess asked for once she had used the yes/no pair —
  /// "not quite as simple as yes or no well behaved". Free text; blank means
  /// not recorded, same third state as everywhere else.
  final String bathingNotes;
  final String dryingNotes;
  final String shampooUsed;
  final List<Equipment> equipmentUsed;

  /// What was actually done, as opposed to what the owner asked for at intake.
  final String finalBody;
  final String finalFeet;
  final String finalTail;
  final String finalFace;

  /// The finishing checklist, and why anything on it was skipped.
  ///
  /// All eight are **nullable and null means the list was never worked down**
  /// — not that the job was skipped. Same rule as [bathedWellBehaved] and
  /// [highVelocityDryer]: every groom card written up before this list existed
  /// reads null, and rendering that as "not done" would put words in Jess's
  /// mouth about grooms she finished months ago.
  ///
  /// [nailsDone] is shared with the nails/fleas/ticks questions below —
  /// whether the nails were clipped at this visit is one fact, not two.
  /// [bathed] and [blowDried] record whether it happened; [bathedWellBehaved]
  /// and [highVelocityDryer] record how the dog took it. The server fills the
  /// first pair in from the second where that follows, and refuses the
  /// contradiction.
  final bool? nailsDone;
  final bool? hygieneAreaDone;
  final bool? healthCheckDone;
  final bool? earsCleaned;
  final bool? feetClippedOut;
  final bool? bathed;
  final bool? blowDried;
  final bool? usualGroomDone;
  final String checklistNotes;

  final bool fleasTreated;
  final bool ticksRemoved;

  final String notes;
  final String sensitiveNotes;
  final String temperamentObserved;
  final String temperamentObservedDisplay;

  GroomSession({
    this.invoiceId,
    this.invoiceNumber,
    this.invoiceState = 'LEGACY',
    required this.id,
    this.pendingSync = false,
    this.pendingError,
    this.pendingTrouble,
    this.clientReference,
    required this.dogId,
    required this.dogName,
    required this.startedAt,
    required this.timings,
    required this.totalMinutes,
    int? bookableMinutes,
    this.visitType = VisitType.groom,
    this.visitTypeDisplay = '',
    this.recordedMinutes,
    this.appliedToDogAt,
    this.appointmentId,
    this.appointmentStartAt,
    this.appointmentStatus = '',
    this.appointmentStatusBefore,
    this.healthCheckNotes = '',
    this.mattingPaws = false,
    this.mattingArmpits = false,
    this.mattingEars = false,
    this.mattingElsewhere = false,
    this.mattingNotes = '',
    this.mattingFound = false,
    this.bathedWellBehaved,
    this.highVelocityDryer,
    this.bathingNotes = '',
    this.dryingNotes = '',
    this.shampooUsed = '',
    this.equipmentUsed = const [],
    this.finalBody = '',
    this.finalFeet = '',
    this.finalTail = '',
    this.finalFace = '',
    this.nailsDone,
    this.hygieneAreaDone,
    this.healthCheckDone,
    this.earsCleaned,
    this.feetClippedOut,
    this.bathed,
    this.blowDried,
    this.usualGroomDone,
    this.checklistNotes = '',
    this.fleasTreated = false,
    this.ticksRemoved = false,
    this.notes = '',
    this.sensitiveNotes = '',
    this.temperamentObserved = '',
    this.temperamentObservedDisplay = '',
  }) : bookableMinutes = bookableMinutes ?? totalMinutes;

  factory GroomSession.fromJson(Map<String, dynamic> json) => GroomSession(
        invoiceId: (json['invoice'] as num?)?.toInt(),
        invoiceNumber: json['invoice_number']?.toString(),
        invoiceState: json['invoice_state']?.toString() ?? 'LEGACY',
        id: json['id'] as int,
        pendingSync: json['pending_sync'] == true,
        pendingError: json['pending_error']?.toString(),
        pendingTrouble: json['pending_trouble']?.toString(),
        clientReference: json['client_reference']?.toString(),
        dogId: (json['dog'] as num?)?.toInt() ?? 0,
        dogName: json['dog_name']?.toString() ?? '',
        visitType: json['visit_type']?.toString() ?? VisitType.groom,
        visitTypeDisplay: json['visit_type_display']?.toString() ?? '',
        startedAt: _dateTime(json['started_at']) ?? DateTime.now(),
        timings: ((json['timings'] as List?) ?? const [])
            .map((t) => PhaseTiming.fromJson(t as Map<String, dynamic>))
            .toList(),
        totalMinutes: (json['total_minutes'] as num?)?.toInt() ?? 0,
        bookableMinutes: (json['bookable_minutes'] as num?)?.toInt(),
        recordedMinutes: (json['recorded_minutes'] as num?)?.toInt(),
        appliedToDogAt: _dateTime(json['applied_to_dog_at']),
        appointmentId: (json['appointment'] as num?)?.toInt(),
        appointmentStartAt: _dateTime(json['appointment_start_at']),
        appointmentStatus: json['appointment_status']?.toString() ?? '',
        appointmentStatusBefore: json['appointment_status_before']?.toString(),
        healthCheckNotes: json['health_check_notes']?.toString() ?? '',
        mattingPaws: json['matting_paws'] == true,
        mattingArmpits: json['matting_armpits'] == true,
        mattingEars: json['matting_ears'] == true,
        mattingElsewhere: json['matting_elsewhere'] == true,
        mattingNotes: json['matting_notes']?.toString() ?? '',
        mattingFound: json['matting_found'] == true,
        // Deliberately not coerced: a null means it wasn't recorded.
        bathedWellBehaved:
            json['bathed_well_behaved'] is bool ? json['bathed_well_behaved'] as bool : null,
        highVelocityDryer:
            json['high_velocity_dryer'] is bool ? json['high_velocity_dryer'] as bool : null,
        bathingNotes: json['bathing_notes']?.toString() ?? '',
        dryingNotes: json['drying_notes']?.toString() ?? '',
        shampooUsed: json['shampoo_used']?.toString() ?? '',
        equipmentUsed: ((json['equipment_used_detail'] as List?) ?? const [])
            .map((e) => Equipment.fromJson(e as Map<String, dynamic>))
            .toList(),
        finalBody: json['final_body']?.toString() ?? '',
        finalFeet: json['final_feet']?.toString() ?? '',
        finalTail: json['final_tail']?.toString() ?? '',
        finalFace: json['final_face']?.toString() ?? '',
        // Not coerced, for the same reason as the two above: a missing or
        // null key is "nobody worked down the list", never "not done".
        nailsDone: _tristate(json['nails_done']),
        hygieneAreaDone: _tristate(json['hygiene_area_done']),
        healthCheckDone: _tristate(json['health_check_done']),
        earsCleaned: _tristate(json['ears_cleaned']),
        feetClippedOut: _tristate(json['feet_clipped_out']),
        bathed: _tristate(json['bathed']),
        blowDried: _tristate(json['blow_dried']),
        usualGroomDone: _tristate(json['usual_groom_done']),
        checklistNotes: json['checklist_notes']?.toString() ?? '',
        fleasTreated: json['fleas_treated'] == true,
        ticksRemoved: json['ticks_removed'] == true,
        notes: json['notes']?.toString() ?? '',
        sensitiveNotes: json['sensitive_notes']?.toString() ?? '',
        temperamentObserved: json['temperament_observed']?.toString() ?? '',
        temperamentObservedDisplay: json['temperament_observed_display']?.toString() ?? '',
      );

  bool get isGroom => visitType == VisitType.groom;

  /// What the stopwatch actually measured, phase by phase, ignoring anything
  /// typed in for the visit as a whole.
  ///
  /// **Not [totalMinutes]**, which prefers [recordedMinutes] when Jess has
  /// filled that in. The two answer different questions and the card shows
  /// both: how long the groom took, which sizes the next booking, and how long
  /// the clippers were actually in her hand.
  int get timedSeconds =>
      timings.fold(0, (sum, timing) => sum + timing.durationSeconds);

  int get timedMinutes => (timedSeconds / 60).round();

  /// Whether the timer was used at all. A nails visit and a groom Jess wrote
  /// up afterwards both have nothing to show.
  bool get wasTimed => timings.isNotEmpty;

  /// The phases that were used, in the order the timer runs them rather than
  /// whatever order they came back in.
  List<PhaseTiming> get timingsInOrder {
    final byPhase = {for (final timing in timings) timing.phase: timing};
    return [
      for (final phase in PhaseTiming.phaseOrder)
        if (byPhase[phase] != null) byPhase[phase]!,
      // Anything the server knows about that this build does not. Better shown
      // under its own code than silently dropped from a total that claims to
      // be the whole groom.
      for (final timing in timings)
        if (!PhaseTiming.phaseOrder.contains(timing.phase)) timing,
    ];
  }

  /// Which of the three a nails visit covered, for a one-line summary.
  String get nailsSummary => [
        if (nailsDone == true) 'Nails',
        if (fleasTreated) 'Fleas',
        if (ticksRemoved) 'Ticks',
      ].join(' · ');

  /// The finishing checklist as label/state pairs, in the order Jess wrote it
  /// — *"Health Checked, Nails Clipped, Ears Cleaned, Hygiene Area, Feet
  /// Clipped Out, Bathed, Blow Dried, Usual Groom Carried Out"*.
  ///
  /// Entries whose state is null are still included: "not recorded" is an
  /// answer worth showing, and dropping them would make a half-filled list
  /// look complete.
  List<({String label, bool? done})> get checklist => buildChecklist(
        healthCheckDone: healthCheckDone,
        nailsDone: nailsDone,
        earsCleaned: earsCleaned,
        hygieneAreaDone: hygieneAreaDone,
        feetClippedOut: feetClippedOut,
        bathed: bathed,
        blowDried: blowDried,
        usualGroomDone: usualGroomDone,
      );

  /// Whether anything on the checklist was answered at all.
  bool get hasChecklist => checklist.any((item) => item.done != null);

  /// What was explicitly **not** done, for a one-line summary.
  ///
  /// `false` only — a null is "not recorded", and listing those as skipped
  /// would report every card written before this list existed as a groom where
  /// nothing got done.
  List<String> get checklistSkipped => [
        for (final item in checklist)
          if (item.done == false) item.label.toLowerCase(),
      ];

  /// Where matting was found, in the order the paper card lists it.
  List<String> get mattingPlaces => [
        if (mattingPaws) 'paws',
        if (mattingArmpits) 'armpits',
        if (mattingEars) 'ears',
        if (mattingElsewhere) 'elsewhere',
      ];
}

/// The eight checklist items in Jess's order, shared by [GroomSession] and
/// [GroomReport] so the staff card and the owner's report can never disagree
/// about what the list says or what it is called.
List<({String label, bool? done})> buildChecklist({
  required bool? healthCheckDone,
  required bool? nailsDone,
  required bool? earsCleaned,
  required bool? hygieneAreaDone,
  required bool? feetClippedOut,
  required bool? bathed,
  required bool? blowDried,
  required bool? usualGroomDone,
}) =>
    [
      (label: 'Health check', done: healthCheckDone),
      (label: 'Nails clipped', done: nailsDone),
      (label: 'Ears cleaned', done: earsCleaned),
      (label: 'Hygiene area', done: hygieneAreaDone),
      (label: 'Feet clipped out', done: feetClippedOut),
      (label: 'Bathed', done: bathed),
      (label: 'Blow dried', done: blowDried),
      (label: 'Usual groom carried out', done: usualGroomDone),
    ];

/// What the owner sees of a visit — the groom report card.
///
/// Jess: *"The owner should be able to see this"* — the checklist, why
/// anything on it was skipped, how the dog was, and the visit note. Served by
/// `/groom-reports/`, which whitelists exactly these fields; everything else
/// on the record card is her working notes and never reaches this model.
class GroomReport {
  final int id;
  final int dogId;
  final String dogName;
  final String visitType;
  final String visitTypeDisplay;
  final DateTime startedAt;

  /// The checklist, tristate on both sides of the wire: null means the list
  /// was never worked down, and rendering that as "not done" would tell an
  /// owner their dog's nails were skipped when nobody said any such thing.
  final bool? healthCheckDone;
  final bool? nailsDone;
  final bool? earsCleaned;
  final bool? hygieneAreaDone;
  final bool? feetClippedOut;
  final bool? bathed;
  final bool? blowDried;
  final bool? usualGroomDone;
  final String checklistNotes;

  /// What the health check found, '' when nothing was written. Owner-visible
  /// at Jess's request, always under her not-a-vet disclaimer.
  final String healthCheckNotes;

  /// Where matting was found. Two-state, like the card's chips.
  final bool mattingPaws;
  final bool mattingArmpits;
  final bool mattingEars;
  final bool mattingElsewhere;
  final String mattingNotes;

  final bool fleasTreated;
  final bool ticksRemoved;

  /// Jess's aftercare wording from Settings. The server sends it only for a
  /// visit it applies to, so '' means there is nothing to say.
  final String fleaAftercare;
  final String tickAftercare;

  /// Jess's wording for how the dog was on the day, or '' when unrecorded.
  final String temperamentDisplay;
  final String notes;

  GroomReport({
    required this.id,
    required this.dogId,
    required this.dogName,
    required this.startedAt,
    this.visitType = VisitType.groom,
    this.visitTypeDisplay = '',
    this.healthCheckDone,
    this.nailsDone,
    this.earsCleaned,
    this.hygieneAreaDone,
    this.feetClippedOut,
    this.bathed,
    this.blowDried,
    this.usualGroomDone,
    this.checklistNotes = '',
    this.healthCheckNotes = '',
    this.mattingPaws = false,
    this.mattingArmpits = false,
    this.mattingEars = false,
    this.mattingElsewhere = false,
    this.mattingNotes = '',
    this.fleasTreated = false,
    this.ticksRemoved = false,
    this.fleaAftercare = '',
    this.tickAftercare = '',
    this.temperamentDisplay = '',
    this.notes = '',
  });

  factory GroomReport.fromJson(Map<String, dynamic> json) => GroomReport(
        id: json['id'] as int,
        dogId: (json['dog'] as num?)?.toInt() ?? 0,
        dogName: json['dog_name']?.toString() ?? '',
        visitType: json['visit_type']?.toString() ?? VisitType.groom,
        visitTypeDisplay: json['visit_type_display']?.toString() ?? '',
        startedAt: _dateTime(json['started_at']) ?? DateTime.now(),
        healthCheckDone: _tristate(json['health_check_done']),
        nailsDone: _tristate(json['nails_done']),
        earsCleaned: _tristate(json['ears_cleaned']),
        hygieneAreaDone: _tristate(json['hygiene_area_done']),
        feetClippedOut: _tristate(json['feet_clipped_out']),
        bathed: _tristate(json['bathed']),
        blowDried: _tristate(json['blow_dried']),
        usualGroomDone: _tristate(json['usual_groom_done']),
        checklistNotes: json['checklist_notes']?.toString() ?? '',
        healthCheckNotes: json['health_check_notes']?.toString() ?? '',
        mattingPaws: json['matting_paws'] == true,
        mattingArmpits: json['matting_armpits'] == true,
        mattingEars: json['matting_ears'] == true,
        mattingElsewhere: json['matting_elsewhere'] == true,
        mattingNotes: json['matting_notes']?.toString() ?? '',
        fleasTreated: json['fleas_treated'] == true,
        ticksRemoved: json['ticks_removed'] == true,
        fleaAftercare: json['flea_aftercare']?.toString() ?? '',
        tickAftercare: json['tick_aftercare']?.toString() ?? '',
        temperamentDisplay: json['temperament_display']?.toString() ?? '',
        notes: json['notes']?.toString() ?? '',
      );

  bool get isGroom => visitType == VisitType.groom;

  /// Where matting was found, in the card's own words. "Anywhere else" is
  /// left out: on its own it says nothing, and [mattingNotes] says where.
  List<String> get mattingAreas => [
        if (mattingPaws) 'In paws',
        if (mattingArmpits) 'Under armpits',
        if (mattingEars) 'Under ears',
        if (mattingElsewhere && mattingNotes.isEmpty) 'Elsewhere',
      ];

  bool get hasMatting => mattingAreas.isNotEmpty || mattingNotes.isNotEmpty;

  List<({String label, bool? done})> get checklist => buildChecklist(
        healthCheckDone: healthCheckDone,
        nailsDone: nailsDone,
        earsCleaned: earsCleaned,
        hygieneAreaDone: hygieneAreaDone,
        feetClippedOut: feetClippedOut,
        bathed: bathed,
        blowDried: blowDried,
        usualGroomDone: usualGroomDone,
      );

  bool get hasChecklist => checklist.any((item) => item.done != null);

  /// What was explicitly marked not done — `false` only, same rule as the
  /// staff card's summary.
  List<String> get checklistSkipped => [
        for (final item in checklist)
          if (item.done == false) item.label.toLowerCase(),
      ];

  /// Which of nails, fleas or ticks the visit covered, for the tile line.
  String get treatmentsSummary => [
        if (nailsDone == true) 'Nails',
        if (fleasTreated) 'Fleas',
        if (ticksRemoved) 'Ticks',
      ].join(' · ');
}

class TodoItem {
  final int id;
  final String text;
  final bool isDone;
  final DateTime? dueDate;

  const TodoItem({
    required this.id,
    required this.text,
    required this.isDone,
    this.dueDate,
  });

  factory TodoItem.fromJson(Map<String, dynamic> json) => TodoItem(
        id: json['id'] as int,
        text: json['text']?.toString() ?? '',
        isDone: json['is_done'] == true,
        dueDate: _dateTime(json['due_date']),
      );
}

class Equipment {
  final int id;
  final String name;
  final String uid;
  final DateTime? lastSharpened;
  final bool patTested;
  final DateTime? patTestedDate;
  final String notes;
  final bool isActive;

  const Equipment({
    required this.id,
    required this.name,
    required this.uid,
    required this.patTested,
    required this.notes,
    required this.isActive,
    this.lastSharpened,
    this.patTestedDate,
  });

  factory Equipment.fromJson(Map<String, dynamic> json) => Equipment(
        id: json['id'] as int,
        name: json['name']?.toString() ?? '',
        uid: json['uid']?.toString() ?? '',
        lastSharpened: _dateTime(json['last_sharpened']),
        patTested: json['pat_tested'] == true,
        patTestedDate: _dateTime(json['pat_tested_date']),
        notes: json['notes']?.toString() ?? '',
        isActive: json['is_active'] != false,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'uid': uid,
        'last_sharpened': lastSharpened?.toIso8601String().split('T').first,
        'pat_tested': patTested,
        'pat_tested_date': patTestedDate?.toIso8601String().split('T').first,
        'notes': notes,
        'is_active': isActive,
      };
}

class InvoiceLine {
  final int? appointmentId;
  final String description;
  final num quantity;
  final num unitPrice;
  final num lineTotal;

  const InvoiceLine({
    this.appointmentId,
    required this.description,
    required this.quantity,
    required this.unitPrice,
    required this.lineTotal,
  });

  factory InvoiceLine.fromJson(Map<String, dynamic> json) => InvoiceLine(
        appointmentId: (json['appointment'] as num?)?.toInt(),
        description: json['description']?.toString() ?? '',
        quantity: _num(json['quantity']),
        unitPrice: _num(json['unit_price']),
        lineTotal: _num(json['line_total']),
      );

  Map<String, dynamic> toJson() => {
        'appointment': ?appointmentId,
        'description': description,
        'quantity': quantity.toString(),
        'unit_price': unitPrice.toString(),
      };
}

class Invoice {
  final String notes;
  final bool? autoGenerated;
  final int id;
  final int clientId;
  final String clientName;
  final String number;
  final DateTime? issueDate;
  final String status;
  final List<InvoiceLine> lines;
  final num total;
  final num amountPaid;
  final num balance;

  const Invoice({
    this.notes = '',
    this.autoGenerated,
    required this.id,
    required this.clientId,
    required this.clientName,
    required this.number,
    required this.status,
    required this.lines,
    required this.total,
    required this.amountPaid,
    required this.balance,
    this.issueDate,
  });

  factory Invoice.fromJson(Map<String, dynamic> json) => Invoice(
        notes: json['notes']?.toString() ?? '',
        autoGenerated: _tristate(json['auto_generated']),
        id: json['id'] as int,
        clientId: (json['client'] as num?)?.toInt() ?? 0,
        clientName: json['client_name']?.toString() ?? '',
        number: json['number']?.toString() ?? '',
        issueDate: _dateTime(json['issue_date']),
        status: json['status']?.toString() ?? 'DRAFT',
        lines: ((json['lines'] as List?) ?? const [])
            .map((l) => InvoiceLine.fromJson(l as Map<String, dynamic>))
            .toList(),
        total: _num(json['total']),
        amountPaid: _num(json['amount_paid']),
        balance: _num(json['balance']),
      );
}

class AppSettings {
  final String businessName;
  final String contactPhone;
  final String contactEmail;
  final bool invoicingVisibleToClients;

  /// A nails/fleas/ticks visit takes neither its length nor its price from the
  /// breed grid — that grid prices full grooms, and Jess's price list has
  /// nothing for this at all.
  ///
  /// Null means she hasn't set it yet, which is **not** zero. Show "Not set"
  /// and let her fill it in; never render a null as a price.
  final int? nailVisitMinutes;
  final num? nailVisitPrice;

  /// Gap left either side of a booking when looking for the next free slot.
  ///
  /// Zero by default, so nothing changes until Jess sets one.
  final int bookingSlotBufferMinutes;

  /// What to add to a groom the timer measured to get how long to book.
  ///
  /// The timer counts five phases; a booking also covers the nails, the ears,
  /// the hygiene area, the health check and handing the dog over at both ends.
  /// Jess: the groom time is *"nowhere near the appointment time (which would
  /// be how long to book them in for)"*.
  ///
  /// **Null means she hasn't set one**, not zero — show "Not set" rather than
  /// "None", the same rule as [nailVisitMinutes]. Nothing is guessed, so until
  /// she fills it in a timed groom books at exactly what it timed.
  final int? groomTimeBufferMinutes;

  /// Aftercare on the owner's groom report — Jess's wording, edited in
  /// Settings. '' shows nothing.
  final String fleaAftercare;
  final String tickAftercare;

  const AppSettings({
    required this.businessName,
    required this.contactPhone,
    required this.contactEmail,
    required this.invoicingVisibleToClients,
    this.nailVisitMinutes,
    this.nailVisitPrice,
    this.bookingSlotBufferMinutes = 0,
    this.groomTimeBufferMinutes,
    this.fleaAftercare = '',
    this.tickAftercare = '',
  });

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        businessName: json['business_name']?.toString() ?? 'Mojo and Co',
        contactPhone: json['contact_phone']?.toString() ?? '',
        contactEmail: json['contact_email']?.toString() ?? '',
        invoicingVisibleToClients: json['invoicing_visible_to_clients'] == true,
        bookingSlotBufferMinutes:
            (json['booking_slot_buffer_minutes'] as num?)?.toInt() ?? 0,
        nailVisitMinutes: (json['nail_visit_minutes'] as num?)?.toInt(),
        // Not defaulted to 0 for the same reason as the nails figures: an
        // older server sending nothing has no buffer set, which is a different
        // statement from one Jess deliberately set to none.
        groomTimeBufferMinutes: (json['groom_time_buffer_minutes'] as num?)?.toInt(),
        fleaAftercare: json['flea_aftercare']?.toString() ?? '',
        tickAftercare: json['tick_aftercare']?.toString() ?? '',
        // Deliberately not defaulted: a null price is "not set", not free.
        nailVisitPrice:
            json['nail_visit_price'] == null ? null : _num(json['nail_visit_price']),
      );
}

class IntakeSubmission {
  final int id;
  final String firstName;
  final String lastName;
  final String email;
  final String phone;
  final String address;
  final String postcode;
  final String emergencyContactName;
  final String emergencyContactPhone;
  final List<dynamic> dogs;
  final String status;
  final DateTime? createdAt;

  /// Who the form was sent to, when it was sent from a client's profile.
  /// Null is somebody new.
  final int? clientId;
  final String clientName;

  /// For each of [dogs], whether that dog is already on the client's record.
  final List<bool> dogsOnFile;

  const IntakeSubmission({
    required this.id,
    required this.firstName,
    required this.lastName,
    required this.email,
    required this.phone,
    required this.postcode,
    required this.dogs,
    required this.status,
    this.createdAt,
    this.address = '',
    this.emergencyContactName = '',
    this.emergencyContactPhone = '',
    this.clientId,
    this.clientName = '',
    this.dogsOnFile = const [],
  });

  factory IntakeSubmission.fromJson(Map<String, dynamic> json) => IntakeSubmission(
        id: json['id'] as int,
        firstName: json['first_name']?.toString() ?? '',
        lastName: json['last_name']?.toString() ?? '',
        email: json['email']?.toString() ?? '',
        phone: json['phone']?.toString() ?? '',
        postcode: json['postcode']?.toString() ?? '',
        dogs: (json['dogs'] as List?) ?? const [],
        status: json['status']?.toString() ?? 'PENDING',
        createdAt: _dateTime(json['created_at']),
        address: json['address']?.toString() ?? '',
        emergencyContactName: json['emergency_contact_name']?.toString() ?? '',
        emergencyContactPhone: json['emergency_contact_phone']?.toString() ?? '',
        clientId: (json['client'] as num?)?.toInt(),
        clientName: json['client_name']?.toString() ?? '',
        dogsOnFile: [
          for (final on in (json['dogs_on_file'] as List?) ?? const []) on == true,
        ],
      );

  String get fullName => '$firstName $lastName'.trim();

  bool get isForExistingClient => clientId != null;

  String get emergencyContact => [
        emergencyContactName,
        emergencyContactPhone,
      ].where((part) => part.isNotEmpty).join(' · ');

  bool isOnFile(int dogIndex) => dogIndex < dogsOnFile.length && dogsOnFile[dogIndex];
}

/// What approving an intake form did, for the line that says so.
class IntakeApplied {
  final List<String> dogsAdded;
  final List<String> dogsUpdated;

  /// Answers that differed from what was on file. Jess's own words are never
  /// overwritten, so these went into the dog's general notes.
  final int answersInNotes;

  const IntakeApplied({
    this.dogsAdded = const [],
    this.dogsUpdated = const [],
    this.answersInNotes = 0,
  });

  factory IntakeApplied.fromJson(Map<String, dynamic> json) => IntakeApplied(
        dogsAdded: [for (final n in (json['dogs_added'] as List?) ?? const []) n.toString()],
        dogsUpdated: [for (final n in (json['dogs_updated'] as List?) ?? const []) n.toString()],
        answersInNotes: (json['answers_in_notes'] as num?)?.toInt() ?? 0,
      );

  String describe(String clientName, {required bool existing}) => [
        existing ? '$clientName updated.' : '$clientName added.',
        if (existing && dogsAdded.isNotEmpty) 'New: ${dogsAdded.join(', ')}.',
        if (answersInNotes > 0)
          '$answersInNotes answer${answersInNotes == 1 ? '' : 's'} differed from your '
              'record, so ${answersInNotes == 1 ? 'it is' : 'they are'} in the general '
              'notes for ${dogsUpdated.join(', ')}.',
      ].join(' ');
}

class ClaimRequest {
  final int id;
  final String username;
  final String claimedName;
  final String claimedEmail;
  final String claimedPostcode;
  final int? matchedClientId;
  final String? matchedClientName;
  final String status;

  const ClaimRequest({
    required this.id,
    required this.username,
    required this.claimedName,
    required this.claimedEmail,
    required this.claimedPostcode,
    required this.status,
    this.matchedClientId,
    this.matchedClientName,
  });

  factory ClaimRequest.fromJson(Map<String, dynamic> json) => ClaimRequest(
        id: json['id'] as int,
        username: json['username']?.toString() ?? '',
        claimedName: json['claimed_name']?.toString() ?? '',
        claimedEmail: json['claimed_email']?.toString() ?? '',
        claimedPostcode: json['claimed_postcode']?.toString() ?? '',
        matchedClientId: (json['matched_client'] as num?)?.toInt(),
        matchedClientName: json['matched_client_name']?.toString(),
        status: json['status']?.toString() ?? 'PENDING',
      );
}

/// A login, as a superuser sees it when choosing who to send a reset link to.
class AccountSummary {
  final int id;
  final String username;
  final String email;
  final String fullName;
  final bool isStaff;
  final bool isSuperuser;
  final bool isActive;
  final DateTime? lastLogin;

  /// The client record this login is attached to, when there is one. Jess
  /// looks people up by who they are, not by what they typed at sign-up, so a
  /// list without this is unmatchable against her clients.
  final String? clientName;
  final String? clientUid;

  const AccountSummary({
    required this.id,
    required this.username,
    required this.email,
    required this.fullName,
    required this.isStaff,
    required this.isSuperuser,
    required this.isActive,
    this.lastLogin,
    this.clientName,
    this.clientUid,
  });

  factory AccountSummary.fromJson(Map<String, dynamic> json) => AccountSummary(
        id: json['id'] as int,
        username: json['username']?.toString() ?? '',
        email: json['email']?.toString() ?? '',
        fullName: json['full_name']?.toString() ?? '',
        isStaff: json['is_staff'] == true,
        isSuperuser: json['is_superuser'] == true,
        isActive: json['is_active'] != false,
        lastLogin: DateTime.tryParse(json['last_login']?.toString() ?? ''),
        clientName: json['client_name']?.toString(),
        clientUid: json['client_uid']?.toString(),
      );

  /// What to show under the username: the client they are, falling back to
  /// their own name, then their email.
  String get subtitle {
    if (clientName != null && clientName!.isNotEmpty) {
      return clientUid == null || clientUid!.isEmpty ? clientName! : '$clientName · $clientUid';
    }
    if (fullName.isNotEmpty) return fullName;
    return email.isEmpty ? 'No email on file' : email;
  }
}

/// A reset link that has just been issued.
///
/// [link] is carried once, in the response that created it, and never appears
/// in the history list — so this is the only chance to hand it over.
class IssuedResetLink {
  final String link;
  final String email;
  final bool emailed;
  final bool emailConfigured;
  final String? emailError;
  final DateTime? expiresAt;

  const IssuedResetLink({
    required this.link,
    required this.email,
    required this.emailed,
    required this.emailConfigured,
    this.emailError,
    this.expiresAt,
  });

  factory IssuedResetLink.fromJson(Map<String, dynamic> json) => IssuedResetLink(
        link: json['link']?.toString() ?? '',
        email: json['email']?.toString() ?? '',
        emailed: json['emailed'] == true,
        emailConfigured: json['email_configured'] == true,
        emailError: json['email_error']?.toString(),
        expiresAt: DateTime.tryParse(json['expires_at']?.toString() ?? ''),
      );
}

/// Someone locked out, asking for a way back in.
class PasswordHelpRequest {
  final int id;

  /// What they typed. Kept even when it matched nothing — someone typing the
  /// wrong thing is exactly who needs help, and Jess can usually tell who they
  /// meant from it.
  final String identifier;
  final String note;
  final String? username;
  final String? clientName;
  final String status;
  final DateTime? createdAt;

  const PasswordHelpRequest({
    required this.id,
    required this.identifier,
    required this.note,
    required this.status,
    this.username,
    this.clientName,
    this.createdAt,
  });

  factory PasswordHelpRequest.fromJson(Map<String, dynamic> json) => PasswordHelpRequest(
        id: json['id'] as int,
        identifier: json['identifier']?.toString() ?? '',
        note: json['note']?.toString() ?? '',
        username: json['username']?.toString(),
        clientName: json['client_name']?.toString(),
        status: json['status']?.toString() ?? 'PENDING',
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? ''),
      );

  /// Whether the server could work out which account they meant. When it
  /// couldn't, there is nothing to issue a link against and Jess has to
  /// identify them herself.
  bool get isMatched => username != null && username!.isNotEmpty;
}
