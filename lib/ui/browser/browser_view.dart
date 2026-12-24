import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The page of the active tab. Replaced in widget tests.
final browserViewProvider =
    Provider<Widget Function(BuildContext context, String conversationId)>(
        (_) => (_, id) => _AndroidBrowserView(id));

class _AndroidBrowserView extends StatelessWidget {
  const _AndroidBrowserView(this.browser);
  final String browser;

  static const _type = 'tabou/browser_view';

  @override
  Widget build(BuildContext context) => PlatformViewLink(
        viewType: _type,
        surfaceFactory: (context, controller) => AndroidViewSurface(
          controller: controller as AndroidViewController,
          gestureRecognizers: const {
            Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
          },
          hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        ),
        onCreatePlatformView: (params) =>
            PlatformViewsService.initSurfaceAndroidView(
          id: params.id,
          viewType: _type,
          layoutDirection: TextDirection.ltr,
          creationParams: browser,
          creationParamsCodec: const StandardMessageCodec(),
          onFocus: () => params.onFocusChanged(true),
        )
              ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
              ..create(),
      );
}
