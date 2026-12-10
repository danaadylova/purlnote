import 'package:flutter/services.dart';

/// Whether this device can use iCloud right now.
enum CloudStatus {
  available,

  /// Not signed in to iCloud (or iCloud Drive is off).
  noAccount,

  /// Turned off by Screen Time or a device manager.
  restricted,

  /// iCloud couldn't be asked, such as offline. Try again later.
  unknown,
}

/// One synced document: its name and its content as JSON text.
class CloudRecord {
  const CloudRecord({required this.name, required this.payload, this.filePath});

  /// Such as "project_r123" or "file_<sha256>".
  final String name;
  final String payload;

  /// A PDF to keep with the record, for imported patterns.
  final String? filePath;
}

/// What changed in iCloud since the last fetch.
class CloudChanges {
  const CloudChanges({required this.records, required this.deleted, required this.token});

  final List<CloudRecord> records;
  final List<String> deleted;

  /// Pass to the next fetch to get only what changed after this one.
  final String? token;
}

/// The change token was too old; fetch everything again without one.
class CloudTokenExpired implements Exception {
  const CloudTokenExpired();
}

/// iCloud couldn't be reached or refused the request.
class CloudUnavailable implements Exception {
  const CloudUnavailable(this.message);

  final String message;

  @override
  String toString() => 'CloudUnavailable: $message';
}

/// The knitter's private iCloud storage for Purlnote. Only they can read it.
abstract class CloudStore {
  Future<CloudStatus> status();

  /// Everything that changed since [token], or everything when it's null.
  /// Throws [CloudTokenExpired] or [CloudUnavailable].
  Future<CloudChanges> fetchChanges(String? token);

  /// Saves records, replacing their content. Throws [CloudUnavailable].
  Future<void> save(List<CloudRecord> records);

  /// Throws [CloudUnavailable].
  Future<void> delete(List<String> names);

  /// Downloads the PDF kept with a record, to a temporary file. Returns its
  /// path, or null if the record has no PDF.
  Future<String?> downloadFile(String name);
}

/// [CloudStore] through Apple's CloudKit, in ios/Runner/AppDelegate.swift
/// (CloudSync), on the channel "purlnote/cloud".
class ChannelCloudStore implements CloudStore {
  static const _channel = MethodChannel('purlnote/cloud');

  @override
  Future<CloudStatus> status() async {
    try {
      final status = await _channel.invokeMethod<String>('status');
      return switch (status) {
        'available' => CloudStatus.available,
        'noAccount' => CloudStatus.noAccount,
        'restricted' => CloudStatus.restricted,
        _ => CloudStatus.unknown,
      };
    } on PlatformException {
      return CloudStatus.unknown;
    } on MissingPluginException {
      return CloudStatus.unknown;
    }
  }

  @override
  Future<CloudChanges> fetchChanges(String? token) async {
    final reply = await _call<Map<Object?, Object?>>('fetchChanges', {'token': token});
    return CloudChanges(
      records: [
        for (final record in (reply['records'] as List<Object?>? ?? const []).whereType<Map<Object?, Object?>>())
          CloudRecord(name: record['name'] as String, payload: record['payload'] as String? ?? ''),
      ],
      deleted: (reply['deleted'] as List<Object?>? ?? const []).whereType<String>().toList(),
      token: reply['token'] as String?,
    );
  }

  @override
  Future<void> save(List<CloudRecord> records) async {
    await _call<Object?>('save', {
      'records': [
        for (final record in records)
          {'name': record.name, 'payload': record.payload, if (record.filePath != null) 'filePath': record.filePath},
      ],
    });
  }

  @override
  Future<void> delete(List<String> names) async {
    await _call<Object?>('delete', {'names': names});
  }

  @override
  Future<String?> downloadFile(String name) => _call<String?>('downloadFile', {'name': name});

  Future<T> _call<T>(String method, Map<String, Object?> arguments) async {
    try {
      return (await _channel.invokeMethod<T>(method, arguments)) as T;
    } on PlatformException catch (error) {
      if (error.code == 'token_expired') throw const CloudTokenExpired();
      throw CloudUnavailable(error.message ?? error.code);
    } on MissingPluginException {
      throw const CloudUnavailable('iCloud isn\'t available in this build.');
    }
  }
}
