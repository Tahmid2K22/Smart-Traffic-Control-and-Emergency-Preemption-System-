import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../constants/app_config.dart';
import 'supabase_service.dart';

/// Details read from an NID card photo.
class NidScanResult {
  const NidScanResult({
    required this.valid,
    required this.reason,
    this.nameEn = '',
    this.nameBn = '',
    this.dateOfBirth,
    this.nidNumber = '',
  });

  final bool valid;

  /// Machine-readable reason code (`ok`, `back_side`, `not_nid`, ...).
  final String reason;
  final String nameEn;
  final String nameBn;
  final DateTime? dateOfBirth;
  final String nidNumber;

  /// Registered name: prefer the English line, fall back to Bangla.
  String get name => nameEn.isNotEmpty ? nameEn : nameBn;

  /// DD/MM/YYYY for display.
  String get dateOfBirthLabel {
    final date = dateOfBirth;
    if (date == null) return '—';
    return '${date.day.toString().padLeft(2, '0')}/'
        '${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  /// Message to show the user when [valid] is false.
  String get message => switch (reason) {
        'back_side' =>
          'That is the back of the NID card. Please upload the front side.',
        'not_nid' => 'That photo is not a Bangladesh NID card.',
        'screenshot' =>
          'Please photograph the physical NID card, not a screenshot.',
        'blank_or_sample' => 'That looks like a blank or sample NID card.',
        'unreadable' =>
          'The card photo is too blurry to read. Please retake it in good light.',
        'nid_unreadable' => 'The NID number could not be read. Please retake it.',
        'dob_unreadable' =>
          'The date of birth could not be read. Please retake it.',
        'edited' =>
          'That NID card looks edited. Please upload an unedited photo.',
        'image_too_large' => 'The NID photo is too large. Please retake it.',
        'image_too_small' => 'The NID photo could not be read. Please retake it.',
        'rate_limited' =>
          'Too many NID scans from this device. Please try again later.',
        'auth_failed' =>
          'NID scanning is not configured correctly. Please contact support.',
        'scan_unavailable' =>
          'NID scanning is not available on this build. Please try again later.',
        'ocr_failed' =>
          'We could not read the NID card. Please try again in better light.',
        'timeout' => 'Reading the NID card timed out. Please try again.',
        _ => 'We could not read your NID card. Please try again.',
      };
}

/// Outcome of the Supabase `nid_records` lookup.
class NidLookupResult {
  const NidLookupResult({required this.verified, required this.reason});

  final bool verified;
  final String reason;

  String get message => switch (reason) {
        'not_found' =>
          'This NID is not in the national database. Please check the card.',
        'name_mismatch' =>
          'The name on the card does not match the NID database record.',
        'dob_mismatch' =>
          'The date of birth on the card does not match the NID database record.',
        'bad_nid_format' =>
          'The NID number on the card is not a valid 10/13/17-digit number.',
        'supabase_unavailable' =>
          'NID verification is unavailable right now. Please try again later.',
        'lookup_failed' =>
          'Could not reach the NID database. Please try again.',
        _ => 'This NID could not be verified. Please try again.',
      };
}

/// Reads a Bangladeshi NID card with Groq's vision model, then checks the
/// details it read against the Supabase `nid_records` table.
///
/// The scan runs straight from the app against `api.groq.com` (OpenAI-compatible
/// chat completions), so no Firebase plan upgrade or Cloud Function is needed.
/// The Groq key comes from `GROQ_API_KEY` in `.env`.
class NidService {
  static const String _endpoint =
      'https://api.groq.com/openai/v1/chat/completions';

  /// A card photo worth scanning is a few hundred KB; anything past this is
  /// rejected before it is base64-encoded and uploaded.
  static const int _maxImageBytes = 4 * 1024 * 1024;

  static const Duration _timeout = Duration(seconds: 45);

