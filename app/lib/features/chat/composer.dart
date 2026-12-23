import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/file_icons.dart';
import '../../core/storage.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'chat_controller.dart';
import 'device_files.dart';
import '../../core/host.dart';
import '../../core/app_icons.dart';

/// Claude Code–style composer: attachments, text, then a toolbar with attach, mode, model/effort
/// and send. Typing `@name` searches project files and attaches the pick. The attach menu also
/// takes photos, camera shots and files from the phone, and clipboard images can be pasted.
class Composer extends StatefulWidget {
  const Composer({super.key, required this.chat, required this.controller, required this.busy, required this.sending, required this.onSend, required this.onStop, this.disabledReason});
  final ChatController chat;
  final TextEditingController controller;
  final bool busy;
  final bool sending;
  final Future<bool> Function(List<Attachment> files, List<Upload> uploads) onSend;
  final VoidCallback onStop;
  final String? disabledReason;

  @override
  State<Composer> createState() => _ComposerState();
}

final _mentionRe = RegExp(r'(^|\s)@([^\s@]*)$');

class _ComposerState extends State<Composer> with WidgetsBindingObserver {
  final _focus = FocusNode();
  final _files = <Attachment>[];
  final _uploads = <Upload>[];
  List<Attachment> _suggest = const [];
  Timer? _debounce;
  int _searchGen = 0;
  /// The image on the clipboard, if any.
  int? _clipImage;
  bool get _clipHasImage => _clipImage != null;

  /// The last clipboard image pasted, so it isn't offered again (in any chat, or after a restart).
  static int? _clipPasted;

  /// The paste button was dismissed. It stays away until the clipboard stops holding an image:
  /// the image's id alone isn't enough, since iOS can change it without a new copy.
  static bool _clipDismissed = false;
  static Future<void>? _clipLoaded;

  static Future<void> _loadClipOffer() async {
    try {
      final (pasted, dismissed) = await Prefs.clipOffer();
      _clipPasted = pasted;
      _clipDismissed = dismissed;
    } catch (_) {
      // Offer it again rather than fail.
    }
  }

  void _clipHandled({bool dismissed = false}) {
    setState(() {
      if (dismissed) {
        _clipDismissed = true;
      } else {
        _clipPasted = _clipImage;
      }
    });
    Prefs.setClipOffer(_clipPasted, _clipDismissed).ignore();
  }

  /// The composer the iOS keyboard pastes images into: the last one focused.
  static _ComposerState? _keyboardOwner;

