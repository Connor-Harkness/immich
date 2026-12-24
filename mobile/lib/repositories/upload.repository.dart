import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:background_downloader/background_downloader.dart';
import 'package:cancellation_token_http/http.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' show ClientException, Request;
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:logging/logging.dart';
import 'package:immich_mobile/utils/debug_print.dart';

class UploadTaskWithFile {
  final File file;
  final UploadTask task;

  const UploadTaskWithFile({required this.file, required this.task});
}

final uploadRepositoryProvider = Provider((ref) => UploadRepository());
final assetUploadRepositoryProvider = Provider((ref) => AssetUploadRepository());

class UploadRepository extends AssetUploadRepository {
  void Function(TaskStatusUpdate)? onUploadStatus;
  void Function(TaskProgressUpdate)? onTaskProgress;

  UploadRepository() {
    FileDownloader().registerCallbacks(
      group: kBackupGroup,
      taskStatusCallback: (update) => onUploadStatus?.call(update),
      taskProgressCallback: (update) => onTaskProgress?.call(update),
    );
    FileDownloader().registerCallbacks(
      group: kBackupLivePhotoGroup,
      taskStatusCallback: (update) => onUploadStatus?.call(update),
      taskProgressCallback: (update) => onTaskProgress?.call(update),
    );
    FileDownloader().registerCallbacks(
      group: kManualUploadGroup,
      taskStatusCallback: (update) => onUploadStatus?.call(update),
      taskProgressCallback: (update) => onTaskProgress?.call(update),
    );
  }

  Future<void> enqueueBackground(UploadTask task) {
    return FileDownloader().enqueue(task);
  }

  Future<List<bool>> enqueueBackgroundAll(List<UploadTask> tasks) {
    return FileDownloader().enqueueAll(tasks);
  }

  Future<void> deleteDatabaseRecords(String group) {
    return FileDownloader().database.deleteAllRecords(group: group);
  }

  Future<bool> cancelAll(String group) {
    return FileDownloader().cancelAll(group: group);
  }

  Future<int> reset(String group) {
    return FileDownloader().reset(group: group);
  }

  /// Get a list of tasks that are ENQUEUED or RUNNING
  Future<List<Task>> getActiveTasks(String group) {
    return FileDownloader().allTasks(group: group);
  }

  Future<void> start() {
    return FileDownloader().start();
  }

  Future<void> getUploadInfo() async {
    final [enqueuedTasks, runningTasks, canceledTasks, waitingTasks, pausedTasks] = await Future.wait([
      FileDownloader().database.allRecordsWithStatus(TaskStatus.enqueued, group: kBackupGroup),
      FileDownloader().database.allRecordsWithStatus(TaskStatus.running, group: kBackupGroup),
      FileDownloader().database.allRecordsWithStatus(TaskStatus.canceled, group: kBackupGroup),
      FileDownloader().database.allRecordsWithStatus(TaskStatus.waitingToRetry, group: kBackupGroup),
      FileDownloader().database.allRecordsWithStatus(TaskStatus.paused, group: kBackupGroup),
    ]);

    dPrint(
      () =>
          """
      Upload Info:
      Enqueued: ${enqueuedTasks.length}
      Running: ${runningTasks.length}
      Canceled: ${canceledTasks.length}
      Waiting: ${waitingTasks.length}
      Paused: ${pausedTasks.length}
    """,
    );
  }
}

class AssetUploadRepository {
  final Logger logger = Logger('UploadRepository');

