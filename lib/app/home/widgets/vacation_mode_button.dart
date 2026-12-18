import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/tags/tag_form_page.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/modal_container.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class VacationModeButton extends StatefulWidget {
  const VacationModeButton({super.key});

  @override
  State<VacationModeButton> createState() => _VacationModeButtonState();
}

class _VacationModeButtonState extends State<VacationModeButton> {
  final _activeTag = TagService.instance.watchVacationTag();

  Future<void> _selectTag(Tag? active) async {
    final tags = await TagService.instance.getTags().first;
    if (!mounted) return;

    final choice = await RouteUtils.showResponsiveModal<ModalResult<Tag>>(
      context,
      builder: (context) => ModalContainer(
        title: t.vacation.title,
        subtitle: t.vacation.description,
        body: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: const Icon(Icons.new_label_outlined),
              title: Text(t.tags.create),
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
      ),
    );
    if (choice == null || !mounted) return;

    final tag =
        choice.result ??
        await RouteUtils.showResponsiveForm<Tag>(const TagFormPage());
    if (tag != null && mounted) await _setTag(tag);
  }

  Future<void> _setTag(Tag? tag) async {
    try {
      await TagService.instance.setVacationTag(tag);
    } catch (error) {
      if (mounted) MonekinSnackbar.error(SnackbarParams.fromError(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = Translations.of(context).vacation;
    return StreamBuilder<Tag?>(
      stream: _activeTag,
      builder: (context, snapshot) {
        final tag = snapshot.data;
        if (tag == null) {
          return IconButton.filledTonal(
            tooltip: labels.title,
            icon: const Icon(Icons.beach_access_rounded, size: 20),
            onPressed: () => _selectTag(null),
          );
        }

        return InputChip(
          avatar: const Icon(Icons.beach_access_rounded, size: 18),
          label: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * 0.22,
            ),
            child: Text(tag.name, overflow: TextOverflow.ellipsis),
          ),
          tooltip: labels.title,
          onPressed: () => _selectTag(tag),
          deleteButtonTooltipMessage: labels.stop,
          onDeleted: () => _setTag(null),
        );
      },
    );
  }
}
