import 'package:material_ui/material_ui.dart';

import 'empty_state_view.dart';

/// Clean placeholder screen for features scheduled in Phases 3–9.
class SectionPlaceholderScreen extends StatelessWidget {
  const SectionPlaceholderScreen({
    super.key,
    required this.title,
    required this.icon,
    required this.description,
    required this.targetPhase,
  });

  final String title;
  final IconData icon;
  final String description;
  final String targetPhase;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: EmptyStateView(
        icon: icon,
        title: title,
        subtitle: '$description\n\nScheduled for $targetPhase.',
      ),
    );
  }
}
