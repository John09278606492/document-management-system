import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';

class LocalDatabase {
  static Database? _db;
  static final LocalDatabase instance = LocalDatabase._();
  LocalDatabase._();

  Future<Database> get db async {
    _db ??= await _initDb();
    return _db!;
  }

  Future<Database> _initDb() async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'bisu_dms.db');
    return openDatabase(
      path,
      version: 2,
      onCreate: (db, version) async {
        // Pending uploads table
        await db.execute('''
          CREATE TABLE pending_uploads (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            file_name TEXT NOT NULL,
            file_path TEXT NOT NULL,
            file_type TEXT NOT NULL,
            file_size INTEGER NOT NULL,
            category_id TEXT,
            retention_years INTEGER DEFAULT 5,
            uploaded_by TEXT NOT NULL,
            upload_date TEXT NOT NULL,
            created_at TEXT NOT NULL,
            synced INTEGER DEFAULT 0
          )
        ''');

        // Cached documents table
        await db.execute('''
          CREATE TABLE cached_documents (
            id TEXT PRIMARY KEY,
            name TEXT,
            file_name TEXT,
            file_url TEXT,
            file_type TEXT,
            file_size INTEGER,
            category_id TEXT,
            category_name TEXT,
            uploaded_by TEXT,
            uploader_name TEXT,
            status TEXT,
            upload_date TEXT,
            retention_date TEXT,
            created_at TEXT
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        // v1 -> v2: pending_uploads gained retention_years, so offline
        // uploads can remember the office's retention period at the
        // time they were queued (used once a sync path writes them to
        // Supabase's documents table). Existing rows default to 5 —
        // same as before this column existed.
        if (oldVersion < 2) {
          await db.execute(
            'ALTER TABLE pending_uploads ADD COLUMN retention_years INTEGER DEFAULT 5',
          );
        }
      },
    );
  }

  // Save pending upload
  Future<int> savePendingUpload(Map<String, dynamic> data) async {
    final database = await db;
    return database.insert('pending_uploads', data);
  }

  // Get all pending uploads
  Future<List<Map<String, dynamic>>> getPendingUploads() async {
    final database = await db;
    return database.query('pending_uploads',
        where: 'synced = ?', whereArgs: [0]);
  }

  // Mark as synced
  Future<void> markAsSynced(int id) async {
    final database = await db;
    await database.update(
      'pending_uploads',
      {'synced': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // Save cached documents
  Future<void> cacheDocuments(List<Map<String, dynamic>> docs) async {
    final database = await db;
    final batch = database.batch();
    for (final doc in docs) {
      batch.insert(
        'cached_documents',
        doc,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit();
  }

  // Get cached documents
  Future<List<Map<String, dynamic>>> getCachedDocuments() async {
    final database = await db;
    return database.query('cached_documents',
        orderBy: 'created_at DESC');
  }

  // Count pending
  Future<int> pendingCount() async {
    final database = await db;
    final result = await database.rawQuery(
        'SELECT COUNT(*) as count FROM pending_uploads WHERE synced = 0');
    return result.first['count'] as int;
  }

  // Clear synced
  Future<void> clearSynced() async {
    final database = await db;
    await database.delete('pending_uploads',
        where: 'synced = ?', whereArgs: [1]);
  }
}
