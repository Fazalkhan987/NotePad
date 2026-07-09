import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();

  const windowOptions = WindowOptions(
    size: Size(900, 650),
    minimumSize: Size(420, 300),
    center: true,
    title: 'Untitled - Notepad',
  );

  await windowManager.waitUntilReadyToShow(windowOptions, () async {
    await windowManager.show();
    await windowManager.focus();
  });

  runApp(const NotepadApp());
}

class NotepadApp extends StatelessWidget {
  const NotepadApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Notepad',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: false,
        scaffoldBackgroundColor: Colors.white,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0078D4),
          brightness: Brightness.light,
        ),
        fontFamily: 'Segoe UI',
        popupMenuTheme: const PopupMenuThemeData(
          color: Colors.white,
          elevation: 4,
        ),
      ),
      home: const NotepadHome(),
    );
  }
}

class NotepadHome extends StatefulWidget {
  const NotepadHome({super.key});

  @override
  State<NotepadHome> createState() => _NotepadHomeState();
}

class _NotepadHomeState extends State<NotepadHome> with WindowListener {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  String? _currentFilePath;
  bool _isDirty = false;
  bool _wordWrap = true;
  double _fontSize = 14;
  String _fontFamily = 'Consolas';

  final List<String> _undoStack = [];
  final List<String> _redoStack = [];
  Timer? _historyDebounce;
  bool _restoringHistory = false;

  int _line = 1;
  int _column = 1;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    windowManager.setPreventClose(true);
    _controller.addListener(_onTextChanged);
    _updateCaretPosition();
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    _historyDebounce?.cancel();
    _controller.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------
  // Window close handling (mimics Notepad's "Do you want to save?" prompt)
  // ---------------------------------------------------------------------
  @override
  void onWindowClose() async {
    final canClose = await _confirmDiscardChanges();
    if (canClose) {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    }
  }

  void _onTextChanged() {
    if (_restoringHistory) {
      _updateCaretPosition();
      return;
    }
    if (!_isDirty) {
      setState(() => _isDirty = true);
      _updateTitle();
    }
    _updateCaretPosition();

    _historyDebounce?.cancel();
    _historyDebounce = Timer(const Duration(milliseconds: 400), () {
      if (_undoStack.isEmpty || _undoStack.last != _controller.text) {
        _undoStack.add(_controller.text);
        _redoStack.clear();
      }
    });
  }

  void _updateCaretPosition() {
    final text = _controller.text;
    final offset = _controller.selection.baseOffset;
    if (offset < 0) return;
    final upToCaret = text.substring(0, offset.clamp(0, text.length));
    final lines = upToCaret.split('\n');
    final newLine = lines.length;
    final newColumn = lines.last.length + 1;
    if (newLine != _line || newColumn != _column) {
      setState(() {
        _line = newLine;
        _column = newColumn;
      });
    }
  }

  Future<void> _updateTitle() async {
    final name = _currentFilePath == null
        ? 'Untitled'
        : p.basename(_currentFilePath!);
    final star = _isDirty ? '*' : '';
    await windowManager.setTitle('$star$name - Notepad');
  }

  // ---------------------------------------------------------------------
  // File operations
  // ---------------------------------------------------------------------
  Future<bool> _confirmDiscardChanges() async {
    if (!_isDirty) return true;
    final name = _currentFilePath == null
        ? 'Untitled'
        : p.basename(_currentFilePath!);
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Notepad'),
        content: Text('Do you want to save changes to $name?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('Save'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'dont_save'),
            child: const Text("Don't Save"),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );

    if (result == 'save') {
      return _saveFile();
    } else if (result == 'dont_save') {
      return true;
    }
    return false; // cancel
  }

  Future<void> _newFile() async {
    if (!await _confirmDiscardChanges()) return;
    _controller.clear();
    _undoStack.clear();
    _redoStack.clear();
    setState(() {
      _currentFilePath = null;
      _isDirty = false;
    });
    _updateTitle();
  }

  Future<void> _openFile() async {
    if (!await _confirmDiscardChanges()) return;
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['txt', 'log', 'md', 'json', 'xml', 'csv', 'ini'],
      dialogTitle: 'Open',
    );
    if (result == null || result.files.single.path == null) return;

