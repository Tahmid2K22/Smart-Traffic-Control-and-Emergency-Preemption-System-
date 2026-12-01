import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:velocity_x/velocity_x.dart';

import '../../constants/colors.dart';
import '../../models/intersection_point.dart';
import '../../models/user_profile.dart';
import '../../services/admin_service.dart';
import '../../services/intersection_service.dart';
import '../../widgets/admin_record_details.dart';

class UsersManagementPage extends StatefulWidget {
  const UsersManagementPage({super.key});

  @override
  State<UsersManagementPage> createState() => _UsersManagementPageState();
}

class _UsersManagementPageState extends State<UsersManagementPage>
    with SingleTickerProviderStateMixin {
  final _adminService = AdminService();
  late final TabController _tabs;
  // One stream for the page's lifetime; re-creating it on every build
  // resubscribes and flashes the spinner on every tab switch.
  late final Stream<List<UserProfile>> _usersStream =
      _adminService.allUsersStream();

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _tabs.addListener(() {
      if (_tabs.indexIsChanging) return;
      setState(() {});
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
          child: Container(
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(12),
            ),
            child: TabBar(
              controller: _tabs,
              indicator: BoxDecoration(
                color: AppColors.primary,
                borderRadius: BorderRadius.circular(10),
              ),
              indicatorSize: TabBarIndicatorSize.tab,
              labelColor: Colors.white,
              unselectedLabelColor: AppColors.textGrey,
              labelStyle: GoogleFonts.poppins(
                  fontSize: 13, fontWeight: FontWeight.w600),
              tabs: const [
                Tab(text: 'All'),
                Tab(text: 'Traffic Police'),
              ],
            ),
          ),
        ),
        Expanded(
          child: StreamBuilder<List<UserProfile>>(
            stream: _usersStream,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(child: Text('Error: ${snapshot.error}'));
              }
              var users = snapshot.data ?? [];
              if (_tabs.index == 1) {
                users = users
                    .where((u) => u.role == 'traffic_police')
                    .toList();
              }
              if (users.isEmpty) {
                return _buildEmpty();
              }
              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                itemCount: users.length,
                separatorBuilder: (context, index) => 12.heightBox,
                itemBuilder: (context, index) {
                  final user = users[index];
                  return _UserCard(
                    uid: user.uid,
                    data: user.toData(),
                    adminService: _adminService,
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.people_outline_rounded,
            size: 64,
            color: AppColors.textLight,
          ),
          16.heightBox,
          Text(
            'No users found',
            style: GoogleFonts.poppins(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppColors.textGrey,
            ),
          ),
        ],
      ),
    );
  }
}

class _UserCard extends StatefulWidget {
  final String uid;
  final Map<String, dynamic> data;
  final AdminService adminService;

  const _UserCard({
    required this.uid,
    required this.data,
    required this.adminService,
  });

  @override
  State<_UserCard> createState() => _UserCardState();
}

class _UserCardState extends State<_UserCard> {
  bool _loading = false;

