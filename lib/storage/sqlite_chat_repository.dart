import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../core/contracts.dart';
import '../core/models.dart';
import '../core/tools.dart';
import '../l10n/l10n.dart';
import 'file_store.dart';
import 'storage_exceptions.dart';

const _schemaVersion = 10;
const _previewLength = 120;
const _sqliteMagic = 'SQLite format 3\u0000';

const _schema = '''
CREATE TABLE conversations(
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  system_prompt TEXT NOT NULL,
  provider_id TEXT,
  model_id TEXT,
  pinned INTEGER NOT NULL,
  temperature REAL,
  max_tokens INTEGER
);
CREATE TABLE messages(
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  conversation_id TEXT NOT NULL
    REFERENCES conversations(id) ON DELETE CASCADE,
  role TEXT NOT NULL,
  content TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  reasoning TEXT NOT NULL,
  status TEXT NOT NULL,
  error TEXT,
  model_id TEXT,
  privacy TEXT NOT NULL,
  edited INTEGER NOT NULL
);
CREATE INDEX messages_by_conversation ON messages(conversation_id, seq);
CREATE TABLE providers(
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  json TEXT NOT NULL
);
CREATE TABLE system_prompts(
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  content TEXT NOT NULL,
  is_default INTEGER NOT NULL
);
CREATE TABLE settings(key TEXT PRIMARY KEY, json TEXT NOT NULL);
''';

/// Version 2: photos in messages and the thinking switch.
const _schema2 = '''
CREATE TABLE images(
  message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  width INTEGER NOT NULL,
  height INTEGER NOT NULL,
  data BLOB NOT NULL,
  PRIMARY KEY(message_id, position)
);
ALTER TABLE conversations ADD COLUMN thinking TEXT NOT NULL DEFAULT 'auto';
''';

/// Version 3: tool calls. `tool` holds the calls of an assistant message or
/// the call a tool message answers.
const _schema3 = '''
ALTER TABLE messages ADD COLUMN tool TEXT;
ALTER TABLE conversations ADD COLUMN tools TEXT NOT NULL DEFAULT '';
''';

/// Version 4: files the model sent. Null sizes mean that it is no picture.
const _schema4 = '''
CREATE TABLE files(
  message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  name TEXT NOT NULL,
  size INTEGER NOT NULL,
  width INTEGER,
  height INTEGER,
  data BLOB NOT NULL,
  PRIMARY KEY(message_id, position)
);
''';

/// Version 5: reactions and events.
const _schema5 = '''
ALTER TABLE messages ADD COLUMN reaction TEXT;
ALTER TABLE messages ADD COLUMN event INTEGER NOT NULL DEFAULT 0;
''';

/// Version 6: compressed conversations.
const _schema6 = '''
ALTER TABLE messages ADD COLUMN summary_of TEXT;
ALTER TABLE conversations ADD COLUMN compact_at INTEGER;
''';

/// Version 7: captions of files.
const _schema7 = '''
ALTER TABLE files ADD COLUMN caption TEXT NOT NULL DEFAULT '';
''';

const _schema8 = '''
ALTER TABLE conversations ADD COLUMN image_limit INTEGER;
''';

const _schema9 = '''
UPDATE conversations
SET tools = CASE tools WHEN '' THEN 'agents' ELSE tools || ',agents' END
WHERE id LIKE 'bot-%';
''';

const _schema10 = '''
ALTER TABLE files ADD COLUMN store_id TEXT;
ALTER TABLE files ADD COLUMN store_key BLOB;
''';

/// [ChatRepository] on a SQLite3MultipleCiphers database encrypted as a whole.
class SqliteChatRepository implements ChatRepository {
  SqliteChatRepository._(this._database, this._files);

  Database? _database;
  final FileStore _files;

  static Directory filesFolder(File database) =>
      Directory('${database.path}-files');

