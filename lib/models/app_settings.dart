class AccountSettings {
  /// 'PersonalApiKey' or 'ConnectLogin' (sender only).
  String mode = 'PersonalApiKey';
  String apiKey = '';
  String email = '';
  String password = '';
}

class AppSettings {
  AccountSettings sender = AccountSettings();
  AccountSettings receiver = AccountSettings();
  String nameFilter = '';
  String dataType = 'Activities'; // Activities | Workouts | Both
  String language = 'en';
  bool saveCredentials = true;
  int hrOffsetSeconds = 0;
}
