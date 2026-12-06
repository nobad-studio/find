/// The filter bar under the search box: kind, date, size, folder, order (0.7.0 labels), "Here" when the window
/// was opened from a File Explorer folder, and Clear filters. Filters combine with whatever the words say.
library;

import 'package:flutter/widgets.dart';

import '../../app/scope.dart';
import '../../state/search_controller.dart';
import '../../state/settings_controller.dart' show errorText;
import '../../engine/engine_api.dart' show FolderPick;
import '../../engine/models/result.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../app/theme/tokens.dart';
import 'browser_filters.dart';

class FilterBar extends StatelessWidget {
  const FilterBar({
    super.key,
    this.onDone,
    this.controller,
    this.horizontal = false,
    this.onMenuChanged,
    this.pickFolder,
    this.pickVisitedDays,
  });
  final FindController? controller;
  final bool horizontal;
  final ValueChanged<bool>? onMenuChanged;
  final Future<FolderPick> Function()? pickFolder;
  final Future<String?> Function(BuildContext)? pickVisitedDays;

  /// After a choice: give the keyboard back to the search box.
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final find = controller ?? s.find;
    return ListenableBuilder(
      listenable: Listenable.merge([find, s.settings]),
      builder: (context, _) {
        final f = find.filters;
        // 0.9.5: Keys & passwords only while that category is indexed (Settings > What to index), names only
        final reading = s.settings.settings.text('browser_data');
        final kinds = [
          ...FilterChoices.kind,
          if (s.settings.settings.flag('include_secrets') || f.kind == 'secret') FilterChoices.secret,
          // 1.2.0 (browser spec §4): no files, only the launcher's settings and apps; the browsers' items while
          // Settings > Privacy reads them
          FilterChoices.launcher,
          if ((reading.isNotEmpty && reading != 'off') || f.isBrowser) FilterChoices.browser,
        ];
        // a file's date, size and folder mean nothing for browser items or settings
        final files = !f.isBrowser && !f.isLauncher;
        void set(SearchFilters next) {
          find.setFilters(next);
          onDone?.call();
        }

        final choices = <Widget>[
          NbSelect(
            label: 'Kind',
            menuHeight: horizontal ? 200 : null,
            onMenuChanged: onMenuChanged,
            compact: true,
            value: f.kind,
            options: kinds,
            highlight: f.kind.isNotEmpty,
            onChanged: (v) => set(f.withKind(v)),
          ),
          ...browserChoices(
            context,
            f,
            logins: reading == 'history_logins',
            set: set,
            menuHeight: horizontal ? 200 : null,
            onMenuChanged: onMenuChanged,
            pickVisitedDays: pickVisitedDays,
          ),
          if (files)
            NbSelect(
              label: 'Changed',
              menuHeight: horizontal ? 200 : null,
              onMenuChanged: onMenuChanged,
              compact: true,
              value: f.modified,
              options: FilterChoices.modified,
              highlight: f.modified.isNotEmpty,
              onChanged: (v) => set(f.copyWith(modified: v)),
            ),
          if (files)
            NbSelect(
              label: 'Size',
              menuHeight: horizontal ? 200 : null,
              onMenuChanged: onMenuChanged,
              compact: true,
              value: f.size,
              options: FilterChoices.size,
              highlight: f.size.isNotEmpty,
              onChanged: (v) => set(f.copyWith(size: v)),
            ),
          if (files)
            NbChipButton(
              f.folder.isEmpty ? 'Any folder' : 'In ${baseName(f.folder)}',
              icon: f.folder.isEmpty ? NbGlyph.folder : NbGlyph.close,
              on: f.folder.isNotEmpty,
              tooltip: f.folder.isEmpty ? 'Only inside one folder' : '${f.folder} (click to search everywhere again)',
              onTap: () async {
                if (f.folder.isNotEmpty) return set(f.copyWith(folder: ''));
                FolderPick p;
                try {
                  p = await (pickFolder ?? s.engine.pickFolder)();
                } on Object catch (e) {
                  return s.toasts.show(errorText(e));
                }
                if (!context.mounted) return;
                if (p.busy) return s.toasts.show('The folder window is already open.');
                if (p.path.isNotEmpty) set(find.filters.copyWith(folder: p.path));
              },
            ),
          if (files && find.here.isNotEmpty && f.folder != find.here)
            Appear(
              key: ValueKey(find.here),
              child: NbChipButton(
                'Here: ${baseName(find.here)}',
                tooltip: find.here,
                onTap: () {
                  find.useHere();
                  onDone?.call();
                },
              ),
            ),
          if (!f.isLauncher)
            NbSelect(
              label: 'Order',
              menuHeight: horizontal ? 200 : null,
              onMenuChanged: onMenuChanged,
              compact: true,
              value: f.sort,
              options: FilterChoices.sort,
              highlight: f.sort.isNotEmpty,
              onChanged: (v) => set(f.copyWith(sort: v)),
            ),
          if (!f.isEmpty)
            Appear(
              key: const ValueKey('clear'),
              child: NbChipButton(
                'Clear filters',
                dashed: true,
                onTap: () {
                  find.clearFilters();
                  onDone?.call();
                },
              ),
            ),
        ];
        if (horizontal) {
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [for (final item in choices) Padding(padding: const EdgeInsets.only(right: 6), child: item)],
            ),
          );
        }
        return AnimatedSize(
          duration: NbMotion.size(context, NbMotion.base),
          curve: NbMotion.curve,
          alignment: Alignment.topLeft,
          child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: choices),
        );
      },
    );
  }
}
