import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session.dart';
import '../../core/session_scope.dart';

/// `/resume`：直接续读最近一本。
///
/// 给外部唤起用的（桌面快捷方式、通知、`am start -e route "/resume"`），
/// 省掉「进书架 → 找书 → 点卡片」三步。没有阅读记录就回书架。
class ResumePage extends StatefulWidget {
  const ResumePage({super.key});

  @override
  State<ResumePage> createState() => _ResumePageState();
}

class _ResumePageState extends State<ResumePage> {
  ApiClient? _api;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_api != null) return;
    // 启动握手还没走完时 api 是取不到的（会抛），等 SessionScope 通知再来
    final session = SessionScope.of(context);
    if (session.status != SessionStatus.ready) return;
    _api = session.api;
    _open();
  }

  Future<void> _open() async {
    final api = _api;
    if (api == null) return;
    try {
      final list = await api.continueReading(limit: 1);
      if (!mounted) return;
      if (list.isEmpty) {
        context.go('/library');
        return;
      }
      _enter(list.first);
    } on ApiException catch (e) {
      debugPrint('[Resume] api error ${e.kind} ${e.message}');
      if (!mounted) return;
      if (e.kind == ApiErrorKind.unauthorized) {
        context.go('/login');
        return;
      }
      setState(() => _error = e.message);
    } catch (e, st) {
      debugPrint('[Resume] fail $e $st');
      if (mounted) setState(() => _error = '打开失败，回书架再试一次');
    }
  }

  void _enter(ComicBrief book) {
    final id = Uri.encodeComponent(book.id);
    final title = Uri.encodeComponent(book.title);
    if (book.isNovel) {
      final chapter = book.lastReadPage ?? 0;
      final ratio = (book.positionRatio ?? 0).clamp(0.0, 1.0);
      context.pushReplacement(
        '/read-novel/$id?title=$title&chapter=$chapter&ratio=$ratio',
      );
    } else {
      context.pushReplacement(
        '/read/$id?title=$title&page=${book.lastReadPage ?? 0}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (_error == null)
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: scheme.primary,
                ),
              )
            else
              Text(
                _error!,
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
            const SizedBox(height: 16),
            GestureDetector(
              onTap: () => context.go('/library'),
              child: Text(
                '打开书架',
                style: TextStyle(fontSize: 12.5, color: scheme.primary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
