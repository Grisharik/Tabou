import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import 'pictures.dart';

/// Photos waiting in the composer, each with a remove button.
class DraftImages extends StatelessWidget {
  const DraftImages(this.images, {required this.onRemove, super.key});
  final List<ChatImage> images;
  final ValueChanged<ChatImage> onRemove;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 84,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 2),
          children: [
            for (final image in images)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: PictureBox(PictureItem.photo(image),
                          width: 72, height: 72),
                    ),
                    Positioned(
                      top: 0,
                      right: 0,
                      child: CupertinoButton(
                        padding: const EdgeInsets.all(4),
                        alignment: Alignment.topRight,
                        minimumSize: const Size(44, 44),
                        onPressed: () => onRemove(image),
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Icon(Icons.circle, size: 20, color: Colors.white),
                            Icon(CupertinoIcons.xmark_circle_fill,
                                size: 22,
                                color: Color(0xCC000000),
                                semanticLabel: tr('Remove the photo')),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      );
}
