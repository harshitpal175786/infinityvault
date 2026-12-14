import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers/app_providers.dart';

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final _pageController = PageController();
  int _pageIndex = 0;
  bool _submitting = false;

  static const _slides = [
    (
      icon: Icons.lock_outline,
      title: 'Private by design',
      body: 'Your database, thumbnails, and metadata stay on your phone. No subscription, no third-party cloud, and no external map servers.',
    ),
    (
      icon: Icons.send_outlined,
      title: 'Backed up to Saved Messages',
      body: 'Connect your own Telegram account whenever you are ready. Originals and metadata snapshots live in a chat you own.',
    ),
    (
      icon: Icons.offline_bolt_outlined,
      title: 'Fast, offline-first browsing',
      body: 'Browse your timeline, albums, tags, and local video previews offline—everything runs right inside this Android app.',
    ),
  ];

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      await ref.read(onboardingCompletedProvider.notifier).complete();
      if (!mounted) return;
      context.go('/gallery');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isLast = _pageIndex == _slides.length - 1;

    return Scaffold(
      appBar: AppBar(
        actions: [
          TextButton(
            onPressed: _submitting ? null : _finish,
            child: const Text('Skip'),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: PageView.builder(
                controller: _pageController,
                itemCount: _slides.length,
                onPageChanged: (index) => setState(() => _pageIndex = index),
                itemBuilder: (context, index) {
                  final slide = _slides[index];
                  return Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 28),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 88,
                              height: 88,
                              padding: index == 0
                                  ? const EdgeInsets.all(12)
                                  : EdgeInsets.zero,
                              decoration: BoxDecoration(
                                color: index == 0
                                    ? const Color(0xFF0F172A)
                                    : colors.primaryContainer,
                                borderRadius: BorderRadius.circular(24),
                              ),
                              child: index == 0
                                  ? Image.asset(
                                      'assets/branding/infinityvault_mark.png',
                                      fit: BoxFit.contain,
                                      errorBuilder: (_, _, _) => Icon(
                                        slide.icon,
                                        size: 38,
                                        color: colors.onPrimaryContainer,
                                      ),
                                    )
                                  : Icon(
                                      slide.icon,
                                      size: 38,
                                      color: colors.onPrimaryContainer,
                                    ),
                            ),
                            const SizedBox(height: 24),
                            Text(
                              slide.title,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              slide.body,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(
                _slides.length,
                (index) => AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  width: _pageIndex == index ? 20 : 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: _pageIndex == index
                        ? colors.primary
                        : colors.outlineVariant,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(24),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _submitting
                      ? null
                      : () {
                          if (isLast) {
                            _finish();
                          } else {
                            _pageController.nextPage(
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOut,
                            );
                          }
                        },
                  child: Text(isLast ? 'Open InfinityVault' : 'Continue'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