  Future<void> _doAction(Future<void> Function() action) async {
    setState(() => _loading = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _confirmDelete(BuildContext ctx) {
    showDialog(
      context: ctx,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          'Delete User',
          style: GoogleFonts.poppins(fontWeight: FontWeight.w700),
        ),
        content: Text(
          'Are you sure you want to delete "${_displayName()}"? This action cannot be undone.',
          style: GoogleFonts.poppins(fontSize: 14, color: AppColors.textGrey),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text('Cancel', style: GoogleFonts.poppins()),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(dialogCtx);
              _doAction(() => widget.adminService.deleteUser(widget.uid));
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: Text('Delete', style: GoogleFonts.poppins()),
          ),
        ],
      ),
    );
  }

  String _displayName() {
    final name = widget.data['name']?.toString().trim() ?? '';
    if (name.isNotEmpty) return name;
    final fullName = widget.data['fullName']?.toString().trim() ?? '';
    return fullName.isNotEmpty ? fullName : 'User';
  }

  void _showMakeTrafficPoliceDialog(BuildContext ctx) {
    final name = _displayName();
    showDialog(
      context: ctx,
      builder: (_) => _MakeTrafficPoliceDialog(
        uid: widget.uid,
        name: name,
        initialPoliceId: widget.data['policeId']?.toString() ?? '',
        initialIntersection:
            widget.data['assignedIntersection']?.toString() ?? '',
        initialIntersectionId:
            widget.data['assignedIntersectionId']?.toString() ?? '',
        onAssign: ({
          required String policeId,
          required String assignedIntersection,
          required String assignedIntersectionId,
          double? latitude,
          double? longitude,
        }) => _doAction(
          () => widget.adminService.makeTrafficPolice(
            widget.uid,
            name: name,
            policeId: policeId,
            assignedIntersection: assignedIntersection,
            assignedIntersectionId: assignedIntersectionId,
            intersectionLatitude: latitude,
            intersectionLongitude: longitude,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final String role = (data['role'] as String? ?? 'user').toLowerCase();
    final bool isAdmin = role == 'admin';
    final bool isTrafficPolice = role == 'traffic_police';
    final rawName = data['name']?.toString().trim() ?? '';
    final rawFullName = data['fullName']?.toString().trim() ?? '';
    final String name = rawName.isNotEmpty
        ? rawName
        : (rawFullName.isNotEmpty ? rawFullName : 'Unknown');
    final String email = data['email'] ?? 'Unknown';
    final String phone = data['phone'] ?? 'Unknown';
    final String city = data['city'] ?? 'Unknown';
    final String? policeId = data['policeId']?.toString();
    final String? intersection = data['assignedIntersection']?.toString();

    Color borderColor = AppColors.cardBorder;
    if (isAdmin) {
      borderColor = AppColors.accentOrange.withValues(alpha: 0.4);
    } else if (isTrafficPolice) {
      borderColor = const Color(0xFF2E7D32).withValues(alpha: 0.4);
    }

    return Container(
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isTrafficPolice
                        ? const Color(0xFFE8F5E9)
                        : (isAdmin ? const Color(0xFFFFF3E0) : AppColors.background),
                  ),
                  child: Center(
                    child: Text(
                      _initials(name),
                      style: GoogleFonts.poppins(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: isTrafficPolice
                            ? const Color(0xFF2E7D32)
                            : (isAdmin ? AppColors.accentOrange : AppColors.textGrey),
                      ),
                    ),
                  ),
                ),
                12.widthBox,
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: GoogleFonts.poppins(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textDark,
                        ),
                      ),
                      Text(
                        email,
                        style: GoogleFonts.poppins(
                          fontSize: 12,
                          color: AppColors.textGrey,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                _RoleBadge(role: role),
              ],
            ),
            12.heightBox,
            const Divider(height: 1, color: Color(0xFFF0F0F0)),
            12.heightBox,
            _infoRow(Icons.phone_outlined, 'Phone', phone),
            6.heightBox,
            _infoRow(Icons.location_city_rounded, 'City', city),

            if (isTrafficPolice && policeId != null && policeId.isNotEmpty) ...[
              6.heightBox,
              _infoRow(Icons.badge_outlined, 'Police ID', policeId),
            ],
            if (isTrafficPolice && intersection != null && intersection.isNotEmpty) ...[
              6.heightBox,
              _infoRow(Icons.traffic_outlined, 'Intersection', intersection),
            ],

            AdminRecordDetails(
              title: 'View all account information',
              data: data,
            ),

            14.heightBox,
            if (_loading)
              const Center(
                child: SizedBox(
                  height: 36,
                  width: 36,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              Row(
                children: [
                  if (isTrafficPolice) ...[
                    Expanded(
                      child: _ActionButton(
                        icon: Icons.person_remove_rounded,
                        label: 'Remove Police',
                        color: Colors.orange.shade800,
                        onTap: () => _doAction(
                          () => widget.adminService.removeTrafficPolice(widget.uid, name: name),
                        ),
                      ),
                    ),
                  ] else if (isAdmin) ...[
                    Expanded(
                      child: _ActionButton(
                        icon: Icons.person_remove_rounded,
                        label: 'Remove Admin',
                        color: AppColors.accentOrange,
                        onTap: () => _doAction(
                          () => widget.adminService.removeAdmin(widget.uid, name: name),
                        ),
                      ),
                    ),
                  ] else ...[
                    Expanded(
                      child: _ActionButton(
                        icon: Icons.local_police_rounded,
                        label: 'Make Police',
                        color: const Color(0xFF2E7D32),
                        onTap: () => _showMakeTrafficPoliceDialog(context),
                      ),
                    ),
                    8.widthBox,
                    Expanded(
                      child: _ActionButton(
                        icon: Icons.admin_panel_settings_rounded,
                        label: 'Make Admin',
                        color: AppColors.infoBlue,
                        onTap: () => _doAction(
                          () => widget.adminService.makeAdmin(widget.uid, name: name),
                        ),
                      ),
                    ),
                  ],

                  8.widthBox,
                  SizedBox(
                    width: 44,
                    height: 40,
                    child: OutlinedButton(
                      onPressed: () => _confirmDelete(context),
                      style: OutlinedButton.styleFrom(
                        padding: EdgeInsets.zero,
                        foregroundColor: Colors.red.shade700,
                        side: BorderSide(color: Colors.red.shade300),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      child: const Icon(Icons.delete_outline_rounded, size: 20),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) {
    return Row(
      children: [
        Icon(icon, size: 16, color: AppColors.primary),
        6.widthBox,
        Text(
          '$label: ',
          style: GoogleFonts.poppins(
            fontSize: 12,
            color: AppColors.textLight,
            fontWeight: FontWeight.w500,
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: GoogleFonts.poppins(
              fontSize: 12,
              color: AppColors.textDark,
              fontWeight: FontWeight.w600,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  String _initials(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length >= 2) {
      return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
    }
    final word = parts.first;
    return word.substring(0, word.length >= 2 ? 2 : 1).toUpperCase();
  }
}

class _MakeTrafficPoliceDialog extends StatefulWidget {
  const _MakeTrafficPoliceDialog({
    required this.uid,
    required this.name,
    required this.initialPoliceId,
    required this.initialIntersection,
    required this.initialIntersectionId,
    required this.onAssign,
  });

  final String uid;
  final String name;
  final String initialPoliceId;
  final String initialIntersection;
  final String initialIntersectionId;
  final void Function({
    required String policeId,
    required String assignedIntersection,
    required String assignedIntersectionId,
    double? latitude,
    double? longitude,
  }) onAssign;

  @override
  State<_MakeTrafficPoliceDialog> createState() =>
      _MakeTrafficPoliceDialogState();
}

class _MakeTrafficPoliceDialogState extends State<_MakeTrafficPoliceDialog> {
  late final TextEditingController _policeIdCtrl;
  late final TextEditingController _intersectionCtrl;
  late final Stream<List<IntersectionPoint>> _intersectionsStream;
  String? _selectedIntersectionId;

  @override
  void initState() {
    super.initState();
    _policeIdCtrl = TextEditingController(text: widget.initialPoliceId);
    _intersectionCtrl = TextEditingController(text: widget.initialIntersection);
    _selectedIntersectionId = widget.initialIntersectionId.isNotEmpty
        ? widget.initialIntersectionId
        : null;
    _intersectionsStream = IntersectionService().watchIntersections();
  }

  @override
  void dispose() {
    _policeIdCtrl.dispose();
    _intersectionCtrl.dispose();
    super.dispose();
  }

  IntersectionPoint? _findById(
    List<IntersectionPoint> intersections,
    String? id,
  ) {
    if (id == null) return null;
    for (final point in intersections) {
      if (point.id == id) return point;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<IntersectionPoint>>(
      stream: _intersectionsStream,
      builder: (context, snapshot) {
        final intersections = (snapshot.data ?? const <IntersectionPoint>[])
            .where((p) => p.isActive)
            .toList();
        if (_selectedIntersectionId != null &&
            !intersections.any((p) => p.id == _selectedIntersectionId)) {
          _selectedIntersectionId = null;
        }
        if (_selectedIntersectionId == null &&
            widget.initialIntersection.isNotEmpty) {
          final match = intersections.where(
            (p) => p.matchesOfficer(
              assignedIntersection: widget.initialIntersection,
            ),
          );
          if (match.isNotEmpty) _selectedIntersectionId = match.first.id;
        }
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFE8F5E9),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.local_police_rounded,
                  color: Color(0xFF2E7D32),
                  size: 22,
                ),
              ),
              10.widthBox,
              Expanded(
                child: Text(
                  'Make Traffic Police',
                  style: GoogleFonts.poppins(
                    fontWeight: FontWeight.w700,
                    fontSize: 17,
                  ),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Assign Traffic Police role to "${widget.name}". This authorizes the user to communicate with and control traffic light signals.',
                  style: GoogleFonts.poppins(
                    fontSize: 13,
                    color: AppColors.textGrey,
                  ),
                ),
                16.heightBox,
                TextField(
                  controller: _policeIdCtrl,
                  decoration: InputDecoration(
                    labelText: 'Police / Badge ID (optional)',
                    hintText: 'e.g. TP-402',
                    prefixIcon: const Icon(Icons.badge_outlined, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                  ),
                ),
                12.heightBox,
                if (intersections.isNotEmpty)
                  DropdownButtonFormField<String>(
                    key: ValueKey(_selectedIntersectionId),
                    initialValue: _selectedIntersectionId,
                    decoration: InputDecoration(
                      labelText: 'Assigned Intersection',
                      prefixIcon: const Icon(Icons.traffic_outlined, size: 20),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                    ),
                    items: [
                      for (final point in intersections)
                        DropdownMenuItem(
                          value: point.id,
                          child: Text(
                            '${point.name} · ${point.city}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) {
                      setState(() => _selectedIntersectionId = value);
                      final selected = _findById(intersections, value);
                      if (selected != null) {
                        _intersectionCtrl.text = selected.name;
                      }
                    },
                  )
                else
                  TextField(
                    controller: _intersectionCtrl,
                    decoration: InputDecoration(
                      labelText: 'Assigned Intersection (optional)',
                      hintText: 'e.g. Royal Mor',
                      prefixIcon: const Icon(Icons.traffic_outlined, size: 20),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(
                'Cancel',
                style: GoogleFonts.poppins(color: AppColors.textGrey),
              ),
            ),
            ElevatedButton(
              onPressed: () {
                final selected = _findById(
                  intersections,
                  _selectedIntersectionId,
                );
                Navigator.pop(context);
                widget.onAssign(
                  policeId: _policeIdCtrl.text.trim(),
                  assignedIntersection:
                      selected?.name ?? _intersectionCtrl.text.trim(),
                  assignedIntersectionId: selected?.id ?? '',
                  latitude: selected?.latitude,
                  longitude: selected?.longitude,
                );
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF2E7D32),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: Text(
                'Assign Police Role',
                style: GoogleFonts.poppins(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _RoleBadge extends StatelessWidget {
  final String role;
  const _RoleBadge({required this.role});

  @override
  Widget build(BuildContext context) {
    final (color, icon, label) = switch (role) {
      'admin'          => (AppColors.accentOrange, Icons.admin_panel_settings_rounded, 'Admin'),
      'traffic_police' => (const Color(0xFF2E7D32), Icons.local_police_rounded, 'Traffic Police'),
      'patient'        => (AppColors.infoBlue, Icons.person_rounded, 'Patient'),
      _                => (AppColors.primary, Icons.person_rounded, 'User'),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          4.widthBox,
          Text(
            label,
            style: GoogleFonts.poppins(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _ActionButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ElevatedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 16),
      label: Text(
        label,
        style: GoogleFonts.poppins(fontSize: 12, fontWeight: FontWeight.w600),
      ),
      style: ElevatedButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: color,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: color.withValues(alpha: 0.5)),
        ),
        padding: const EdgeInsets.symmetric(vertical: 10),
      ),
    );
  }
}