  /// Opens [file] with the raw 32-byte [key]. With [create] a missing database
  /// is created; without it the file must already hold one.
  ///
  /// Throws [EncryptionUnavailableException], [VaultCorruptedException] (the
  /// key does not open the file) or [StorageException].
  static SqliteChatRepository open(File file, Uint8List key,
      {bool create = false}) {
    if (key.length != 32) throw ArgumentError('key must be 32 bytes');
    final existed = file.existsSync();
    Database? db;
    var opened = false;
    var unencrypted = false;
    try {
      db = sqlite3.open(file.path,
          mode: create ? OpenMode.readWriteCreate : OpenMode.readWrite);
      // Plain SQLite ignores `PRAGMA key` silently, so ask before writing.
      if (db.select('PRAGMA cipher').isEmpty) {
        unencrypted = true;
        throw EncryptionUnavailableException();
      }
      db.execute('PRAGMA key = "x\'${hexKey(key)}\'"');
      db.select('SELECT count(*) FROM sqlite_master');
      db.execute('PRAGMA foreign_keys = ON');
      db.execute('PRAGMA secure_delete = ON');
      db.execute('PRAGMA temp_store = MEMORY');
      db.execute('PRAGMA journal_mode = WAL');
      _migrate(db, create: create);
      if (_isPlaintext(file)) {
        unencrypted = true;
        throw EncryptionUnavailableException();
      }
      db.createFunction(
        functionName: 'u_lower',
        argumentCount: const AllowedArgumentCount(1),
        deterministic: true,
        function: (args) => (args[0] as String?)?.toLowerCase(),
      );
      opened = true;
      return SqliteChatRepository._(db, FileStore(filesFolder(file)))
        .._dropUnused(db);
    } on SqliteException catch (e) {
      // The exception text can quote the statement, i.e. the key: drop it.
      // 11 = SQLITE_CORRUPT, 26 = SQLITE_NOTADB.
      if (e.resultCode == 11 || e.resultCode == 26) {
        throw VaultCorruptedException(
            tr('The database is damaged, or the key does not fit it.'));
      }
      throw StorageException(
          tr('Could not open the database (code {0}).', [e.extendedResultCode]));
    } finally {
      if (!opened) {
        db?.close();
        if (unencrypted && !existed && file.existsSync()) file.deleteSync();
      }
    }
  }

  static bool _isPlaintext(File file) {
    final handle = file.openSync();
    try {
      return latin1.decode(handle.readSync(_sqliteMagic.length)) ==
          _sqliteMagic;
    } finally {
      handle.closeSync();
    }
  }

  static void _migrate(Database db, {required bool create}) {
    final version = db.userVersion;
    if (version == _schemaVersion) return;
    if (version > _schemaVersion) {
      throw StorageException(
          tr('The database was made by a newer version of the app.'));
    }
    if (version == 0 && !create) {
      throw VaultCorruptedException(tr('The database file is empty.'));
    }
    _transaction(db, () {
      if (version < 1) db.execute(_schema);
      if (version < 2) db.execute(_schema2);
      if (version < 3) db.execute(_schema3);
      if (version < 4) db.execute(_schema4);
      if (version < 5) db.execute(_schema5);
      if (version < 6) db.execute(_schema6);
      if (version < 7) db.execute(_schema7);
      if (version < 8) db.execute(_schema8);
      if (version < 9) {
        db.execute(_schema9);
        _keepPersona(db);
      }
      db.execute(_schema10);
      db.userVersion = _schemaVersion;
    });
  }

  static void _keepPersona(Database db) {
    final text = _setting(db, 'agent')?['persona'];
    if (text is! String || text.trim().isEmpty) return;
    db.execute(
        'INSERT INTO system_prompts(id, name, content, is_default) '
        "SELECT 'persona', ?1, ?2, 0 WHERE NOT EXISTS("
        'SELECT 1 FROM system_prompts WHERE content = ?2)',
        [tr('Persona'), text]);
  }

