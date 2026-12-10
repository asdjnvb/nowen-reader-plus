import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/app_config.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// 服务器设置（原型 P12）。
///
/// 双地址：地址一 = 局域网（优先），地址二 = 域名 / 内网穿透（备用）。
/// 「自动回退」是真实生效的：`ApiClient._send` 在连接层失败时会切到备用地址
/// 重试一次，并把 Cookie 搬到新域，所以切过去不会掉登录。
class ServerSettingsPage extends StatefulWidget {
  const ServerSettingsPage({super.key});

  @override
  State<ServerSettingsPage> createState() => _ServerSettingsPageState();
}

class _ServerSettingsPageState extends State<ServerSettingsPage> {
  final TextEditingController _primary = TextEditingController();
  final TextEditingController _alt = TextEditingController();
  bool _autoFallback = true;
  bool _trustSelfSigned = false;

  bool _started = false;
  bool _saving = false;
  bool _probing = false;
  int? _primaryMs;
  int? _altMs;
  String? _hint;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    // SessionScope 是 InheritedWidget，initState 里还取不到
    final config = SessionScope.of(context).config;
    _primary.text = config.baseUrl ?? '';
    _alt.text = config.altUrl ?? '';
    _autoFallback = config.autoFallback;
    _trustSelfSigned = config.trustSelfSigned;
  }

  @override
  void dispose() {
    _primary.dispose();
    _alt.dispose();
    super.dispose();
  }

  Future<void> _probeBoth() async {
    setState(() {
      _probing = true;
      _hint = null;
    });
    final results = await Future.wait<int?>(<Future<int?>>[
      ApiClient.probe(_primary.text),
      ApiClient.probe(_alt.text),
    ]);
    if (!mounted) return;
    setState(() {
      _primaryMs = results[0];
      _altMs = results[1];
      _probing = false;
      _hint = (results[0] == null && results[1] == null)
          ? '两个地址都连不上，检查网络或服务是否在跑'
          : null;
    });
  }

  Future<void> _save() async {
    final session = SessionScope.of(context);
    final primary = normalizeBaseUrl(_primary.text);
    if (primary == null) {
      setState(() => _hint = '地址一格式不对，应形如 http://192.168.1.10:6681');
      return;
    }
    var alt = _alt.text.trim().isEmpty ? null : normalizeBaseUrl(_alt.text);
    if (_alt.text.trim().isNotEmpty && alt == null) {
      setState(() => _hint = '地址二格式不对，留空表示不配置备用地址');
      return;
    }
    if (alt == primary) alt = null;

    setState(() {
      _saving = true;
      _hint = null;
    });
    await session.applyServers(
      primary: primary,
      alternate: alt,
      autoFallback: _autoFallback,
      trustSelfSigned: _trustSelfSigned,
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      _primary.text = primary;
      _alt.text = alt ?? '';
      _hint = '已保存';
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final session = SessionScope.of(context);
    final active = session.serverUrl ?? '';

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: const Text(
          '服务器',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        children: <Widget>[
          Text('当前使用', style: TextStyle(fontSize: 11.5, color: c.muted)),
          const SizedBox(height: 7),
          Container(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
            decoration: BoxDecoration(
              color: c.accentWash,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.accent.withValues(alpha: 0.18)),
            ),
            child: Row(
              children: <Widget>[
                Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                    color: Color(0xFF22C55E),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        active.replaceFirst(RegExp(r'^https?://'), ''),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        session.user == null
                            ? '未登录'
                            : '${session.user!.displayName} · ${_slotLabel(active)}',
                        style: TextStyle(fontSize: 11.5, color: c.sub),
                      ),
                    ],
                  ),
                ),
                Text('已连接', style: TextStyle(fontSize: 11.5, color: c.accent)),
              ],
            ),
          ),

          _label(c, '地址一 · 局域网（优先）'),
          _field(c, _primary, hint: 'http://192.168.1.10:6681', ms: _primaryMs),
          _badgeRow(c, '主地址', '家里 Wi-Fi / 同一网段'),

          _label(c, '地址二 · 域名（备用）'),
          _field(c, _alt, hint: 'https://reader.example.com（可留空）', ms: _altMs),
          _badgeRow(c, '备用地址', '外网 / 蜂窝'),

          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              Expanded(
                child: OutlinedButton(
                  onPressed: _probing ? null : _probeBoth,
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    side: BorderSide(color: c.line),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: _probing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(
                          '测试两个',
                          style: TextStyle(fontSize: 13, color: c.ink),
                        ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  onPressed: _saving ? null : _save,
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accent,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('保存', style: TextStyle(fontSize: 13)),
                ),
              ),
            ],
          ),
          if (_hint != null) ...<Widget>[
            const SizedBox(height: 10),
            Text(_hint!, style: TextStyle(fontSize: 12, color: c.sub)),
          ],

          _section(c, '切换策略'),
          _card(c, <Widget>[
            _switchRow(
              c,
              '自动回退',
              '主地址连不上就用备用地址重试',
              _autoFallback,
              (v) => setState(() => _autoFallback = v),
            ),
            _switchRow(
              c,
              '信任自签名证书',
              '只对自己部署的服务器开启',
              _trustSelfSigned,
              (v) => setState(() => _trustSelfSigned = v),
              warn: true,
              last: true,
            ),
          ]),

          _section(c, '安全'),
          _card(c, <Widget>[
            _infoRow(c, '允许明文 HTTP', '局域网部署需要，当前已开启'),
            _infoRow(c, '会话凭据', '只保存 Cookie，不保存密码', last: true),
          ]),

          const SizedBox(height: 18),
          OutlinedButton(
            onPressed: () async {
              final session = SessionScope.of(context);
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('清除登录状态？'),
                  content: const Text('会退出当前账号并删掉本机保存的 Cookie，需要重新登录。'),
                  actions: <Widget>[
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('清除'),
                    ),
                  ],
                ),
              );
              if (ok != true || !mounted) return;
              await session.clearLoginState();
            },
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 13),
              side: BorderSide(color: c.line),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Text('清除登录状态', style: TextStyle(fontSize: 13, color: c.ink)),
          ),
        ],
      ),
    );
  }

  String _slotLabel(String url) {
    final config = SessionScope.of(context).config;
    if (config.altUrl != null && url == config.altUrl) return '备用地址';
    return '局域网';
  }

  Widget _label(AppColors c, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 18, 0, 7),
    child: Text(text, style: TextStyle(fontSize: 11.5, color: c.muted)),
  );

  Widget _field(
    AppColors c,
    TextEditingController ctrl, {
    String? hint,
    int? ms,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: TextField(
              controller: ctrl,
              autocorrect: false,
              keyboardType: TextInputType.url,
              style: TextStyle(fontSize: 13.5, color: c.ink),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: hint,
                hintStyle: TextStyle(fontSize: 13, color: c.muted),
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          if (ms != null)
            Text(
              '${ms}ms',
              style: TextStyle(
                fontSize: 11.5,
                color: ms < 120 ? const Color(0xFF22C55E) : c.sub,
              ),
            ),
        ],
      ),
    );
  }

  Widget _badgeRow(AppColors c, String badge, String note) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: c.accentWash,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              badge,
              style: TextStyle(fontSize: 10.5, color: c.accent),
            ),
          ),
          const SizedBox(width: 8),
          Text(note, style: TextStyle(fontSize: 11.5, color: c.muted)),
        ],
      ),
    );
  }

  Widget _section(AppColors c, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 20, 0, 8),
    child: Text(
      title,
      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.ink),
    ),
  );

  Widget _card(AppColors c, List<Widget> children) {
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(children: children),
    );
  }

  Widget _switchRow(
    AppColors c,
    String title,
    String note,
    bool value,
    ValueChanged<bool> onChanged, {
    bool warn = false,
    bool last = false,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        border: last
            ? null
            : Border(bottom: BorderSide(color: c.line, width: 0.8)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: TextStyle(fontSize: 13, color: c.ink)),
                const SizedBox(height: 2),
                Text(
                  note,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: warn ? const Color(0xFFB45309) : c.muted,
                  ),
                ),
              ],
            ),
          ),
          UiSwitch(
            value: value,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _infoRow(AppColors c, String title, String note, {bool last = false}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      decoration: BoxDecoration(
        border: last
            ? null
            : Border(bottom: BorderSide(color: c.line, width: 0.8)),
      ),
      child: Row(
        children: <Widget>[
          Text(title, style: TextStyle(fontSize: 13, color: c.ink)),
          const Spacer(),
          Flexible(
            child: Text(
              note,
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 11.5, color: c.muted),
            ),
          ),
        ],
      ),
    );
  }
}
