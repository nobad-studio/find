import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../engine/models/result.dart';
import '../../widgets/controls.dart';
import '../../widgets/dialogs.dart';

Future<String?> describePhotoForSearch(
  BuildContext context,
  EngineApi engine,
  FileResult photo, {
  String initial = '',
}) => showDialog<String>(
  context: context,
  builder: (context) => _DescribePhoto(engine: engine, photo: photo, initial: initial),
);

/// Ask for a searchable description when Find has a weak visual match.
class PhotoFeedback extends StatefulWidget {
  const PhotoFeedback({super.key, required this.engine, required this.photo});

  final EngineApi engine;
  final FileResult photo;

  @override
  State<PhotoFeedback> createState() => _PhotoFeedbackState();
}

class _PhotoFeedbackState extends State<PhotoFeedback> {
  bool _dismissed = false;
  String _saved = '';

  @override
  Widget build(BuildContext context) {
    final ask = !_dismissed && _saved.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (ask) const Text('Who or what is in this photo?'),
        if (_saved.isNotEmpty) const Text('Description saved for search.'),
        Wrap(
          spacing: 8,
          children: [
            NbButton(
              _saved.isNotEmpty ? 'Edit description…' : 'Describe for search…',
              small: true,
              kind: NbButtonKind.ghost,
              onPressed: () async {
                final saved = await describePhotoForSearch(context, widget.engine, widget.photo, initial: _saved);
                if (mounted && saved != null) {
                  setState(() {
                    _saved = saved;
                    _dismissed = true;
                  });
                }
              },
            ),
            if (ask)
              NbButton(
                'Skip',
                small: true,
                kind: NbButtonKind.quiet,
                onPressed: () => setState(() => _dismissed = true),
              ),
          ],
        ),
      ],
    );
  }
}

class _DescribePhoto extends StatefulWidget {
  const _DescribePhoto({required this.engine, required this.photo, required this.initial});

  final EngineApi engine;
  final FileResult photo;
  final String initial;

  @override
  State<_DescribePhoto> createState() => _DescribePhotoState();
}

class _DescribePhotoState extends State<_DescribePhoto> {
  late final _text = TextEditingController(text: widget.initial);
  bool _saving = false;
  String _error = '';

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save(String description) async {
    setState(() {
      _saving = true;
      _error = '';
    });
    try {
      final answer = await widget.engine.visionKeep(widget.photo.id, description);
      if (!mounted) return;
      if (answer.ok) {
        Navigator.pop(context, description);
        return;
      }
      setState(() => _error = answer.error);
    } on Object {
      if (mounted) setState(() => _error = 'Could not save the photo description. Try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => NbDialog(
    title: 'Who or what is in this photo?',
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(widget.photo.name),
        const Text('Find saves the description in your local search index. Saving replaces any earlier description.'),
        const SizedBox(height: 12),
        TextField(
          controller: _text,
          autofocus: true,
          enabled: !_saving,
          minLines: 2,
          maxLines: 4,
          maxLength: 2000,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(labelText: 'Photo description', hintText: 'Only me with a red bicycle'),
        ),
        if (_error.isNotEmpty) Text(_error),
      ],
    ),
    actions: [
      NbButton('Cancel', kind: NbButtonKind.ghost, onPressed: _saving ? null : () => Navigator.pop(context)),
      NbButton(
        'Remove',
        kind: NbButtonKind.quiet,
        onPressed: _saving
            ? null
            : () async {
                final remove = await confirmDialog(
                  context,
                  question: 'Remove the saved description for this photo from the search index?',
                  yes: 'Remove description',
                );
                if (mounted && remove) await _save('');
              },
      ),
      NbButton('Save', onPressed: _saving || _text.text.trim().isEmpty ? null : () => _save(_text.text.trim())),
    ],
  );
}