  void _releaseKeyboard() {
    if (_keyboardOwner != this) return;
    _keyboardOwner = null;
    acceptKeyboardImages(false);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _focus.addListener(() {
      setState(() {});
      if (_focus.hasFocus) {
        _keyboardOwner = this;
        onKeyboardImage(_onKeyboardImage);
        acceptKeyboardImages(true);
        _checkClipboard();
      } else {
        _releaseKeyboard();
      }
    });
    widget.controller.addListener(_onText);
    _checkClipboard();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_onText);
    _debounce?.cancel();
    _releaseKeyboard();
    _focus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back from another app is when the clipboard usually changed.
    if (state == AppLifecycleState.resumed) _checkClipboard();
  }

  Future<void> _checkClipboard() async {
    await (_clipLoaded ??= _loadClipOffer());
    final id = await clipboardImageId();
    if (id == null && _clipDismissed) {
      _clipDismissed = false;
      Prefs.setClipOffer(_clipPasted, false).ignore();
    }
    if (mounted && id != _clipImage) setState(() => _clipImage = id);
  }

  /// Adds phone files, enforcing the per-message limits; reports what didn't fit.
  void _addUploads(Iterable<Upload> ups) {
    var bytes = _uploads.fold<int>(0, (a, u) => a + u.bytes.length);
    String? problem;
    for (final u in ups) {
      final images = _uploads.where((x) => x.isImage).length;
      final others = _uploads.length - images;
      if (u.isImage && images >= maxImages) {
        problem = 'At most $maxImages images per message';
      } else if (!u.isImage && others >= maxOtherUploads) {
        problem = 'At most $maxOtherUploads files per message';
      } else if (bytes + u.bytes.length > maxMessageBytes) {
        problem = 'Attachments are limited to 11 MB per message';
      } else {
        _uploads.add(u);
        bytes += u.bytes.length;
      }
    }
    setState(() {});
    if (problem != null) showError(context, problem);
  }

  /// Runs a picker and attaches what it returns; cancelling is silent, failures show a snackbar.
  Future<void> _pick(Future<List<Upload>> Function() pick) async {
    try {
      final ups = await pick();
      if (mounted && ups.isNotEmpty) _addUploads(ups);
    } on PlatformException catch (e) {
      if (mounted) showError(context, _pickerError(e));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  static String _pickerError(PlatformException e) {
    final code = e.code.toLowerCase();
    if (code.contains('camera_access') || code.contains('photo_access') || code.contains('denied')) {
      return 'Rift needs permission for this. You can allow it in Settings.';
    }
    if (code.contains('no_available_camera')) return 'No camera available';
    return e.message ?? 'Could not attach the file';
  }

  Future<void> _pasteImage() async {
    _clipHandled();
    await _pick(() async {
      final u = await pasteImage();
      if (u == null) throw UploadError('No image on the clipboard');
      return [u];
    });
    _checkClipboard();
  }

  /// The iOS keyboard's own "paste image" suggestion.
  void _onKeyboardImage(Future<Upload> Function() read) {
    if (!mounted) return;
    _clipHandled();
    _pick(() async => [await read()]);
  }

  Future<void> _onKeyboardContent(KeyboardInsertedContent c) => _pick(() async {
    final u = await fromKeyboard(c);
    return [?u];
  });

  /// The `@query` right before the cursor, if any.
  RegExpMatch? _mention() {
    final v = widget.controller.value;
    final cursor = v.selection.isValid ? v.selection.baseOffset : v.text.length;
    if (cursor < 0 || cursor > v.text.length || !widget.chat.filesAllowed) return null;
    return _mentionRe.firstMatch(v.text.substring(0, cursor));
  }

  void _onText() {
    final m = _mention();
    _debounce?.cancel();
    if (m == null) {
      if (_suggest.isNotEmpty) setState(() => _suggest = const []);
      return;
    }
    final gen = ++_searchGen;
    _debounce = Timer(const Duration(milliseconds: 120), () async {
      try {
        final r = await widget.chat.searchFiles(m.group(2)!);
        if (mounted && gen == _searchGen) setState(() => _suggest = r.take(8).toList());
      } catch (_) {}
    });
  }

  void _pickMention(Attachment a) {
    final m = _mention();
    final c = widget.controller;
    if (m != null) {
      final start = m.start + m.group(1)!.length;
      final cursor = m.end;
      final text = c.text.replaceRange(start, cursor, '');
      c.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: start),
      );
    }
    _addFile(a);
    setState(() => _suggest = const []);
  }

  void _addFile(Attachment a) {
    if (!_files.contains(a) && _files.length < 10) setState(() => _files.add(a));
  }

  Future<void> _send() async {
    if (await widget.onSend(List.of(_files), List.of(_uploads)) && mounted) {
      setState(() {
        _files.clear();
        _uploads.clear();
      });
    }
  }

  Future<void> _openAttachMenu() async {
    await _checkClipboard();
    if (!mounted) return;
    final choice = await showModalBottomSheet<_AttachSource>(
      context: context,
      useSafeArea: true,
      builder: (_) => _AttachSheet(clipHasImage: _clipHasImage, projectFiles: widget.chat.filesAllowed),
    );
    if (!mounted) return;
    switch (choice) {
      case _AttachSource.project:
        await _openFilePicker();
      case _AttachSource.photos:
        final room = maxImages - _uploads.where((u) => u.isImage).length;
        if (room <= 0) {
          showError(context, 'At most $maxImages images per message');
          return;
        }
        await _pick(() => pickPhotos(limit: room));
      case _AttachSource.camera:
        await _pick(() async => [?await takePhoto()]);
      case _AttachSource.files:
        await _pick(pickDeviceFiles);
      case _AttachSource.paste:
        await _pasteImage();
      case null:
        break;
    }
  }

  /// The text field's long-press menu, plus "Paste image" when the clipboard holds one.
  Widget _contextMenu(BuildContext context, EditableTextState state) {
    final items = state.contextMenuButtonItems;
    if (_clipHasImage && widget.disabledReason == null) {
      final at = items.indexWhere((i) => i.type == ContextMenuButtonType.paste);
      items.insert(
        at < 0 ? items.length : at + 1,
        ContextMenuButtonItem(
          label: 'Paste image',
          onPressed: () {
            state.hideToolbar();
            _pasteImage();
          },
        ),
      );
    }
    return AdaptiveTextSelectionToolbar.buttonItems(anchors: state.contextMenuAnchors, buttonItems: items);
  }

  Future<void> _openFilePicker() async {
    final picked = await showModalBottomSheet<List<Attachment>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _FilePickerSheet(chat: widget.chat, already: _files),
    );
    for (final a in picked ?? const <Attachment>[]) {
      _addFile(a);
    }
  }

  Future<void> _cycleMode() async {
    try {
      await widget.chat.cycleMode();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _openCommands() async {
    final cmd = await showModalBottomSheet<SlashCommand>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _CommandSheet(chat: widget.chat),
    );
    if (cmd == null) return;
    _insertCommand(widget.controller, cmd);
    _focus.requestFocus();
  }

  Future<void> _openModelSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _ModelSheet(chat: widget.chat),
    );
  }

  Future<void> _openModeSheet() async {
    final mode = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (_) => _ModeSheet(current: widget.chat.permissionMode),
    );
    if (mode != null && mode != widget.chat.permissionMode) {
      await widget.chat.configure(mode: mode).catchError((Object e) {
        if (mounted) showError(context, e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final enabled = w.disabledReason == null;
    // Taps anywhere in the composer (toolbar, suggestions) keep the keyboard; taps outside close it.
    return TextFieldTapRegion(
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedSize(
                duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topLeft,
                child: enabled && _focus.hasFocus && _clipHasImage && !_clipDismissed && _clipImage != _clipPasted
                    ? _PasteImageChip(onPaste: _pasteImage, onDismiss: () => _clipHandled(dismissed: true))
                    : const SizedBox(width: double.infinity),
              ),
              if (_suggest.isNotEmpty) _Suggestions(items: _suggest, onPick: _pickMention),
              _SlashSuggestions(controller: w.controller, chat: w.chat),
              AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                decoration: BoxDecoration(
                  color: RiftColors.panel,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _focus.hasFocus ? Color.lerp(RiftColors.border, RiftColors.accent, 0.7)! : RiftColors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_files.isNotEmpty || _uploads.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            for (final u in _uploads) UploadChip(upload: u, onRemove: () => setState(() => _uploads.remove(u))),
                            for (final f in _files) FileChip(file: f, onRemove: () => setState(() => _files.remove(f))),
                          ],
                        ),
                      ),
                    TextField(
                      controller: w.controller,
                      focusNode: _focus,
                      enabled: enabled,
                      minLines: 1,
                      maxLines: 6,
                      style: const TextStyle(fontSize: 15.5, height: 1.4),
                      textCapitalization: TextCapitalization.sentences,
                      onTapOutside: (_) => _focus.unfocus(),
                      onTap: _checkClipboard,
                      contextMenuBuilder: _contextMenu,
                      contentInsertionConfiguration: ContentInsertionConfiguration(allowedMimeTypes: keyboardMimeTypes, onContentInserted: _onKeyboardContent),
                      decoration: InputDecoration(
                        hintText: w.disabledReason ?? 'Ask Claude… @ to attach files',
                        hintStyle: const TextStyle(color: RiftColors.textDim),
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
                      ),
                    ),
                    const Divider(height: 1, thickness: 1, color: RiftColors.border),
                    ListenableBuilder(
                      listenable: Listenable.merge([w.controller, w.chat]),
                      builder: (context, _) {
                        final hasText = w.controller.text.trim().isNotEmpty || _uploads.isNotEmpty || _files.isNotEmpty;
                        final canSend = hasText && enabled && !w.sending;
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(4, 6, 8, 6),
                          child: Row(
                            children: [
                              _ToolbarIcon(icon: AppIcons.plus, tooltip: 'Attach', onTap: enabled ? _openAttachMenu : null),
                              _ToolbarIcon(icon: AppIcons.plus, glyph: const _SlashGlyph(), tooltip: 'Slash commands', onTap: enabled ? _openCommands : null),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: _ModelChip(label: w.chat.modelLabel, effort: w.chat.effort, onTap: enabled ? _openModelSheet : null),
                                ),
                              ),
                              const SizedBox(width: 4),
                              _ModeChip(mode: w.chat.permissionMode, onTap: enabled ? _openModeSheet : null, onLongPress: enabled ? _cycleMode : null),
                              const SizedBox(width: 6),
                              if (w.busy)
                                SquareButton(
                                  onTap: w.onStop,
                                  color: RiftColors.text,
                                  child: const AppIcon(AppIcons.stop, size: 18, color: RiftColors.bg),
                                ),
                              if (w.busy && hasText) const SizedBox(width: 6),
                              if (!w.busy || hasText)
                                SquareButton(
                                  onTap: canSend ? _send : null,
                                  color: canSend ? RiftColors.accent : RiftColors.border,
                                  child: w.sending
                                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                      : AppIcon(AppIcons.send, size: 17, color: canSend ? Colors.white : RiftColors.textDim),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Offers the copied image right above the keyboard, so it takes one tap instead of a long press.
class _PasteImageChip extends StatelessWidget {
  const _PasteImageChip({required this.onPaste, required this.onDismiss});
  final VoidCallback onPaste;
  final VoidCallback onDismiss;
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Color.alphaBlend(RiftColors.accentSoft, RiftColors.sidebar),
        shape: StadiumBorder(side: BorderSide(color: RiftColors.accent.withValues(alpha: 0.6))),
        clipBehavior: Clip.antiAlias,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          InkWell(
            onTap: onPaste,
            child: const Padding(
              padding: EdgeInsets.fromLTRB(14, 10, 8, 10),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                AppIcon(AppIcons.image, size: 18, color: RiftColors.accentText),
                SizedBox(width: 8),
                Text('Paste copied image', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
              ]),
            ),
          ),
          Semantics(
            button: true,
            label: 'Dismiss',
            child: InkWell(
              onTap: onDismiss,
              child: const Padding(padding: EdgeInsets.fromLTRB(6, 11, 12, 11), child: AppIcon(AppIcons.close, size: 16, color: RiftColors.textDim)),
            ),
          ),
        ]),
      ),
    ),
  );
}

