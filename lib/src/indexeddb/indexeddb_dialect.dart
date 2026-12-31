// 2.0.0 — WebDialect.
//
// The "dialect" for the web engine is NOT
// SQL — IndexedDB has its own API. The
// dialect is a tiny s-expression-like
// language that the LINQ → engine
// translator emits (in a future sprint).
// For now, the dialect is parsed by hand
// in tests; the production usage will
// flow through `LINQ → IndexedDB` once
// the translator is built.
//
// The dialect uses a token-aware splitter
// that respects quoted strings (so map
// values like `name: "Ada Lovelace"` are
// parsed as a single token, not three).

library;

import '../web_engine.dart';

/// The kind of statement in a
/// [WebDialectStatement]. IndexedDB's
/// API surface is small — the dialect
/// covers it.
enum WebDialectKind {
  /// `PUT <store> <values> [key]` —
  /// insert or update a row.
  put,

  /// `GET <store> <key>` — read a single
  /// row by key.
  get,

  /// `GETALL <store>` — read all rows.
  getAll,

  /// `DELETE <store> <key>` — delete a
  /// single row by key.
  delete,

  /// `COUNT <store>` — count rows.
  count,

  /// `CREATE OBJECT STORE <schema>` —
  /// create an object store.
  createObjectStore,

  /// `DROP OBJECT STORE <name>` — drop an
  /// object store.
  dropObjectStore,
}

/// A parsed [WebDialect] statement.
class WebDialectStatement {
  /// Creates a [WebDialectStatement].
  const WebDialectStatement({
    required this.kind,
    this.storeName,
    this.store,
    this.values = const <String, Object?>{},
    this.key,
  });

  /// The kind of operation.
  final WebDialectKind kind;

  /// The target object store (for CRUD
  /// statements).
  final String? storeName;

  /// The full object store schema (for
  /// `CREATE OBJECT STORE`).
  final WebObjectStoreSchema? store;

  /// The values to put (for PUT).
  final Map<String, Object?> values;

  /// The key (for GET, DELETE, PUT with
  /// out-of-line key).
  final Object? key;
}

/// A tiny parser for the web dialect.
///
/// The grammar (one statement per line):
///
/// ```
/// PUT <store> {<key>: <value>, ...} [key]
/// GET <store> <key>
/// GETALL <store>
/// DELETE <store> <key>
/// COUNT <store>
/// CREATE OBJECT STORE <name> KEY=<path|-> [AUTOINCREMENT] [INDEX <name>:<path>]
/// DROP OBJECT STORE <name>
/// ```
class WebDialect {
  /// Creates a [WebDialect].
  const WebDialect();

  /// Parses a [sql] string. The [binds]
  /// parameter is a list of positional
  /// values to substitute (using `?` as
  /// the placeholder). IndexedDB's data
  /// model is JSON, so most values are
  /// stored as-is.
  WebDialectStatement parse(String sql, [List<Object?>? binds]) {
    final String substituted = _substitute(sql, binds);
    final String trimmed = substituted.trim();
    final List<String> parts = _tokenize(trimmed);
    if (parts.isEmpty) {
      throw const FormatException('empty statement');
    }
    final String head = parts[0].toUpperCase();
    switch (head) {
      case 'PUT':
        return _parsePut(parts);
      case 'GET':
        return _parseGet(parts);
      case 'GETALL':
        return _parseGetAll(parts);
      case 'DELETE':
        return _parseDelete(parts);
      case 'COUNT':
        return _parseCount(parts);
      case 'CREATE':
        if (parts.length >= 3 &&
            parts[1].toUpperCase() == 'OBJECT' &&
            parts[2].toUpperCase() == 'STORE') {
          return _parseCreateObjectStore(parts);
        }
        throw FormatException(
            'expected OBJECT STORE, got: ${parts.skip(1).join(' ')}');
      case 'DROP':
        if (parts.length >= 4 &&
            parts[1].toUpperCase() == 'OBJECT' &&
            parts[2].toUpperCase() == 'STORE') {
          return WebDialectStatement(
            kind: WebDialectKind.dropObjectStore,
            storeName: parts[3],
          );
        }
        throw FormatException(
            'expected OBJECT STORE, got: ${parts.skip(1).join(' ')}');
      default:
        throw FormatException('unknown statement: $head');
    }
  }

