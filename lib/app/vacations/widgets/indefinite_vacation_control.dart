import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/tags/tag_form_page.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/modal_container.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class IndefiniteVacationControl extends StatefulWidget {
  const IndefiniteVacationControl({super.key, required this.isPaused});

  final bool isPaused;

  @override
  State<IndefiniteVacationControl> createState() =>
      _IndefiniteVacationControlState();
}

class _IndefiniteVacationControlState extends State<IndefiniteVacationControl> {
  final _activeTag = TagService.instance.watchVacationTag();

  Future<void> _selectTag(BuildContext anchor, Tag? active) async {
    final tags = await TagService.instance.getTags().first;
    if (!anchor.mounted) return;

    final choice = await RouteUtils.showResponsiveModal<ModalResult<Tag>>(
      anchor,
      builder: (context) {
        final labels = Translations.of(context);
        return ModalContainer(
          title: labels.vacation.indefinite,
          subtitle: labels.vacation.description,
          body: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: const Icon(Icons.new_label_outlined),
                title: Text(labels.tags.create),
                onTap: () => RouteUtils.popRoute(const ModalResult<Tag>(null)),
              ),
              for (final tag in tags)
                ListTile(
                  leading: tag.displayIcon(),
                  title: Text(tag.name),
                  selected: tag.id == active?.id,
                  onTap: () => RouteUtils.popRoute(ModalResult(tag)),
                ),
            ],
          ),
        );
      },
    );
    if (choice == null || !mounted) return;

    final tag =
        choice.result ??
        await RouteUtils.showResponsiveForm<Tag>(const TagFormPage());
    if (tag != null && mounted) await _setTag(tag);
  }

  Future<void> _setTag(Tag? tag) async {
    final labels = Translations.of(context).vacation;
    try {
      await TagService.instance.setVacationTag(tag);
    } catch (_) {
      if (mounted) MonekinSnackbar.error(SnackbarParams(labels.update_error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = Translations.of(context).vacation;
    return Card(
      child: StreamBuilder<Tag?>(
        stream: _activeTag,
        builder: (context, snapshot) {
          final tag = snapshot.data;
          final subtitle = switch (tag) {
            null => labels.choose_tag,
            _ when widget.isPaused => labels.indefinite_paused(tag: tag.name),
            _ => tag.name,
          };

          return ListTile(
            leading: const Icon(Icons.beach_access_rounded),
            title: Text(labels.indefinite),
            subtitle: Text(subtitle),
            onTap: () => _selectTag(context, tag),
            trailing: tag == null
                ? const Icon(Icons.chevron_right)
                : IconButton(
                    tooltip: labels.stop,
                    icon: const Icon(Icons.close),
                    onPressed: () => _setTag(null),
                  ),
          );
        },
      ),
    );
  }
}
