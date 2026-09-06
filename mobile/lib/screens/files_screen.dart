import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import '../api/protocol.dart';
import '../api/relay.dart';

/// 文件浏览器：只读查看电脑端文件系统。
/// 树形浏览目录，点文件预览内容（文本/图片）。
class FilesScreen extends StatefulWidget {
  final RelayApp app;
  final Device device;
  final String startPath;
  const FilesScreen({
    super.key,
    required this.app,
    required this.device,
    this.startPath = '',
  });

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FileEntry {
  final String name;
  final String path;
  final int size;
  final int modified;
  final bool isDir;
  _FileEntry({
    required this.name,
    required this.path,
    required this.size,
    required this.modified,
    required this.isDir,
  });
}

class _FilesScreenState extends State<FilesScreen> {
  String _path = '';
  String _parent = '';
  List<_FileEntry> _entries = [];
  bool _loading = true;
  String? _error;

  // 搜索
  bool _searchMode = false;
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  bool _searching = false;
  bool _searchTruncated = false;
  List<_FileEntry> _searchResults = [];

  @override
  void initState() {
    super.initState();
    _path = widget.startPath;
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  /// 在当前目录下新建目录
  Future<void> _createDir() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建目录'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            hintText: '目录名称',
            hintStyle: const TextStyle(fontSize: 14),
            isDense: true,
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8)),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final base = _path.isEmpty ? '' : _path;
    final sep = base.endsWith('/') ? '' : '/';
    final dir = '$base$sep$name';
    final r = await widget.app
        .cmd(widget.device.id, 'POST', '/agent/mkdir', {'dir': dir});
    if (!mounted) return;
    if (!r.ok) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('创建失败: ${r.error}')));
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('目录已创建: $name')));
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await widget.app.cmd(widget.device.id, 'GET',
          '/dir?path=${Uri.encodeQueryComponent(_path)}');
      if (!r.ok) throw ApiError(r.error ?? '获取目录失败');
      final d = r.data as Map<String, dynamic>;
      if (!mounted) return;
      final dirs = ((d['dirs'] as List?) ?? const [])
          .map((e) => _FileEntry(
                name: (e as Map)['name'] as String? ?? '',
                path: e['path'] as String? ?? '',
                size: 0,
                modified: 0,
                isDir: true,
              ))
          .toList();
      final files = ((d['files'] as List?) ?? const [])
          .map((e) => _FileEntry(
                name: (e as Map)['name'] as String? ?? '',
                path: e['path'] as String? ?? '',
                size: (e['size'] as num?)?.toInt() ?? 0,
                modified: (e['modified'] as num?)?.toInt() ?? 0,
                isDir: false,
              ))
          .toList();
      setState(() {
        _path = d['path'] as String? ?? _path;
        _parent = d['parent'] as String? ?? '';
        _entries = [...dirs, ...files];
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$e';
        });
      }
    }
  }

  void _goUp() {
    if (_parent.isEmpty) return;
    _path = _parent;
    _load();
  }

  void _goHome() {
    _path = '';
    _load();
  }

  void _enterSearch() {
    setState(() {
      _searchMode = true;
      _searchResults = [];
      _searchTruncated = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      FocusScope.of(context).requestFocus();
    });
  }

  void _exitSearch() {
    _debounce?.cancel();
    _searchCtrl.clear();
    setState(() {
      _searchMode = false;
      _searchResults = [];
      _searchTruncated = false;
      _searching = false;
    });
  }

  void _onQueryChanged(String q) {
    _debounce?.cancel();
    final query = q.trim();
    if (query.isEmpty) {
      setState(() {
        _searchResults = [];
        _searchTruncated = false;
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 350), () {
      _doSearch(query);
    });
  }

  Future<void> _doSearch(String query) async {
    try {
      final r = await widget.app.cmd(widget.device.id, 'GET',
          '/search?path=${Uri.encodeQueryComponent(_path)}&q=${Uri.encodeQueryComponent(query)}');
      if (!r.ok) throw ApiError(r.error ?? '搜索失败');
      final d = r.data as Map<String, dynamic>;
      if (!mounted) return;
      final results = ((d['results'] as List?) ?? const [])
          .map((e) => _FileEntry(
                name: (e as Map)['name'] as String? ?? '',
                path: e['path'] as String? ?? '',
                size: (e['size'] as num?)?.toInt() ?? 0,
                modified: (e['modified'] as num?)?.toInt() ?? 0,
                isDir: (e['isDir'] as bool?) ?? false,
              ))
          .toList();
      setState(() {
        _searchResults = results;
        _searchTruncated = (d['truncated'] as bool?) ?? false;
        _searching = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _searching = false;
          _error = '$e';
        });
      }
    }
  }

  void _open(_FileEntry e) {
    if (e.isDir) {
      if (_searchMode) _exitSearch();
      _path = e.path;
      _load();
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => _FilePreviewPage(
        app: widget.app,
        device: widget.device,
        entry: e,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_path.isEmpty ? '电脑文件' : _dirName(_path),
            maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (_searchMode)
            IconButton(
              tooltip: '退出搜索',
              icon: const Icon(Icons.close, size: 20),
              onPressed: _exitSearch,
            )
          else
            IconButton(
              tooltip: '搜索',
              icon: const Icon(Icons.search, size: 20),
              onPressed: _enterSearch,
            ),
          IconButton(
            tooltip: '新建目录',
            icon: const Icon(Icons.create_new_folder_outlined, size: 20),
            onPressed: _createDir,
          ),
          IconButton(
            tooltip: '根目录',
            icon: const Icon(Icons.home_outlined, size: 20),
            onPressed: _path.isEmpty ? null : _goHome,
          ),
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: _load,
          ),
        ],
      ),
      body: Column(
        children: [
          if (_searchMode)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: TextField(
                controller: _searchCtrl,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: '搜索「$_path」下的文件…',
                  hintStyle: const TextStyle(fontSize: 13),
                  prefixIcon: const Icon(Icons.search, size: 18),
                  suffixIcon: _searchCtrl.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear, size: 16),
                          onPressed: () {
                            _searchCtrl.clear();
                            _onQueryChanged('');
                          },
                        ),
                  isDense: true,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                onChanged: _onQueryChanged,
                onSubmitted: (q) {
                  final query = q.trim();
                  if (query.isNotEmpty) _doSearch(query);
                },
              ),
            ),
          if (_path.isNotEmpty && !_searchMode)
            Container(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              decoration: const BoxDecoration(
                border:
                    Border(bottom: BorderSide(color: Color(0xFFF0F1F3))),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '上一级',
                    icon: const Icon(Icons.arrow_upward, size: 18),
                    onPressed: _parent.isEmpty ? null : _goUp,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                        minWidth: 32, minHeight: 32),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(_path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 12, color: Color(0xFF57606A))),
                  ),
                ],
              ),
            ),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_searchMode) {
      return _buildSearchBody();
    }
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(_error!,
            style: const TextStyle(color: Colors.red, fontSize: 13)),
      );
    }
    if (_entries.isEmpty) {
      return const Center(
        child: Text('空目录',
            style: TextStyle(fontSize: 13, color: Color(0xFF8C959F))),
      );
    }
    return ListView.builder(
      itemCount: _entries.length,
      itemBuilder: (_, i) {
        final e = _entries[i];
        return _EntryTile(
          entry: e,
          onTap: () => _open(e),
        );
      },
    );
  }

  Widget _buildSearchBody() {
    if (_searching) {
      return const Center(child: CircularProgressIndicator());
    }
    final query = _searchCtrl.text.trim();
    if (query.isEmpty) {
      return const Center(
        child: Text('输入关键词搜索当前目录下所有文件（含子目录）',
            style: TextStyle(fontSize: 13, color: Color(0xFF8C959F))),
      );
    }
    if (_searchResults.isEmpty) {
      return Center(
        child: Text('没有找到匹配「$query」的文件',
            style: const TextStyle(fontSize: 13, color: Color(0xFF8C959F))),
      );
    }
    return ListView.builder(
      itemCount: _searchResults.length + (_searchTruncated ? 1 : 0),
      itemBuilder: (_, i) {
        if (i == _searchResults.length) {
          return const Padding(
            padding: EdgeInsets.all(12),
            child: Text('结果过多，已截断，请更精确搜索',
                style: TextStyle(fontSize: 12, color: Color(0xFF8A6D1A))),
          );
        }
        final e = _searchResults[i];
        return _EntryTile(
          entry: e,
          showFullPath: true,
          onTap: () => _open(e),
        );
      },
    );
  }
}

