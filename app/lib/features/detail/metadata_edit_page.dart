import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// P6b 编辑元数据（原型 1565-1631）：全部在 App 内完成，不跳网页端。
///
/// - 基本信息 / 简介：字段级 diff，保存时只提交真正改动的字段；
/// - 原作（publisher）：写入 Comic.publisher；
/// - 分类：pill 增删，按 slug 关联（后端只认 slug，名字要反查）；
/// - 标签：pill 增删，输入即搜已有标签、回车直接新建（挂上书即创建）；
/// - 写回原文件：单独开关，保存后再发一次 write-back，失败不影响已入库的改动。
class MetadataEditPage extends StatefulWidget {
  const MetadataEditPage({super.key, required this.comicId});

  final String comicId;

  @override
  State<MetadataEditPage> createState() => _MetadataEditPageState();
}

class _MetadataEditPageState extends State<MetadataEditPage> {
  bool _loading = true;
  String? _error;
  ComicDetail? _detail;

  final _title = TextEditingController();
  final _author = TextEditingController();
  final _publisher = TextEditingController();
  final _year = TextEditingController();
  final _description = TextEditingController();

  /// 磁盘文件名（图片文件夹漫画是整个文件夹名）。改名由后端做身份迁移，
  /// 进度 / 书签 / 标签 / 分享都会保留，但漫画 ID 会变。
  final _filename = TextEditingController();
  String _originalFilename = '';
  String _extension = '';
  bool _isFolder = false;

  /// 当前分类 / 标签（可增删），初始从详情载入。
  List<String> _categories = <String>[];
  List<String> _tags = <String>[];
  List<String> _initialCategories = <String>[];
  List<String> _initialTags = <String>[];

  /// 全部分类词条（名字 → slug）与标签词条，供添加时搜索 / 新建。
  List<FacetItem> _allCategories = <FacetItem>[];
  List<FacetItem> _allTags = <FacetItem>[];

  /// 已有原作（后端 publishers 分面），供「原作」字段选择已有数据。
  List<FacetItem> _allPublishers = <FacetItem>[];

  bool _writeBack = false;
  bool _saving = false;

  ApiClient get _api => SessionScope.of(context).api;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _title.dispose();
    _author.dispose();
    _publisher.dispose();
    _year.dispose();
    _description.dispose();
    _filename.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait<dynamic>(<Future<dynamic>>[
        _api.comic(widget.comicId),
        _api.categories(),
        _api.tags(),
        _safePublishers(),
      ]);
      final detail = results[0] as ComicDetail;
      _allCategories = results[1] as List<FacetItem>;
      _allTags = results[2] as List<FacetItem>;
      _allPublishers = results[3] as List<FacetItem>;

      _title.text = detail.brief.title;
      _author.text = detail.brief.author ?? '';
      _publisher.text = detail.publisher ?? '';
      _year.text = detail.year?.toString() ?? '';
      _description.text = detail.description;

      // 详情接口的 relativePath 就是相对书库根的路径；末尾带 / 表示图片文件夹漫画。
      final rel = detail.brief.relativePath.trim();
      final parts = rel.split('/').where((s) => s.isNotEmpty).toList();
      final full = parts.isEmpty ? '' : parts.last;
      _isFolder = rel.endsWith('/');
      final dot = _isFolder ? -1 : full.lastIndexOf('.');
      _extension = dot > 0 ? full.substring(dot) : '';
      _originalFilename = dot > 0 ? full.substring(0, dot) : full;
      _filename.text = _originalFilename;

