import 'package:shared_preferences/shared_preferences.dart';

abstract interface class CheckoutIntentPreferences {
  Future<bool> saveString(String key, String value);
  Future<String?> getString(String key);
  Future<bool> remove(String key);
}

/// Local preferences abstraction backed by `shared_preferences` for persistent
/// app settings (remember-me flag, cached values, etc).
///
/// Named [AppPrefs] (rather than LocalStorage) to avoid colliding with the
/// `LocalStorage` type exported by `supabase_flutter`.
class AppPrefs implements CheckoutIntentPreferences {
  AppPrefs._();

  static final AppPrefs instance = AppPrefs._();

  @override
  Future<bool> saveString(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.setString(key, value);
  }

  @override
  Future<String?> getString(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }

  Future<void> saveBool(String key, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, value);
  }

  Future<bool?> getBool(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(key);
  }

  @override
  Future<bool> remove(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.remove(key);
  }

  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
  }
}