  /// Bangla NID cards put the photo, name, DOB and ID number on the front.
  static const String _prompt = '''You are a strict document verifier for Bangladesh National ID (NID) cards.

STEP 1 - VALIDATE. The image is valid ONLY if ALL of these are true:
1. It is the FRONT side of a Bangladesh NID card (smart card or old laminated card).
2. It shows the header "Government of the People's Republic of Bangladesh".
3. It shows the title "National ID Card" / "National ID".
4. It has the holder's photo, a Name line, a Date of Birth line and an "ID NO" / "NID No" line.
5. The NID number has exactly 10, 13 or 17 digits.
6. The date of birth is a real date (not in the future, holder not older than 120 years).

Mark it INVALID if any of these apply:
- back side of the card, or another document (passport, driving licence, birth certificate, voter slip, TIN certificate, NID application slip)
- a screenshot of a website or app, a plain text document, or an unrelated photo
- a blank, sample, specimen, mock-up or template card (e.g. "John Doe", "Sample", all-zero numbers)
- fields missing, cropped, covered by fingers/stickers, or too blurry to read
- signs of editing: mismatched fonts, misaligned text, visible overlays

STEP 2 - EXTRACT (only if valid). Read the printed values, never guess:
- name_en: holder's name in English exactly as printed (the "Name" line, NOT Father/Mother).
- name_bn: holder's name in Bangla exactly as printed.
- dob: Date of Birth in YYYY-MM-DD format.
- nid_number: digits only, no spaces.
Use null for any field you cannot read with certainty.

OUTPUT: reply with ONLY one JSON object, no extra text.
If invalid: {"valid": false, "reason": "<not_nid|back_side|screenshot|blank_or_sample|unreadable|edited>"}
If valid: {"valid": true, "name_en": "...", "name_bn": "...", "dob": "YYYY-MM-DD", "nid_number": "..."}''';

  /// A Bangladeshi NID is 10, 13 or 17 digits.
  static bool isValidNidFormat(String nid) =>
      RegExp(r'^\d{10}$|^\d{13}$|^\d{17}$').hasMatch(nid.trim());

  /// Reads the card photo. Nothing is compared here.
  static Future<NidScanResult> scan(Uint8List imageBytes) async {
    if (imageBytes.isEmpty) {
      return const NidScanResult(valid: false, reason: 'image_too_small');
    }
    if (imageBytes.length > _maxImageBytes) {
      return const NidScanResult(valid: false, reason: 'image_too_large');
    }
    final apiKey = AppConfig.groqApiKey;
    if (apiKey.isEmpty) {
      return const NidScanResult(valid: false, reason: 'scan_unavailable');
    }
    final model = AppConfig.groqVisionModel;

    final payload = <String, dynamic>{
      'model': model,
      'temperature': 0,
      'response_format': {'type': 'json_object'},
      // Qwen / gpt-oss are reasoning models; "none" keeps the reply pure JSON.
      if (_isReasoningModel(model)) 'reasoning_effort': 'none',
      'messages': [
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': _prompt},
            {
              'type': 'image_url',
              'image_url': {
                'url': 'data:image/jpeg;base64,${base64Encode(imageBytes)}',
              },
            },
          ],
        },
      ],
    };

    try {
      final response = await http
          .post(
            Uri.parse(_endpoint),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $apiKey',
            },
            body: jsonEncode(payload),
          )
          .timeout(_timeout);

      if (response.statusCode == 401 || response.statusCode == 403) {
        return const NidScanResult(valid: false, reason: 'auth_failed');
      }
      if (response.statusCode == 413) {
        return const NidScanResult(valid: false, reason: 'image_too_large');
      }
      if (response.statusCode == 429) {
        return const NidScanResult(valid: false, reason: 'rate_limited');
      }
      if (response.statusCode != 200) {
        debugPrint('Groq scan failed (${response.statusCode}): ${response.body}');
        return const NidScanResult(valid: false, reason: 'ocr_failed');
      }

      final decoded = jsonDecode(response.body);
      final content = _messageContent(decoded);
      final result = _parseJsonObject(content);
      if (result == null) {
        debugPrint('Groq scan returned non-JSON: $content');
        return const NidScanResult(valid: false, reason: 'ocr_failed');
      }
      if (result['valid'] != true) {
        return NidScanResult(
          valid: false,
          reason: result['reason']?.toString() ?? 'unreadable',
        );
      }

