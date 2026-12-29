import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_agent/core/app_state.dart';
import 'package:lumina_agent/core/models.dart';
import 'package:lumina_agent/features/chat/chat_extras.dart';
import 'package:lumina_agent/features/chat/chat_page.dart';
import 'package:lumina_agent/features/contacts/group_pages.dart';
import 'package:lumina_agent/features/moments/moments_page.dart';
import 'package:lumina_agent/features/wallet/wallet_page.dart';
import 'package:lumina_agent/ui/components.dart';
import 'package:lumina_agent/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support.dart';

class CommunityApi extends FixtureApi {
  static const groupId = 'g_321';
  static const messageId = '1789123456789012345';
  static const originalText = '下周的活动需要 <确认> 一次';
  static const group = {'id': groupId, 'name': '活动交流群', 'type': 1};
  static const answer = {'id': '22', 'username': '答疑同学', 'content': '先完成报名'};
  bool owner = false;
  String momentOwner = '100';
  bool accepted = false;
  bool applied = false;
  bool approved = false;
  Json? published;
  final mutations = <(String, Json)>[];

  @override
  Future<dynamic> get(String path, {Json? query}) async {
    return switch (path) {
      '/conversation/linkableGroups' => [
        group,
        {'id': 'g_01', 'name': '文件资料组'},
      ],
      '/conversation/groupDetail/$groupId' => {
        'groupName': group['name'],
        'ownerId': owner ? '100' : '200',
      },
      '/conversation/groupMemberList/$groupId' => [
        {'userId': '100', 'username': '我', 'role': owner ? 2 : 0},
        if (approved) {'userId': '200', 'username': '申请人', 'role': 0},
      ],
      '/conversation/moment/11/join' => {
        'status': applied ? 'pending' : 'available',
      },
      '/conversation/$groupId/momentJoinRequests' => [
        if (!approved)
          {
            'userId': '200',
            'username': '申请人',
            'requestedAt': '2026-12-28T12:00:00',
          },
      ],
      '/moments/detail/11' => {
        'id': '11',
        'userId': momentOwner,
        'username': '发帖人',
        'content': '<p>社团活动答疑</p>',
        'linkedGroup': group,
        'acceptedComment': accepted ? answer : null,
      },
      '/moments/comments/query' => [answer],
      '/wallet/records' => {
        'records': [
          {'type': 3, 'businessId': '11', 'amount': '2.00'},
          {'type': 1, 'businessId': '12', 'amount': '10.00'},
        ],
      },
      '/message/$messageId/replies' => [
        {'id': '31', 'senderId': '100', 'msgType': 1, 'content': '已经确认'},
      ],
      '/message/$messageId/fileVersions' => [
        {'versionNumber': 2, 'fileName': '新版.docx'},
        {'versionNumber': 1, 'fileName': '初版.docx'},
      ],
      _ => super.get(path, query: query),
    };
  }

  @override
  Future<dynamic> post(String path, {dynamic data, Json? query}) async {
    mutations.add((path, query ?? {}));
    if (path == '/moments/publish') published = asJson(data);
    if (path == '/conversation/moment/11/join') applied = true;
    if (path == '/conversation/$groupId/momentJoinRequests/200') {
      approved = flag(query?['approved']);
      return {
        'avatarTicket': 'avatar-ticket',
        'avatarUrls': [null, null],
      };
    }
    if (path == '/conversation/inviteAvatar') {
      final form = data as FormData;
      expect(Map.fromEntries(form.fields)['avatarTicket'], 'avatar-ticket');
      expect(form.files.single.value.length, greaterThan(0));
      return 'https://example.test/group.png';
    }
    return null;
  }

  @override
  Future<dynamic> put(String path, {dynamic data, Json? query}) async {
    mutations.add((path, query ?? {}));
    if (path == '/moments/11/acceptedComment') {
      accepted = query?['commentId'] == '22';
    }
    return null;
  }
}

