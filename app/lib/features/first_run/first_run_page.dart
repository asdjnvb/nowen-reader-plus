import 'package:flutter/material.dart';

import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// 服务器能用，但一个用户都没有：必须先去网页端建管理员。
/// 这个状态在 `/api/auth/me` 里通过 `needsSetup: true` 返回。
class FirstRunPage extends StatefulWidget {
  const FirstRunPage({super.key});

  @override
  State<FirstRunPage> createState() => _FirstRunPageState();
}

class _FirstRunPageState extends State<FirstRunPage> {
  bool _busy = false;

  Future<void> _recheck() async {
    setState(() => _busy = true);
    await SessionScope.of(context).refresh();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final session = SessionScope.of(context);

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 40, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const BrandHeader(subtitle: '服务器连上了，但上面还没有账号。'),
              const SizedBox(height: 28),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.line),
                  boxShadow: c.cardShadow,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '怎么创建第一个账号',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 12),
                    _Step(
                      index: 1,
                      text: '用手机或电脑浏览器打开 ${session.serverUrl ?? ''}',
                    ),
                    _Step(index: 2, text: '按页面提示注册管理员账号'),
                    _Step(index: 3, text: '回到这里点下面的按钮重新检测'),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              PrimaryButton(
                label: '我已创建好，重新检测',
                onPressed: _recheck,
                busy: _busy,
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: session.changeServer,
                style: TextButton.styleFrom(foregroundColor: c.sub),
                child: const Text('换个服务器地址'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.index, required this.text});

  final int index;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 18,
            height: 18,
            margin: const EdgeInsets.only(top: 2),
            decoration: BoxDecoration(
              color: c.bg,
              shape: BoxShape.circle,
              border: Border.all(color: c.line),
            ),
            alignment: Alignment.center,
            child: Text(
              '$index',
              style: TextStyle(fontSize: 11, color: c.sub, height: 1),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 13, color: c.ink, height: 1.5),
            ),
          ),
        ],
      ),
    );
  }
}
