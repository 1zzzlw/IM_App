import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lumina_agent/core/app_state.dart';
import 'package:lumina_agent/core/file_service.dart';
import 'package:lumina_agent/core/models.dart';

import 'support.dart';

class UploadApi extends FixtureApi {
  final calls = <(String, dynamic)>[];
  final requests = <(String, Json?)>[];
  final updates = <Json?>[];
  bool hasFinishedCopy = false;
  @override
  Future<dynamic> get(String path, {Json? query}) async {
    requests.add((path, query));
    if (path.startsWith('/message/verifyUploadToken/')) {
      if (hasFinishedCopy && query?['sourceFileId'] != null) {
        return {'alreadyUploaded': true, 'minioFilePath': 'test/file'};
      }
      return {'verify': 'ticket', 'minioFilePath': 'test/file'};
    }
    if (path == '/message/checkUploaded') return [0];
    return super.get(path, query: query);
  }

  @override
  Future<dynamic> put(String path, {dynamic data, Json? query}) async {
    if (path == '/message/updateFileSendStatus') updates.add(query);
    return null;
  }

  @override
  Future<dynamic> post(String path, {dynamic data, Json? query}) async {
    calls.add((path, data));
    return path == '/message/send'
        ? {...asJson(data), 'remoteUrl': 'http://test.invalid/file'}
        : null;
  }

  @override
  Future<Response<dynamic>> response(
    String method,
    String path, {
    dynamic data,
    Json? query,
    ResponseType? type,
    CancelToken? cancelToken,
    bool authenticated = true,
  }) async {
    calls.add((path, data));
    return Response(
      requestOptions: RequestOptions(),
      statusCode: 200,
      data: {'code': 1},
    );
  }
}

void main() {
  test('file upload skips uploaded chunks, merges first and announces the same saved message ID', () async {
    SharedPreferences.setMockInitialValues({});
    final api = UploadApi();
    final socket = FakeSocket();
    final app = AppState(
      MemoryStorage(await SharedPreferences.getInstance()),
      client: api,
      connection: socket,
    );
    await app.acceptUser({'id': '100', 'username': '测试用户'});
    final bytes = Uint8List(FileService.chunkSize + 3);
    var completed = 0.0;
    await FileService(app).send(
      app.conversations.single,
      PlatformFile(name: 'sample.bin', size: bytes.length, bytes: bytes),
      onProgress: (v) => completed = v,
    );
    expect(api.calls.map((c) => c.$1), [
      '/message/uploadChunk',
      '/message/merge',
      '/message/send',
    ]);
    final chunk = api.calls[0].$2 as FormData;
    expect(Map.fromEntries(chunk.fields)['chunkIndex'], '1');
    expect(chunk.files.single.value.length, 3);
    final saved = asJson(api.calls[2].$2);
    final announced = socket.sent.where((frame) => frame.$1 == 1).single.$2;
    expect(announced['id'], saved['id']);
    expect(announced['remoteUrl'], 'http://test.invalid/file');
    expect(completed, 1);
    await app.logout();
    app.dispose();
  });

  test(
    'group file revision registers through merge and sends no chat message',
    () async {
      SharedPreferences.setMockInitialValues({});
      final api = UploadApi();
      final socket = FakeSocket();
      final app = AppState(
        MemoryStorage(await SharedPreferences.getInstance()),
        client: api,
        connection: socket,
      );
      await app.acceptUser({'id': '100', 'username': '测试用户'});
      final bytes = Uint8List.fromList([1, 2, 3]);
      await FileService(app).send(
        Conversation({'id': 'g_321', 'type': 1}),
        PlatformFile(name: '新版.png', size: bytes.length, bytes: bytes),
        versionOf: ChatMessage({
          'id': '1789123456789012345',
          'fileId': 'original',
        }),
        onProgress: (_) {},
      );

      final merged = asJson(api.calls.single.$2);
      expect(api.calls.single.$1, '/message/merge');
      expect(merged['fileType'], 5);
      expect(merged['versionOf'], '1789123456789012345');
      expect(merged['verify'], 'ticket');
      expect(socket.sent.where((message) => message.$1 == 3), isEmpty);
      app.dispose();
    },
  );

  test(
    'a repeated file reuses the stored object and updates its own message',
    () async {
      SharedPreferences.setMockInitialValues({});
      final api = UploadApi();
      final socket = FakeSocket();
      final app = AppState(
        MemoryStorage(await SharedPreferences.getInstance()),
        client: api,
        connection: socket,
      );
      addTearDown(app.dispose);
      await app.acceptUser({'id': '100', 'username': '测试用户'});
      final bytes = Uint8List.fromList([1, 2, 3]);
      final file = PlatformFile(
        name: 'same.bin',
        size: bytes.length,
        bytes: bytes,
      );
      final service = FileService(app);
      await service.send(app.conversations.single, file, onProgress: (_) {});
      api.hasFinishedCopy = true;
      await service.send(app.conversations.single, file, onProgress: (_) {});

      final tickets = api.requests
          .where((call) => call.$1.startsWith('/message/verifyUploadToken/'))
          .toList();
      expect(tickets.first.$1, isNot(tickets.last.$1));
      expect(tickets.first.$2, tickets.last.$2);
      expect(
        api.calls.where((call) => call.$1 == '/message/merge'),
        hasLength(1),
      );
      final sent = socket.sent
          .where((frame) => frame.$1 == 1)
          .map((frame) => frame.$2)
          .toList();
      expect(sent.first['id'], isNot(sent.last['id']));
      expect(sent.first['fileId'], sent.last['fileId']);
      expect(api.updates, [
        {'messageId': sent.first['id'], 'sendStatus': 1},
        {'messageId': sent.last['id'], 'sendStatus': 1},
      ]);
    },
  );
}
