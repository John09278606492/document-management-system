import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'local_database.dart';

class SyncService {
  static final SyncService instance = SyncService._();
  SyncService._();

  bool _isSyncing = false;

  // Check internet. dart:io's InternetAddress.lookup() doesn't exist on
  // Flutter Web, so it's only used on mobile/desktop; web uses
  // connectivity_plus instead (same package main.dart's startup gate
  // uses), which works on every platform including web.
  Future<bool> isOnline() async {
    try {
      if (kIsWeb) {
        final results = await Connectivity()
            .checkConnectivity()
            .timeout(const Duration(seconds: 3));
        return results.isNotEmpty &&
            !results.every((r) => r == ConnectivityResult.none);
      }
      final result = await InternetAddress.lookup('google.com')
          .timeout(const Duration(seconds: 3));
      return result.isNotEmpty && result[0].rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  // Sync all pending uploads to Supabase
  Future<SyncResult> syncPendingUploads() async {
    if (_isSyncing) return SyncResult(success: 0, failed: 0);
    _isSyncing = true;

    int success = 0;
    int failed = 0;

    try {
      final online = await isOnline();
      if (!online) {
        _isSyncing = false;
        return SyncResult(success: 0, failed: 0, offline: true);
      }

      final pending = await LocalDatabase.instance.getPendingUploads();
      final supabase = Supabase.instance.client;

      for (final item in pending) {
        try {
          final filePath = item['file_path'] as String;
          final file = File(filePath);

          if (!await file.exists()) {
            await LocalDatabase.instance.markAsSynced(item['id'] as int);
            continue;
          }

          final bytes = await file.readAsBytes();
          final fileName = item['file_name'] as String;
          final userId = item['uploaded_by'] as String;
          final contentType = _getContentType(item['file_type'] as String);

          final storagePath = '$userId/offline/$fileName';
          await supabase.storage.from('documents').uploadBinary(
            storagePath,
            bytes,
            fileOptions: FileOptions(contentType: contentType),
          );

          final publicUrl = supabase.storage
              .from('documents')
              .getPublicUrl(storagePath);

          await supabase.from('documents').insert({
            'name': fileName,
            'file_name': fileName,
            'file_url': publicUrl,
            'file_type': item['file_type'],
            'file_size': item['file_size'],
            'uploaded_by': userId,
            'status': 'pending',
            'category_id': item['category_id'],
            'upload_date': item['upload_date'],
            'created_at': item['created_at'],
          });

          await LocalDatabase.instance.markAsSynced(item['id'] as int);
          success++;
        } catch (e) {
          failed++;
          debugPrint('Sync error: $e');
        }
      }

      await LocalDatabase.instance.clearSynced();
    } finally {
      _isSyncing = false;
    }

    return SyncResult(success: success, failed: failed);
  }

  String _getContentType(String fileType) {
    switch (fileType.toLowerCase()) {
      case 'pdf': return 'application/pdf';
      case 'jpg': case 'jpeg': return 'image/jpeg';
      case 'png': return 'image/png';
      case 'txt': return 'text/plain';
      case 'docx': return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'doc': return 'application/msword';
      case 'xlsx': return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case 'xls': return 'application/vnd.ms-excel';
      case 'csv': return 'text/csv';
      default: return 'application/octet-stream';
    }
  }
}

class SyncResult {
  final int success;
  final int failed;
  final bool offline;
  SyncResult({
    required this.success,
    required this.failed,
    this.offline = false,
  });
}