// ---- toolbar pieces -------------------------------------------------------------------------

class _ToolbarIcon extends StatelessWidget {
  const _ToolbarIcon({required this.icon, required this.tooltip, required this.onTap, this.glyph});
  final AppIconData icon;
  final Widget? glyph;
  final String tooltip;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    visualDensity: VisualDensity.compact,
    icon: glyph ?? AppIcon(icon, size: 21, color: RiftColors.textDim),
    onPressed: onTap,
  );
}

/// A slash in a rounded square: the "commands" toolbar glyph.
class _SlashGlyph extends StatelessWidget {
  const _SlashGlyph();
  @override
  Widget build(BuildContext context) => Container(
    width: 18,
    height: 18,
    decoration: BoxDecoration(
      border: Border.all(color: RiftColors.textDim, width: 1.5),
      borderRadius: BorderRadius.circular(3.5),
    ),
    alignment: Alignment.center,
    child: const Text(
      '/',
      style: TextStyle(fontSize: 12, height: 1, fontWeight: FontWeight.w600, color: RiftColors.textDim),
    ),
  );
}

AppIconData modeIcon(String m) => switch (m) {
  'acceptEdits' => AppIcons.shield,
  'auto' => AppIcons.bolt,
  'plan' => AppIcons.map,
  _ => AppIcons.handStop,
};