  static void _transaction(Database db, void Function() body) {
    db.execute('BEGIN IMMEDIATE');
    try {
      body();
      db.execute('COMMIT');
    } catch (_) {
      if (!db.autocommit) db.execute('ROLLBACK');
      rethrow;
    }
  }

  void close() {
    _database?.close();
    _database = null;
  }

  Future<T> _run<T>(T Function(Database db) body) async {
    final db = _database;
    if (db == null) {
      throw StorageException(tr('The storage is locked.'));
    }
    try {
      return body(db);
    } on SqliteException catch (e) {
      // toString() of the original would include message texts and API keys.
      throw storageError(e);
    }
  }

  // ---------------------------------------------------------- conversations

  @override
  Future<List<Conversation>> conversations() => _run(_conversations);

  @override
  Future<List<Conversation>> searchConversations(String query) => _run((db) {
        final needle = query.trim().toLowerCase();
        if (needle.isEmpty) return _conversations(db);
        // instr() rather than LIKE: no wildcards to escape.
        return _conversations(db, '''
WHERE instr(u_lower(c.title), ?1) > 0 OR EXISTS(
  SELECT 1 FROM messages m
  WHERE m.conversation_id = c.id AND m.role <> 'tool'
    AND m.summary_of IS NULL AND instr(u_lower(m.content), ?1) > 0)''',
            [needle]);
      });

  List<Conversation> _conversations(Database db,
      [String where = '', List<Object?> args = const []]) {
    final rows = db.select('''
SELECT c.*, (SELECT CASE
               WHEN m.content = '' AND EXISTS(
                 SELECT 1 FROM images i WHERE i.message_id = m.id) THEN '${tr('Photo')}'
               WHEN m.content = '' AND EXISTS(
                 SELECT 1 FROM files f WHERE f.message_id = m.id) THEN '${tr('File')}'
               ELSE substr(m.content, 1, 400) END
             FROM messages m
             WHERE m.conversation_id = c.id AND m.role <> 'tool' AND m.event = 0
               AND (m.content <> '' OR m.tool IS NULL)
             ORDER BY m.seq DESC LIMIT 1) AS preview
FROM conversations c $where
ORDER BY c.pinned DESC, c.updated_at DESC, c.rowid DESC''', args);
    return [
      for (final r in rows)
        Conversation(
          id: r['id'] as String,
          title: r['title'] as String,
          createdAt: _date(r['created_at']),
          updatedAt: _date(r['updated_at']),
          systemPrompt: r['system_prompt'] as String,
          model: r['provider_id'] == null
              ? null
              : ModelRef(r['provider_id'] as String, r['model_id'] as String),
          pinned: r['pinned'] == 1,
          temperature: (r['temperature'] as num?)?.toDouble(),
          maxTokens: r['max_tokens'] as int?,
          thinking: ThinkingMode.values.byName(r['thinking'] as String),
          compactAt: r['compact_at'] as int?,
          imageLimit: r['image_limit'] as int?,
          tools: {
            for (final t in (r['tools'] as String).split(','))
              if (t.isNotEmpty) ToolGroup.values.byName(t),
          },
          preview: _preview(r['preview'] as String? ?? ''),
        ),
    ];
  }

  static String _preview(String text) {
    final line = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return String.fromCharCodes(line.runes.take(_previewLength));
  }

  static DateTime _date(Object? micros) =>
      DateTime.fromMicrosecondsSinceEpoch(micros as int);

