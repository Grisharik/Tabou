import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/sandbox/image_info.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/file_saver.dart';
import '../common/theme.dart';
import 'picture_viewer.dart';

/// A picture in the chat: a photo in memory, or a file whose content is read
/// from the database when it is shown.
@immutable
class PictureItem {
  PictureItem.photo(ChatImage image)
      : bytes = image.bytes,
        fileId = null,
        width = image.width,
        height = image.height,
        caption = '',
        // Photos of the user are stored without a name.
        name = 'photo.${switch (imageType(image.bytes)) {
          'PNG' => 'png',
          'GIF' => 'gif',
          'WebP' => 'webp',
          _ => 'jpg',
        }}';

  PictureItem.file((String, int) id, ChatFile file)
      : bytes = null,
        fileId = id,
        width = file.width!,
        height = file.height!,
        caption = file.caption,
        name = file.name;

  final Uint8List? bytes;

  /// For [fileDataProvider].
  final (String, int)? fileId;
  final int width, height;
  final String name, caption;

  String get label => caption.isNotEmpty
      ? caption
      : fileId == null
          ? tr('Photo')
          : tr('Picture {0}', [name]);

  AsyncValue<Uint8List?> watch(WidgetRef ref) => fileId == null
      ? AsyncData(bytes)
      : ref.watch(fileDataProvider(fileId!));
}

/// "4 pictures".
String countPictures(int n) => currentLanguage == AppLanguage.ru
    ? '$n ${switch ((n % 10, n % 100)) {
        (1, != 11) => 'изображение',
        (2 || 3 || 4, < 12 || > 14) => 'изображения',
        _ => 'изображений',
      }}'
    : n == 1
        ? tr('1 picture')
        : tr('{0} pictures', [n]);

/// Fills a box with a picture, decoding no more pixels than are shown.
class PictureBox extends ConsumerWidget {
  const PictureBox(this.item,
      {required this.width, required this.height, super.key});
  final PictureItem item;
  final double width, height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = item.watch(ref);
    final Widget broken = Center(
        child: Icon(CupertinoIcons.photo, color: context.colors.secondaryText));
    // The size at which the picture covers the box.
    final scale = math.max(width / item.width, height / item.height) *
        MediaQuery.devicePixelRatioOf(context);
    return Container(
      width: width,
      height: height,
      color: context.colors.neutralBubble,
      child: switch (data.value) {
        final bytes? => Image.memory(
            bytes,
            width: width,
            height: height,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            excludeFromSemantics: true,
            cacheWidth: math
                .max(1, math.min(item.width, item.width * scale))
                .ceil(),
            errorBuilder: (_, _, _) => broken,
          ),
        _ when data.isLoading => const Center(child: CupertinoActivityIndicator()),
        _ => broken,
      },
    );
  }
}

/// The pictures of a message: one as it is, several as a pile of cards that
/// opens into a gallery.
class Pictures extends StatelessWidget {
  const Pictures(this.items,
      {this.alignEnd = false, this.spread = false, super.key});
  final List<PictureItem> items;

  /// On the user's side the cards peep out to the left.
  final bool alignEnd;

  /// Deals the cards out: for a message that has just arrived.
  final bool spread;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
      builder: (context, box) =>
          items.length == 1 ? _single(context, box) : _pile(context, box));

  Widget _single(BuildContext context, BoxConstraints box) {
    final item = items.single;
    final scale = [
      2.0, // Small pictures are not blown up beyond twice their size.
      math.min(300, box.maxWidth) / item.width,
      340 / item.height,
    ].reduce(math.min);
    return Semantics(
      button: true,
      label: item.label,
      child: GestureDetector(
        onTap: () => openPictures(context, items),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          // Very long pictures are cropped rather than shown as a line.
          child: PictureBox(item,
              width: math.max(90, item.width * scale),
              height: math.max(60, item.height * scale)),
        ),
      ),
    );
  }

  static const _shown = 4;
  static const _turn = .045, _step = 10.0;

  Widget _pile(BuildContext context, BoxConstraints box) {
    final c = context.colors;
    final cards = math.min(items.length, _shown);
    final ratio = (items.first.width / items.first.height).clamp(.72, 1.35);
    final most = math.min(230.0, box.maxWidth - 70);
    final width = ratio < 1 ? math.min(most, 280 * ratio) : most;
    final height = width / ratio;
    final sign = alignEnd ? -1 : 1;
    // Room for the corners that stick out.
    final tilt = math.sin((cards - 1) * _turn);
    final side = (cards - 1) * _step + height * tilt;
    final below = (cards - 1) * 3 + width * tilt;

    Widget card(int i, double t) => Positioned(
          left: alignEnd ? null : 0,
          right: alignEnd ? 0 : null,
          top: 0,
          child: Transform.translate(
            offset: Offset(sign * i * _step * t, i * 3 * t),
            child: Transform.rotate(
              angle: sign * i * _turn * t,
              alignment: alignEnd ? Alignment.bottomRight : Alignment.bottomLeft,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: const [
                    BoxShadow(color: Color(0x30000000), blurRadius: 8),
                  ],
                ),
                foregroundDecoration: BoxDecoration(
                  border: Border.all(color: c.separator, width: .8),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: PictureBox(items[i], width: width, height: height),
                ),
              ),
            ),
          ),
        );

    return Semantics(
      button: true,
      label: tr('{0}, open', [countPictures(items.length)]),
      excludeSemantics: true,
      onTap: () => openPictures(context, items),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => openPictures(context, items),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment:
              alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: width + side,
              height: height + below,
              child: TweenAnimationBuilder(
                tween: Tween(begin: spread ? 0.0 : 1.0, end: 1.0),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 650),
                curve: const Interval(.25, 1, curve: Curves.easeOutBack),
                builder: (context, t, _) => Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (var i = cards - 1; i >= 0; i--) card(i, t),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.photo_on_rectangle,
                      size: 15, color: c.secondaryText),
                  const SizedBox(width: 6),
                  Text(countPictures(items.length),
                      style: TextStyle(fontSize: 14, color: c.secondaryText)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
