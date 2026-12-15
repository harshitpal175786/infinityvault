import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/repositories/people_repository.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../gallery/paged_media_grid.dart';
import 'organization_common.dart';

final _labels = FutureProvider.autoDispose<List<PersonLabel>>((ref) async {
  ref.watch(lockedMediaIdsProvider);
  return (await ref.watch(peopleRepositoryProvider.future)).manualLabels();
});

class PeopleScreen extends ConsumerStatefulWidget {
  const PeopleScreen({super.key, this.tagIds});
  final List<String>? tagIds;
  @override
  ConsumerState<PeopleScreen> createState() => _PeopleScreenState();
}

class _PeopleScreenState extends ConsumerState<PeopleScreen> {
  final _name = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _apply([PersonLabel? selected]) async {
    if (_saving) return;
    final ids = widget.tagIds;
    if (ids == null && selected != null) {
      await Navigator.of(
        context,
      ).push<void>(MaterialPageRoute(builder: (_) => _PersonScreen(selected)));
      if (mounted) ref.invalidate(_labels);
      return;
    }
    if (ids == null || selected == null && _name.text.trim().isEmpty) return;
    setState(() => _saving = true);
    try {
      final repo = await ref.read(peopleRepositoryProvider.future);
      final name = _name.text.trim();
      final matches = (await repo.manualLabels()).where(
        (p) => p.name.toLowerCase() == name.toLowerCase(),
      );
      final id = selected?.id ?? (matches.isEmpty ? null : matches.first.id);
      final count = await repo.tagItems(ids, personId: id, name: name);
      if (!mounted) return;
      ref.invalidate(_labels);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            count == 0
                ? 'Already tagged'
                : 'Added $count to ${selected?.name ?? name}',
          ),
        ),
      );
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not apply this name.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tagging = widget.tagIds != null;
    return Scaffold(
      appBar: AppBar(title: Text(tagging ? 'Tag a person' : 'People')),
      body: Column(
        children: [
          if (tagging)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _name,
                      textCapitalization: TextCapitalization.words,
                      onSubmitted: (_) => _apply(),
                      decoration: const InputDecoration(labelText: 'Name'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: _saving ? null : () => _apply(),
                    child: const Text('Apply'),
                  ),
                ],
              ),
            ),
          if (tagging)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text('Names are included in Telegram metadata backups.'),
            ),
          if (_saving) const LinearProgressIndicator(),
          Expanded(
            child: showGroups(ref.watch(_labels), (people) {
              if (people.isEmpty) {
                return EmptyStateView(
                  icon: Icons.people_outline,
                  title: 'No people tagged yet',
                  subtitle: tagging ? 'Enter a name to tag the selection.' : 'Select photos in Photos and tap the person icon to add a name.',
                );
              }
              return ListView.builder(
                itemCount: people.length,
                itemBuilder: (_, i) {
                  final person = people[i];
                  return ListTile(
                    leading: CircleAvatar(
                      child: Text(person.name.characters.first.toUpperCase()),
                    ),
                    title: Text(person.name),
                    subtitle: Text('${person.count} items'),
                    trailing: Icon(tagging ? Icons.add : Icons.chevron_right),
                    onTap: _saving ? null : () => _apply(person),
                  );
                },
              );
            }, () => ref.invalidate(_labels)),
          ),
        ],
      ),
    );
  }
}

class _PersonScreen extends ConsumerStatefulWidget {
  const _PersonScreen(this.person);
  final PersonLabel person;
  @override
  ConsumerState<_PersonScreen> createState() => _PersonScreenState();
}

class _PersonScreenState extends ConsumerState<_PersonScreen> {
  final _selected = <String>{};
  late String _name = widget.person.name;
  late MediaFilter _filter = MediaFilter(manualPersonId: widget.person.id);

  Future<void> _rename() async {
    var draft = _name;
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename person'),
        content: TextFormField(
          initialValue: _name,
          autofocus: true,
          onChanged: (text) => draft = text,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, draft.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (!mounted || name == null || name.isEmpty) return;
    final repo = await ref.read(peopleRepositoryProvider.future);
    await repo.updatePerson(widget.person.id, name: name);
    if (mounted) setState(() => _name = name);
  }

  Future<void> _remove() async {
    final repo = await ref.read(peopleRepositoryProvider.future);
    await repo.untagItems(widget.person.id, _selected.toList());
    if (!mounted) return;
    setState(() {
      _selected.clear();
      _filter = MediaFilter(manualPersonId: widget.person.id);
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(_selected.isEmpty ? _name : '${_selected.length} selected'),
      actions: [
        if (_selected.isEmpty)
          IconButton(
            tooltip: 'Rename',
            icon: const Icon(Icons.edit_outlined),
            onPressed: _rename,
          )
        else
          TextButton(onPressed: _remove, child: const Text('Remove tag')),
      ],
    ),
    body: PagedMediaGrid(
      filter: _filter,
      selected: _selected,
      onToggle: (id) => setState(() {
        if (!_selected.add(id)) _selected.remove(id);
      }),
      empty: const EmptyStateView(
        icon: Icons.person_outline,
        title: 'No items',
        subtitle: 'Tag more photos from the gallery.',
      ),
    ),
  );
}
