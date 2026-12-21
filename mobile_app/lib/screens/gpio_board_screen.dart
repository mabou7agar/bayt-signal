import 'package:flutter/material.dart';

import '../core/app_strings.dart';

class GpioBoardScreen extends StatefulWidget {
  const GpioBoardScreen({super.key});

  @override
  State<GpioBoardScreen> createState() => _GpioBoardScreenState();
}

class _GpioBoardScreenState extends State<GpioBoardScreen> {
  static const _maxScale = 6.0;
  static const _zoomStep = 1.5;
  final _transform = TransformationController();
  final _viewer = GlobalKey();

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _fit() {
    _transform.value = Matrix4.identity();
  }

  void _zoom(double factor) {
    final size = _viewer.currentContext?.size;
    if (size == null || size.isEmpty) return;

    final scale =
        (_transform.value.getMaxScaleOnAxis() * factor)
            .clamp(1.0, _maxScale)
            .toDouble();
    if (scale == 1) {
      _fit();
      return;
    }

    final center = size.center(Offset.zero);
    final point = _transform.toScene(center);
    final offset = center - point * scale;
    final x = offset.dx.clamp(size.width * (1 - scale), 0.0).toDouble();
    final y = offset.dy.clamp(size.height * (1 - scale), 0.0).toDouble();
    _transform.value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(x, y, 0);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('GPIO board'))),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(
                context.tr(
                  'Pinch to zoom and drag to move around the diagram.',
                ),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            Expanded(
              child: InteractiveViewer(
                key: _viewer,
                transformationController: _transform,
                maxScale: _maxScale,
                child: Center(
                  child: Image.asset(
                    'assets/gpio-pinout.png',
                    fit: BoxFit.contain,
                    semanticLabel: context.tr(
                      'Board diagram with physical pin numbers and GPIO labels',
                    ),
                    errorBuilder:
                        (_, __, ___) => Text(
                          context.tr('The diagram could not be loaded.'),
                          textAlign: TextAlign.center,
                        ),
                  ),
                ),
              ),
            ),
            ValueListenableBuilder<Matrix4>(
              valueListenable: _transform,
              builder: (context, matrix, _) {
                final scale = matrix.getMaxScaleOnAxis();
                return Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: context.tr('Zoom out'),
                      onPressed: scale > 1 ? () => _zoom(1 / _zoomStep) : null,
                      icon: const Icon(Icons.zoom_out_rounded),
                    ),
                    IconButton(
                      tooltip: context.tr('Fit diagram'),
                      onPressed: scale > 1 ? _fit : null,
                      icon: const Icon(Icons.fit_screen_rounded),
                    ),
                    IconButton(
                      tooltip: context.tr('Zoom in'),
                      onPressed:
                          scale < _maxScale ? () => _zoom(_zoomStep) : null,
                      icon: const Icon(Icons.zoom_in_rounded),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
