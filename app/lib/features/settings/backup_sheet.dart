import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/backup_service.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../core/ui_prefs.dart';

/// 设置页「备份与恢复」弹层：导出到剪贴板 / 从剪贴板或手动文本导入。
Future<void> showBackupSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => const _BackupSheet(),
  );
}

class _BackupSheet extends StatefulWidget {
  const _BackupSheet();

  @override
  State<_BackupSheet> createState() => _BackupSheetState();
}

class _BackupSheetState extends State<_BackupSheet> {
  bool _busy = false;

  void _toast(String msg) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(milliseconds: 2000),
        ),
      );
  }

  Future<void> _export() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final json = await BackupService.exportJson();
      final count = await BackupService.exportCount();
      await Clipboard.setData(ClipboardData(text: json));
      if (!mounted) return;
      _toast('已导出 $count 项设置到剪贴板，粘贴到记事本保存即可');
    } catch (e) {
      _toast('导出失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFromClipboard() async {
    if (_busy) return;
    final raw = await Clipboard.getData(Clipboard.kTextPlain);
    final text = raw?.text?.trim() ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      _toast('剪贴板里没有文本，请先复制备份 JSON');
      return;
    }
    await _confirmAndImport(text);
  }

  Future<void> _importFromText() async {
    final ctrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('粘贴备份文本'),
        content: SizedBox(
          width: double.maxFinite,
          child: TextField(
            controller: ctrl,
            maxLines: 8,
            style: const TextStyle(fontSize: 11.5, height: 1.4),
            decoration: const InputDecoration(
              hintText: '把之前导出的 JSON 粘贴到这里',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('下一步'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    await _confirmAndImport(raw);
  }

  Future<void> _confirmAndImport(String raw) async {
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复设置'),
        content: const Text(
          '将用备份覆盖本机同名设置（主题、阅读偏好、搜索条件、服务器地址等）。\n'
          '不会改动登录状态和书库数据；服务器地址变更需重启 App 生效。',
          style: TextStyle(fontSize: 13, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final count = await BackupService.importJson(raw);
      // 让运行时立即生效：UI 开关重新加载 + 主题/配色同步到 AppConfig
      await UiPrefs.load();
      final sp = await SharedPreferences.getInstance();
      if (mounted) {
        final config = SessionScope.of(context).config;
        final modeIdx = sp.getInt('ui.theme_mode');
        if (modeIdx != null &&
            modeIdx >= 0 &&
            modeIdx < ThemeMode.values.length) {
          await config.saveThemeMode(ThemeMode.values[modeIdx]);
        }
        final accentId = sp.getString('ui.accent');
        if (accentId != null && accentId.isNotEmpty) {
          await config.saveAccent(accentId);
        }
      }
      if (!mounted) return;
      _toast('已恢复 $count 项设置，阅读与界面设置已生效');
    } on BackupException catch (e) {
      _toast('导入失败：${e.message}');
    } catch (e) {
      _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: EdgeInsets.fromLTRB(
        18,
        14,
        18,
        18 + MediaQuery.of(context).padding.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.outer,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '备份与恢复',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: c.ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '导出一份 JSON 设置（主题、阅读偏好、搜索条件、服务器地址等），'
            '换机或重装后导入即可恢复。不包含登录 Cookie 与缓存文件。',
            style: TextStyle(fontSize: 11.5, height: 1.6, color: c.sub),
          ),
          const SizedBox(height: 16),
          _row(
            c,
            icon: Icons.upload_file_rounded,
            title: '导出到剪贴板',
            hint: '生成备份 JSON 并复制，可粘贴到记事本长期保存',
            onTap: _busy ? null : _export,
          ),
          const SizedBox(height: 8),
          _row(
            c,
            icon: Icons.content_paste_go_rounded,
            title: '从剪贴板导入',
            hint: '读取剪贴板里的备份 JSON 并恢复设置',
            onTap: _busy ? null : _importFromClipboard,
          ),
          const SizedBox(height: 8),
          _row(
            c,
            icon: Icons.edit_note_rounded,
            title: '粘贴备份文本',
            hint: '手动粘贴一段 JSON 文本导入',
            onTap: _busy ? null : _importFromText,
          ),
          const SizedBox(height: 14),
          Text(
            '服务器地址变更后需要重启 App 才会重新连接；'
            '阅读器底色、字号等偏好下次打开阅读器时生效。',
            style: TextStyle(fontSize: 10.5, height: 1.5, color: c.muted),
          ),
        ],
      ),
    );
  }

  Widget _row(
    AppColors c, {
    required IconData icon,
    required String title,
    required String hint,
    required VoidCallback? onTap,
  }) {
    return Material(
      color: c.fill,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
          child: Row(
            children: <Widget>[
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c.accentWash,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 17, color: c.accent),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hint,
                      style: TextStyle(fontSize: 11, color: c.sub, height: 1.35),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 16, color: c.muted),
            ],
          ),
        ),
      ),
    );
  }
}
