import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../../shared/widgets/media_tile.dart';
import '../media_viewer/media_viewer_screen.dart';

class LockedFolderScreen extends ConsumerStatefulWidget {
  const LockedFolderScreen({super.key});

  @override
  ConsumerState<LockedFolderScreen> createState() => _LockedFolderScreenState();
}

class _LockedFolderScreenState extends ConsumerState<LockedFolderScreen> {
  final _pinController = TextEditingController();
  bool _unlocked = false;
  bool _hasPin = false;
  bool _canBiometric = false;
  bool _checking = true;
  String? _error;
  List<MediaItem> _items = const [];

  @override
  void initState() {
    super.initState();
    _initLockState();
  }

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _initLockState() async {
    final service = await ref.read(lockedFolderServiceProvider.future);
    final hasPin = await service.hasPin();
    final canBio = await service.canUseBiometrics();
    if (!mounted) return;
    setState(() {
      _hasPin = hasPin;
      _canBiometric = canBio;
      _checking = false;
    });
  }

  Future<void> _loadLockedItems() async {
    final service = await ref.read(lockedFolderServiceProvider.future);
    final repo = await ref.read(mediaRepositoryProvider.future);
    final ids = await service.loadLockedIds();
    final loaded = <MediaItem>[];
    for (final id in ids) {
      final item = await repo.getMedia(id);
      if (item != null && item.trashedAt == null) {
        loaded.add(item);
      }
    }
    loaded.sort((a, b) => b.captureTime.compareTo(a.captureTime));
    if (!mounted) return;
    setState(() => _items = loaded);
  }

  Future<void> _unlockWithBiometrics() async {
    final service = await ref.read(lockedFolderServiceProvider.future);
    final ok = await service.authenticateWithBiometrics();
    if (!mounted) return;
    if (ok) {
      setState(() {
        _unlocked = true;
        _error = null;
      });
      await _loadLockedItems();
    } else {
      setState(() => _error = 'Authentication cancelled or failed.');
    }
  }

  Future<void> _submitPin() async {
    final pin = _pinController.text.trim();
    if (pin.length < 4) {
      setState(() => _error = 'Enter at least 4 digits.');
      return;
    }
    final service = await ref.read(lockedFolderServiceProvider.future);
    if (!_hasPin) {
      await service.setPin(pin);
      if (!mounted) return;
      _pinController.clear();
      setState(() {
        _hasPin = true;
        _unlocked = true;
        _error = null;
      });
      await _loadLockedItems();
      return;
    }
    final ok = await service.verifyPin(pin);
    if (!mounted) return;
    if (ok) {
      _pinController.clear();
      setState(() {
        _unlocked = true;
        _error = null;
      });
      await _loadLockedItems();
    } else {
      setState(() => _error = 'Incorrect PIN.');
    }
  }

  Future<void> _removeFromLocked(MediaItem item) async {
    final service = await ref.read(lockedFolderServiceProvider.future);
    await service.unlockItems([item.id]);
    await _loadLockedItems();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Moved ${item.originalName} back to Gallery.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Locked Folder'),
        actions: [
          if (_unlocked)
            IconButton(
              tooltip: 'Lock now',
              onPressed: () => setState(() {
                _unlocked = false;
                _items = const [];
              }),
              icon: const Icon(Icons.lock_outline_rounded),
            ),
        ],
      ),
      body: _checking
          ? const Center(child: CircularProgressIndicator())
          : !_unlocked
          ? Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.lock_rounded,
                        size: 56,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _hasPin
                            ? 'Enter PIN to unlock'
                            : 'Create a Locked Folder PIN',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Items moved here are hidden from your main gallery timeline.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        key: const Key('locked_folder_pin_field'),
                        controller: _pinController,
                        keyboardType: TextInputType.number,
                        obscureText: true,
                        maxLength: 8,
                        decoration: InputDecoration(
                          labelText: _hasPin
                              ? 'Vault PIN'
                              : 'New PIN (4+ digits)',
                          errorText: _error,
                        ),
                        onSubmitted: (_) => _submitPin(),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          key: const Key('locked_folder_unlock_button'),
                          onPressed: _submitPin,
                          child: Text(_hasPin ? 'Unlock' : 'Set PIN & Unlock'),
                        ),
                      ),
                      if (_canBiometric) ...[
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _unlockWithBiometrics,
                            icon: const Icon(Icons.fingerprint_rounded),
                            label: const Text('Use Biometrics / Device Lock'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            )
          : _items.isEmpty
          ? const EmptyStateView(
              icon: Icons.lock_open_rounded,
              title: 'Locked Folder is empty',
              subtitle: 'Long-press any photo or video in Gallery and choose Lock to hide it here.',
            )
          : GridView.builder(
              padding: const EdgeInsets.all(4),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 4,
                crossAxisSpacing: 4,
              ),
              itemCount: _items.length,
              itemBuilder: (context, index) {
                final item = _items[index];
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    MediaTile(
                      item: item,
                      onOpen: (preview) {
                        Navigator.of(context, rootNavigator: true).push(
                          MaterialPageRoute<void>(
                            builder: (_) => MediaViewerScreen(
                              initialPreview: preview,
                              initialItems: _items,
                              initialIndex: index,
                            ),
                          ),
                        );
                      },
                      onLongPress: () => _removeFromLocked(item),
                    ),
                    Positioned(
                      left: 4,
                      top: 4,
                      child: IconButton.filledTonal(
                        style: IconButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(26, 26),
                        ),
                        tooltip: 'Move back to Gallery',
                        onPressed: () => _removeFromLocked(item),
                        icon: const Icon(Icons.lock_open_rounded, size: 14),
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }
}