class _ModeChip extends StatelessWidget {
  const _ModeChip({required this.mode, required this.onTap, this.onLongPress});
  final String mode;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  @override
  Widget build(BuildContext context) {
    final on = mode != 'default';
    return Tooltip(
      message: '${modeLabel(mode)} · long-press to cycle',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(7),
          child: AppIcon(modeIcon(mode), size: 20, color: on ? RiftColors.secondary : RiftColors.textDim, semanticLabel: modeLabel(mode)),
        ),
      ),
    );
  }
}

class _ModelChip extends StatelessWidget {
  const _ModelChip({required this.label, required this.effort, required this.onTap});
  final String label;
  final String? effort;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Material(
    color: RiftColors.border.withValues(alpha: 0.7),
    shape: const StadiumBorder(),
    child: InkWell(
      customBorder: const StadiumBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: RiftColors.text),
              ),
            ),
            const SizedBox(width: 5),
            Text(effortLabel(effort), style: const TextStyle(fontSize: 13.5, color: RiftColors.textDim)),
          ],
        ),
      ),
    ),
  );
}

class SquareButton extends StatelessWidget {
  const SquareButton({super.key, required this.onTap, required this.color, required this.child});
  final VoidCallback? onTap;
  final Color color;
  final Widget child;
  @override
  Widget build(BuildContext context) => Material(
    color: color,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    child: InkWell(
      customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      onTap: onTap,
      child: SizedBox(width: 34, height: 34, child: Center(child: child)),
    ),
  );
}

