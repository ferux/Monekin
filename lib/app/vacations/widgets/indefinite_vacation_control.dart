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
  final _mode = TagService.instance.watchVacationMode();

  Future<void> _selectTag(BuildContext anchor, Tag? remembered) async {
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
                  selected: tag.id == remembered?.id,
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
    if (tag == null || !mounted) return;

    await _update(() {
      final service = TagService.instance;
      return remembered == null
          ? service.setVacationTag(tag)
          : service.rememberVacationTag(tag);
    });
  }

  Future<void> _update(Future<void> Function() save) async {
    final labels = Translations.of(context).vacation;
    try {
      await save();
    } catch (_) {
      if (mounted) MonekinSnackbar.error(SnackbarParams(labels.update_error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = Translations.of(context).vacation;
    return Card(
      child: StreamBuilder<({Tag? tag, bool isEnabled})>(
        stream: _mode,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return ListTile(title: Text(labels.read_error));
          }
          final mode = snapshot.data;
          if (mode == null) return const LinearProgressIndicator();

          final rememberedTag = mode.tag;
          if (rememberedTag == null) {
            return ListTile(
              leading: const Icon(Icons.beach_access_rounded),
              title: Text(labels.indefinite),
              subtitle: Text(labels.choose_tag),
              onTap: () => _selectTag(context, null),
              trailing: const Icon(Icons.chevron_right),
            );
          }

          final isPaused = mode.isEnabled && widget.isPaused;
          return Column(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.beach_access_rounded),
                title: Text(labels.indefinite),
                subtitle: Text(
                  isPaused
                      ? labels.indefinite_paused(tag: rememberedTag.name)
                      : rememberedTag.name,
                ),
                value: mode.isEnabled,
                onChanged: (enabled) => _update(() {
                  final service = TagService.instance;
                  return enabled
                      ? service.enableRememberedVacationTag()
                      : service.setVacationTag(null);
                }),
              ),
              const Divider(height: 1),
              Builder(
                builder: (context) => ListTile(
                  leading: const Icon(Icons.label_outline),
                  title: Text(labels.change_tag),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _selectTag(context, rememberedTag),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