    final path = result.files.single.path!;
    try {
      final content = await File(path).readAsString();
      _restoringHistory = true;
      _controller.text = content;
      _restoringHistory = false;
      _undoStack
        ..clear()
        ..add(content);
      _redoStack.clear();
      setState(() {
        _currentFilePath = path;
        _isDirty = false;
      });
      _updateTitle();
    } catch (e) {
      _showError('Could not open the file.\n$e');
    }
  }

  Future<bool> _saveFile() async {
    if (_currentFilePath == null) {
      return _saveFileAs();
    }
    try {
      await File(_currentFilePath!).writeAsString(_controller.text);
      setState(() => _isDirty = false);
      _updateTitle();
      return true;
    } catch (e) {
      _showError('Could not save the file.\n$e');
      return false;
    }
  }

  Future<bool> _saveFileAs() async {
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Save As',
      fileName: _currentFilePath == null
          ? 'Untitled.txt'
          : p.basename(_currentFilePath!),
      type: FileType.custom,
      allowedExtensions: ['txt'],
    );
    if (path == null) return false;

    final finalPath = path.endsWith('.txt') ? path : '$path.txt';
    try {
      await File(finalPath).writeAsString(_controller.text);
      setState(() {
        _currentFilePath = finalPath;
        _isDirty = false;
      });
      _updateTitle();
      return true;
    } catch (e) {
      _showError('Could not save the file.\n$e');
      return false;
    }
  }

  void _showError(String message) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Notepad'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _exit() async {
    if (await _confirmDiscardChanges()) {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    }
  }

  // ---------------------------------------------------------------------
  // Edit operations
  // ---------------------------------------------------------------------
  void _undo() {
    if (_undoStack.length <= 1) return;
    _redoStack.add(_undoStack.removeLast());
    final prev = _undoStack.last;
    _restoringHistory = true;
    _controller.value = TextEditingValue(
      text: prev,
      selection: TextSelection.collapsed(offset: prev.length),
    );
    _restoringHistory = false;
    setState(() => _isDirty = true);
    _updateTitle();
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    final next = _redoStack.removeLast();
    _undoStack.add(next);
    _restoringHistory = true;
    _controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _restoringHistory = false;
    setState(() => _isDirty = true);
    _updateTitle();
  }

  void _cut() {
    final selection = _controller.selection;
    if (!selection.isValid || selection.isCollapsed) return;
    final selected = selection.textInside(_controller.text);
    Clipboard.setData(ClipboardData(text: selected));
    _controller.text = selection.textBefore(_controller.text) +
        selection.textAfter(_controller.text);
    _controller.selection =
        TextSelection.collapsed(offset: selection.start);
  }

  void _copy() {
    final selection = _controller.selection;
    if (!selection.isValid || selection.isCollapsed) return;
    Clipboard.setData(
      ClipboardData(text: selection.textInside(_controller.text)),
    );
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData('text/plain');
    if (data?.text == null) return;
    final selection = _controller.selection;
    final newText = selection.textBefore(_controller.text) +
        data!.text! +
        selection.textAfter(_controller.text);
    final newOffset = selection.start + data.text!.length;
    _controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: newOffset),
    );
  }

  void _selectAll() {
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _controller.text.length,
    );
  }

  void _deleteSelection() {
    final selection = _controller.selection;
    if (!selection.isValid || selection.isCollapsed) return;
    _controller.text = selection.textBefore(_controller.text) +
        selection.textAfter(_controller.text);
    _controller.selection = TextSelection.collapsed(offset: selection.start);
  }

  // ---------------------------------------------------------------------
  // Find / Replace / Go To
  // ---------------------------------------------------------------------
  void _findNext(String query, {bool backwards = false}) {
    if (query.isEmpty) return;
    final text = _controller.text;
    final caret = _controller.selection.extentOffset < 0
        ? 0
        : _controller.selection.extentOffset;
    int index;
    if (backwards) {
      index = text
          .substring(0, (caret - 1).clamp(0, text.length))
          .toLowerCase()
          .lastIndexOf(query.toLowerCase());
      if (index == -1) {
        index = text.toLowerCase().lastIndexOf(query.toLowerCase());
      }
    } else {
      index = text.toLowerCase().indexOf(query.toLowerCase(), caret);
      if (index == -1) {
        index = text.toLowerCase().indexOf(query.toLowerCase());
      }
    }
    if (index == -1) {
      _showError('Cannot find "$query"');
      return;
    }
    _controller.selection = TextSelection(
      baseOffset: index,
      extentOffset: index + query.length,
    );
    _focusNode.requestFocus();
  }

  void _showFindDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Find'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Find what:'),
          onSubmitted: (v) {
            Navigator.pop(ctx);
            _findNext(v);
          },
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _findNext(controller.text);
            },
            child: const Text('Find Next'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  void _showReplaceDialog() {
    final findCtrl = TextEditingController();
    final replaceCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Replace'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: findCtrl,
              autofocus: true,
              decoration: const InputDecoration(hintText: 'Find what:'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: replaceCtrl,
              decoration: const InputDecoration(hintText: 'Replace with:'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => _findNext(findCtrl.text),
            child: const Text('Find Next'),
          ),
          TextButton(
            onPressed: () {
              final selection = _controller.selection;
              if (selection.isValid &&
                  !selection.isCollapsed &&
                  selection.textInside(_controller.text).toLowerCase() ==
                      findCtrl.text.toLowerCase()) {
                final newText = selection.textBefore(_controller.text) +
                    replaceCtrl.text +
                    selection.textAfter(_controller.text);
                _controller.text = newText;
                _controller.selection = TextSelection.collapsed(
                  offset: selection.start + replaceCtrl.text.length,
                );
              }
              _findNext(findCtrl.text);
            },
            child: const Text('Replace'),
          ),
          TextButton(
            onPressed: () {
              if (findCtrl.text.isEmpty) return;
              final newText = _controller.text
                  .split(findCtrl.text)
                  .join(replaceCtrl.text);
              _controller.text = newText;
            },
            child: const Text('Replace All'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _showGoToDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Go To Line'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(hintText: 'Line number:'),
        ),
        actions: [
          TextButton(
            onPressed: () {
              final lineNum = int.tryParse(controller.text);
              Navigator.pop(ctx);
              if (lineNum == null) return;
              final lines = _controller.text.split('\n');
              if (lineNum < 1 || lineNum > lines.length) return;
              var offset = 0;
              for (var i = 0; i < lineNum - 1; i++) {
                offset += lines[i].length + 1;
              }
              _controller.selection = TextSelection.collapsed(offset: offset);
              _focusNode.requestFocus();
            },
            child: const Text('Go To'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Format / View
  // ---------------------------------------------------------------------
  void _toggleWordWrap() => setState(() => _wordWrap = !_wordWrap);

  void _zoomIn() =>
      setState(() => _fontSize = (_fontSize + 2).clamp(6, 96));
  void _zoomOut() =>
      setState(() => _fontSize = (_fontSize - 2).clamp(6, 96));
  void _resetZoom() => setState(() => _fontSize = 14);

  void _showFontDialog() {
    const families = [
      'Consolas',
      'Courier New',
      'Segoe UI',
      'Arial',
      'Georgia',
      'Roboto Mono',
    ];
    String selectedFamily = _fontFamily;
    double selectedSize = _fontSize;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Font'),
          content: SizedBox(
            width: 300,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Font:'),
                DropdownButton<String>(
                  isExpanded: true,
                  value: selectedFamily,
                  items: families
                      .map((f) => DropdownMenuItem(value: f, child: Text(f)))
                      .toList(),
                  onChanged: (v) =>
                      setDialogState(() => selectedFamily = v ?? selectedFamily),
                ),
                const SizedBox(height: 12),
                const Text('Size:'),
                Slider(
                  value: selectedSize,
                  min: 8,
                  max: 48,
                  divisions: 40,
                  label: selectedSize.round().toString(),
                  onChanged: (v) => setDialogState(() => selectedSize = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                setState(() {
                  _fontFamily = selectedFamily;
                  _fontSize = selectedSize;
                });
                Navigator.pop(ctx);
              },
              child: const Text('OK'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
  }

  void _showAbout() {
    showAboutDialog(
      context: context,
      applicationName: 'Notepad',
      applicationVersion: '1.0.0',
      applicationIcon: const Icon(Icons.description_outlined, size: 32),
      children: const [
        Text('A simple Flutter desktop text editor inspired by '
            'Microsoft Notepad.'),
      ],
    );
  }

  // ---------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          _buildMenuBar(),
          const Divider(height: 1),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Shortcuts(
                shortcuts: {
                  LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyN):
                      const _NewIntent(),
                  LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyO):
                      const _OpenIntent(),
                  LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyS):
                      const _SaveIntent(),
                  LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyF):
                      const _FindIntent(),
                  LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyH):
                      const _ReplaceIntent(),
                  LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyG):
                      const _GoToIntent(),
                  LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyZ):
                      const _UndoIntent(),
                  LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyY):
                      const _RedoIntent(),
                },
                child: Actions(
                  actions: {
                    _NewIntent: CallbackAction(onInvoke: (_) => _newFile()),
                    _OpenIntent: CallbackAction(onInvoke: (_) => _openFile()),
                    _SaveIntent: CallbackAction(onInvoke: (_) => _saveFile()),
                    _FindIntent:
                        CallbackAction(onInvoke: (_) => _showFindDialog()),
                    _ReplaceIntent:
                        CallbackAction(onInvoke: (_) => _showReplaceDialog()),
                    _GoToIntent:
                        CallbackAction(onInvoke: (_) => _showGoToDialog()),
                    _UndoIntent: CallbackAction(onInvoke: (_) => _undo()),
                    _RedoIntent: CallbackAction(onInvoke: (_) => _redo()),
                  },
                  child: TextField(
                    controller: _controller,
                    focusNode: _focusNode,
                    scrollController: _scrollController,
                    maxLines: null,
                    expands: true,
                    autofocus: true,
                    style: TextStyle(
                      fontFamily: _fontFamily,
                      fontSize: _fontSize,
                      height: 1.3,
                    ),
                    keyboardType: TextInputType.multiline,
                    textAlignVertical: TextAlignVertical.top,
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(horizontal: 6),
                    ),
                  ),
                ),
              ),
            ),
          ),
          _buildStatusBar(),
        ],
      ),
    );
  }

  Widget _buildMenuBar() {
    return Container(
      color: const Color(0xFFF3F3F3),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _menuButton('File', [
            _item('New', 'Ctrl+N', _newFile),
            _item('Open...', 'Ctrl+O', _openFile),
            _item('Save', 'Ctrl+S', _saveFile),
            _item('Save As...', 'Ctrl+Shift+S', _saveFileAs),
            const PopupMenuDivider(),
            _item('Exit', null, _exit),
          ]),
          _menuButton('Edit', [
            _item('Undo', 'Ctrl+Z', _undo),
            _item('Redo', 'Ctrl+Y', _redo),
            const PopupMenuDivider(),
            _item('Cut', 'Ctrl+X', _cut),
            _item('Copy', 'Ctrl+C', _copy),
            _item('Paste', 'Ctrl+V', _paste),
            _item('Delete', 'Del', _deleteSelection),
            const PopupMenuDivider(),
            _item('Find...', 'Ctrl+F', _showFindDialog),
            _item('Replace...', 'Ctrl+H', _showReplaceDialog),
            _item('Go To...', 'Ctrl+G', _showGoToDialog),
            const PopupMenuDivider(),
            _item('Select All', 'Ctrl+A', _selectAll),
          ]),
          _menuButton('Format', [
            _item(_wordWrap ? '✓ Word Wrap' : 'Word Wrap', null,
                _toggleWordWrap),
            _item('Font...', null, _showFontDialog),
          ]),
          _menuButton('View', [
            _item('Zoom In', 'Ctrl++', _zoomIn),
            _item('Zoom Out', 'Ctrl+-', _zoomOut),
            _item('Restore Default Zoom', 'Ctrl+0', _resetZoom),
          ]),
          _menuButton('Help', [
            _item('About Notepad', null, _showAbout),
          ]),
        ],
      ),
    );
  }

  PopupMenuEntry<VoidCallback> _item(
      String label, String? shortcut, VoidCallback onTap) {
    return PopupMenuItem<VoidCallback>(
      value: onTap,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 13)),
          if (shortcut != null)
            Padding(
              padding: const EdgeInsets.only(left: 24),
              child: Text(
                shortcut,
                style: const TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
        ],
      ),
    );
  }

  Widget _menuButton(String label, List<PopupMenuEntry<VoidCallback>> items) {
    return PopupMenuButton<VoidCallback>(
      tooltip: '',
      offset: const Offset(0, 32),
      itemBuilder: (ctx) => items,
      onSelected: (callback) => callback(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Text(label, style: const TextStyle(fontSize: 13)),
      ),
    );
  }

  Widget _buildStatusBar() {
    final charCount = _controller.text.length;
    return Container(
      height: 24,
      color: const Color(0xFFF3F3F3),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Text('$charCount characters',
              style: const TextStyle(fontSize: 11, color: Colors.black54)),
          const SizedBox(width: 16),
          Text('Ln $_line, Col $_column',
              style: const TextStyle(fontSize: 11, color: Colors.black54)),
          const SizedBox(width: 16),
          Text(_wordWrap ? 'Wrap: On' : 'Wrap: Off',
              style: const TextStyle(fontSize: 11, color: Colors.black54)),
          const SizedBox(width: 16),
          Text('${_fontSize.round()}pt',
              style: const TextStyle(fontSize: 11, color: Colors.black54)),
          const SizedBox(width: 16),
          const Text('UTF-8',
              style: TextStyle(fontSize: 11, color: Colors.black54)),
        ],
      ),
    );
  }
}

class _NewIntent extends Intent {
  const _NewIntent();
}

class _OpenIntent extends Intent {
  const _OpenIntent();
}

class _SaveIntent extends Intent {
  const _SaveIntent();
}

class _FindIntent extends Intent {
  const _FindIntent();
}

class _ReplaceIntent extends Intent {
  const _ReplaceIntent();
}

class _GoToIntent extends Intent {
  const _GoToIntent();
}

class _UndoIntent extends Intent {
  const _UndoIntent();
}

class _RedoIntent extends Intent {
  const _RedoIntent();
}