  Future<UploadResult> uploadFile({
    required File file,
    required String originalFileName,
    required Map<String, String> headers,
    required Map<String, String> fields,
    required Client httpClient,
    required CancellationToken cancelToken,
    required void Function(int bytes, int totalBytes) onProgress,
    required String logContext,
  }) async {
    final String savedEndpoint = Store.get(StoreKey.serverEndpoint);

    try {
      if (CurrentPlatform.isAndroid) {
        final result = await _uploadInChunks(
          file: file,
          originalFileName: originalFileName,
          headers: headers,
          fields: fields,
          httpClient: httpClient,
          cancelToken: cancelToken,
          onProgress: onProgress,
          endpoint: savedEndpoint,
        );
        if (result != null) {
          return result;
        }
      }

      final fileStream = file.openRead();
      final assetRawUploadData = MultipartFile("assetData", fileStream, file.lengthSync(), filename: originalFileName);

      final baseRequest = _CustomMultipartRequest('POST', Uri.parse('$savedEndpoint/assets'), onProgress: onProgress);

      baseRequest.headers.addAll(headers);
      baseRequest.fields.addAll(fields);
      baseRequest.files.add(assetRawUploadData);

      final response = await httpClient.send(baseRequest, cancellationToken: cancelToken);
      final responseBodyString = await response.stream.bytesToString();

      return _parseUploadResponse(response.statusCode, responseBodyString);
    } on CancelledException {
      logger.warning("Upload $logContext was cancelled");
      return UploadResult.cancelled();
    } catch (error, stackTrace) {
      logger.warning("Error uploading $logContext: ${error.toString()}: $stackTrace");
      return UploadResult.error(errorMessage: error.toString());
    }
  }

  UploadResult _parseUploadResponse(int statusCode, String responseBodyString) {
    if (![200, 201].contains(statusCode)) {
      String? errorMessage;

      if (statusCode == 413) {
        errorMessage = 'Error(413) File is too large to upload';
        return UploadResult.error(statusCode: statusCode, errorMessage: errorMessage);
      }

      try {
        final error = jsonDecode(responseBodyString);
        errorMessage = error['message'] ?? error['error'];
      } catch (_) {
        errorMessage = responseBodyString.isNotEmpty ? responseBodyString : 'Upload failed with status $statusCode';
      }

      return UploadResult.error(
        statusCode: statusCode,
        errorMessage: errorMessage ?? 'Upload failed with status $statusCode',
      );
    }

    try {
      final responseBody = jsonDecode(responseBodyString);
      return UploadResult.success(remoteAssetId: responseBody['id'] as String, statusCode: statusCode);
    } catch (e) {
      return UploadResult.error(errorMessage: 'Failed to parse server response');
    }
  }

  UploadResult _unexpectedResponse(int statusCode, String body) {
    if (statusCode == 200 || statusCode == 201) {
      return UploadResult.error(statusCode: statusCode, errorMessage: 'Unexpected server response');
    }
    return _parseUploadResponse(statusCode, body);
  }

  Future<({int status, String body})> _sendRequest(
    Client client,
    CancellationToken token,
    String method,
    Uri uri,
    Map<String, String> headers, {
    String? contentType,
    List<int>? bytes,
  }) async {
    final request = Request(method, uri)..headers.addAll(headers);
    if (contentType != null) {
      request.headers['content-type'] = contentType;
    }
    if (bytes != null) {
      request.bodyBytes = bytes;
    }
    final response = await client.send(request, cancellationToken: token);
    return (status: response.statusCode, body: await response.stream.bytesToString());
  }

