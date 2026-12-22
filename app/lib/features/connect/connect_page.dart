import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/app_config.dart';
import '../../core/offline_library.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/offline_entry.dart';
import '../../widgets/ui.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key});

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final TextEditingController _hostController = TextEditingController();
  final TextEditingController _portController = TextEditingController(
    text: kDefaultServerPort,
  );
  bool _prefilled = false;
  bool _busy = false;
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
    // InheritedWidget 只能在 didChangeDependencies 之后读，initState 里读会抛异常
    if (!_prefilled) {
      _prefilled = true;
      final parts = splitServerAddress(
        SessionScope.of(context).config.baseUrl,
      );
      _hostController.text = parts.host;
      _portController.text = parts.port;
    }
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    FocusScope.of(context).unfocus();
    final session = SessionScope.of(context);
    final host = _hostController.text.trim();
    if (host.isEmpty) {
      setState(() => _error = '先填一个服务器地址');
      return;
    }
    final raw = composeServerAddress(host, _portController.text);
    if (raw == null) {
      setState(() => _error = '地址或端口格式不对，端口应为 1–65535 的数字');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      await session.connect(raw);
      // 成功后由路由重定向接管；失败时 connect 会把原因写进 session.error
      if (!mounted) return;
      setState(() => _error = session.error);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '连接失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final session = SessionScope.of(context);
    final err = _error ?? session.error;
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 40, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const BrandHeader(subtitle: '先连上你的书库服务器，之后所有内容都从它来。'),
              const SizedBox(height: 36),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        const FieldLabel('服务器地址 / IP'),
                        TextField(
                          controller: _hostController,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          enableSuggestions: false,
                          style: TextStyle(fontSize: 15, color: c.ink),
                          decoration: appInputDecoration(
                            context,
                            hint: '192.168.1.10',
                          ),
                          onSubmitted: (_) => _connect(),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 96,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        const FieldLabel('端口'),
                        TextField(
                          controller: _portController,
                          keyboardType: TextInputType.number,
                          autocorrect: false,
                          enableSuggestions: false,
                          style: TextStyle(fontSize: 15, color: c.ink),
                          decoration: appInputDecoration(
                            context,
                            hint: kDefaultServerPort,
                          ),
                          onSubmitted: (_) => _connect(),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '局域网填 IP，端口默认 6681；外网访问填域名或内网穿透地址（https 可清空端口）。',
                style: TextStyle(fontSize: 12, color: c.sub, height: 1.5),
              ),
              if (err != null) ...<Widget>[
                const SizedBox(height: 16),
                ErrorBanner(err),
              ],
              const SizedBox(height: 24),
              PrimaryButton(label: '连接', onPressed: _connect, busy: _busy),
              const SizedBox(height: 12),
              OfflineShelfEntryCard(
                count: _offlineCount,
                bytes: _offlineBytes,
                emphasized: err != null && _offlineCount > 0,
                onTap: _openOffline,
              ),
              const SizedBox(height: 28),
              Divider(color: c.line),
              const SizedBox(height: 16),
              Text(
                '连接的是你自建的 NowenReader 服务，端口默认 6681。\n如果连不上，先确认手机和服务器在同一 WiFi，再用浏览器试试这个地址能不能打开。',
                style: TextStyle(fontSize: 12, color: c.sub, height: 1.7),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
