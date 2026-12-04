import 'package:flutter_dotenv/flutter_dotenv.dart';

 /// Call AppConfig.load() in main() before other init.

class AppConfig {
  AppConfig._();

  /// Loads .env; call once at startup.
  static Future<void> load() => dotenv.load(fileName: '.env');

  static String get googleMapsApiKey => _required('GOOGLE_MAPS_API_KEY');
  static String get supabaseUrl       => _required('SUPABASE_URL');
  static String get supabaseAnonKey   => _required('SUPABASE_ANON_KEY');

  /// Groq key used by `NidService` to read NID cards.
  ///
  /// Empty when the key is missing: NID scanning then reports "unavailable"
  /// instead of blocking the whole app at startup.
  ///
  /// Note: `.env` is a bundled Flutter asset, so this key ships inside the app.
  /// Keep it a dedicated key, watch its usage on console.groq.com and rotate it
  /// if someone else starts using it.
  static String get groqApiKey =>
      dotenv.maybeGet('GROQ_API_KEY')?.trim() ?? '';

  /// Vision model for NID scanning; defaults to Qwen 3.8 on Groq.
  static String get groqVisionModel {
    final value = dotenv.maybeGet('GROQ_VISION_MODEL');
    return (value == null || value.trim().isEmpty)
        ? 'qwen/qwen3.8-27b'
        : value.trim();
  }

  static String _required(String key) {
    final value = dotenv.maybeGet(key);
    if (value == null || value.isEmpty || value.startsWith('YOUR_')) {
      throw StateError(
        '  Missing env key: "$key"\n'
        '  Copy .env.example to .env and fill in your real values.',
      );
    }
    return value;
  }
}