  Future<UploadResult?> _uploadInChunks({
    required File file,
    required String originalFileName,
    required Map<String, String> headers,
    required Map<String, String> fields,
    required Client httpClient,
    required CancellationToken cancelToken,
    required void Function(int bytes, int totalBytes) onProgress,
    required String endpoint,
  }) async {
    final base = '$endpoint/assets/chunked-upload';
    final info = await _sendRequest(httpClient, cancelToken, 'GET', Uri.parse('$base/config'), headers);
    if (info.status == 404 || info.status == 405) {
      return null;
    }
    if (info.status != 200) {
      return _unexpectedResponse(info.status, info.body);
    }
    final config = jsonDecode(info.body);
    final chunkSize = config['chunkSize'] as int;
    if (chunkSize == 0) {
      return null;
    }
    if (chunkSize < 262144 || chunkSize > 67108864) {
      throw const FormatException('Invalid server chunk size');
    }
    final size = await file.length();
    if (size <= chunkSize) {
      return null;
    }

    final start = await _sendRequest(
      httpClient,
      cancelToken,
      'POST',
      Uri.parse(base),
      headers,
      contentType: 'application/json',
      bytes: utf8.encode(jsonEncode({'size': size})),
    );
    if (start.status != 201) {
      return _unexpectedResponse(start.status, start.body);
    }
    final session = jsonDecode(start.body);
    final id = session['id'] as String;
    var completed = false;
    try {
      if (session['chunkSize'] != chunkSize) {
        throw const FormatException('Server chunk size changed');
      }
      for (var offset = 0; offset < size; offset += chunkSize) {
        if (cancelToken.isCancelled) {
          return UploadResult.cancelled();
        }
        final end = (offset + chunkSize < size) ? offset + chunkSize : size;
        final buffer = BytesBuilder(copy: false);
        await for (final part in file.openRead(offset, end)) {
          buffer.add(part);
        }
        final bytes = buffer.takeBytes();
        if (bytes.length != end - offset) {
          throw FileSystemException('File changed during upload');
        }
        ({int status, String body})? chunk;
        for (var attempt = 0; attempt < 3; attempt++) {
          try {
            chunk = await _sendRequest(
              httpClient,
              cancelToken,
              'PUT',
              Uri.parse('$base/$id/$offset'),
              headers,
              contentType: 'application/octet-stream',
              bytes: bytes,
            );
            if ((chunk.status < 500 && chunk.status != 409) || attempt == 2) {
              break;
            }
          } on CancelledException {
            rethrow;
          } on SocketException {
            if (attempt == 2) rethrow;
          } on ClientException {
            if (attempt == 2) rethrow;
          }
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        if (chunk == null || chunk.status != 200) {
          return _unexpectedResponse(chunk?.status ?? 500, chunk?.body ?? 'Chunk upload failed');
        }
        if (jsonDecode(chunk.body)['offset'] != end) {
          throw const FormatException('Invalid chunk upload response');
        }
        onProgress(end, size);
      }

      final finish = await _sendRequest(
        httpClient,
        cancelToken,
        'POST',
        Uri.parse('$base/$id/complete'),
        headers,
        contentType: 'application/json',
        bytes: utf8.encode(jsonEncode({...fields, 'filename': originalFileName})),
      );
      final result = _parseUploadResponse(finish.status, finish.body);
      completed = result.isSuccess;
      return result;
    } finally {
      if (!completed) {
        final cleanupToken = CancellationToken();
        try {
          final response = await _sendRequest(
            httpClient,
            cleanupToken,
            'DELETE',
            Uri.parse('$base/$id'),
            headers,
          ).timeout(
            const Duration(seconds: 10),
            onTimeout: () {
              cleanupToken.cancel();
              throw TimeoutException('Timed out removing chunked upload');
            },
          );
          if (response.status != 204) {
            logger.warning('Failed to remove chunked upload $id: ${response.status}');
          }
        } catch (error) {
          logger.warning('Failed to remove chunked upload $id: $error');
        }
      }
    }
  }
}

class UploadResult {
  final bool isSuccess;
  final bool isCancelled;
  final String? remoteAssetId;
  final String? errorMessage;
  final int? statusCode;

  const UploadResult({
    required this.isSuccess,
    required this.isCancelled,
    this.remoteAssetId,
    this.errorMessage,
    this.statusCode,
  });

  factory UploadResult.success({required String remoteAssetId, int? statusCode}) {
    return UploadResult(isSuccess: true, isCancelled: false, remoteAssetId: remoteAssetId, statusCode: statusCode);
  }

  factory UploadResult.error({String? errorMessage, int? statusCode}) {
    return UploadResult(isSuccess: false, isCancelled: false, errorMessage: errorMessage, statusCode: statusCode);
  }

  factory UploadResult.cancelled() {
    return const UploadResult(isSuccess: false, isCancelled: true);
  }
}

class _CustomMultipartRequest extends MultipartRequest {
  _CustomMultipartRequest(super.method, super.url, {required this.onProgress});

  final void Function(int bytes, int totalBytes) onProgress;

  @override
  ByteStream finalize() {
    final byteStream = super.finalize();
    final total = contentLength;
    var bytes = 0;

    final t = StreamTransformer.fromHandlers(
      handleData: (List<int> data, EventSink<List<int>> sink) {
        bytes += data.length;
        onProgress.call(bytes, total);
        sink.add(data);
      },
    );
    final stream = byteStream.transform(t);
    return ByteStream(stream);
  }
}