  /// Tokenize [sql], respecting double-quoted
  /// strings and braces.
  List<String> _tokenize(String sql) {
    final List<String> tokens = <String>[];
    final StringBuffer current = StringBuffer();
    bool inQuote = false;
    int braceDepth = 0;
    for (int i = 0; i < sql.length; i++) {
      final String c = sql[i];
      if (c == '"') {
        current.write(c);
        inQuote = !inQuote;
        continue;
      }
      if (c == '{') braceDepth++;
      if (c == '}') braceDepth--;
      if (inQuote || braceDepth > 0) {
        current.write(c);
        continue;
      }
      if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
        if (current.isNotEmpty) {
          tokens.add(current.toString());
          current.clear();
        }
        continue;
      }
      current.write(c);
    }
    if (current.isNotEmpty) {
      tokens.add(current.toString());
    }
    return tokens;
  }

  String _substitute(String sql, List<Object?>? binds) {
    if (binds == null || binds.isEmpty) return sql;
    String out = sql;
    int i = 0;
    out = out.replaceAllMapped(RegExp(r'\?'), (_) {
      final Object? v = i < binds.length ? binds[i] : null;
      i++;
      return _formatLiteral(v);
    });
    return out;
  }

  String _formatLiteral(Object? v) {
    if (v == null) return 'null';
    if (v is num || v is bool) return v.toString();
    if (v is String) return '"${v.replaceAll('"', '\\"')}"';
    return '"${v.toString()}"';
  }

  WebDialectStatement _parsePut(List<String> parts) {
    if (parts.length < 3) {
      throw const FormatException('PUT needs <store> <values>');
    }
    final String store = parts[1];
    final String valuesRaw = parts.sublist(2).join(' ');
    final Map<String, Object?> values = _parseInlineMap(valuesRaw);
    return WebDialectStatement(
      kind: WebDialectKind.put,
      storeName: store,
      values: values,
    );
  }

  WebDialectStatement _parseGet(List<String> parts) {
    if (parts.length < 3) {
      throw const FormatException('GET needs <store> <key>');
    }
    return WebDialectStatement(
      kind: WebDialectKind.get,
      storeName: parts[1],
      key: _parseLiteral(parts[2]),
    );
  }

  WebDialectStatement _parseGetAll(List<String> parts) {
    if (parts.length < 2) {
      throw const FormatException('GETALL needs <store>');
    }
    return WebDialectStatement(
      kind: WebDialectKind.getAll,
      storeName: parts[1],
    );
  }

  WebDialectStatement _parseDelete(List<String> parts) {
    if (parts.length < 3) {
      throw const FormatException('DELETE needs <store> <key>');
    }
    return WebDialectStatement(
      kind: WebDialectKind.delete,
      storeName: parts[1],
      key: _parseLiteral(parts[2]),
    );
  }

  WebDialectStatement _parseCount(List<String> parts) {
    if (parts.length < 2) {
      throw const FormatException('COUNT needs <store>');
    }
    return WebDialectStatement(
      kind: WebDialectKind.count,
      storeName: parts[1],
    );
  }

  WebDialectStatement _parseCreateObjectStore(List<String> parts) {
    if (parts.length < 4) {
      throw const FormatException(
          'CREATE OBJECT STORE needs <name> KEY=<path|-> [AUTOINCREMENT] [INDEX ...]');
    }
    final String name = parts[3];
    String? keyPath;
    bool autoIncrement = false;
    final List<WebIndexSchema> indexes = <WebIndexSchema>[];
    for (int i = 4; i < parts.length; i++) {
      final String p = parts[i].toUpperCase();
      if (p == 'AUTOINCREMENT') {
        autoIncrement = true;
      } else if (p.startsWith('KEY=')) {
        final String v = parts[i].substring(4);
        if (v != '-') keyPath = v;
      } else if (p == 'INDEX' && i + 1 < parts.length) {
        final String spec = parts[++i];
        final List<String> idxParts = spec.split(':');
        if (idxParts.length == 2) {
          indexes.add(WebIndexSchema(name: idxParts[0], keyPath: idxParts[1]));
        }
      }
    }
    return WebDialectStatement(
      kind: WebDialectKind.createObjectStore,
      store: WebObjectStoreSchema(
        name: name,
        keyPath: keyPath,
        autoIncrement: autoIncrement,
        indexes: indexes,
      ),
    );
  }

  Map<String, Object?> _parseInlineMap(String raw) {
    final String s = raw.trim();
    if (!s.startsWith('{') || !s.endsWith('}')) {
      throw FormatException('expected `{...}` map literal, got: $s');
    }
    final String body = s.substring(1, s.length - 1).trim();
    if (body.isEmpty) return <String, Object?>{};
    final List<String> entries = _splitTopLevel(body, ',');
    final Map<String, Object?> result = <String, Object?>{};
    for (final String entry in entries) {
      final List<String> kv = _splitTopLevel(entry, ':');
      if (kv.length != 2) {
        throw FormatException('bad map entry: $entry');
      }
      result[kv[0].trim()] = _parseLiteral(kv[1].trim());
    }
    return result;
  }

  /// Splits [s] on [sep] at the top level,
  /// respecting quoted strings and braces.
  List<String> _splitTopLevel(String s, String sep) {
    final List<String> out = <String>[];
    final StringBuffer cur = StringBuffer();
    bool inQuote = false;
    int depth = 0;
    for (int i = 0; i < s.length; i++) {
      final String c = s[i];
      if (c == '"') {
        cur.write(c);
        inQuote = !inQuote;
        continue;
      }
      if (c == '{' || c == '[') depth++;
      if (c == '}' || c == ']') depth--;
      if (!inQuote && depth == 0 && c == sep) {
        out.add(cur.toString());
        cur.clear();
        continue;
      }
      cur.write(c);
    }
    if (cur.isNotEmpty) out.add(cur.toString());
    return out;
  }

  Object? _parseLiteral(String s) {
    if (s == 'null') return null;
    if (s == 'true') return true;
    if (s == 'false') return false;
    if (s.startsWith('"') && s.endsWith('"')) {
      return s.substring(1, s.length - 1);
    }
    return int.tryParse(s) ?? s;
  }
}
