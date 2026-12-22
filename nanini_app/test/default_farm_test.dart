import 'package:flutter_test/flutter_test.dart';
import 'package:nanini_app/core/auth/app_modules.dart';
import 'package:nanini_app/core/auth/app_user.dart';

void main() {
  test("Each user's apps open on their own farm (app_users.default_farm); none set: the first", () {
    // Made-up farms and user.
    const farms = ['Farm Testdraai - North', 'Farm Proefkraal - South'];
    final u = AppUser.fromJson({'id': 'u1', 'username': 'test', 'display_name': 'Test User', 'role': 'staff', 'default_farm': ' Proefkraal '});
    expect(u.defaultFarm, 'proefkraal');
    expect(usersFarm(u.defaultFarm, farms, (f) => f), 'Farm Proefkraal - South');
    expect(usersFarm(null, farms, (f) => f), isNull);
    expect(usersFarm('elsewhere', farms, (f) => f), isNull);
    expect(AppUser.fromJson(u.toJson()).defaultFarm, 'proefkraal');
    expect(AppUser.fromJson({'id': 'u2', 'username': 'x', 'display_name': 'X', 'role': 'admin'}).defaultFarm, isNull);
  });
}
