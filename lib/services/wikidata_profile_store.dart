import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/wikidata_profile.dart';

abstract interface class WikidataProfileStore {
  Future<Map<String, WikidataProfile>> load();

  Future<void> save(Map<String, WikidataProfile> profiles);
}

/// Persists the structured reader data independently from the traversal tree.
/// The tree keeps the exact graph screen; this cache keeps its readable facts
/// available when the user returns without a network connection.
class LocalWikidataProfileStore implements WikidataProfileStore {
  static const String fileName = 'perihelion-wikidata-profiles.json';

  Future<File> get _file async {
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}/$fileName');
  }

  @override
  Future<Map<String, WikidataProfile>> load() async {
    try {
      final file = await _file;
      if (!await file.exists()) return {};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return {};
      return {
        for (final entry in decoded.entries)
          if (entry.value is Map<dynamic, dynamic>)
            entry.key: WikidataProfile.fromJson(
              (entry.value as Map<dynamic, dynamic>).cast<String, dynamic>(),
            ),
      };
    } on Object {
      return {};
    }
  }

  @override
  Future<void> save(Map<String, WikidataProfile> profiles) async {
    final file = await _file;
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        for (final entry in profiles.entries) entry.key: entry.value.toJson(),
      }),
      flush: true,
    );
    await temporary.rename(file.path);
  }
}
