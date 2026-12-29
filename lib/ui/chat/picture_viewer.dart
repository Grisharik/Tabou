import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../../state/file_saver.dart';
import '../common/round_button.dart';
import '../common/theme.dart';
import 'common.dart';
import 'pictures.dart';

/// Saves a file and says where it went.
Future<void> saveFile(BuildContext context, FileSaver saver, String name,
        Stream<Uint8List> data) =>
    saveFiles(context, saver, [(name, () async => data)]);

/// Saves files one after the other and says where they went.
Future<void> saveFiles(BuildContext context, FileSaver saver,
    List<(String, Future<Stream<Uint8List>?> Function())> files) async {
  final saved = <String>[];
  String? note;
  try {
    for (final (name, load) in files) {
      final data = await load();
      if (data == null) {
        throw ProviderException(tr('The file is no longer there.'));
      }
      if (await saver.save(name, data)) saved.add(name);
    }
  } on ProviderException catch (e) {
    note = e.message;
  }
  final done = switch (saved) {
    [] => null,
    [final name] => tr('Saved to Downloads: {0}', [name]),
    _ => tr('Saved to Downloads, files: {0}', [saved.length]),
  };
  note = [?done, ?note].join('\n');
  if (note.isNotEmpty && context.mounted) await showNotice(context, note);
}

/// Shows pictures full screen, with saving behind the three dots.
void openPictures(BuildContext context, List<PictureItem> items) =>
    Navigator.of(context).push(PageRouteBuilder<void>(
      opaque: false,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (_, animation, _) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: animation.drive(Tween(begin: .94, end: 1.0)
              .chain(CurveTween(curve: Curves.easeOutCubic))),
          child: _Viewer(items),
        ),
      ),
    ));

