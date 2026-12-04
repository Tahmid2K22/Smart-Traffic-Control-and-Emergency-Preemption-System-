import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/user_profile.dart';
import 'request_service.dart';
import 'user_service.dart';

class AdminService {
  AdminService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  // ── Admin identity helpers ─────────────────────────────────────────────────

  Future<String> _adminUid() async =>
      FirebaseAuth.instance.currentUser?.uid ?? 'unknown';

  Future<String> _adminName() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('userName') ?? 'Admin';
  }

  // ── Admin activity log ─────────────────────────────────────────────────────

  Future<void> _writeLog({
    required String action,
    required String targetType,
    required String targetId,
    required String targetName,
  }) async {
    try {
      await _firestore.collection('admin_logs').add({
        'adminUid': await _adminUid(),
        'adminName': await _adminName(),
        'action': action,
        'targetType': targetType,
        'targetId': targetId,
        'targetName': targetName,
        'timestamp': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      // Logging failure must never block the actual admin action.
    }
  }

  /// All admin logs, newest first.
  Stream<QuerySnapshot> adminLogsStream() => _firestore
      .collection('admin_logs')
      .orderBy('timestamp', descending: true)
      .limit(200)
      .snapshots();

  // ── Driver management ──────────────────────────────────────────────────────

  Stream<List<UserProfile>> pendingDriversStream() =>
      UserService.instance.watchUsers(roles: const ['driver'], isApproved: false)
          // Rejected applications are queued out of the pending list.
          .map(
            (rows) => rows
                .where((profile) => profile.verificationStatus != 'REJECTED')
                .toList(),
          );

  Stream<List<UserProfile>> allUsersStream() =>
      UserService.instance.watchUsers(
        roles: const ['patient', 'user', 'admin', 'traffic_police'],
      );

  Future<void> makeTrafficPolice(
    String uid, {
    String name = '',
    String policeId = '',
    String assignedIntersection = '',
    String assignedIntersectionId = '',
    double? intersectionLatitude,
    double? intersectionLongitude,
  }) async {
    await UserService.instance.update(uid, {
      'role': 'traffic_police',
      'is_verified': true,
      'verification_status': 'APPROVED',
      'is_active': true,
      if (policeId.isNotEmpty) 'police_id': policeId,
      if (assignedIntersection.isNotEmpty)
        'assigned_intersection': assignedIntersection,
      if (assignedIntersectionId.isNotEmpty)
        'assigned_intersection_id': assignedIntersectionId,
      'intersection_lat': ?intersectionLatitude,
      'intersection_lng': ?intersectionLongitude,
    });
    await _writeLog(
      action: 'make_traffic_police',
      targetType: 'user',
      targetId: uid,
      targetName: name,
    );
  }

  Future<void> removeTrafficPolice(String uid, {String name = ''}) async {
    await UserService.instance.update(uid, {
      'role': 'user',
      'is_verified': false,
      'verification_status': 'NONE',
      'is_active': false,
      'police_id': null,
      'assigned_intersection': null,
      'assigned_intersection_id': null,
      'intersection_lat': null,
      'intersection_lng': null,
    });
    await _writeLog(
      action: 'remove_traffic_police',
      targetType: 'user',
      targetId: uid,
      targetName: name,
    );
  }

  Future<void> verifyDriver(String uid, {String name = ''}) async {
    await UserService.instance.update(uid, {
      'is_approved': true,
      'verification_status': 'APPROVED',
    });
    await _syncDriverRow(uid, isApproved: true);
    await _writeLog(
      action: 'approve_driver',
      targetType: 'driver',
      targetId: uid,
      targetName: name,
    );
  }

  /// Revoke an approved driver's access without deleting the registration.
  Future<void> revokeDriver(String uid, {String name = ''}) async {
    await UserService.instance.update(uid, {'is_approved': false});
    await _syncDriverRow(uid, isApproved: false);
    await _writeLog(
      action: 'revoke_driver',
      targetType: 'driver',
      targetId: uid,
      targetName: name,
    );
  }

  /// Reject a pending driver application.
  ///
  /// The account and its details are kept (an admin can still approve later),
  /// but the flag changes so the tile leaves the pending queue and the driver
  /// sees a rejection instead of waiting forever. The dispatch row is removed
  /// so a rejected driver cannot receive rides.
  Future<void> rejectDriver(String uid, {String name = ''}) async {
    await UserService.instance.update(uid, {
      'is_approved': false,
      'verification_status': 'REJECTED',
    });
    try {
      await RequestService.deleteDriverProfile(uid);
    } catch (_) {
      // Dispatch row cleanup is best-effort; the approval flag is the gate.
    }
    await _writeLog(
      action: 'reject_driver',
      targetType: 'driver',
      targetId: uid,
      targetName: name,
    );
  }

  /// Keep the Supabase dispatch row in step with the users approval flag.
  Future<void> _syncDriverRow(String uid, {required bool isApproved}) async {
    try {
      final profile = await UserService.instance.fetch(uid);
      if (profile == null) return;
      await RequestService.upsertDriverProfile(
        firebaseUid: profile.uid,
        name: profile.displayName,
        phone: profile.phone,
        vehicleType: profile.vehicleType ?? 'Basic',
        vehicleNumber: profile.vehicleNumber ?? '',
        isApproved: isApproved,
      );
    } catch (_) {
      // Best-effort: the driver's next login re-syncs the same values.
    }
  }

  Future<void> makeAdmin(String uid, {String name = ''}) async {
    await UserService.instance.update(uid, {'role': 'admin'});
    await _writeLog(
      action: 'make_admin',
      targetType: 'user',
      targetId: uid,
      targetName: name,
    );
  }

  Future<void> removeAdmin(String uid, {String name = ''}) async {
    await UserService.instance.update(uid, {'role': 'user'});
    await _writeLog(
      action: 'remove_admin',
      targetType: 'user',
      targetId: uid,
      targetName: name,
    );
  }

  // deletes profile only; auth account stays but unusable
  Future<void> deleteUser(String uid, {String name = ''}) async {
    await UserService.instance.delete(uid);
    try {
      await RequestService.deleteDriverProfile(uid);
    } catch (_) {
      // Not a driver (or Supabase offline): nothing to clean up.
    }
    await _writeLog(
      action: 'delete_user',
      targetType: 'user',
      targetId: uid,
      targetName: name,
    );
  }

  // ── Hospital management ────────────────────────────────────────────────────

  /// All hospitals.
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
  allHospitalsStream() => _firestore
      .collection('hospitals')
      .orderBy('createdAt', descending: true)
      .snapshots()
      .map((snapshot) => snapshot.docs);

  /// Pending hospitals; rejected applications stay out of the approval queue.
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
  pendingHospitalsStream() => _firestore
      .collection('hospitals')
      .where('isApproved', isEqualTo: false)
      .snapshots()
      .map(
        (snapshot) => snapshot.docs
            .where((doc) => doc.data()['isRejected'] != true)
            .toList(),
      );

  /// Approved hospitals (booking screen).
  Stream<QuerySnapshot> approvedHospitalsStream() => _firestore
      .collection('hospitals')
      .where('isApproved', isEqualTo: true)
      .snapshots();

  Future<void> approveHospital(String id, {String name = ''}) async {
    final hospital = await _firestore.collection('hospitals').doc(id).get();
    await _firestore.collection('hospitals').doc(id).update({
      'isApproved': true,
      'isRejected': false,
      'approvedAt': FieldValue.serverTimestamp(),
    });
    final registeredBy = hospital.data()?['registeredBy'] as String?;
    if (registeredBy != null && registeredBy.isNotEmpty) {
      // Restores the hospital role for an account that was released by a
      // rejection, so approval works without a new registration.
      await UserService.instance.update(registeredBy, {
        'role': 'hospital',
        'is_approved': true,
        'verification_status': 'APPROVED',
      });
    }
    await _writeLog(
      action: 'approve_hospital',
      targetType: 'hospital',
      targetId: id,
      targetName: name,
    );
  }

  /// Reject a pending hospital registration.
  ///
  /// The record is kept (an admin can approve it later) but leaves the pending
  /// queue, and the account is released back to a regular user instead of being
  /// stranded forever on the approval screen.
  Future<void> rejectHospital(String id, {String name = ''}) async {
    final hospital = await _firestore.collection('hospitals').doc(id).get();
    await _firestore.collection('hospitals').doc(id).update({
      'isApproved': false,
      'isRejected': true,
      'rejectedAt': FieldValue.serverTimestamp(),
    });
    await _releaseHospitalAccount(
      hospital.data()?['registeredBy'] as String?,
      rejected: true,
    );
    await _writeLog(
      action: 'reject_hospital',
      targetType: 'hospital',
      targetId: id,
      targetName: name,
    );
  }

  /// Revoke an approved hospital — flips approval flags without deleting data.
  Future<void> revokeHospital(String id, {String name = ''}) async {
    final hospital = await _firestore.collection('hospitals').doc(id).get();
    await _firestore
        .collection('hospitals')
        .doc(id)
        .update({'isApproved': false});
    final registeredBy = hospital.data()?['registeredBy'] as String?;
    if (registeredBy != null && registeredBy.isNotEmpty) {
      await UserService.instance.update(registeredBy, {'is_approved': false});
    }
    await _writeLog(
      action: 'revoke_hospital',
      targetType: 'hospital',
      targetId: id,
      targetName: name,
    );
  }

  /// Hard-delete a hospital registration (used by the Delete button only).
  Future<void> deleteHospital(String id, {String name = ''}) async {
    final hospital = await _firestore.collection('hospitals').doc(id).get();
    await _firestore.collection('hospitals').doc(id).delete();
    // Never leave the owner account pointing at a record that no longer exists.
    await _releaseHospitalAccount(hospital.data()?['registeredBy'] as String?);
    await _writeLog(
      action: 'delete_hospital',
      targetType: 'hospital',
      targetId: id,
      targetName: name,
    );
  }

  /// Return a hospital owner's profile to a plain user account, so it can sign
  /// in normally instead of being stuck on the hospital approval screen.
  Future<void> _releaseHospitalAccount(
    String? uid, {
    bool rejected = false,
  }) async {
    if (uid == null || uid.isEmpty) return;
    try {
      await UserService.instance.update(uid, {
        'role': 'user',
        'is_approved': true,
        'verification_status': rejected ? 'REJECTED' : 'NONE',
      });
    } catch (_) {
      // Best-effort: the hospital record change is what gates access.
    }
  }

  // ── Stats ──────────────────────────────────────────────────────────────────

  // totals for overview cards
  Future<Map<String, int>> fetchStats() async {
    final results = await Future.wait([
      UserService.instance.countUsers(
        role: 'traffic_police',
        verificationStatus: 'PENDING',
      ),
      UserService.instance.countUsers(roles: const ['user', 'patient']),
      UserService.instance.countUsers(role: 'driver'),
      UserService.instance.countUsers(
        role: 'driver',
        isApproved: false,
        verificationStatusNot: 'REJECTED',
      ),
      UserService.instance.countUsers(role: 'admin'),
      _firestore.collection('hospitals').count().get().then((r) => r.count ?? 0),
      _firestore
          .collection('hospitals')
          .where('isApproved', isEqualTo: false)
          .get()
          .then(
            (snapshot) =>
                snapshot.docs.where((doc) => doc.data()['isRejected'] != true).length,
          ),
    ]);

    return {
      'pendingTrafficPolice': results[0],
      'totalUsers': results[1],
      'totalDrivers': results[2],
      'pendingDrivers': results[3],
      'totalAdmins': results[4],
      'totalHospitals': results[5],
      'pendingHospitals': results[6],
    };
  }
}
