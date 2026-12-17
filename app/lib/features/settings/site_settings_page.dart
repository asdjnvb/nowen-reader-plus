import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/compress_settings.dart';
import '../../core/session_scope.dart';
import '../../core/site_branding.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// 站点设置（admin）。
///
/// 一页收齐跟「当前站点」有关、且需要手动请求的四件事：
///  - 站点名称：改完写后端 `/api/site-settings`
///  - 站点图标：选 PNG/JPG/WebP 上传，或删除恢复内置图标
///  - 内容识别：电子书（EPUB/MOBI/AZW3）内容类型自动识别策略
///  - 同步数据：手动把服务器上的站点名称 + 图标拉到本地，首页顶栏随即更新
///
/// 设计取舍：首页顶栏只读本地缓存，绝不自动请求；所有网络请求都收敛到这里，
/// 且必须由用户点按钮触发，避免每次开屏/下拉都重复下载品牌资源。
class SiteSettingsPage extends StatefulWidget {
  const SiteSettingsPage({super.key});

  @override
  State<SiteSettingsPage> createState() => _SiteSettingsPageState();
}

class _SiteSettingsPageState extends State<SiteSettingsPage> {
  bool _started = false;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String _toast = '';

  final TextEditingController _nameCtrl = TextEditingController();

  /// 本地已同步的品牌（顶栏正在用的那份）
  SiteBrandingData _local = const SiteBrandingData();

  /// 服务器上的品牌（点「同步数据」拉取后填充，可与本地不同）
  String? _serverIconPath;
  Uint8List? _serverIconPreview;
  DateTime? _serverFetchedAt;

  /// 内容识别策略：off | comics | all
  String _detect = 'comics';

  /// 站点级画质压缩配置（GET/PUT /api/site-settings）
  bool _pageCompressEnabled = true;
  ComicQuality _shareCompressMode = ComicQuality.balanced;
  bool _qualitySaving = false;
  static const _detectOptions = <(String, String, String)>[
    ('off', '关闭', '严格按目录判定：漫画目录=comic，小说目录=novel'),
    ('comics', '仅漫画目录', '只对漫画目录里的电子书做图文检测，小说目录锁定为小说（推荐）'),
    ('all', '全部电子书', '对所有电子书做图文检测，可能把图文教材误判为漫画'),
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  ApiClient? get _api => SessionScope.of(context).apiOrNull;

  Future<void> _load() async {
    final api = _api;
    if (api == null) {
      setState(() {
        _loading = false;
        _error = '未连接到服务器';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // 站点设置读一次，拿到 siteName / siteIcon / 内容识别策略
      final settings = await api.siteSettings();
      if (!mounted) return;
      final name = settings['siteName'];
      final icon = settings['siteIcon'];
      final detect = settings['ebookTypeAutoDetect'];
      final local = SiteBrandingStore.current.value;
      final compress = SiteCompressSettings.fromJson(settings);
      SiteCompressStore.apply(compress);
      setState(() {
        _nameCtrl.text =
            name is String && name.trim().isNotEmpty ? name.trim() : local.name;
        _hasServerIcon = icon is String && icon.trim().isNotEmpty;
        _detect = detect is String &&
                _detectOptions.any((o) => o.$1 == detect)
            ? detect
            : 'comics';
        _pageCompressEnabled = compress.pageCompressEnabled;
        _shareCompressMode = compress.sharePageCompressMode;
        _local = local;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取站点设置失败：$e';
      });
    }
  }

  bool _hasServerIcon = false;

  void _flash(String msg) {
    if (!mounted) return;
    setState(() => _toast = msg);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted && _toast == msg) setState(() => _toast = '');
    });
  }

  Future<void> _saveName() async {
    final api = _api;
    final name = _nameCtrl.text.trim();
    if (api == null) return;
    if (name.isEmpty) {
      _flash('站点名称不能为空');
      return;
    }
    setState(() => _busy = true);
    try {
      await api.updateSiteSettings(<String, dynamic>{'siteName': name});
      if (!mounted) return;
      setState(() {
        _busy = false;
      });
      _flash('站点名称已保存，点「同步数据」更新首页顶栏');
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _flash('保存失败：$e');
    }
  }

  Future<void> _saveDetect() async {
    final api = _api;
    if (api == null) return;
    setState(() => _busy = true);
    try {
      await api.updateSiteSettings(
        <String, dynamic>{'ebookTypeAutoDetect': _detect},
      );
      if (!mounted) return;
      setState(() => _busy = false);
      _flash('内容识别设置已保存');
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _flash('保存失败：$e');
    }
  }

