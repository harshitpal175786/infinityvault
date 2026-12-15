import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../../core/database/repositories/upload_repository.dart';
import '../../services/backup_service/integrity_and_backup_service.dart';
import '../../services/telegram_service/telegram_models.dart';
import '../../services/telegram_service/telegram_upload_worker.dart';

class TelegramConnectScreen extends ConsumerStatefulWidget {
  const TelegramConnectScreen({super.key});

  @override
  ConsumerState<TelegramConnectScreen> createState() =>
      _TelegramConnectScreenState();
}

class _TelegramConnectScreenState extends ConsumerState<TelegramConnectScreen> {
  final _apiIdController = TextEditingController();
  final _apiHashController = TextEditingController();
  final _phoneController = TextEditingController();
  final _codeController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _loading = true;
  bool _busy = false;
  bool _obscureApiHash = true;
  bool _obscurePassword = true;
  bool _hasSavedApiCredentials = false;
  TelegramAuthStage _stage = TelegramAuthStage.unconfigured;
  String? _passwordHint;
  String? _errorMessage;
  String? _statusMessage;
  UploadQueueSnapshot? _queueSnapshot;
  IntegrityReport? _lastIntegrityReport;

  @override
  void initState() {
    super.initState();
    _loadInitialState();
  }

  @override
  void dispose() {
    _apiIdController.dispose();
    _apiHashController.dispose();
    _phoneController.dispose();
    _codeController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _loadInitialState() async {
    setState(() {
      _loading = true;
      _errorMessage = null;
    });
    try {
      final vault = ref.read(secureVaultProvider);
      final gateway = ref.read(telegramGatewayProvider);
      final paths = await ref.read(storagePathsProvider.future);
      final uploadRepo = await ref.read(uploadRepositoryProvider.future);

      final creds = await vault.getTelegramApiCredentials();
      _hasSavedApiCredentials = creds != null;
      if (creds != null) {
        _apiIdController.text = creds.apiId.toString();
        final dbKey = await vault.getOrCreateTdlibEncryptionKey();
        await gateway.configureAndInitialize(
          apiId: creds.apiId,
          apiHash: creds.apiHash,
          tdlibDirectory: paths.tdlibDir.path,
          databaseEncryptionKey: dbKey,
        );
      }

      var stage = await gateway.getCurrentStage();
      if (stage == TelegramAuthStage.ready) {
        final profile = await gateway.getConnectedUser();
        if (profile != null) {
          await uploadRepo.saveConnection(
            telegramUserId: profile.userId,
            displayName: profile.displayName,
            username: profile.username,
          );
        }
      } else {
        final conn = await uploadRepo.getConnection();
        if (conn != null && creds == null) {
          stage = TelegramAuthStage.unconfigured;
        }
      }

      final queue = await uploadRepo.getQueueSnapshot();
      if (!mounted) return;
      setState(() {
        _stage = stage;
        _queueSnapshot = queue;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _errorMessage = _formatError(err);
        _loading = false;
      });
    }
  }

  Future<void> _saveApiCredentials() async {
    final parsedId = int.tryParse(_apiIdController.text.trim());
    final hash = _apiHashController.text.trim();
    if (parsedId == null || parsedId <= 0 || hash.length < 16) {
      setState(() {
        _errorMessage =
            'Enter a valid numeric API ID and API hash from my.telegram.org.';
      });
      return;
    }

    await _runAction(() async {
      final vault = ref.read(secureVaultProvider);
      final gateway = ref.read(telegramGatewayProvider);
      final paths = await ref.read(storagePathsProvider.future);
      await vault.saveTelegramApiCredentials(apiId: parsedId, apiHash: hash);
      final dbKey = await vault.getOrCreateTdlibEncryptionKey();
      await gateway.configureAndInitialize(
        apiId: parsedId,
        apiHash: hash,
        tdlibDirectory: paths.tdlibDir.path,
        databaseEncryptionKey: dbKey,
      );
      final stage = await gateway.getCurrentStage();
      _apiHashController.clear();
      if (!mounted) return;
      setState(() {
        _hasSavedApiCredentials = true;
        _stage = stage;
        _statusMessage = 'API credentials saved securely on this device.';
      });
    });
  }

  Future<void> _sendCode() async {
    await _runAction(() async {
      final gateway = ref.read(telegramGatewayProvider);
      final result = await gateway.requestCode(_phoneController.text);
      await _applyAuthResult(
        result,
        successNotice: 'Verification code sent to your Telegram app.',
      );
    });
  }

  Future<void> _verifyCode() async {
    await _runAction(() async {
      final gateway = ref.read(telegramGatewayProvider);
      final result = await gateway.verifyCode(_codeController.text);
      await _applyAuthResult(
        result,
        successNotice: result.stage == TelegramAuthStage.waitPassword
            ? 'Two-step verification password required.'
            : 'Connected to Telegram Saved Messages.',
      );
    });
  }

  Future<void> _verifyPassword() async {
    await _runAction(() async {
      final gateway = ref.read(telegramGatewayProvider);
      final result = await gateway.verifyPassword(_passwordController.text);
      await _applyAuthResult(
        result,
        successNotice: 'Connected to Telegram Saved Messages.',
      );
    });
  }

  Future<void> _applyAuthResult(
    TelegramAuthResult result, {
    required String successNotice,
  }) async {
    if (result.stage == TelegramAuthStage.ready && result.userProfile != null) {
      final uploadRepo = await ref.read(uploadRepositoryProvider.future);
      await uploadRepo.saveConnection(
        telegramUserId: result.userProfile!.userId,
        displayName: result.userProfile!.displayName,
        username: result.userProfile!.username,
      );
      _codeController.clear();
      _passwordController.clear();
      final worker = await ref.read(telegramUploadWorkerProvider.future);
      await worker.processPendingUploads();
    }
    final queue = await (await ref.read(uploadRepositoryProvider.future))
        .getQueueSnapshot();
    if (!mounted) return;
    setState(() {
      _stage = result.stage;
      _passwordHint = result.passwordHint;
      _queueSnapshot = queue;
      _statusMessage = successNotice;
    });
  }

  Future<void> _disconnect() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Disconnect Telegram?'),
        content: const Text(
          'Your local library stays intact, but uploads and remote fetches pause until you sign in again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Disconnect'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await _runAction(() async {
      final gateway = ref.read(telegramGatewayProvider);
      final uploadRepo = await ref.read(uploadRepositoryProvider.future);
      final vault = ref.read(secureVaultProvider);
      await gateway.disconnect();
      await uploadRepo.clearConnection();
      await vault.clearTelegramSessionSecret();
      await vault.clearTdlibEncryptionKey();
      final creds = await vault.getTelegramApiCredentials();
      if (creds != null) {
        final paths = await ref.read(storagePathsProvider.future);
        final nextKey = await vault.getOrCreateTdlibEncryptionKey();
        await gateway.configureAndInitialize(
          apiId: creds.apiId,
          apiHash: creds.apiHash,
          tdlibDirectory: paths.tdlibDir.path,
          databaseEncryptionKey: nextKey,
        );
      }
      final nextStage = await gateway.getCurrentStage();
      if (!mounted) return;
      setState(() {
        _stage = nextStage;
        _statusMessage = 'Disconnected from Telegram.';
      });
    });
  }

  Future<void> _uploadQueuedNow() async {
    await _runAction(() async {
      final uploadRepo = await ref.read(uploadRepositoryProvider.future);
      final session = await ref.read(backupSessionProvider.future);
      final uploaded = (await session.run(
        scan: false,
        retry: true,
      )).uploadedCount;
      final queue = await uploadRepo.getQueueSnapshot();
      if (!mounted) return;
      setState(() {
        _queueSnapshot = queue;
        if (uploaded > 0) {
          _statusMessage = 'Uploaded $uploaded item(s) to Saved Messages.';
        } else if (queue.queued + queue.uploading > 0) {
          _statusMessage = 'Uploads pending. Check Backup status for details.';
        } else if (queue.failed > 0) {
          _statusMessage =
              'No items uploaded (${queue.failed} failed — check connection or missing local files).';
        } else {
          _statusMessage = 'All existing vault items are already backed up.';
        }
      });
    });
  }

  Future<void> _backupMetadataNow() async {
    await _runAction(() async {
      final backupService = await ref.read(
        integrityAndBackupServiceProvider.future,
      );
      final result = await backupService.backupMetadataToTelegram();
      if (!mounted) return;
      setState(() {
        _statusMessage =
            'Backed up metadata for ${result.mediaCount} item(s) to Saved Messages (msg #${result.messageId}).';
      });
    });
  }

  Future<void> _checkIntegrity() async {
    await _runAction(() async {
      final backupService = await ref.read(
        integrityAndBackupServiceProvider.future,
      );
      final report = await backupService.checkIntegrity();
      if (!mounted) return;
      setState(() {
        _lastIntegrityReport = report;
        _statusMessage = report.missingCount == 0
            ? 'All ${report.okCount} backed-up item(s) verified in Saved Messages.'
            : '${report.missingCount} of ${report.checkedCount} item(s) missing in Saved Messages.';
      });
    });
  }

  Future<void> _restoreFromTelegram() async {
    await _runAction(() async {
      final backupService = await ref.read(
        integrityAndBackupServiceProvider.future,
      );
      final scan = await backupService.scanSavedMessagesForRestore();
      if (!mounted) return;

      if (scan.totalNewMediaCount == 0 && scan.snapshot == null) {
        setState(() {
          _statusMessage =
              'Scanned ${scan.scannedMessagesCount} message(s) in Saved Messages: no new photos or videos to restore. (Plain text and links are ignored.)';
        });
        return;
      }

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Restore from Telegram Saved Messages'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Scanned ${scan.scannedMessagesCount} Saved Messages.'),
              const SizedBox(height: 8),
              if (scan.snapshot != null)
                Text(
                  'Metadata snapshot found: ${scan.snapshotMediaCount} photo/video item(s), ${scan.snapshotAlbumCount} album(s), ${scan.snapshotTagCount} tag(s).',
                )
              else
                const Text(
                  'No metadata snapshot found; restoring from Saved Messages media directly.',
                ),
              if (scan.candidates.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  '${scan.candidates.length} additional Saved Messages photo/video item(s) discovered.',
                ),
              ],
              const SizedBox(height: 10),
              Text(
                'Already in local library: ${scan.alreadyPresentCount}. Only photos and videos are restored (plain text messages and links are ignored).',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Restore Library'),
            ),
          ],
        ),
      );

      if (confirmed != true) return;
      final applied = await backupService.applyRestore(scan);
      final uploadRepo = await ref.read(uploadRepositoryProvider.future);
      final queue = await uploadRepo.getQueueSnapshot();
      if (!mounted) return;
      setState(() {
        _queueSnapshot = queue;
        _statusMessage =
            'Restored ${applied.restoredMediaCount} photo/video(s), ${applied.restoredAlbumsCount} album(s), and ${applied.restoredTagsCount} tag(s) (${applied.skippedExistingCount} already present). Open any item in Gallery to fetch originals on demand.';
      });
    });
  }

  Future<void> _runAction(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      await action();
    } catch (err) {
      if (mounted) {
        setState(() => _errorMessage = _formatError(err));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  String _formatError(Object err) {
    if (err is TelegramGatewayException) return err.message;
    return err.toString();
  }

  @override
  Widget build(BuildContext context) {
    final connection = ref.watch(telegramConnectionProvider).value;
    final uploadProgress = ref.watch(uploadProgressProvider).value;
    final theme = Theme.of(context);
    final isConnected = _stage == TelegramAuthStage.ready || connection != null;

    return Scaffold(
      appBar: AppBar(title: const Text('Telegram Saved Messages')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (_errorMessage != null)
                  MaterialBanner(
                    backgroundColor: theme.colorScheme.errorContainer,
                    content: Text(
                      _errorMessage!,
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => setState(() => _errorMessage = null),
                        child: const Text('Dismiss'),
                      ),
                    ],
                  ),
                if (_statusMessage != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Card(
                      color: theme.colorScheme.secondaryContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            Icon(
                              Icons.info_outline,
                              color: theme.colorScheme.onSecondaryContainer,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                _statusMessage!,
                                style: TextStyle(
                                  color: theme.colorScheme.onSecondaryContainer,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      if (isConnected)
                        _buildConnectedCard(theme, connection, uploadProgress)
                      else ...[
                        _buildCredentialsCard(theme),
                        if (_hasSavedApiCredentials) ...[
                          const SizedBox(height: 16),
                          _buildAuthStepCard(theme),
                        ],
                      ],
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildCredentialsCard(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '1. Telegram API Credentials',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Create an app at my.telegram.org and enter your API ID and API hash. Credentials are stored encrypted on this device via Android Keystore.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('telegram_api_id_field'),
              controller: _apiIdController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'API ID',
                hintText: 'e.g. 12345678',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('telegram_api_hash_field'),
              controller: _apiHashController,
              obscureText: _obscureApiHash,
              decoration: InputDecoration(
                labelText: _hasSavedApiCredentials
                    ? 'API Hash (saved — enter only to replace)'
                    : 'API Hash',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  onPressed: () =>
                      setState(() => _obscureApiHash = !_obscureApiHash),
                  icon: Icon(
                    _obscureApiHash
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _busy ? null : _saveApiCredentials,
                icon: const Icon(Icons.key_outlined),
                label: Text(
                  _hasSavedApiCredentials
                      ? 'Update API Credentials'
                      : 'Save API Credentials',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAuthStepCard(ThemeData theme) {
    final isCodeStep = _stage == TelegramAuthStage.waitCode;
    final isPasswordStep = _stage == TelegramAuthStage.waitPassword;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isPasswordStep
                  ? '3. Two-Step Verification'
                  : (isCodeStep
                        ? '2. Enter Verification Code'
                        : '2. Sign in with Phone Number'),
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            if (!isCodeStep && !isPasswordStep) ...[
              TextField(
                key: const ValueKey('telegram_phone_field'),
                controller: _phoneController,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'Phone Number (E.164)',
                  hintText: '+919876543210',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _busy ? null : _sendCode,
                child: const Text('Send Verification Code'),
              ),
            ] else if (isCodeStep) ...[
              TextField(
                key: const ValueKey('telegram_code_field'),
                controller: _codeController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Verification Code',
                  hintText: '5-digit code from Telegram',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  FilledButton(
                    onPressed: _busy ? null : _verifyCode,
                    child: const Text('Verify Code'),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(
                            () => _stage = TelegramAuthStage.waitPhoneNumber,
                          ),
                    child: const Text('Change Phone'),
                  ),
                ],
              ),
            ] else ...[
              if (_passwordHint != null) ...[
                Text(
                  'Hint: $_passwordHint',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              TextField(
                key: const ValueKey('telegram_password_field'),
                controller: _passwordController,
                obscureText: _obscurePassword,
                decoration: InputDecoration(
                  labelText: '2FA Cloud Password',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _busy ? null : _verifyPassword,
                child: const Text('Verify Password'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildConnectedCard(
    ThemeData theme,
    TelegramConnection? connection,
    UploadWorkerProgress? uploadProgress,
  ) {
    final queue = _queueSnapshot;
    return Column(
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: theme.colorScheme.primaryContainer,
                      child: Icon(
                        Icons.verified_outlined,
                        color: theme.colorScheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            connection?.displayName ?? 'Telegram Connected',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (connection?.username != null)
                            Text(
                              '@${connection!.username}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : _disconnect,
                      child: const Text('Disconnect'),
                    ),
                  ],
                ),
                if (uploadProgress != null) ...[
                  const SizedBox(height: 16),
                  Text(
                    'Uploading ${uploadProgress.fileName}…',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: uploadProgress.fraction),
                ],
                if (queue != null) ...[
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      Chip(label: Text('${queue.backedUp} backed up')),
                      Chip(label: Text('${queue.queued} queued')),
                      if (queue.failed > 0)
                        Chip(
                          backgroundColor: theme.colorScheme.errorContainer,
                          label: Text('${queue.failed} failed'),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy ? null : _uploadQueuedNow,
                      icon: const Icon(Icons.cloud_upload_outlined),
                      label: const Text('Sync Queue Now'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _backupMetadataNow,
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('Backup Metadata'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _checkIntegrity,
                      icon: const Icon(Icons.verified_user_outlined),
                      label: const Text('Check Integrity'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _restoreFromTelegram,
                      icon: const Icon(Icons.cloud_download_outlined),
                      label: const Text('Restore from Telegram'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => context.push('/device-backup'),
                      icon: const Icon(Icons.folder_copy_outlined),
                      label: const Text('Device Folders'),
                    ),
                  ],
                ),
                if (_lastIntegrityReport != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Last integrity check: ${_lastIntegrityReport!.okCount} OK, ${_lastIntegrityReport!.missingCount} missing out of ${_lastIntegrityReport!.checkedCount}.',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