      _categories = List<String>.from(detail.categories);
      _tags = List<String>.from(detail.brief.tags);
      _initialCategories = List<String>.from(_categories);
      _initialTags = List<String>.from(_tags);
      if (mounted)
        setState(() {
          _detail = detail;
          _loading = false;
        });
    } catch (e) {
      if (mounted)
        setState(() {
          _error = '$e';
          _loading = false;
        });
    }
  }

  void _flash(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
      );
  }

  Future<void> _save() async {
    if (_saving) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      _flash('书名不能为空');
      return;
    }

    // 文件名：文件漫画只改主体名、扩展名自动带上；文件夹漫画改整个目录名。
    // 在线书源的虚拟 ID 没有磁盘文件，直接跳过。
    String? renameTo;
    if (!(_detail?.brief.isOnline ?? true) && _originalFilename.isNotEmpty) {
      var name = _filename.text.trim();
      if (!_isFolder &&
          _extension.isNotEmpty &&
          name.toLowerCase().endsWith(_extension.toLowerCase())) {
        name = name.substring(0, name.length - _extension.length);
      }
      if (name != _originalFilename) {
        if (name.isEmpty ||
            name.contains('/') ||
            name.contains('\\') ||
            name.contains(RegExp(r'[<>:"|?*]'))) {
          _flash('文件名不能为空，也不能包含 / \\ < > : " | ? *');
          return;
        }
        if (name.endsWith(' ') || name.endsWith('.') || name.length > 200) {
          _flash('文件名不能以空格或点结尾，且不能超过 200 字符');
          return;
        }
        renameTo = _isFolder ? name : '$name$_extension';
      }
    }

    setState(() => _saving = true);
    final api = _api;
    var changed = 0;
    var writeBackError = '';
    String? renamedId;
    try {
      // 1) 字段级 diff：只提交变化的字段
      final d = _detail!;
      final year = int.tryParse(_year.text.trim());
      final bodyChanged = <String, dynamic>{
        if (title != d.brief.title) 'title': title,
        if (_author.text.trim() != (d.brief.author ?? ''))
          'author': _author.text.trim(),
        if (_publisher.text.trim() != (d.publisher ?? ''))
          'publisher': _publisher.text.trim(),
        if (year != d.year) 'year': year,
        if (_description.text != d.description)
          'description': _description.text,
      };
      if (bodyChanged.isNotEmpty) {
        await api.updateComicMetadata(
          widget.comicId,
          title: bodyChanged['title'] as String?,
          author: bodyChanged['author'] as String?,
          publisher: bodyChanged['publisher'] as String?,
          year: year != d.year ? year : null,
          description: bodyChanged['description'] as String?,
        );
        changed += bodyChanged.length;
      }

      // 2) 分类 diff：后端只认 slug，按名字反查；新增词条若查不到 slug 就跳过并提示
      if (_setChanged(_categories, _initialCategories)) {
        final slugs = <String>[];
        for (final name in _categories) {
          final slug = _slugOf(name);
          if (slug != null) slugs.add(slug);
        }
        await api.setComicCategories(widget.comicId, slugs);
        changed++;
      }

      // 3) 标签 diff：新增的挂上书（同时创建词条），移除的解绑
      final tagAdded = _tags.where((t) => !_initialTags.contains(t)).toList();
      final tagRemoved = _initialTags.where((t) => !_tags.contains(t)).toList();
      if (tagAdded.isNotEmpty) {
        await api.addComicTags(widget.comicId, tagAdded);
        changed += tagAdded.length;
      }
      for (final t in tagRemoved) {
        await api.removeComicTag(widget.comicId, t);
        changed++;
      }

      // 4) 写回原文件：失败不回滚已入库的改动，如实提示
      if (_writeBack) {
        try {
          await api.writeMetadataBack(widget.comicId);
        } catch (e) {
          writeBackError = '写回原文件失败：$e';
        }
      }

      // 5) 磁盘改名：放在最后，前面的元数据写成功才动文件。
      // 服务端事务会迁移旧 ID 上的进度/书签/标签等，返回的新 ID 要用来跳页。
      if (renameTo != null) {
        final renamed = await api.renameComicFile(widget.comicId, renameTo);
        renamedId = renamed.id;
        changed++;
      }

      if (mounted) {
        if (renamedId != null && renamedId.isNotEmpty) {
          _flash('已重命名为 ${_filename.text}');
          context.go('/comic/$renamedId');
          return;
        }
        _flash(
          changed == 0
              ? '没有改动'
              : '已保存 $changed 项${writeBackError.isEmpty ? '' : ' · $writeBackError'}',
        );
        // 回到详情页后它会重新加载，这里只回报「有改动」。
        Navigator.of(context).pop(changed > 0);
      }
    } catch (e) {
      _flash('保存失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String? _slugOf(String name) {
    for (final f in _allCategories) {
      if (f.name == name) return f.key;
    }
    return null;
  }

  static bool _setChanged(List<String> a, List<String> b) {
    if (a.length != b.length) return true;
    return a.any((x) => !b.contains(x));
  }

  /// 已有原作列表只是辅助选择，拉取失败不影响编辑页其它内容。
  Future<List<FacetItem>> _safePublishers() async {
    try {
      return await _api.publishers();
    } catch (_) {
      return FacetItem.empty;
    }
  }

  Future<void> _pickPublisher() async {
    final c = context.colors;
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: c.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => _PublisherPicker(
        options: _allPublishers,
        selected: _publisher.text.trim(),
        colors: c,
      ),
    );
    if (picked == null || !mounted) return;
    _publisher.text = picked;
    setState(() {});
  }

  Future<void> _pickPills({required bool isCategory}) async {
    final c = context.colors;
    final seed = isCategory ? _allCategories : _allTags;
    final picked = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: c.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => _PillPicker(
        title: isCategory ? '选择分类' : '选择标签',
        hint: '输入即搜索已有项，回车可直接新建',
        options: seed,
        selected: isCategory ? _categories : _tags,
        colors: c,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (isCategory) {
        _categories = picked;
      } else {
        _tags = picked;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 12,
        title: const Text(
          '编辑元数据',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: _saving ? null : _save,
            child: Text(
              _saving ? '保存中…' : '保存',
              style: TextStyle(
                fontSize: 14,
                color: c.accentDeep,
                fontWeight: FontWeight.w600,
              ),
            ),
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
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(Icons.cloud_off_outlined, size: 40, color: c.muted),
                    const SizedBox(height: 12),
                    Text(
                      '加载失败：$_error',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: c.text2),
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
                _intro(c),
                _section('基本信息', c),
                _card(<Widget>[
                  _field('书名', _title, c),
                  _field('作者', _author, c),
                  _field(
                    '原作',
                    _publisher,
                    c,
                    hint: '出版方 / 原作名',
                    trailing: IconButton(
                      tooltip: '从已有原作选择',
                      onPressed: _pickPublisher,
                      icon: Icon(
                        Icons.expand_more_rounded,
                        size: 21,
                        color: c.accentDeep,
                      ),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                    ),
                  ),
                  _field('年份', _year, c, hint: '如 2024', numeric: true),
                ], c),
                if (!(_detail?.brief.isOnline ?? true) &&
                    _originalFilename.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 18),
                  _section('文件名', c),
                  _card(<Widget>[
                    _field('文件名', _filename, c),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(58, 2, 0, 8),
                      child: Text(
                        _isFolder
                            ? '图片文件夹漫画：改的是整个文件夹名'
                            : '扩展名 $_extension 保持不变；改名后阅读进度、书签、标签都会跟随迁移。',
                        style: TextStyle(
                          fontSize: 10.5,
                          height: 1.5,
                          color: c.muted,
                        ),
                      ),
                    ),
                  ], c),
                ],
                const SizedBox(height: 18),
                _section(
                  '分类',
                  c,
                  action: '管理全部分类',
                  onAction: () => context.push('/metadata-manage'),
                ),
                _pillCard(
                  c,
                  items: _categories,
                  onRemove: (name) => setState(() => _categories.remove(name)),
                  onAdd: () => _pickPills(isCategory: true),
                  addLabel: '＋ 添加分类',
                  note: '分类写入 Comic.genre，管理页改名会批量同步已选书籍。',
                ),
                const SizedBox(height: 18),
                _section(
                  '标签',
                  c,
                  action: '管理全部标签',
                  onAction: () => context.push('/metadata-manage'),
                ),
                _pillCard(
                  c,
                  items: _tags,
                  onRemove: (name) => setState(() => _tags.remove(name)),
                  onAdd: () => _pickPills(isCategory: false),
                  addLabel: '＋ 添加标签',
                  note: '输入即搜索已有标签，回车可直接新建；新建项同时出现在管理页。',
                ),
                const SizedBox(height: 18),
                _section('简介', c),
                _card(<Widget>[
                  TextField(
                    controller: _description,
                    maxLines: 4,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.7,
                      color: c.text2,
                    ),
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      isDense: true,
                    ),
                  ),
                ], c),
                const SizedBox(height: 14),
                _card(<Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '写回原文件',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: c.ink,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '关闭时只改数据库，CBZ / EPUB 内的元数据文件保持不变',
                              style: TextStyle(
                                fontSize: 10.5,
                                height: 1.5,
                                color: c.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      UiSwitch(
                        value: _writeBack,
                        onChanged: (v) => setState(() => _writeBack = v),
                      ),
                    ],
                  ),
                ], c),
                const SizedBox(height: 18),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _saving
                            ? null
                            : () => Navigator.of(context).pop(),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 46),
                          side: BorderSide(color: c.line),
                          foregroundColor: c.text2,
                        ),
                        child: const Text(
                          '取消',
                          style: TextStyle(fontSize: 13.5),
                        ),
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      flex: 2,
                      child: FilledButton(
                        onPressed: _saving ? null : _save,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 46),
                          backgroundColor: c.accent,
                        ),
                        child: Text(
                          _saving ? '保存中…' : '保存修改',
                          style: const TextStyle(fontSize: 13.5),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Center(
                  child: Text(
                    '接口 PUT /api/comics/:id/metadata · 只提交改动字段',
                    style: TextStyle(fontSize: 10, color: c.muted),
                  ),
                ),
              ],
            ),
          if (_saving)
            const Positioned.fill(
              child: ColoredBox(
                color: Color(0x22000000),
                child: Center(child: CircularProgressIndicator()),
              ),
            ),
        ],
      ),
    );
  }

  Widget _intro(AppColors c) => Container(
    padding: const EdgeInsets.all(13),
    decoration: BoxDecoration(
      color: c.card,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.accentWash),
      boxShadow: c.cardShadow,
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: c.accentWash,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            Icons.description_outlined,
            size: 17,
            color: c.accentDeep,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            '分类、标签与原作（出版方）可在此就地新建、删除；保存时只提交改动字段。'
            '全部在 App 内完成，不需要网页端。',
            style: TextStyle(fontSize: 11.5, height: 1.65, color: c.text2),
          ),
        ),
      ],
    ),
  );

  Widget _section(
    String title,
    AppColors c, {
    String? action,
    VoidCallback? onAction,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
    child: Row(
      children: <Widget>[
        Text(
          title,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: c.ink,
          ),
        ),
        const Spacer(),
        if (action != null)
          GestureDetector(
            onTap: onAction,
            child: Text(
              action,
              style: TextStyle(fontSize: 11, color: c.accentDeep),
            ),
          ),
      ],
    ),
  );

  Widget _card(List<Widget> children, AppColors c) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
    decoration: BoxDecoration(
      color: c.card,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.line),
      boxShadow: c.cardShadow,
    ),
    child: Column(children: children),
  );

  Widget _field(
    String label,
    TextEditingController controller,
    AppColors c, {
    String? hint,
    bool numeric = false,
    Widget? trailing,
  }) => Row(
    children: <Widget>[
      SizedBox(
        width: 58,
        child: Text(label, style: TextStyle(fontSize: 12.5, color: c.sub)),
      ),
      Expanded(
        child: TextField(
          controller: controller,
          keyboardType: numeric ? TextInputType.number : TextInputType.text,
          style: TextStyle(fontSize: 13, color: c.ink),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(fontSize: 12, color: c.muted),
            border: InputBorder.none,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 12),
          ),
        ),
      ),
      ?trailing,
    ],
  );

  Widget _pillCard(
    AppColors c, {
    required List<String> items,
    required void Function(String) onRemove,
    required VoidCallback onAdd,
    required String addLabel,
    required String note,
  }) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: c.card,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.line),
      boxShadow: c.cardShadow,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: <Widget>[
            for (final item in items)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: c.fill,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      item,
                      style: TextStyle(fontSize: 11.5, color: c.text2),
                    ),
                    const SizedBox(width: 5),
                    GestureDetector(
                      onTap: () => onRemove(item),
                      child: Icon(Icons.close, size: 13, color: c.muted),
                    ),
                  ],
                ),
              ),
            GestureDetector(
              onTap: onAdd,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: c.accentWash,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  addLabel,
                  style: TextStyle(fontSize: 11.5, color: c.accentDeep),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 9),
        Text(note, style: TextStyle(fontSize: 10, height: 1.6, color: c.muted)),
      ],
    ),
  );
}