/// Attached file pill, also used under sent user messages (read-only when [onRemove] is null).
class FileChip extends StatelessWidget {
  const FileChip({super.key, required this.file, this.onRemove});
  final Attachment file;
  final VoidCallback? onRemove;
  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.fromLTRB(8, 4, onRemove == null ? 9 : 4, 4),
    decoration: BoxDecoration(
      color: RiftColors.accentSoft,
      borderRadius: BorderRadius.circular(7),
      border: Border.all(color: RiftColors.accent.withValues(alpha: 0.35)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        FileIconView(_base(file.path), size: 14, dir: file.dir, fallback: AppIcon(file.dir ? AppIcons.folder : AppIcons.fileText, size: 14, color: RiftColors.secondary)),
        const SizedBox(width: 5),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 200),
          child: Text(
            file.label,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontFamily: monoFont, fontSize: 12, color: RiftColors.secondary),
          ),
        ),
        if (onRemove != null)
          InkWell(
            onTap: onRemove,
            customBorder: const CircleBorder(),
            child: const Padding(
              padding: EdgeInsets.all(2),
              child: AppIcon(AppIcons.close, size: 14, color: RiftColors.textDim),
            ),
          ),
      ],
    ),
  );
}

/// A file from the phone: a thumbnail for images, a name pill otherwise.
class UploadChip extends StatelessWidget {
  const UploadChip({super.key, required this.upload, this.onRemove});
  final Upload upload;
  final VoidCallback? onRemove;
  @override
  Widget build(BuildContext context) {
    final remove = onRemove == null
        ? null
        : InkWell(
            onTap: onRemove,
            customBorder: const CircleBorder(),
            child: const Padding(
              padding: EdgeInsets.all(2),
              child: AppIcon(AppIcons.close, size: 14, color: RiftColors.textDim),
            ),
          );
    if (upload.isImage) {
      return Stack(
        clipBehavior: Clip.none,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: Image.memory(upload.bytes, width: 52, height: 52, fit: BoxFit.cover, cacheWidth: 156, semanticLabel: upload.name, gaplessPlayback: true),
          ),
          if (remove != null)
            Positioned(
              top: -6,
              right: -6,
              child: Material(color: RiftColors.panel, shape: const CircleBorder(side: BorderSide(color: RiftColors.border)), child: remove),
            ),
        ],
      );
    }
    return AttachmentPill(icon: upload.mediaType == 'application/pdf' ? AppIcons.filePdf : AppIcons.file, label: upload.name, trailing: remove);
  }
}

