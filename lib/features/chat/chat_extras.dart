import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/file_service.dart';
import '../../core/models.dart';
import '../../ui/components.dart';
import '../../ui/theme.dart';

Future<void> showMessageReplies(
  BuildContext context,
  Conversation conversation,
  ChatMessage original,
) async {
  final app = AppScope.of(context);
  const pageSize = 50;
  final path = '/message/${original.id}/replies';
  List<Json> replies = [];
  bool loadingOlder = false;
  bool more = false;
  final members = app.members[conversation.id] ?? [];
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .68,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SectionLabel('消息回复'),
                  GlassCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '原消息',
                          style: TextStyle(
                            color: AppColors.muted,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          original.displayText,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Loadable(
                load: () async {
                  replies = asList(await app.api.get(path));
                  more = replies.length == pageSize;
                  return replies;
                },
                builder: (context, data, reload) => StatefulBuilder(
                  builder: (context, setSheetState) => ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      if (replies.isEmpty)
                        const EmptyState(title: '还没有人回复这条消息'),
                      for (final row in replies)
                        Builder(
                          builder: (context) {
                            final reply = ChatMessage(row);
                            final member = members
                                .where(
                                  (m) => str(m['userId']) == reply.senderId,
                                )
                                .firstOrNull;
                            final mine = reply.senderId == app.user?.id;
                            final name = mine
                                ? (app.user?.name ?? '')
                                : str(member?['username'] ?? conversation.name);
                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: UserAvatar(
                                name: name,
                                url: mine
                                    ? (app.user?.avatar ?? '')
                                    : str(
                                        member?['avatar'] ??
                                            conversation.avatar,
                                      ),
                                size: 36,
                              ),
                              title: Text(name),
                              trailing: Text(
                                clockText(reply.time),
                                style: const TextStyle(
                                  color: AppColors.muted,
                                  fontSize: 11,
                                ),
                              ),
                              subtitle: Text(reply.displayText),
                            );
                          },
                        ),
                      if (more)
                        TextButton(
                          onPressed: loadingOlder
                              ? null
                              : () async {
                                  setSheetState(() => loadingOlder = true);
                                  await runAction(context, () async {
                                    // 用最后一条回复的 ID 作为游标，避免并发新消息导致翻页重复。
                                    final older = asList(
                                      await app.api.get(
                                        path,
                                        query: {'before': replies.last['id']},
                                      ),
                                    );
                                    if (!context.mounted) return;
                                    setSheetState(() {
                                      replies.addAll(older);
                                      more = older.length == pageSize;
                                    });
                                  });
                                  if (context.mounted) {
                                    setSheetState(() => loadingOlder = false);
                                  }
                                },
                          child: Text(loadingOlder ? '加载中…' : '更早回复'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class ChatFileVersionsPage extends StatefulWidget {
  const ChatFileVersionsPage({
    super.key,
    required this.conversation,
    required this.message,
    required this.onSave,
  });

  final Conversation conversation;
  final ChatMessage message;
  final Future<void> Function(String url, String fileName) onSave;

  @override
  State<ChatFileVersionsPage> createState() => _ChatFileVersionsPageState();
}

class _ChatFileVersionsPageState extends State<ChatFileVersionsPage> {
  CancelToken? upload;
  double? progress;
  bool picking = false;

  @override
  void dispose() {
    upload?.cancel();
    super.dispose();
  }

  Future<void> addVersion(Future<void> Function() reload) async {
    setState(() => picking = true);
    await runAction(context, () async {
      final result = await FilePicker.platform.pickFiles(withData: true);
      if (result == null || !mounted) return;
      final token = upload = CancelToken();
      setState(() => progress = 0);
      await FileService(AppScope.of(context)).send(
        widget.conversation,
        result.files.single,
        cancelToken: token,
        versionOf: widget.message,
        onProgress: (value) {
          if (mounted) setState(() => progress = value);
        },
      );
      if (mounted) await reload();
    });
    if (mounted) {
      setState(() {
        picking = false;
        upload = null;
        progress = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return PageScaffold(
      title: '群文件版本',
      child: Loadable(
        load: () => app.api.get('/message/${widget.message.id}/fileVersions'),
        builder: (context, data, reload) {
          final versions = asList(data);
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                widget.message.fileName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              if (progress != null) LinearProgressIndicator(value: progress),
              if (widget.message.senderId == app.user?.id)
                FilledButton.tonalIcon(
                  onPressed: picking ? null : () => addVersion(reload),
                  icon: const Icon(Icons.upload_file_outlined),
                  label: Text(progress == null ? '上传新版' : '正在上传…'),
                ),
              const SizedBox(height: 12),
              if (versions.isEmpty) const EmptyState(title: '暂无文件版本'),
              for (final version in versions)
                GlassCard(
                  padding: EdgeInsets.zero,
                  child: ListTile(
                    leading: const Icon(
                      Icons.insert_drive_file_outlined,
                      color: AppColors.primary,
                    ),
                    title: Text(str(version['fileName'])),
                    subtitle: Text(
                      '第 ${version['versionNumber']} 版 · ${clockText(version['createdAt'])}',
                    ),
                    trailing: IconButton(
                      tooltip: '保存此版本',
                      icon: const Icon(Icons.download_outlined),
                      onPressed: () => widget.onSave(
                        str(version['remoteUrl']),
                        str(version['fileName']),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