  // Upserts use ON CONFLICT, never REPLACE: REPLACE deletes the old row, which
  // would cascade to the messages and move rows to the end.
  @override
  Future<void> saveConversation(Conversation c) => _run((db) => db.execute('''
INSERT INTO conversations(id, title, created_at, updated_at, system_prompt,
  provider_id, model_id, pinned, temperature, max_tokens, thinking, tools,
  compact_at, image_limit)
VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
ON CONFLICT(id) DO UPDATE SET
  title=excluded.title, created_at=excluded.created_at,
  updated_at=excluded.updated_at, system_prompt=excluded.system_prompt,
  provider_id=excluded.provider_id, model_id=excluded.model_id,
  pinned=excluded.pinned, temperature=excluded.temperature,
  max_tokens=excluded.max_tokens, thinking=excluded.thinking,
  tools=excluded.tools, compact_at=excluded.compact_at,
  image_limit=excluded.image_limit''', [
        c.id,
        c.title,
        c.createdAt.microsecondsSinceEpoch,
        c.updatedAt.microsecondsSinceEpoch,
        c.systemPrompt,
        c.model?.providerId,
        c.model?.modelId,
        c.pinned ? 1 : 0,
        c.temperature,
        c.maxTokens,
        c.thinking.name,
        c.tools.map((t) => t.name).join(','),
        c.compactAt,
        c.imageLimit,
      ]));

  @override
  Future<void> deleteConversation(String id) => _run((db) {
        db.execute('DELETE FROM conversations WHERE id = ?', [id]);
        _dropUnused(db);
      });

  // --------------------------------------------------------------- messages

  @override
  Future<List<ChatMessage>> messages(String conversationId,
          {int? limit, String? before}) =>
      _run((db) {
        // Along the index: a page costs the same in a chat of any length.
        final rows = db.select('''
SELECT * FROM messages WHERE conversation_id = ?1
  AND (?2 IS NULL OR seq < (SELECT seq FROM messages WHERE id = ?2))
ORDER BY seq DESC LIMIT ?3''', [conversationId, before, limit ?? -1]);
        if (rows.isEmpty) return const [];
        final range = [conversationId, rows.last['seq'], rows.first['seq']];
        final images = <String, List<ChatImage>>{};
        for (final r in db.select('''
SELECT i.* FROM images i JOIN messages m ON m.id = i.message_id
WHERE m.conversation_id = ? AND m.seq BETWEEN ? AND ?
ORDER BY m.seq, i.position''', range)) {
          (images[r['message_id'] as String] ??= []).add(ChatImage(
            bytes: r['data'] as Uint8List,
            width: r['width'] as int,
            height: r['height'] as int,
          ));
        }
        // Without the content: a chat can hold far more than fits in memory.
        final files = <String, List<ChatFile>>{};
        for (final r in db.select('''
SELECT f.message_id, f.name, f.size, f.width, f.height, f.caption
FROM files f JOIN messages m ON m.id = f.message_id
WHERE m.conversation_id = ? AND m.seq BETWEEN ? AND ?
ORDER BY m.seq, f.position''', range)) {
          (files[r['message_id'] as String] ??= []).add(ChatFile(
            name: r['name'] as String,
            size: r['size'] as int,
            width: r['width'] as int?,
            height: r['height'] as int?,
            caption: r['caption'] as String,
          ));
        }
        return [
        for (final r in rows.reversed)
          ChatMessage(
            id: r['id'] as String,
            conversationId: r['conversation_id'] as String,
            role: MessageRole.values.byName(r['role'] as String),
            content: r['content'] as String,
            createdAt: _date(r['created_at']),
            reasoning: r['reasoning'] as String,
            status: MessageStatus.values.byName(r['status'] as String),
            error: r['error'] as String?,
            modelId: r['model_id'] as String?,
            privacy: PrivacyMode.values.byName(r['privacy'] as String),
            edited: r['edited'] == 1,
            isEvent: r['event'] == 1,
            summaryOf: r['summary_of'] as String?,
            reaction: r['reaction'] as String?,
            images: images[r['id']] ?? const [],
            files: files[r['id']] ?? const [],
            toolCalls: [
              if (r['role'] == 'assistant' && r['tool'] != null)
                for (final call in jsonDecode(r['tool'] as String) as List)
                  ToolCall.fromJson((call as Map).cast<String, Object?>()),
            ],
            toolResult: r['role'] == 'tool'
                ? ToolResultInfo.fromJson(_decode(r['tool']))
                : null,
          ),
        ];
      });

