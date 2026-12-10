import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key});

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final TextEditingController _urlController = TextEditingController();
  bool _prefilled = false;
  bool _busy = false;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // InheritedWidget 只能在 didChangeDependencies 之后读，initState 里读会抛异常
    if (!_prefilled) {
      _prefilled = true;
      _urlController.text = SessionScope.of(context).config.baseUrl ?? '';
    }
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    FocusScope.of(context).unfocus();
    final session = SessionScope.of(context);
    final raw = _urlController.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = '先填一个服务器地址');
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
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 40, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const BrandHeader(subtitle: '先连上你的书库服务器，之后所有内容都从它来。'),
              const SizedBox(height: 36),
              const FieldLabel('服务器地址'),
              TextField(
                controller: _urlController,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                style: TextStyle(fontSize: 15, color: c.ink),
                decoration: appInputDecoration(
                  context,
                  hint: '192.168.1.10:6681',
                ),
                onSubmitted: (_) => _connect(),
              ),
              const SizedBox(height: 10),
              Text(
                '局域网填 IP:端口；外网访问填你的域名或内网穿透地址。',
                style: TextStyle(fontSize: 12, color: c.sub, height: 1.5),
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 16),
                ErrorBanner(_error!),
              ],
              const SizedBox(height: 24),
              PrimaryButton(label: '连接', onPressed: _connect, busy: _busy),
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