/// Read-only pill for things attached to a sent message (phone files, an image count).
class AttachmentPill extends StatelessWidget {
  const AttachmentPill({super.key, required this.icon, required this.label, this.trailing});
  final AppIconData icon;
  final String label;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.fromLTRB(8, 4, trailing == null ? 9 : 4, 4),
    decoration: BoxDecoration(
      color: RiftColors.border.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(7),
      border: Border.all(color: RiftColors.border),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIcon(icon, size: 14, color: RiftColors.textDim),
        const SizedBox(width: 5),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 200),
          child: Text(label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: RiftColors.text)),
        ),
        ?trailing,
      ],
    ),
  );
}

enum _AttachSource { project, photos, camera, files, paste }

class _AttachSheet extends StatelessWidget {
  const _AttachSheet({required this.clipHasImage, this.projectFiles = true});
  final bool clipHasImage;
  /// False in a free chat (no project to pick files from).
  final bool projectFiles;
  @override
  Widget build(BuildContext context) {
    Widget tile(_AttachSource s, AppIconData icon, String title, String subtitle) => ListTile(
      leading: AppIcon(icon, color: RiftColors.textDim),
      title: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
      onTap: () => Navigator.pop(context, s),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SheetTitle('ATTACH'),
        if (projectFiles) tile(_AttachSource.project, AppIcons.folder, 'Project files', 'Files and folders on your ${Host.word}'),
        tile(_AttachSource.photos, AppIcons.gallery, 'Photos', 'Screenshots and pictures from this phone'),
        tile(_AttachSource.camera, AppIcons.camera, 'Camera', 'Take a photo'),
        tile(_AttachSource.files, AppIcons.fileUp, 'Files on this phone', 'Images, PDFs and text files'),
        if (clipHasImage) tile(_AttachSource.paste, AppIcons.paste, 'Paste image', 'The image on your clipboard'),
        const SizedBox(height: 12),
      ],
    );
  }
}

// ---- suggestions ----------------------------------------------------------------------------

class _Suggestions extends StatelessWidget {
  const _Suggestions({required this.items, required this.onPick});
  final List<Attachment> items;
  final void Function(Attachment) onPick;
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 6),
    constraints: const BoxConstraints(maxHeight: 240),
    decoration: BoxDecoration(
      color: RiftColors.sidebar,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: RiftColors.border),
    ),
    clipBehavior: Clip.antiAlias,
    child: ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(vertical: 4),
      children: [for (final a in items) FileRow(file: a, onTap: () => onPick(a))],
    ),
  );
}

class FileRow extends StatelessWidget {
  const FileRow({super.key, required this.file, required this.onTap, this.selected = false});
  final Attachment file;
  final VoidCallback onTap;
  final bool selected;
  @override
  Widget build(BuildContext context) {
    final i = file.path.lastIndexOf('/');
    final dir = i > 0 ? file.path.substring(0, i) : '';
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          children: [
            FileIconView(_base(file.path), size: 17, dir: file.dir, fallback: AppIcon(file.dir ? AppIcons.folder : AppIcons.fileText, size: 17, color: selected ? RiftColors.secondary : RiftColors.textDim)),
            const SizedBox(width: 10),
            Text(
              file.name,
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: selected ? RiftColors.secondary : RiftColors.text),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                dir,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: RiftColors.textDim),
              ),
            ),
            if (selected) const AppIcon(AppIcons.check, size: 18, color: RiftColors.secondary),
          ],
        ),
      ),
    );
  }
}

/// Replaces the whole input with `/name ` (keeping nothing else: commands start the prompt).
void _insertCommand(TextEditingController c, SlashCommand cmd) {
  final text = '/${cmd.name} ';
  c.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
}