  @override
  Future<void> saveMessage(ChatMessage m,
          {List<StoredFile> fileData = const []}) =>
      _run((db) {
        if (m.images.isEmpty && fileData.isEmpty) return _saveMessage(db, m);
        _transaction(db, () {
          _saveMessage(db, m);
          for (final (i, image) in m.images.indexed) {
            // Images never change once their message exists.
            db.execute(
                'INSERT INTO images(message_id, position, width, height, data) '
                'VALUES(?,?,?,?,?) ON CONFLICT DO NOTHING',
                [m.id, i, image.width, image.height, image.bytes]);
          }
          for (final (i, stored) in fileData.indexed) {
            final file = m.files[i];
            db.execute(
                'INSERT INTO files(message_id, position, name, size, width, '
                'height, caption, data, store_id, store_key) '
                "VALUES(?,?,?,?,?,?,?,x'',?,?)",
                [
                  m.id,
                  i,
                  file.name,
                  file.size,
                  file.width,
                  file.height,
                  file.caption,
                  stored.id,
                  stored.key,
                ]);
          }
        });
        for (final stored in fileData) {
          _files.linked(stored.id);
        }
      });

  @override
  Future<StoredFile> storeFile(Stream<Uint8List> data) async {
    if (_database == null) {
      throw StorageException(tr('The storage is locked.'));
    }
    return _files.write(data);
  }

  @override
  Future<void> discardFile(StoredFile file) async {
    if (_database == null) return _files.discard(file.id);
    await _run((db) {
      final used = db.select(
          'SELECT 1 FROM files WHERE store_id = ? LIMIT 1', [file.id]);
      if (used.isEmpty) _files.discard(file.id);
    });
  }

  void _dropUnused(Database db) => _files.keepOnly({
        for (final r in db.select(
            'SELECT store_id FROM files WHERE store_id IS NOT NULL'))
          r['store_id'] as String,
      });

  @override
  Future<Stream<Uint8List>?> openFile(String messageId, int position) =>
      _run((db) {
        final row = db.select(
            'SELECT data, store_id, store_key FROM files '
            'WHERE message_id = ? AND position = ?',
            [messageId, position]).firstOrNull;
        if (row == null) return null;
        final id = row['store_id'] as String?;
        return id == null
            ? Stream.value(row['data'] as Uint8List)
            : _files.read(id, row['store_key'] as Uint8List);
      });

  @override
  Future<Uint8List?> fileData(String messageId, int position) async {
    final data = await openFile(messageId, position);
    if (data == null) return null;
    final bytes = BytesBuilder(copy: false);
    await data.forEach(bytes.add);
    return bytes.takeBytes();
  }

  static void _saveMessage(Database db, ChatMessage m) => db.execute('''
INSERT INTO messages(id, conversation_id, role, content, created_at, reasoning,
  status, error, model_id, privacy, edited, reaction, event,
  summary_of, tool)
VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
ON CONFLICT(id) DO UPDATE SET
  conversation_id=excluded.conversation_id, role=excluded.role,
  content=excluded.content, created_at=excluded.created_at,
  reasoning=excluded.reasoning, status=excluded.status, error=excluded.error,
  model_id=excluded.model_id, privacy=excluded.privacy,
  edited=excluded.edited, reaction=excluded.reaction,
  tool=excluded.tool''', [
        m.id,
        m.conversationId,
        m.role.name,
        m.content,
        m.createdAt.microsecondsSinceEpoch,
        m.reasoning,
        m.status.name,
        m.error,
        m.modelId,
        m.privacy.name,
        m.edited ? 1 : 0,
        m.reaction,
        m.isEvent ? 1 : 0,
        m.summaryOf,
        if (m.toolResult case final result?)
          jsonEncode(result.toJson())
        else if (m.toolCalls.isNotEmpty)
          jsonEncode([for (final c in m.toolCalls) c.toJson()])
        else
          null,
      ]);