class _Viewer extends ConsumerStatefulWidget {
  const _Viewer(this.items);
  final List<PictureItem> items;
  @override
  ConsumerState<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends ConsumerState<_Viewer> {
  final _pages = PageController();
  var _index = 0;
  bool _zoomed = false;

  /// How far the picture was pulled down to close the gallery.
  double _pull = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _save(List<PictureItem> items) => saveFiles(
        context,
        ref.read(fileSaverProvider),
        [
          for (final item in items)
            (
              item.name,
              () async => item.fileId == null
                  ? Stream.value(item.bytes!)
                  : await ref
                      .read(repositoryProvider)
                      ?.openFile(item.fileId!.$1, item.fileId!.$2)
            ),
        ],
      );

  void _show(int index) => _pages.animateToPage(index,
      duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic);

  void _release(DragEndDetails d) {
    if (_pull > 110 || (d.primaryVelocity ?? 0) > 700) {
      Navigator.of(context).pop();
    } else {
      setState(() => _pull = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final many = items.length > 1;
    return Theme(
      data: buildTheme(Brightness.dark),
      child: Builder(
        builder: (context) => Material(
          color: Colors.black
              .withValues(alpha: 1 - (_pull / 500).clamp(0, .7)),
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  // A zoomed picture is moved around instead.
                  onVerticalDragUpdate: _zoomed
                      ? null
                      : (d) => setState(() =>
                          _pull = (_pull + d.delta.dy).clamp(0, 2000)),
                  onVerticalDragEnd: _zoomed ? null : _release,
                  onVerticalDragCancel:
                      _zoomed ? null : () => setState(() => _pull = 0),
                  child: Transform.translate(
                    offset: Offset(0, _pull),
                    child: PageView.builder(
                      controller: _pages,
                      physics: _zoomed
                          ? const NeverScrollableScrollPhysics()
                          : const BouncingScrollPhysics(),
                      itemCount: items.length,
                      onPageChanged: (i) => setState(() => _index = i),
                      itemBuilder: (_, i) => _Page(
                        items[i],
                        padding: many
                            ? const EdgeInsets.fromLTRB(12, 70, 12, 150)
                            : EdgeInsets.zero,
                        onZoom: (on) {
                          if (on != _zoomed) setState(() => _zoomed = on);
                        },
                      ),
                    ),
                  ),
                ),
              ),
              SafeArea(
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      RoundButton(
                        icon: const Icon(CupertinoIcons.xmark),
                        label: tr('Close'),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      if (many)
                        Text(tr('{0} of {1}', [_index + 1, items.length]),
                            style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: Colors.white)),
                      _Menu([
                        (tr('Download'), CupertinoIcons.arrow_down_to_line,
                            () => _save([items[_index]])),
                        if (many)
                          (tr('Download all'), CupertinoIcons.square_arrow_down_on_square,
                              () => _save(items)),
                      ]),
                    ],
                  ),
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: IgnorePointer(
                  ignoring: _zoomed,
                  child: AnimatedOpacity(
                    opacity: _zoomed || _pull > 0 ? 0 : 1,
                    duration: const Duration(milliseconds: 150),
                    child: SafeArea(
                      top: false,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (items[_index].caption case final text
                              when text.isNotEmpty)
                            Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(24, 8, 24, 12),
                              child: Text(text,
                                  textAlign: TextAlign.center,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 16,
                                      height: 1.3,
                                      color: Color(0xFFD0D0D4))),
                            ),
                          if (many) _Strip(items, _index, onTap: _show),
                          const SizedBox(height: 12),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Menu extends StatelessWidget {
  const _Menu(this.items);
  final List<(String, IconData, VoidCallback)> items;

  @override
  Widget build(BuildContext context) => GlassMenu(
        autoAdjustToScreen: true,
        menuWidth: 220,
        triggerBuilder: (context, toggle) => RoundButton(
          icon: const Icon(CupertinoIcons.ellipsis),
          label: tr('Actions'),
          onPressed: toggle,
        ),
        items: [
          for (final (title, icon, onTap) in items)
            GlassMenuItem(
              title: title,
              icon: Icon(icon),
              iconColor: Colors.white,
              titleStyle: const TextStyle(fontSize: 17, color: Colors.white),
              onTap: onTap,
            ),
        ],
      );
}

/// One picture that can be zoomed, also with a double tap.
class _Page extends ConsumerStatefulWidget {
  const _Page(this.item, {required this.padding, required this.onZoom});
  final PictureItem item;
  final EdgeInsets padding;
  final ValueChanged<bool> onZoom;
  @override
  ConsumerState<_Page> createState() => _PageState();
}

class _PageState extends ConsumerState<_Page> {
  final _view = TransformationController();
  Offset _tap = Offset.zero;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _view.addListener(() {
      final zoomed = _view.value.getMaxScaleOnAxis() > 1.02;
      if (zoomed == _zoomed) return;
      setState(() => _zoomed = zoomed);
      widget.onZoom(zoomed);
    });
  }

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  void _toggle() {
    const zoom = 2.5;
    _view.value = _zoomed
        ? Matrix4.identity()
        : (Matrix4.identity()
          ..translateByDouble(
              -_tap.dx * (zoom - 1), -_tap.dy * (zoom - 1), 0, 1)
          ..scaleByDouble(zoom, zoom, 1, 1));
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.item.watch(ref);
    return GestureDetector(
      onDoubleTapDown: (d) => _tap = d.localPosition,
      onDoubleTap: _toggle,
      child: InteractiveViewer(
        transformationController: _view,
        maxScale: 6,
        // Otherwise it would compete with turning the page.
        panEnabled: _zoomed,
        child: SizedBox.expand(
          child: Padding(
            padding: widget.padding + MediaQuery.paddingOf(context),
            child: Center(
              child: switch (data.value) {
                final bytes? => ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.memory(bytes,
                        fit: BoxFit.contain,
                        semanticLabel: widget.item.label,
                        errorBuilder: (_, _, _) => const _Broken()),
                  ),
                _ when data.isLoading =>
                  const CupertinoActivityIndicator(color: Colors.white),
                _ => const _Broken(),
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _Broken extends StatelessWidget {
  const _Broken();
  @override
  Widget build(BuildContext context) => Icon(CupertinoIcons.photo,
      size: 48, color: Colors.white54, semanticLabel: tr('Could not show it'));
}

/// Small pictures to choose from; the current one stays in the middle.
class _Strip extends StatefulWidget {
  const _Strip(this.items, this.index, {required this.onTap});
  final List<PictureItem> items;
  final int index;
  final ValueChanged<int> onTap;
  @override
  State<_Strip> createState() => _StripState();
}

class _StripState extends State<_Strip> {
  static const _size = 54.0, _gap = 8.0;
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(_Strip old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index && _scroll.hasClients) {
      _scroll.animateTo(widget.index * (_size + _gap),
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        height: _size,
        child: LayoutBuilder(
          builder: (context, box) => ListView.separated(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding:
                EdgeInsets.symmetric(horizontal: (box.maxWidth - _size) / 2),
            itemCount: widget.items.length,
            separatorBuilder: (_, _) => const SizedBox(width: _gap),
            itemBuilder: (_, i) {
              final current = i == widget.index;
              return Semantics(
                button: true,
                selected: current,
                label: tr('Picture {0} of {1}', [i + 1, widget.items.length]),
                child: GestureDetector(
                  onTap: () => widget.onTap(i),
                  child: AnimatedOpacity(
                    opacity: current ? 1 : .5,
                    duration: const Duration(milliseconds: 200),
                    child: Container(
                      foregroundDecoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            width: 2,
                            color:
                                current ? Colors.white : Colors.transparent),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: PictureBox(widget.items[i],
                            width: _size, height: _size),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
}
