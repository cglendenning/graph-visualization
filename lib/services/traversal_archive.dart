import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/rosette_state.dart';

/// One durable point in the user's exploration tree.
class TrailEntry {
  TrailEntry({
    required this.id,
    required this.parentId,
    required this.rosette,
    required this.createdAt,
    List<String>? children,
  }) : children = children ?? <String>[];

  final String id;
  final String? parentId;
  final RosetteState rosette;
  final DateTime createdAt;
  final List<String> children;

  Map<String, dynamic> toJson() => {
    'id': id,
    'parentId': parentId,
    'rosette': rosette.toJson(),
    'createdAt': createdAt.toIso8601String(),
    'children': children,
  };

  factory TrailEntry.fromJson(Map<String, dynamic> json) => TrailEntry(
    id: json['id'] as String,
    parentId: json['parentId'] as String?,
    rosette: RosetteState.fromJson(
      (json['rosette'] as Map<dynamic, dynamic>).cast<String, dynamic>(),
    ),
    createdAt:
        DateTime.tryParse(json['createdAt'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    children: [
      for (final child in (json['children'] as List<dynamic>? ?? const []))
        if (child is String) child,
    ],
  );
}

/// The whole local exploration forest. Multiple roots are created by
/// choosing NEW TOPIC; they are never pruned automatically.
class TraversalArchive {
  TraversalArchive({
    Map<String, TrailEntry>? entries,
    List<String>? roots,
    this.currentId,
  }) : entries = entries ?? <String, TrailEntry>{},
       roots = roots ?? <String>[];

  final Map<String, TrailEntry> entries;
  final List<String> roots;
  String? currentId;

  Map<String, dynamic> toJson() => {
    'version': 1,
    'currentId': currentId,
    'roots': roots,
    'entries': [for (final entry in entries.values) entry.toJson()],
  };

  factory TraversalArchive.fromJson(Map<String, dynamic> json) {
    final entries = <String, TrailEntry>{};
    for (final raw in json['entries'] as List<dynamic>? ?? const []) {
      if (raw is! Map<dynamic, dynamic>) continue;
      final entry = TrailEntry.fromJson(raw.cast<String, dynamic>());
      entries[entry.id] = entry;
    }
    final roots = [
      for (final root in json['roots'] as List<dynamic>? ?? const [])
        if (root is String && entries.containsKey(root)) root,
    ];
    return TraversalArchive(
      entries: entries,
      roots: roots,
      currentId: entries.containsKey(json['currentId'])
          ? json['currentId'] as String
          : null,
    );
  }
}

abstract interface class TraversalArchiveStore {
  Future<TraversalArchive?> load();

  Future<void> save(TraversalArchive archive);
}

/// Stores only the exploration map in the app's private documents directory.
/// It is not uploaded, shared, or used for analytics.
class LocalTraversalArchiveStore implements TraversalArchiveStore {
  static const String fileName = 'perihelion-exploration-trail.json';

  Future<File> get _file async {
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}/$fileName');
  }

  @override
  Future<TraversalArchive?> load() async {
    try {
      final file = await _file;
      if (!await file.exists()) return null;
      final json = jsonDecode(await file.readAsString());
      if (json is! Map<String, dynamic>) return null;
      return TraversalArchive.fromJson(json);
    } on Object {
      // A corrupt or interrupted archive should not strand the reader on a
      // loading screen. The next successful traversal replaces it.
      return null;
    }
  }

  @override
  Future<void> save(TraversalArchive archive) async {
    final file = await _file;
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(archive.toJson()), flush: true);
    // A power loss during a direct write should not destroy the only copy of
    // a user's exploration map.
    await temporary.rename(file.path);
  }
}