  @override
  Future<void> deleteMessage(String id) => _run((db) {
        db.execute('DELETE FROM messages WHERE id = ?', [id]);
        _dropUnused(db);
      });

  @override
  Future<void> deleteMessagesFrom(String conversationId, String messageId,
          {required bool inclusive}) =>
      // An unknown id makes the subquery NULL, so nothing is deleted.
      _run((db) {
        db.execute('''
DELETE FROM messages WHERE conversation_id = ?1 AND seq ${inclusive ? '>=' : '>'}
  (SELECT seq FROM messages WHERE id = ?2 AND conversation_id = ?1)''',
            [conversationId, messageId]);
        _dropUnused(db);
      });

  // -------------------------------------------------------------- providers

  @override
  Future<List<ProviderConfig>> providers() => _run((db) => [
        for (final r in db.select('SELECT json FROM providers ORDER BY seq'))
          ProviderConfig.fromJson(_decode(r['json'])),
      ]);

  static Map<String, Object?> _decode(Object? json) =>
      (jsonDecode(json as String) as Map).cast<String, Object?>();

  @override
  Future<void> saveProvider(ProviderConfig p) => _run((db) => db.execute(
      'INSERT INTO providers(id, json) VALUES(?,?) '
      'ON CONFLICT(id) DO UPDATE SET json=excluded.json',
      [p.id, jsonEncode(p.toJson())]));

  @override
  Future<void> deleteProvider(String id) =>
      _run((db) => db.execute('DELETE FROM providers WHERE id = ?', [id]));

  // --------------------------------------------------------- system prompts

  @override
  Future<List<SystemPrompt>> systemPrompts() => _run((db) => [
        for (final r in db.select('SELECT * FROM system_prompts ORDER BY seq'))
          SystemPrompt(
            id: r['id'] as String,
            name: r['name'] as String,
            content: r['content'] as String,
            isDefault: r['is_default'] == 1,
          ),
      ]);

  @override
  Future<void> saveSystemPrompt(SystemPrompt p) =>
      _run((db) => _transaction(db, () {
            if (p.isDefault) {
              db.execute('UPDATE system_prompts SET is_default = 0');
            }
            db.execute(
                'INSERT INTO system_prompts(id, name, content, is_default) '
                'VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET '
                'name=excluded.name, content=excluded.content, '
                'is_default=excluded.is_default',
                [p.id, p.name, p.content, p.isDefault ? 1 : 0]);
          }));

  @override
  Future<void> deleteSystemPrompt(String id) =>
      _run((db) => db.execute('DELETE FROM system_prompts WHERE id = ?', [id]));

  // --------------------------------------------------------------- settings

  static Map<String, Object?>? _setting(Database db, String key) {
    final rows = db.select('SELECT json FROM settings WHERE key = ?', [key]);
    return rows.isEmpty ? null : _decode(rows.first['json']);
  }

  Future<void> _saveSetting(String key, Map<String, Object?> json) =>
      _run((db) => db.execute(
          'INSERT INTO settings(key, json) VALUES(?, ?) '
          'ON CONFLICT(key) DO UPDATE SET json=excluded.json',
          [key, jsonEncode(json)]));

  @override
  Future<AppSettings> settings() => _run((db) =>
      switch (_setting(db, 'app')) {
        final json? => AppSettings.fromJson(json),
        null => const AppSettings(),
      });

  @override
  Future<void> saveSettings(AppSettings s) => _saveSetting('app', s.toJson());

  @override
  Future<AgentSettings> agentSettings() => _run((db) =>
      switch (_setting(db, 'agent')) {
        final json? => AgentSettings.fromJson(json),
        null => const AgentSettings(),
      });

  @override
  Future<void> saveAgentSettings(AgentSettings s) =>
      _saveSetting('agent', s.toJson());
}
