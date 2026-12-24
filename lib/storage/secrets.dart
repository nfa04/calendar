import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The system's place for passwords.
abstract interface class Vault {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Android's Keystore, the iOS keychain, Windows' credentials, or the keyring
/// on Linux.
class SystemVault implements Vault {
  const SystemVault();

  static const _storage = FlutterSecureStorage(
    // The background task reads it while the phone is locked; and it stays on
    // this device, out of backups.
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Where the accounts' passwords and tokens are kept: in the [vault], or in
/// SharedPreferences (plain text in the app's private storage) where there is
/// none or it doesn't work, such as Linux without a keyring. What an older
/// version saved there moves over when it is first read.
class Secrets {
  Secrets([this.vault]);

  static final Secrets instance = Secrets();

  /// Null: SharedPreferences only, as in tests.
  Vault? vault;

  /// Uses the system's vault from now on. Not on macOS: the app isn't signed
  /// with a developer's certificate, so the keychain would ask for the login
  /// password again after every update. Nor in the browser, which has none.
  void useSystem() {
    if (!kIsWeb && defaultTargetPlatform != TargetPlatform.macOS) {
      vault = const SystemVault();
    }
  }

  /// Says in SharedPreferences that [key] is in the vault. Without it the
  /// vault isn't asked: on iOS it outlives the app, and what a deleted app
  /// left there must not sign anyone in.
  static String _mark(String key) => 'in_vault_$key';

  /// The secret; null if there is none or it can't be read now.
  Future<String?> read(String key) async {
    final p = await SharedPreferences.getInstance();
    // Text here is newer than the vault's: it was saved when that failed.
    final plain = p.get(key);
    if (plain is String && plain.isNotEmpty) {
      if (vault != null) await write(key, plain);
      return plain;
    }
    final v = vault;
    if (v == null || !p.containsKey(_mark(key))) return null;
    try {
      final secret = await v.read(key);
      return secret == null || secret.isEmpty ? null : secret;
    } catch (e) {
      debugPrint('Could not read $key: ${e.runtimeType}');
      return null;
    }
  }

  Future<void> write(String key, String value) async {
    final p = await SharedPreferences.getInstance();
    final v = vault;
    if (v != null) {
      try {
        await v.write(key, value);
        if (await v.read(key) != value) throw StateError('not kept');
        await p.setBool(_mark(key), true);
        await p.remove(key);
        return;
      } catch (e) {
        debugPrint('$key is kept without the vault: ${e.runtimeType}');
      }
    }
    await p.setString(key, value);
  }

  Future<void> delete(String key) async {
    final p = await SharedPreferences.getInstance();
    await p.remove(key);
    if (!p.containsKey(_mark(key))) return;
    await p.remove(_mark(key));
    try {
      await vault?.delete(key);
    } catch (e) {
      debugPrint('Could not delete $key: ${e.runtimeType}');
    }
  }
}
