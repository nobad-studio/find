/// Reads only the selected result's indexed excerpt, after selection settles.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../app/theme/colors.dart';
import '../../app/theme/typography.dart';
import '../../engine/engine_api.dart';
import '../../engine/models/result.dart';

class SelectedTextPreview extends StatefulWidget {
  const SelectedTextPreview({
    super.key,
    required this.engine,
    required this.result,
    this.maxLines = 10,
    this.compact = false,
  });

  final EngineApi engine;
  final FileResult result;
  final int maxLines;
  final bool compact;

  @override
  State<SelectedTextPreview> createState() => _SelectedTextPreviewState();
}

class _SelectedTextPreviewState extends State<SelectedTextPreview> {
  Timer? _timer;
  var _request = 0;
  var _text = '';

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(SelectedTextPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.engine != widget.engine ||
        oldWidget.result.id != widget.result.id ||
        oldWidget.result.kind != widget.result.kind ||
        oldWidget.result.mtime != widget.result.mtime) {
      _schedule();
    }
  }

  void _schedule() {
    _timer?.cancel();
    _text = '';
    final request = ++_request;
    if (!widget.result.hasTextPreview) return;
    final id = widget.result.id;
    _timer = Timer(const Duration(milliseconds: 100), () async {
      try {
        final text = await widget.engine.textPreview(id);
        if (mounted && request == _request && text.isNotEmpty) {
          setState(() => _text = text);
        }
      } catch (_) {
        // Older or disconnected engines, or an unavailable preview: leave the file details visible.
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_text.isEmpty) return const SizedBox.shrink();
    final c = NbColors.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.compact ? 2 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.compact)
            Text(
              'Indexed text preview',
              style: NbType.text(11, c.dim, weight: FontWeight.w600),
            ),
          Text(
            _text,
            maxLines: widget.maxLines,
            overflow: TextOverflow.ellipsis,
            style: NbType.text(
              widget.compact ? 11.5 : 12,
              c.muted,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}
