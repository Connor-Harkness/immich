import 'dart:convert';
import 'dart:io';

import 'package:cancellation_token_http/http.dart' as cancellable;
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:immich_mobile/services/app_settings.service.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:mocktail/mocktail.dart';

import '../domain/service.mock.dart';
import '../fixtures/asset.stub.dart';
import '../infrastructure/repository.mock.dart';
import '../mocks/asset_entity.mock.dart';
import '../repository.mocks.dart';

class MockHttpClient extends Mock implements cancellable.Client {}

class MockConnectivityApi extends Mock implements ConnectivityApi {}

class FakeRequest extends Fake implements cancellable.BaseRequest {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Drift db;
  late Directory directory;
  late File file;
  late MockHttpClient client;
  late cancellable.CancellationToken token;

  setUpAll(() async {
    registerFallbackValue(FakeRequest());
    registerFallbackValue(cancellable.CancellationToken());
    registerFallbackValue(MockHttpClient());
    registerFallbackValue((int _, int __) {});
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: DriftStoreRepository(db));
    await Store.put(StoreKey.serverEndpoint, 'http://example.test/api');
    await Store.put(StoreKey.deviceId, 'test-device');
  });

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    directory = await Directory.systemTemp.createTemp('immich-upload-test-');
    file = File('${directory.path}/photo.jpg');
    await file.writeAsBytes(List.generate(262145, (index) => index % 251));
    client = MockHttpClient();
    token = cancellable.CancellationToken();
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await directory.delete(recursive: true);
  });

  tearDownAll(() => db.close());

  cancellable.StreamedResponse response(int status, Object body) =>
      cancellable.StreamedResponse(Stream.value(utf8.encode(jsonEncode(body))), status);

  test('uploads chunks in order and completes the asset', () async {
    final requests = <cancellable.BaseRequest>[];
    when(() => client.send(any(), cancellationToken: token)).thenAnswer((invocation) async {
      final request = invocation.positionalArguments.single as cancellable.BaseRequest;
      requests.add(request);
      if (request.method == 'GET') return response(200, {'chunkSize': 262144});
      if (request.url.path.endsWith('/complete')) return response(201, {'id': 'asset-id'});
      if (request.method == 'POST') return response(201, {'id': 'upload-id', 'chunkSize': 262144});
      if (request.url.path.endsWith('/0')) return response(200, {'offset': 262144});
      return response(200, {'offset': 262145});
    });

    final progress = <int>[];
    final result = await AssetUploadRepository().uploadFile(
      file: file,
      originalFileName: 'photo.jpg',
      headers: {'x-immich-user-token': 'test'},
      fields: {'deviceId': 'device', 'deviceAssetId': 'asset'},
      httpClient: client,
      cancelToken: token,
      onProgress: (bytes, _) => progress.add(bytes),
      logContext: 'test',
    );

    expect(result.remoteAssetId, 'asset-id');
    expect(result.statusCode, 201);
    expect(requests.map((request) => request.method), ['GET', 'POST', 'PUT', 'PUT', 'POST']);
    expect((requests[2] as cancellable.Request).bodyBytes, hasLength(262144));
    expect((requests[3] as cancellable.Request).bodyBytes, hasLength(1));
    expect(jsonDecode((requests.last as cancellable.Request).body)['filename'], 'photo.jpg');
    expect(progress, [262144, 262145]);
  });

  test('falls back to the existing multipart endpoint for older servers', () async {
    final requests = <cancellable.BaseRequest>[];
    when(() => client.send(any(), cancellationToken: token)).thenAnswer((invocation) async {
      final request = invocation.positionalArguments.single as cancellable.BaseRequest;
      requests.add(request);
      if (request.method == 'GET') return response(404, {'message': 'Not found'});
      return response(200, {'id': 'duplicate'});
    });

    final result = await AssetUploadRepository().uploadFile(
      file: file,
      originalFileName: 'photo.jpg',
      headers: {},
      fields: {'deviceId': 'device'},
      httpClient: client,
      cancelToken: token,
      onProgress: (_, __) {},
      logContext: 'test',
    );

    expect(result.remoteAssetId, 'duplicate');
    expect(result.statusCode, 200);
    expect(requests.last, isA<cancellable.MultipartRequest>());
    expect(requests.last.url.path, '/api/assets');
  });

  test('rejects invalid advertised chunk sizes before falling back to multipart', () async {
    when(() => client.send(any(), cancellationToken: token)).thenAnswer((_) async => response(200, {
      'chunkSize': 67108865,
    }));

    final result = await AssetUploadRepository().uploadFile(
      file: file,
      originalFileName: 'photo.jpg',
      headers: {},
      fields: {},
      httpClient: client,
      cancelToken: token,
      onProgress: (_, __) {},
      logContext: 'test',
    );

    expect(result.isSuccess, isFalse);
    expect(result.errorMessage, contains('Invalid server chunk size'));
    verify(() => client.send(any(), cancellationToken: token)).called(1);
  });

  test('retries a chunk after a cancellable HTTP client exception', () async {
    var attempts = 0;
    when(() => client.send(any(), cancellationToken: token)).thenAnswer((invocation) async {
      final request = invocation.positionalArguments.single as cancellable.BaseRequest;
      if (request.method == 'GET') return response(200, {'chunkSize': 262144});
      if (request.url.path.endsWith('/complete')) return response(201, {'id': 'asset-id'});
      if (request.method == 'POST') return response(201, {'id': 'upload-id', 'chunkSize': 262144});
      if (request.url.path.endsWith('/0')) {
        if (++attempts == 1) throw cancellable.ClientException('Connection failed');
        return response(200, {'offset': 262144});
      }
      return response(200, {'offset': 262145});
    });

    final result = await AssetUploadRepository().uploadFile(
      file: file,
      originalFileName: 'photo.jpg',
      headers: {},
      fields: {},
      httpClient: client,
      cancelToken: token,
      onProgress: (_, __) {},
      logContext: 'test',
    );

    expect(result.remoteAssetId, 'asset-id');
    expect(attempts, 2);
  });

  test('removes the session when a chunk fails', () async {
    final requests = <cancellable.BaseRequest>[];
    when(() => client.send(any(), cancellationToken: any(named: 'cancellationToken'))).thenAnswer((invocation) async {
      final request = invocation.positionalArguments.single as cancellable.BaseRequest;
      requests.add(request);
      if (request.method == 'GET') return response(200, {'chunkSize': 262144});
      if (request.method == 'POST') return response(201, {'id': 'upload-id', 'chunkSize': 262144});
      if (request.method == 'PUT') return response(400, {'message': 'Invalid chunk'});
      return cancellable.StreamedResponse(const Stream.empty(), 204);
    });

    final result = await AssetUploadRepository().uploadFile(
      file: file,
      originalFileName: 'photo.jpg',
      headers: {},
      fields: {},
      httpClient: client,
      cancelToken: token,
      onProgress: (_, __) {},
      logContext: 'test',
    );

    expect(result.isSuccess, isFalse);
    expect(result.errorMessage, 'Invalid chunk');
    expect(requests.map((request) => request.method), ['GET', 'POST', 'PUT', 'DELETE']);
  });

  for (final sequential in [false, true]) {
    test('${sequential ? 'background' : 'foreground'} backup uses chunked uploads', () async {
      final asset = LocalAssetStub.image1;
      final uploadRepository = MockUploadRepository();
      final storage = MockStorageRepository();
      final backup = MockDriftBackupRepository();
      final connectivity = MockConnectivityApi();
      final settings = MockAppSettingsService();
      final assetMedia = MockAssetMediaRepository();
      final entity = MockAssetEntity();
      final requests = <cancellable.BaseRequest>[];

      when(() => backup.getCandidates('user')).thenAnswer((_) async => [asset]);
      when(() => connectivity.getCapabilities()).thenAnswer((_) async => [NetworkCapability.unmetered]);
      when(() => settings.getSetting(AppSettingsEnum.useCellularForUploadPhotos)).thenReturn(false);
      when(() => settings.getSetting(AppSettingsEnum.useCellularForUploadVideos)).thenReturn(false);
      when(() => storage.clearCache()).thenAnswer((_) async {});
      when(() => storage.getAssetEntityForAsset(asset)).thenAnswer((_) async => entity);
      when(() => entity.isLivePhoto).thenReturn(false);
      when(() => storage.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => storage.getFileForAsset(asset.id)).thenAnswer((_) async => file);
      when(() => assetMedia.getOriginalFilename(asset.id)).thenAnswer((_) async => asset.name);
      when(() => client.send(any(), cancellationToken: token)).thenAnswer((invocation) async {
        final request = invocation.positionalArguments.single as cancellable.BaseRequest;
        requests.add(request);
        if (request.method == 'GET') return response(200, {'chunkSize': 262144});
        if (request.url.path.endsWith('/complete')) return response(201, {'id': 'asset-id'});
        if (request.method == 'POST') return response(201, {'id': 'upload-id', 'chunkSize': 262144});
        if (request.url.path.endsWith('/0')) return response(200, {'offset': 262144});
        return response(200, {'offset': 262145});
      });
      when(
        () => uploadRepository.uploadFile(
          file: file,
          originalFileName: asset.name,
          headers: any(named: 'headers'),
          fields: any(named: 'fields'),
          httpClient: any(named: 'httpClient'),
          cancelToken: token,
          onProgress: any(named: 'onProgress'),
          logContext: 'asset[${asset.id}]',
        ),
      ).thenAnswer((invocation) {
        final named = invocation.namedArguments;
        return AssetUploadRepository().uploadFile(
          file: file,
          originalFileName: asset.name,
          headers: named[#headers] as Map<String, String>,
          fields: named[#fields] as Map<String, String>,
          httpClient: client,
          cancelToken: token,
          onProgress: named[#onProgress] as void Function(int, int),
          logContext: 'test',
        );
      });

      final service = ForegroundUploadService(uploadRepository, storage, backup, connectivity, settings, assetMedia);
      String? remoteId;
      await service.uploadCandidates(
        'user',
        token,
        useSequentialUpload: sequential,
        callbacks: UploadCallbacks(onSuccess: (_, id) => remoteId = id),
      );

      expect(remoteId, 'asset-id');
      expect(requests.map((request) => request.method), ['GET', 'POST', 'PUT', 'PUT', 'POST']);
    });
  }
}
