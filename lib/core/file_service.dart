import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import 'app_state.dart';
import 'models.dart';
import 'media_preview.dart';

/// 复用桌面端的 5 MiB 分片、MD5 校验、上传凭证与合并接口。
class FileService {
  FileService(this.app);
  final AppState app;
  static const chunkSize = 5 * 1024 * 1024;
  Future<void> send(
    Conversation conversation,
    PlatformFile file, {
    required void Function(double) onProgress,
    CancelToken? cancelToken,
    ChatMessage? quote,
    ChatMessage? versionOf,
  }) async {
    final generationUser = app.user?.id;
    if (generationUser == null) throw Exception('登录状态已失效');
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) throw Exception('文件为空或无法读取');
    if (bytes.length > 50 * 1024 * 1024) throw Exception('移动端暂支持 50 MB 以内的文件');
    final type = versionOf == null ? fileType(file.name) : 5;
    if (cancelToken?.isCancelled ?? false) throw Exception('上传已取消');
    final fileId = md5.convert(bytes).toString();
    if (versionOf != null && fileId == str(versionOf.data['fileId'])) {
      throw Exception('新版文件内容与原版相同');
    }
    final messageId = versionOf == null ? app.nextId() : null;
    // 消息复用完整文件时仍用独立的消息 ID；未命中秒传的分片也按消息隔离。
    final uploadId = messageId == null
        ? fileId
        : md5.convert(utf8.encode('message:$messageId:$fileId')).toString();
    final ticket = asJson(
      await app.api.get(
        '/message/verifyUploadToken/$uploadId',
        query: messageId == null
            ? null
            : {'sourceFileId': fileId, 'fileType': type},
      ),
    );
    if (ticket['alreadyUploaded'] != true) {
      final preview = type == 2 || type == 3
          ? await MediaPreview.create(bytes, type, kIsWeb ? null : file.path)
          : null;
      if (app.user?.id != generationUser) throw Exception('登录状态已变化，上传已停止');
      if (preview != null) {
        app.api.unwrap(
          await app.api.response(
            'POST',
            '/message/uploadPreview',
            cancelToken: cancelToken,
            data: FormData.fromMap({
              'preview': MultipartFile.fromBytes(
                preview,
                filename: type == 2 ? 'preview.png' : 'preview.jpg',
              ),
              'fileId': uploadId,
              'verify': ticket['verify'],
              'fileType': type,
            }),
          ),
        );
      }
      final uploaded = await app.api.get(
        '/message/checkUploaded',
        query: {'verify': ticket['verify'], 'fileId': uploadId},
      );
      final indices = uploaded is List ? uploaded.map(number).toSet() : <int>{};
      final count = (bytes.length / chunkSize).ceil();
      for (var i = 0; i < count; i++) {
        if (app.user?.id != generationUser) throw Exception('登录状态已变化，上传已停止');
        if (cancelToken?.isCancelled ?? false) throw Exception('上传已取消');
        if (!indices.contains(i)) {
          final chunk = Uint8List.sublistView(
            bytes,
            i * chunkSize,
            min((i + 1) * chunkSize, bytes.length),
          );
          app.api.unwrap(
            await app.api.response(
              'POST',
              '/message/uploadChunk',
              cancelToken: cancelToken,
              data: FormData.fromMap({
                'chunkBlob': MultipartFile.fromBytes(
                  chunk,
                  filename: '${file.name}.part$i',
                ),
                'chunkIndex': i,
                'chunkHash': md5.convert(chunk).toString(),
                'fileId': uploadId,
                'fileType': type,
                'verify': ticket['verify'],
              }),
            ),
          );
        }
        onProgress((i + 1) / (count + 1));
      }
      await app.api.post(
        '/message/merge',
        data: {
          'fileHash': uploadId,
          'fileName': file.name,
          'fileType': type,
          'minioFilePath': ticket['minioFilePath'],
          'chunkCount': count,
          if (versionOf != null) ...{
            'versionOf': versionOf.id,
            'verify': ticket['verify'],
          },
        },
      );
    }
    // 新版由合并接口登记在原消息上，不走普通消息的发送流程。
    if (versionOf != null) {
      onProgress(1);
      return;
    }
    if (app.user?.id != generationUser) throw Exception('登录状态已变化，上传已停止');
    final body =
        app.messageBody(
          conversation,
          switch (type) {
            2 => '[图片]',
            3 => '[视频]',
            4 => '[语音]',
            _ => '[文件] ${file.name}',
          },
          type,
          quote: quote,
          messageId: messageId,
        )..addAll({
          'fileId': fileId,
          'fileName': file.name,
          'fileSize': bytes.length,
          'remotePath': ticket['minioFilePath'],
        });
    final saved = asJson(await app.api.post('/message/send', data: body));
    await app.api.put(
      '/message/updateFileSendStatus',
      query: {'messageId': messageId, 'sendStatus': 1},
    );
    if (app.user?.id != generationUser) return;
    await app.send(
      conversation,
      str(body['content']),
      type: type,
      quote: quote,
      extra: {...body, ...saved, 'sendStatus': 0},
    );
    onProgress(1);
  }

  static int fileType(String name) {
    final ext = name.split('.').last.toLowerCase();
    if (['jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'bmp'].contains(ext)) {
      return 2;
    }
    if (['mp4', 'mov', 'm4v', 'webm', 'mkv'].contains(ext)) return 3;
    if (['mp3', 'wav', 'm4a', 'aac', 'ogg', 'opus'].contains(ext)) return 4;
    return 5;
  }
}
