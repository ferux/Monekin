import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';

/// Keep the automatic tag separate so it never leaks into the next form.
class TransactionFormTags {
  List<Tag> selected = [];
  Tag? vacationTag;

  Tag? automaticTagFor(TransactionType type, {required bool recurrent}) {
    final tag = vacationTag;
    if (tag == null || type != TransactionType.expense || recurrent) {
      return null;
    }

    return selected.any((item) => item.id == tag.id) ? null : tag;
  }

  void update(List<Tag> tags, {required Tag? automaticTag}) {
    final id = vacationTag?.id;
    final wasSelected =
        automaticTag != null || selected.any((tag) => tag.id == id);
    if (id != null && wasSelected && !tags.any((tag) => tag.id == id)) {
      vacationTag = null;
    }

    selected = automaticTag == null
        ? tags
        : tags.where((tag) => tag.id != automaticTag.id).toList();
  }
}