/// Inline command list while the input is `/something` (no space yet).
class _SlashSuggestions extends StatelessWidget {
  const _SlashSuggestions({required this.controller, required this.chat});
  final TextEditingController controller;
  final ChatController chat;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, chat]),
    builder: (context, _) {
      final t = controller.text;
      if (!t.startsWith('/') || t.contains(RegExp(r'\s'))) return const SizedBox.shrink();
      if (chat.commands.isEmpty) {
        chat.loadCommands();
        return const SizedBox.shrink();
      }
      final matches = chat.matchCommands(t.substring(1), limit: 8);
      if (matches.isEmpty) return const SizedBox.shrink();
      return Container(
        margin: const EdgeInsets.only(bottom: 6),
        constraints: const BoxConstraints(maxHeight: 260),
        decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(12), border: Border.all(color: RiftColors.border)),
        clipBehavior: Clip.antiAlias,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 4),
          children: [for (final c in matches) CommandRow(command: c, onTap: () => _insertCommand(controller, c))],
        ),
      );
    },
  );
}

class CommandRow extends StatelessWidget {
  const CommandRow({super.key, required this.command, required this.onTap});
  final SlashCommand command;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: '/${command.name}', style: const TextStyle(fontFamily: monoFont, fontSize: 13.5, fontWeight: FontWeight.w600, color: RiftColors.secondary)),
                if (command.argumentHint.isNotEmpty) TextSpan(text: ' ${command.argumentHint}', style: const TextStyle(fontFamily: monoFont, fontSize: 12.5, color: RiftColors.textDim)),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (command.description.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(command.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim, height: 1.3)),
          ],
        ],
      ),
    ),
  );
}

class _CommandSheet extends StatefulWidget {
  const _CommandSheet({required this.chat});
  final ChatController chat;
  @override
  State<_CommandSheet> createState() => _CommandSheetState();
}

class _CommandSheetState extends State<_CommandSheet> {
  final _q = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.chat.loadCommands();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.75,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('Commands', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              controller: _q,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(hintText: 'Search commands and skills', prefixIcon: AppIcon(AppIcons.search, size: 20)),
            ),
          ),
          const Divider(),
          Expanded(
            child: ListenableBuilder(
              listenable: widget.chat,
              builder: (context, _) {
                if (widget.chat.commands.isEmpty) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
                final list = widget.chat.matchCommands(_q.text.trim().replaceFirst(RegExp('^/'), ''), limit: 500);
                if (list.isEmpty) return const Center(child: Text('No matching commands', style: TextStyle(color: RiftColors.textDim)));
                return ListView(children: [for (final c in list) CommandRow(command: c, onTap: () => Navigator.pop(context, c))]);
              },
            ),
          ),
        ],
      ),
    ),
  );
}

// ---- sheets ---------------------------------------------------------------------------------

class _SheetTitle extends StatelessWidget {
  const _SheetTitle(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
    child: Text(
      text,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: RiftColors.textDim, letterSpacing: 0.3),
    ),
  );
}

class _ModeSheet extends StatelessWidget {
  const _ModeSheet({required this.current});
  final String current;
  static const _desc = {
    'default': 'Claude asks before editing files or running commands.',
    'acceptEdits': 'Claude edits files without asking. Commands still need approval.',
    'auto': 'Claude runs actions a safety check approves and pauses for your OK on anything risky.',
    'plan': 'Claude explores and proposes a plan without changing anything.',
  };
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const _SheetTitle('MODE'),
      for (final m in permissionModes) _OptionTile(icon: modeIcon(m), title: modeLabel(m), subtitle: _desc[m]!, selected: m == current, onTap: () => Navigator.pop(context, m)),
      const SizedBox(height: 12),
    ],
  );
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({required this.title, required this.subtitle, required this.selected, required this.onTap, this.icon});
  final AppIconData? icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
    child: Material(
      color: selected ? RiftColors.accentSoft : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              if (icon != null) ...[AppIcon(icon, size: 20, color: selected ? RiftColors.secondary : RiftColors.textDim), const SizedBox(width: 12)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: selected ? RiftColors.secondary : RiftColors.text),
                    ),
                    if (subtitle.isNotEmpty) ...[const SizedBox(height: 2), Text(subtitle, style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim, height: 1.35))],
                  ],
                ),
              ),
              if (selected) const AppIcon(AppIcons.check, size: 20, color: RiftColors.secondary),
            ],
          ),
        ),
      ),
    ),
  );
}