/// 单条文件/文件夹列表项
class _EntryTile extends StatelessWidget {
  final _FileEntry entry;
  final bool showFullPath;
  final VoidCallback onTap;
  const _EntryTile({
    required this.entry,
    this.showFullPath = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      leading: Icon(
        entry.isDir
            ? Icons.folder_outlined
            : Icons.insert_drive_file_outlined,
        size: 20,
        color: entry.isDir
            ? const Color(0xFF1F6FEB)
            : const Color(0xFF8C959F),
      ),
      title: Text(entry.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14)),
      subtitle: Text(
        entry.isDir ? (showFullPath ? entry.path : '文件夹') : _formatSize(entry.size),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 11, color: Color(0xFF8C959F)),
      ),
      trailing: entry.isDir
          ? const Icon(Icons.chevron_right,
              size: 18, color: Color(0xFFB9C3CD))
          : null,
      onTap: onTap,
    );
  }
}

/// 文件预览页：文本/图片
class _FilePreviewPage extends StatefulWidget {
  final RelayApp app;
  final Device device;
  final _FileEntry entry;
  const _FilePreviewPage({
    required this.app,
    required this.device,
    required this.entry,
  });

  @override
  State<_FilePreviewPage> createState() => _FilePreviewPageState();
}

class _FilePreviewPageState extends State<_FilePreviewPage> {
  bool _loading = true;
  String? _error;
  String? _kind;
  String _content = '';
  bool _truncated = false;
  bool _isMarkdown = false;
  Uint8List? _imageBytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool _looksMarkdown(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.md') ||
        lower.endsWith('.markdown') ||
        lower.endsWith('.mdown') ||
        lower.endsWith('.mkd');
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await widget.app.cmd(widget.device.id, 'GET',
          '/file?path=${Uri.encodeQueryComponent(widget.entry.path)}',
          null, const Duration(milliseconds: 30000));
      if (!r.ok) throw ApiError(r.error ?? '读取文件失败');
      final d = r.data as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _kind = d['kind'] as String? ?? 'text';
        _truncated = (d['truncated'] as bool?) ?? false;
        _content = (d['content'] as String?) ?? '';
        _isMarkdown = _kind == 'text' && _looksMarkdown(widget.entry.name);
        if (_kind == 'image' && _content.isNotEmpty) {
          try {
            _imageBytes = base64Decode(_content);
          } catch (_) {
            _imageBytes = null;
          }
        }
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.entry.name,
            maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '重新加载',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: _load,
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(_error!,
            style: const TextStyle(color: Colors.red, fontSize: 13)),
      );
    }
    if (_kind == 'image') {
      if (_imageBytes == null) {
        return const Center(
          child: Text('图片过大，无法预览',
              style: TextStyle(fontSize: 13, color: Color(0xFF8C959F))),
        );
      }
      return InteractiveViewer(
        maxScale: 5,
        child: Center(
          child: Image.memory(_imageBytes!),
        ),
      );
    }
    // 文本
    return Column(
      children: [
        if (_truncated)
          Container(
            width: double.infinity,
            color: const Color(0xFFFFF8E1),
            padding: const EdgeInsets.all(8),
            child: Text('文件较大，已截断显示前部分内容（共 ${_formatSize(widget.entry.size)}）',
                style: const TextStyle(fontSize: 12, color: Color(0xFF8A6D00))),
          ),
        Expanded(
          child: _isMarkdown
              ? SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: MarkdownBody(
                    data: _content.isEmpty ? '（空文件）' : _content,
                    styleSheet: MarkdownStyleSheet(
                      p: const TextStyle(
                          fontSize: 14.5,
                          height: 1.55,
                          color: Color(0xFF1F2328)),
                      h1: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1F2328)),
                      h2: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1F2328)),
                      h3: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1F2328)),
                      strong: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1F2328)),
                      a: const TextStyle(
                          color: Color(0xFF1F6FEB),
                          decoration: TextDecoration.underline),
                      code: const TextStyle(
                          fontSize: 12.5,
                          fontFamily: 'monospace',
                          color: Color(0xFF24292F),
                          backgroundColor: Color(0xFFE8ECF0)),
                      codeblockDecoration: BoxDecoration(
                        color: const Color(0xFF0D1117),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      codeblockPadding: const EdgeInsets.all(10),
                      blockquoteDecoration: BoxDecoration(
                        color: const Color(0xFFE8ECF0),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      blockquote: const TextStyle(color: Color(0xFF57606A)),
                      horizontalRuleDecoration: const BoxDecoration(
                        border:
                            Border(top: BorderSide(color: Color(0xFFD0D7DE))),
                      ),
                    ),
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(
                    _content.isEmpty ? '（空文件）' : _content,
                    style: const TextStyle(
                        fontSize: 12.5, height: 1.45, fontFamily: 'monospace'),
                  ),
                ),
        ),
      ],
    );
  }
}

String _dirName(String dir) {
  final s = dir.trim();
  if (s.isEmpty) return '电脑文件';
  final segs = s.split(RegExp(r'[/\\]')).where((x) => x.isNotEmpty).toList();
  return segs.isEmpty ? s : segs.last;
}

String _formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}
