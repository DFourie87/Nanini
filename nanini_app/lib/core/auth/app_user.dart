class AppUser {
  AppUser({required this.id, required this.username, required this.displayName, required this.role, this.modules = const [], this.defaultFarm});

  final String id;
  final String username;
  final String displayName;
  final String role; // 'admin' | 'staff'

  /// Hub tile keys this account can see -- only meaningful for 'staff';
  /// an admin can see everything regardless of what's in here.
  final List<String> modules;

  /// The farm this user's apps open on ("haaskraal", see farmKey), from
  /// app_users.default_farm; null: the first farm.
  final String? defaultFarm;

  bool get isAdmin => role == 'admin';
  bool hasModule(String key) => isAdmin || modules.contains(key);

  /// An extra right (see extraRightsFor): every admin has it, a staff
  /// account only when given it in Manage users.
  bool can(String right) => isAdmin || modules.contains(right);

  factory AppUser.fromJson(Map<String, dynamic> j) => AppUser(
        id: j['id'] as String,
        username: j['username'] as String,
        displayName: j['display_name'] as String,
        role: j['role'] as String,
        modules: ((j['modules'] as List?) ?? const []).map((e) => e as String).toList(),
        defaultFarm: (j['default_farm'] as String?)?.trim().toLowerCase(),
      );

  Map<String, dynamic> toJson() => {'id': id, 'username': username, 'display_name': displayName, 'role': role, 'modules': modules, 'default_farm': defaultFarm};
}
