import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import 'api.dart';

/// 把书库里的原文件导出到设备（系统「另存为」选择位置）。
///
/// 走后端 `GET /api/comics/:id/export?format=original`，文件名取响应头里的
/// `Content-Disposition`；流式写入，避免整本书先读进内存。
class ExportService {
  ExportService._();

  static final ExportService instance = ExportService._();

  /// 导出单本。返回保存位置；用户取消时返回 null。
  ///
  /// 在线书（`online:`）没有本地文件，后端会 400，这里直接把错误抛给界面。
  Future<Uri?> exportComic({
    required ApiClient api,
    required String comicId,
    required String title,
    bool isNovel = false,
  }) async {
    final fallbackExt = isNovel ? 'epub' : 'cbz';
    final handle = await api.openExport(
      comicId,
      format: 'original',
      fallbackExt: fallbackExt,
    );
    final fallbackName =
        '${_safeBase(title).isEmpty ? 'export' : _safeBase(title)}.$fallbackExt';
    final fileName = _safeFileName(handle.fileName, fallbackName);

    try {
      if (FilePicker.supportsSaveFileFromStream) {
        return await FilePicker.saveFileFromStream(
          fileName: fileName,
          data: handle.stream,
          mimeType: handle.mimeType,
          dialogTitle: '导出到',
        );
      }
      // 不支持流式保存的平台（桌面 / Web 部分版本）退回整包保存
      final builder = BytesBuilder(copy: false);
      await for (final chunk in handle.stream) {
        builder.add(chunk);
      }
      return await FilePicker.saveFile(
        fileName: fileName,
        bytes: builder.takeBytes(),
        mimeType: handle.mimeType,
        dialogTitle: '导出到',
      );
    } on ApiException {
      rethrow;
    } catch (e) {
      final msg = e
          .toString()
          .replaceFirst(RegExp(r'^[A-Za-z0-9_]+Exception:?\s*'), '')
          .trim();
      throw ApiException(
        ApiErrorKind.unknown,
        msg.isEmpty ? '导出失败' : '导出失败：$msg',
      );
    }
  }
}

String _safeBase(String raw) =>
    raw.trim().replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_');

/// 去掉路径分隔符等非法字符，过长时保留扩展名截断。
String _safeFileName(String raw, String fallback) {
  var name = _safeBase(raw);
  if (name.isEmpty || name == '.' || name == '..') return fallback;
  if (name.length > 120) {
    final dot = name.lastIndexOf('.');
    if (dot > 0 && dot < name.length - 1) {
      final ext = name.substring(dot);
      final keep = ext.length > 16 ? 100 : 120 - ext.length;
      name = '${name.substring(0, keep)}$ext';
    } else {
      name = name.substring(0, 120);
    }
  }
  return name;
}
