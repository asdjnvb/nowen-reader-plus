import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/offline_library.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/offline_entry.dart';
import '../../widgets/ui.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final TextEditingController _userController = TextEditingController();
  final TextEditingController _passController = TextEditingController();
  bool _prefilled = false;
  bool _busy = false;
  bool _obscure = true;
  String? _error;
  int _offlineCount = 0;
  int _offlineBytes = 0;

  @override
  void initState() {
    super.initState();
    _loadOffline();
  }

  Future<void> _loadOffline() async {
    final all = await OfflineLibrary.instance.all();
    var bytes = 0;
    for (final m in all) {
      bytes += m.totalBytes;
    }
    if (!mounted) return;
    setState(() {
      _offlineCount = all.length;
      _offlineBytes = bytes;
    });
  }

  Future<void> _openOffline() async {
    await context.push('/offline');
    if (mounted) await _loadOffline();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_prefilled) {
      _prefilled = true;
      _userController.text = SessionScope.of(context).config.lastUser ?? '';
    }
  }

  @override
  void dispose() {
    _userController.dispose();
    _passController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    final session = SessionScope.of(context);
    final user = _userController.text.trim();
    final pass = _passController.text;

    if (user.isEmpty || pass.isEmpty) {
      setState(() => _error = '用户名和密码都要填');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      await session.login(user, pass);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '登录失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
              const BrandHeader(subtitle: '登录后书架和阅读进度会跟着账号走。'),
              const SizedBox(height: 28),
              _ServerChip(
                url: session.serverUrl ?? '',
                onChange: session.changeServer,
              ),
              const SizedBox(height: 28),
              const FieldLabel('用户名'),
              TextField(
                controller: _userController,
                autocorrect: false,
                enableSuggestions: false,
                style: TextStyle(fontSize: 15, color: c.ink),
                decoration: appInputDecoration(context, hint: '例如 admin'),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 16),
              const FieldLabel('密码'),
              TextField(
                controller: _passController,
                obscureText: _obscure,
                style: TextStyle(fontSize: 15, color: c.ink),
                decoration: appInputDecoration(context, hint: '••••••••')
                    .copyWith(
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscure
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 20,
                          color: c.sub,
                        ),
                        onPressed: () => setState(() => _obscure = !_obscure),
                      ),
                    ),
                onSubmitted: (_) => _submit(),
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 16),
                ErrorBanner(_error!),
              ],
              const SizedBox(height: 28),
              PrimaryButton(label: '登录', onPressed: _submit, busy: _busy),
              const SizedBox(height: 12),
              OfflineShelfEntryCard(
                count: _offlineCount,
                bytes: _offlineBytes,
                emphasized: _error != null && _offlineCount > 0,
                onTap: _openOffline,
              ),
              const SizedBox(height: 10),
              Text(
                '手机和书库不在同一网络、或者服务没开时，可以先读已经下载好的离线书。',
                style: TextStyle(fontSize: 11.5, color: c.sub, height: 1.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ServerChip extends StatelessWidget {
  const _ServerChip({required this.url, required this.onChange});

  final String url;
  final Future<void> Function() onChange;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.dns_outlined, size: 18, color: c.sub),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              url,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: c.sub),
            ),
          ),
          TextButton(
            onPressed: () => onChange(),
            style: TextButton.styleFrom(
              foregroundColor: c.accent,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('更换', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
    );
  }
}