void main() {
  late AppState app;
  late CommunityApi api;
  late FakeSocket socket;
  late Conversation group;

  Future<void> host(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          theme: appTheme(),
          home: Scaffold(body: page),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = CommunityApi();
    socket = FakeSocket();
    group = Conversation(Map.of(CommunityApi.group));
    app = AppState(
      MemoryStorage(await SharedPreferences.getInstance()),
      client: api,
      connection: socket,
    )..user = ImUser({'id': '100', 'username': '我'});
    app.conversations = [group];
  });

  tearDown(() => app.dispose());

  testWidgets('群成员从长按菜单打开回复，并可将聊天正文作为动态草稿', (tester) async {
    app.messages[group.id] = [
      ChatMessage({
        'id': CommunityApi.messageId,
        'conversationId': group.id,
        'senderId': '100',
        'msgType': 1,
        'sendStatus': 1,
        'content': CommunityApi.originalText,
      }),
    ];
    await host(tester, ChatPage(conversation: group));
    await tester.longPress(find.text(CommunityApi.originalText));
    await tester.pumpAndSettle();
    await tap(tester, find.text('查看回复'));
    expect(find.text('原消息'), findsOneWidget);
    expect(find.text('已经确认'), findsOneWidget);
    Navigator.of(tester.element(find.text('原消息'))).pop();
    await tester.pumpAndSettle();
    await tester.longPress(find.text(CommunityApi.originalText));
    await tester.pumpAndSettle();
    await tap(tester, find.text('转为动态草稿'));
    expect(find.text(CommunityApi.originalText), findsOneWidget);
    await tap(tester, find.text('关联交流群'));
    await tester.enterText(find.byType(TextField).last, '活动');
    await tester.pumpAndSettle();
    expect(find.text('文件资料组'), findsNothing);
    await tap(tester, find.text('活动交流群').last);
    await tap(tester, find.text('发布'));

    expect(api.published?['linkedGroupId'], CommunityApi.groupId);
    expect(api.published?['content'], contains('&lt;确认&gt;'));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('帖子作者可以采纳，读者可从打赏账单回帖并申请入群', (tester) async {
    await host(tester, const MomentDetailPage(id: '11'));
    await tap(tester, find.text('采纳'));
    expect(find.text('已采纳回答'), findsOneWidget);
    await tap(tester, find.text('取消采纳'));
    expect(api.accepted, isFalse);
    api.momentOwner = '300';

    await host(tester, const WalletRecordsPage());
    await tap(tester, find.text('查看原帖 ›'));
    expect(find.text('活动交流群'), findsOneWidget);
    expect(find.text('采纳'), findsNothing);
    await tap(tester, find.text('申请入群'));
    expect(find.text('等待群主审批'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('群主审批入群，生成并上传群头像，再刷新成员', (tester) async {
    api.owner = true;
    await host(tester, GroupDetailPage(conversation: group));
    await tap(tester, find.text('帖子入群申请'));
    expect(find.text('申请人'), findsOneWidget);
    expect(find.byType(UserAvatar), findsOneWidget);
    await tester.tap(find.text('同意'));
    await tester.runAsync(() async {
      for (var i = 0; i < 30 && group.avatar.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(api.approved, isTrue);
    expect(group.avatar, 'https://example.test/group.png');
    expect(app.members[group.id]?.length, 2);
    expect(find.text('暂无待处理申请'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    // 群成员刷新会触发 AppState 的延迟缓存。
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('群成员能浏览历史文件，仅发布者可上传新版', (tester) async {
    await host(
      tester,
      ChatFileVersionsPage(
        conversation: group,
        message: ChatMessage({
          'id': CommunityApi.messageId,
          'senderId': '200',
          'fileName': '群文件.docx',
        }),
        onSave: (_, _) async {},
      ),
    );
    expect(find.text('新版.docx'), findsOneWidget);
    expect(find.text('初版.docx'), findsOneWidget);
    expect(find.text('上传新版'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