      final nid = (result['nid_number'] ?? '')
          .toString()
          .replaceAll(RegExp(r'\D'), '');
      final dob = DateTime.tryParse((result['dob'] ?? '').toString());
      final scan = NidScanResult(
        valid: isValidNidFormat(nid) && dob != null,
        reason: 'ok',
        nameEn: (result['name_en'] ?? '').toString().trim(),
        nameBn: (result['name_bn'] ?? '').toString().trim(),
        dateOfBirth: dob,
        nidNumber: nid,
      );
      if (!scan.valid) {
        return const NidScanResult(valid: false, reason: 'unreadable');
      }
      if (scan.name.isEmpty) {
        return const NidScanResult(valid: false, reason: 'unreadable');
      }
      return scan;
    } on TimeoutException {
      return const NidScanResult(valid: false, reason: 'timeout');
    } catch (error) {
      debugPrint('Groq scan error: $error');
      return const NidScanResult(valid: false, reason: 'network');
    }
  }

  /// Looks the scanned details up in Supabase `nid_records`.
  ///
  /// The row is fetched by NID number (unique), then the date of birth and the
  /// full name are compared. The name must match exactly, word for word; only
  /// case, punctuation and spacing differences are ignored.
  static Future<NidLookupResult> verifyNid({
    required String nidNumber,
    required String fullName,
    required DateTime dateOfBirth,
  }) async {
    if (!supabaseReady) {
      return const NidLookupResult(
        verified: false,
        reason: 'supabase_unavailable',
      );
    }
    final nid = nidNumber.replaceAll(RegExp(r'\D'), '');
    if (!isValidNidFormat(nid)) {
      return const NidLookupResult(verified: false, reason: 'bad_nid_format');
    }

    try {
      final row = await sb
          .from(SupabaseTables.nidRecords)
          .select()
          .eq('nid_number', nid)
          .maybeSingle();
      if (row == null) {
        return const NidLookupResult(verified: false, reason: 'not_found');
      }

      final storedName = (row['full_name'] ?? '').toString();
      final storedDob = (row['date_of_birth'] ?? '').toString().split('T').first;

      if (storedDob.isNotEmpty && storedDob != _isoDate(dateOfBirth)) {
        return const NidLookupResult(verified: false, reason: 'dob_mismatch');
      }
      if (!namesMatch(storedName, fullName)) {
        return const NidLookupResult(verified: false, reason: 'name_mismatch');
      }
      return const NidLookupResult(verified: true, reason: 'ok');
    } on PostgrestException {
      return const NidLookupResult(verified: false, reason: 'lookup_failed');
    } catch (_) {
      return const NidLookupResult(verified: false, reason: 'lookup_failed');
    }
  }

  /// Qwen and gpt-oss accept `reasoning_effort`; other models reject it.
  static bool _isReasoningModel(String model) {
    final id = model.toLowerCase();
    return id.startsWith('qwen/') || id.startsWith('openai/gpt-oss');
  }

  /// Pulls `choices[0].message.content` out of a chat-completions reply.
  static String _messageContent(Object? decoded) {
    if (decoded is! Map) return '';
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) return '';
    final message = choices.first is Map ? (choices.first as Map)['message'] : null;
    if (message is! Map) return '';
    return (message['content'] ?? '').toString();
  }

  /// Reads the model's JSON even if it wrapped it in ``` fences or chatter.
  static Map<String, dynamic>? _parseJsonObject(String content) {
    var text = content.trim();
    if (text.isEmpty) return null;
    if (text.startsWith('```')) {
      text = text
          .replaceFirst(RegExp(r'^```[a-zA-Z]*\s*'), '')
          .replaceFirst(RegExp(r'\s*```$'), '')
          .trim();
    }
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      final value = jsonDecode(text.substring(start, end + 1));
      return value is Map<String, dynamic> ? value : null;
    } catch (_) {
      return null;
    }
  }

  static String _isoDate(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  /// Lowercase and collapse spacing/punctuation only.
  ///
  /// No word is ever dropped: "Md.", "Mst.", "Sheikh" and every other part of
  /// the name are kept, so the comparison below needs the full name to match.
  static String _normalizeName(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r"[.,'’`_\-/]"), ' ')
      .replaceAll(RegExp(r'[^\p{L}\s]', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// The names must match exactly, word for word.
  ///
  /// Only case, punctuation and extra spacing are ignored; every word counts,
  /// so a missing or different part of the name fails verification.
  static bool namesMatch(String stored, String scanned) {
    final left = _normalizeName(stored);
    final right = _normalizeName(scanned);
    return left.isNotEmpty && left == right;
  }
}