  /// 保存站点画质压缩相关字段（部分更新，只提交改动的键）。
  ///
  /// 点击开关 / 档位即保存；成功后同步更新内存缓存。
  Future<void> _saveCompress({
    bool? pageEnabled,
    ComicQuality? shareMode,
    required String okMsg,
  }) async {
    final api = _api;
    if (api == null || _qualitySaving) return;
    final patch = <String, dynamic>{
      'pageCompressEnabled': ?pageEnabled,
      'sharePageCompressMode': ?shareMode?.name,
    };
    if (patch.isEmpty) return;
    setState(() => _qualitySaving = true);
    try {
      await api.updateSiteSettings(patch);
      final next = SiteCompressSettings(
        pageCompressEnabled: pageEnabled ?? _pageCompressEnabled,
        sharePageCompressMode: shareMode ?? _shareCompressMode,
      );
      SiteCompressStore.apply(next);
      if (!mounted) return;
      setState(() {
        _pageCompressEnabled = next.pageCompressEnabled;
        _shareCompressMode = next.sharePageCompressMode;
        _qualitySaving = false;
      });
      _flash(okMsg);
    } catch (e) {
      if (!mounted) return;
      setState(() => _qualitySaving = false);
      _flash('保存失败：$e');
    }
  }

  Future<void> _pickIcon() async {
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: <String>['png', 'jpg', 'jpeg', 'webp'],
        dialogTitle: '选择站点图标（PNG / JPG / WebP，≤2MB）',
      );
      if (picked.isEmpty) return;
      final file = picked.first;
      final path = file.path;
      if (path == null) return;
      final size = await File(path).length();
      if (size > 2 * 1024 * 1024) {
        _flash('图标不能超过 2MB');
        return;
      }
      final bytes = await File(path).readAsBytes();
      if (!mounted) return;
      setState(() {
        _serverIconPath = path;
        _serverIconPreview = bytes;
      });
    } catch (_) {
      // 用户取消选择，静默
    }
  }

  Future<void> _uploadIcon() async {
    final api = _api;
    final path = _serverIconPath;
    if (api == null || path == null) {
      _flash('请先选择图片');
      return;
    }
    setState(() => _busy = true);
    try {
      await api.uploadSiteIcon(path);
      if (!mounted) return;
      setState(() {
        _hasServerIcon = true;
        _busy = false;
      });
      _flash('站点图标已上传，点「同步数据」更新首页顶栏');
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _flash('上传失败：$e');
    }
  }

  Future<void> _deleteIcon() async {
    final api = _api;
    if (api == null) return;
    setState(() => _busy = true);
    try {
      await api.deleteSiteIcon();
      if (!mounted) return;
      setState(() {
        _hasServerIcon = false;
        _serverIconPreview = null;
        _serverIconPath = null;
        _busy = false;
      });
      _flash('站点图标已删除，点「同步数据」更新首页顶栏');
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _flash('删除失败：$e');
    }
  }

  /// 同步数据：手动把服务器上的站点名称 + 图标拉到本地缓存，
  /// 写完后 SiteBrandingStore.current 会通知首页顶栏即时刷新。
  Future<void> _syncFromServer() async {
    final api = _api;
    if (api == null) {
      _flash('未连接到服务器');
      return;
    }
    setState(() => _busy = true);
    try {
      final settings = await api.siteSettings();
      final rawName = settings['siteName'];
      final name = rawName is String && rawName.trim().isNotEmpty
          ? rawName.trim()
          : 'NowenReader';
      final rawIcon = settings['siteIcon'];
      final hasIcon = rawIcon is String && rawIcon.trim().isNotEmpty;
      Uint8List? iconBytes;
      if (hasIcon) {
        try {
          final bytes = await api.fetchBytes(
            '${api.baseUrl}/api/site-settings/icon'
            '?v=${DateTime.now().millisecondsSinceEpoch}',
          );
          if (bytes.isNotEmpty) iconBytes = bytes;
        } catch (_) {
          // 图标拉取失败时沿用本地已有图标，不把「无图标」写进缓存
          iconBytes = _local.icon;
        }
      }
      final keepIcon = hasIcon && iconBytes == null ? _local.icon : iconBytes;
      final fetchedAt = DateTime.now();
      final data = SiteBrandingData(
        name: name,
        icon: hasIcon ? keepIcon : null,
        fetchedAt: fetchedAt,
      );
      await SiteBrandingStore.save(data);
      if (!mounted) return;
      setState(() {
        _local = data;
        _serverFetchedAt = fetchedAt;
        _hasServerIcon = hasIcon;
        _busy = false;
      });
      _flash('已同步：站点名称与图标已更新到首页');
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _flash('同步失败：$e');
    }
  }

  String _fmtTime(DateTime? at) {
    if (at == null) return '尚未同步';
    final h = at.hour.toString().padLeft(2, '0');
    final m = at.minute.toString().padLeft(2, '0');
    return '${at.month}月${at.day}日 $h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        title: const Text('站点设置'),
        actions: <Widget>[
          IconButton(
            tooltip: '重新读取',
            onPressed: _busy ? null : _load,
            icon: Icon(Icons.refresh_rounded, size: 20, color: c.sub),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Stack(
        children: <Widget>[
          if (_loading)
            const Center(child: CircularProgressIndicator())
          else if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(Icons.cloud_off_outlined, size: 40, color: c.muted),
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: c.sub),
                    ),
                    const SizedBox(height: 14),
                    FilledButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              ),
            )
          else
            ListView(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
              children: <Widget>[
                _hint(c),
                const SizedBox(height: 12),
                _nameCard(c),
                const SizedBox(height: 12),
                _iconCard(c),
                const SizedBox(height: 12),
                _detectCard(c),
                const SizedBox(height: 12),
                _pageCompressCard(c),
                const SizedBox(height: 12),
                _shareCompressCard(c),
                const SizedBox(height: 12),
                _syncCard(c),
              ],
            ),
          if (_busy)
            const Positioned.fill(
              child: ColoredBox(
                color: Color(0x22000000),
                child: Center(child: CircularProgressIndicator()),
              ),
            ),
          if (_toast.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 26,
              child: Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 320),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: c.ink,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _toast,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: c.bg,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _hint(AppColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
      decoration: BoxDecoration(
        color: c.accentWash,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.accent.withValues(alpha: 0.18)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.info_outline_rounded, size: 17, color: c.accentDeep),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              '首页顶栏的站点名称与图标只在点「同步数据」时才从服务器拉取，'
              '平时只读本地缓存，不会重复请求。改动名称或图标后，点同步即可更新首页。',
              style: TextStyle(fontSize: 12, height: 1.5, color: c.sub),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(AppColors c, {
    required IconData icon,
    required String title,
    required String hint,
    required List<Widget> children,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 19, color: c.accentDeep),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 28),
            child: Text(
              hint,
              style: TextStyle(fontSize: 11.5, height: 1.4, color: c.muted),
            ),
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  Widget _nameCard(AppColors c) {
    return _card(
      c,
      icon: Icons.badge_outlined,
      title: '站点名称',
      hint: '显示在首页顶栏，对应后端 siteName',
      children: <Widget>[
        UiSearchCard(
          height: 42,
          radius: 10,
          fill: c.fill,
          border: c.line,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          iconColor: c.muted,
          controller: _nameCtrl,
          hint: '输入站点名称',
          textStyle: TextStyle(fontSize: 14, color: c.ink),
          hintStyle: TextStyle(fontSize: 14, color: c.muted),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: _busy ? null : _saveName,
            child: const Text('保存名称'),
          ),
        ),
      ],
    );
  }

  Widget _iconCard(AppColors c) {
    final preview = _serverIconPreview;
    return _card(
      c,
      icon: Icons.image_outlined,
      title: '站点图标',
      hint: 'PNG / JPG / WebP，最大 2MB；未设置时用内置图标',
      children: <Widget>[
        Row(
          children: <Widget>[
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: c.fill,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.line),
                image: preview != null
                    ? DecorationImage(
                        image: MemoryImage(preview),
                        fit: BoxFit.cover,
                      )
                    : null,
              ),
              child: preview == null
                  ? Icon(Icons.image_outlined, size: 26, color: c.muted)
                  : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    _hasServerIcon ? '服务器已设置图标' : '服务器未设置图标',
                    style: TextStyle(fontSize: 13, color: c.ink),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _serverIconPath == null
                        ? '选择图片后可预览，上传才会生效'
                        : '已选择：${_serverIconPath!.split(Platform.pathSeparator).last}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: c.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: _busy ? null : _pickIcon,
              icon: const Icon(Icons.folder_open_rounded, size: 17),
              label: const Text('选择图片'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _busy || _serverIconPath == null ? null : _uploadIcon,
              icon: const Icon(Icons.upload_rounded, size: 17),
              label: const Text('上传'),
            ),
            const Spacer(),
            if (_hasServerIcon)
              TextButton.icon(
                onPressed: _busy ? null : _deleteIcon,
                icon: const Icon(Icons.delete_outline, size: 17),
                label: const Text('删除'),
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFFF43F5E),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _detectCard(AppColors c) {
    return _card(
      c,
      icon: Icons.auto_awesome_outlined,
      title: '内容识别',
      hint: '电子书（EPUB / MOBI / AZW3）的内容类型自动识别策略',
      children: <Widget>[
        Column(
          children: <Widget>[
            for (final (value, label, desc) in _detectOptions)
              InkWell(
                onTap: _busy
                    ? null
                    : () => setState(() => _detect = value),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        _detect == value
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        size: 19,
                        color: _detect == value ? c.accent : c.muted,
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              label,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: _detect == value
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: c.ink,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              desc,
                              style: TextStyle(
                                fontSize: 11,
                                height: 1.35,
                                color: c.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: _busy ? null : _saveDetect,
            child: const Text('保存识别设置'),
          ),
        ),
      ],
    );
  }

  Widget _switchRow(
    AppColors c, {
    required String title,
    required String desc,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: c.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  desc,
                  style: TextStyle(fontSize: 11, height: 1.35, color: c.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          UiSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  /// 四档画质预设卡片（与后端 page-compress 的 original/clarity/balanced/saver 一致）
  Widget _presetGrid(
    AppColors c, {
    required ComicQuality selected,
    required ValueChanged<ComicQuality>? onTap,
  }) {
    const presets = <ComicQuality>[
      ComicQuality.original,
      ComicQuality.clarity,
      ComicQuality.balanced,
      ComicQuality.saver,
    ];
    final accent = c.dark ? c.accentLight : c.accent;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = (constraints.maxWidth - 8) / 2;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final m in presets)
              SizedBox(
                width: w,
                child: InkWell(
                  borderRadius: BorderRadius.circular(11),
                  onTap: onTap == null ? null : () => onTap(m),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(11, 9, 11, 9),
                    decoration: BoxDecoration(
                      color: selected == m ? c.accentWash : c.fill,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: selected == m
                            ? accent.withValues(alpha: 0.55)
                            : c.line,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Icon(
                              selected == m
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              size: 16,
                              color: selected == m ? accent : c.muted,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              m.label,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: selected == m
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: selected == m ? accent : c.ink,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          m.desc,
                          style: TextStyle(
                            fontSize: 10.5,
                            height: 1.35,
                            color: c.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _pageCompressCard(AppColors c) {
    final disabled = _qualitySaving;
    return _card(
      c,
      icon: Icons.high_quality_outlined,
      title: '阅读页画质',
      hint: '阅读页压缩总开关；关闭后 App 与网页阅读器都直接返回原图',
      children: <Widget>[
        _switchRow(
          c,
          title: '允许压缩超大页面',
          desc: '总开关。关闭后阅读器里所有画质档位都不再压缩，直接返回原图',
          value: _pageCompressEnabled,
          onChanged: disabled
              ? null
              : (v) => _saveCompress(
                  pageEnabled: v,
                  okMsg: v ? '已开启页面压缩' : '已关闭页面压缩',
                ),
        ),
        const SizedBox(height: 6),
        Text(
          '个人画质档位（原图 / 高清 / 均衡 / 省流）在漫画阅读器里选择，默认均衡；压缩在查看时进行并缓存，原文件不会被修改。',
          style: TextStyle(fontSize: 11, height: 1.4, color: c.muted),
        ),
      ],
    );
  }

  Widget _shareCompressCard(AppColors c) {
    final disabled = _qualitySaving;
    return _card(
      c,
      icon: Icons.share_outlined,
      title: '分享页画质',
      hint: '只影响未登录读者在分享页的在线阅读，独立于站内阅读器；下载始终为原文件',
      children: <Widget>[
        _presetGrid(
          c,
          selected: _shareCompressMode,
          onTap: disabled
              ? null
              : (m) => _saveCompress(
                  shareMode: m,
                  okMsg: '分享页画质已切换为「${m.label}」',
                ),
        ),
        const SizedBox(height: 6),
        Text(
          '点击档位即保存。分享链接带 orig=1 可临时取原图；开启「允许下载」时下载的始终是原文件。',
          style: TextStyle(fontSize: 11, height: 1.4, color: c.muted),
        ),
      ],
    );
  }

  Widget _syncCard(AppColors c) {
    final at = _serverFetchedAt ?? _local.fetchedAt;
    return _card(
      c,
      icon: Icons.sync_rounded,
      title: '同步数据',
      hint: '手动拉取服务器上的站点名称与图标，更新首页顶栏',
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: c.fill,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.line),
          ),
          child: Row(
            children: <Widget>[
              Icon(Icons.schedule_rounded, size: 16, color: c.muted),
              const SizedBox(width: 8),
              Text(
                '上次同步：${_fmtTime(at)}',
                style: TextStyle(fontSize: 12, color: c.sub),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _busy ? null : _syncFromServer,
            icon: const Icon(Icons.sync_rounded, size: 17),
            label: const Text('立即同步站点名称与图标'),
          ),
        ),
      ],
    );
  }
}