/// 分类 / 标签选择器：输入即过滤，回车新建；点选/取消多选，返回最终选择列表。
class _PillPicker extends StatefulWidget {
  const _PillPicker({
    required this.title,
    required this.hint,
    required this.options,
    required this.selected,
    required this.colors,
  });

  final String title;
  final String hint;
  final List<FacetItem> options;
  final List<String> selected;
  final AppColors colors;

  @override
  State<_PillPicker> createState() => _PillPickerState();
}

class _PillPickerState extends State<_PillPicker> {
  final _controller = TextEditingController();
  late List<String> _selected;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _selected = List<String>.from(widget.selected);
    _controller.addListener(() {
      if (mounted)
        setState(() => _query = _controller.text.trim().toLowerCase());
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final filtered = widget.options
        .where((f) => f.name.toLowerCase().contains(_query))
        .take(80)
        .toList();
    final canCreate =
        _query.isNotEmpty &&
        !widget.options.any((f) => f.name.toLowerCase() == _query);

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 18,
          right: 18,
          top: 14,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              widget.title,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: c.ink,
              ),
            ),
            const SizedBox(height: 10),
            UiSearchCard(
              height: 42,
              fill: c.fill,
              border: Colors.transparent,
              controller: _controller,
              hint: widget.hint,
              textStyle: TextStyle(fontSize: 13, color: c.ink),
              hintStyle: TextStyle(fontSize: 11, color: c.muted),
              onSubmitted: (value) {
                final v = value.trim();
                if (v.isNotEmpty && !_selected.contains(v))
                  setState(() => _selected.add(v));
                _controller.clear();
              },
            ),
            if (canCreate)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () {
                    final v = _controller.text.trim();
                    if (v.isNotEmpty && !_selected.contains(v))
                      setState(() => _selected.add(v));
                    _controller.clear();
                  },
                  icon: Icon(Icons.add, size: 16, color: c.accentDeep),
                  label: Text(
                    '新建「${_controller.text.trim()}」',
                    style: TextStyle(fontSize: 12, color: c.accentDeep),
                  ),
                ),
              ),
            const SizedBox(height: 6),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: filtered.length,
                itemBuilder: (context, i) {
                  final f = filtered[i];
                  final on = _selected.contains(f.name);
                  return ListTile(
                    dense: true,
                    title: Text(
                      f.name,
                      style: TextStyle(fontSize: 12.5, color: c.ink),
                    ),
                    subtitle: Text(
                      '${f.count} 本引用',
                      style: TextStyle(fontSize: 10, color: c.muted),
                    ),
                    trailing: on
                        ? Icon(Icons.check_rounded, size: 18, color: c.accent)
                        : null,
                    onTap: () => setState(() {
                      if (on) {
                        _selected.remove(f.name);
                      } else {
                        _selected.add(f.name);
                      }
                    }),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Text(
                  '已选 ${_selected.length} 项',
                  style: TextStyle(fontSize: 11, color: c.sub),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: () => Navigator.pop(context, _selected),
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accent,
                    minimumSize: const Size(110, 40),
                  ),
                  child: const Text('确定', style: TextStyle(fontSize: 13)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 已有原作选择器（单选）：顶部搜索 + 按引用数排序，点一项直接填回输入框。
class _PublisherPicker extends StatefulWidget {
  const _PublisherPicker({
    required this.options,
    required this.selected,
    required this.colors,
  });

  final List<FacetItem> options;
  final String selected;
  final AppColors colors;

  @override
  State<_PublisherPicker> createState() => _PublisherPickerState();
}

class _PublisherPickerState extends State<_PublisherPicker> {
  final _controller = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      if (mounted) {
        setState(() => _query = _controller.text.trim().toLowerCase());
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final filtered = widget.options
        .where((f) => f.name.toLowerCase().contains(_query))
        .toList()
      ..sort((a, b) {
        final byCount = b.count.compareTo(a.count);
        return byCount != 0 ? byCount : a.name.compareTo(b.name);
      });
    final shown = filtered.take(80).toList();

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 18,
          right: 18,
          top: 14,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '选择原作',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: c.ink,
              ),
            ),
            const SizedBox(height: 10),
            UiSearchCard(
              height: 42,
              fill: c.fill,
              border: Colors.transparent,
              controller: _controller,
              hint: '搜索已有原作；没有的请关掉后手输',
              textStyle: TextStyle(fontSize: 13, color: c.ink),
              hintStyle: TextStyle(fontSize: 11, color: c.muted),
            ),
            const SizedBox(height: 6),
            if (shown.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 26),
                child: Text(
                  _query.isEmpty
                      ? '还没有已有原作，直接手输即可'
                      : '没有匹配「$_query」的已有原作，关掉后手输新建即可',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: c.muted, height: 1.6),
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: shown.length,
                  itemBuilder: (context, i) {
                    final f = shown[i];
                    final on = f.name == widget.selected;
                    return ListTile(
                      dense: true,
                      title: Text(
                        f.name,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: on ? c.accentDeep : c.ink,
                          fontWeight: on ? FontWeight.w600 : null,
                        ),
                      ),
                      subtitle: Text(
                        '${f.count} 本引用',
                        style: TextStyle(fontSize: 10, color: c.muted),
                      ),
                      trailing: on
                          ? Icon(Icons.check_rounded, size: 18, color: c.accent)
                          : null,
                      onTap: () => Navigator.pop(context, f.name),
                    );
                  },
                ),
              ),
            if (filtered.length > shown.length)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '只显示前 ${shown.length} 项，继续输入关键词缩小范围',
                  style: TextStyle(fontSize: 10, color: c.muted),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