class _ModelSheet extends StatefulWidget {
  const _ModelSheet({required this.chat});
  final ChatController chat;
  @override
  State<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends State<_ModelSheet> {
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.chat.loadModels().catchError((Object e) {
      if (mounted) setState(() => _error = e);
    });
  }

  Future<void> _apply({String? model, String? effort, bool clearEffort = false}) async {
    setState(() => _busy = true);
    try {
      // No confirmation toast: it covered the composer. The effort chip updates from the agent's reply.
      await widget.chat.configure(model: model, effort: effort, clearEffort: clearEffort);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.chat,
    builder: (context, _) {
      final c = widget.chat;
      final current = c.currentModel;
      final efforts = current?.efforts ?? const <String>[];
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(child: _SheetTitle('MODEL')),
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.only(right: 20, bottom: 8),
                    child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
              ],
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text('Could not load models: $_error', style: const TextStyle(color: RiftColors.error)),
              )
            else if (c.models.isEmpty)
              const Padding(
                padding: EdgeInsets.all(28),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final m in c.models)
                      _OptionTile(
                        title: m.name,
                        subtitle: m.description,
                        selected: identical(m, current),
                        onTap: _busy ? () {} : () => _apply(model: m.value),
                      ),
                  ],
                ),
              ),
            if (efforts.isNotEmpty) ...[
              const Divider(height: 24),
              const _SheetTitle('EFFORT'),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final e in <String?>[null, ...efforts])
                      ChoiceChip(
                        label: Text(effortLabel(e)),
                        selected: c.effort == e,
                        showCheckmark: false,
                        labelStyle: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: c.effort == e ? RiftColors.secondary : RiftColors.text),
                        onSelected: _busy ? null : (_) => _apply(effort: e, clearEffort: e == null),
                      ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 4, 20, 0),
                child: Text('Higher effort thinks longer and uses more of your plan. Auto uses the model default.', style: TextStyle(fontSize: 12, color: RiftColors.textDim)),
              ),
            ],
            const SizedBox(height: 16),
          ],
        ),
      );
    },
  );
}

class _FilePickerSheet extends StatefulWidget {
  const _FilePickerSheet({required this.chat, required this.already});
  final ChatController chat;
  final List<Attachment> already;
  @override
  State<_FilePickerSheet> createState() => _FilePickerSheetState();
}

class _FilePickerSheetState extends State<_FilePickerSheet> {
  final _q = TextEditingController();
  final _picked = <Attachment>[];
  List<Attachment> _results = const [];
  Timer? _debounce;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _search('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  void _search(String q) {
    _debounce?.cancel();
    final gen = ++_gen;
    _debounce = Timer(const Duration(milliseconds: 120), () async {
      try {
        final r = await widget.chat.searchFiles(q);
        if (mounted && gen == _gen) setState(() => _results = r);
      } catch (e) {
        if (mounted) showError(context, e);
      }
    });
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.75,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                const Text('Attach files', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                const Spacer(),
                FilledButton(onPressed: _picked.isEmpty ? null : () => Navigator.pop(context, _picked), child: Text(_picked.isEmpty ? 'Attach' : 'Attach ${_picked.length}')),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              controller: _q,
              autofocus: true,
              onChanged: _search,
              decoration: const InputDecoration(hintText: 'Search files and folders', prefixIcon: AppIcon(AppIcons.search, size: 20)),
            ),
          ),
          const Divider(),
          Expanded(
            child: ListView(
              children: [
                for (final a in _results)
                  FileRow(file: a, selected: _picked.contains(a) || widget.already.contains(a), onTap: () => setState(() => _picked.contains(a) ? _picked.remove(a) : _picked.add(a))),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// Last path segment (file or folder name) for its icon.
String _base(String p) => p.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).lastOrNull ?? p;
