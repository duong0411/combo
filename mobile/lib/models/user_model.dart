class UserModel {
  final String id;
  final String name;
  final String email;
  final String phone;
  final String chipId;

  const UserModel({
    required this.id,
    required this.name,
    required this.email,
    required this.phone,
    required this.chipId,
  });

  factory UserModel.fromJson(Map<String, dynamic> j) => UserModel(
        id: (j['id'] ?? j['_id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        email: (j['email'] ?? '').toString(),
        phone: (j['phone'] ?? '').toString(),
        chipId: (j['chipId'] ?? j['chip_id'] ?? 'satlo').toString(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'email': email,
        'phone': phone,
        'chipId': chipId,
      };

  UserModel copyWith({
    String? id,
    String? name,
    String? email,
    String? phone,
    String? chipId,
  }) =>
      UserModel(
        id: id ?? this.id,
        name: name ?? this.name,
        email: email ?? this.email,
        phone: phone ?? this.phone,
        chipId: chipId ?? this.chipId,
      );
}
