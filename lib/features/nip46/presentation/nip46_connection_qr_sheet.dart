import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:symudol/app/route_pop.dart';
import 'package:symudol/app/sensitive_clipboard.dart';
import 'package:symudol/app/sensitive_selection.dart';
import 'package:symudol/features/profile/domain/relay_list.dart';

import '../application/nip46_providers.dart';
import '../domain/nip46_connection_token.dart';
import 'nip46_own_relays.dart';
import 'nip46_qr_scan_screen.dart';

class Nip46ConnectionQrSheet extends ConsumerStatefulWidget {
  const Nip46ConnectionQrSheet({super.key});

  @override
  ConsumerState<Nip46ConnectionQrSheet> createState() =>
      _Nip46ConnectionQrSheetState();
}

class _Nip46ConnectionQrSheetState
    extends ConsumerState<Nip46ConnectionQrSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  Nip46BunkerToken? _generatedToken;
  bool _isGenerating = false;
  String? _generateError;

  final _importController = TextEditingController();
  bool _isImporting = false;
  String? _importError;
  // Whether there is a camera to scan with (#31); null until known.
  bool? _canScan;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    ref.read(nip46QrScannerProvider).isAvailable().then((available) {
      if (mounted) setState(() => _canScan = available);
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _importController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      maxChildSize: 0.9,
      minChildSize: 0.4,
      expand: false,
      builder: (_, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'New NIP-46 Connection',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabController,
            tabs: const [
              Tab(text: 'Generate bunker://'),
              Tab(text: 'Connect to a client'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _GenerateTab(
                  token: _generatedToken,
                  isGenerating: _isGenerating,
                  error: _generateError,
                  onGenerate: _onGenerate,
                ),
                _ImportTab(
                  controller: _importController,
                  isImporting: _isImporting,
                  error: _importError,
                  onImport: _onImport,
                  onScan: _canScan == true ? _onScan : null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _onGenerate() async {
    setState(() {
      _isGenerating = true;
      _generateError = null;
    });
    try {
      final token = await ref
          .read(nip46ControllerProvider.notifier)
          .initiateBunkerSession();
      // A vault lock can close the sheet meanwhile (#123).
      if (!mounted) return;
      setState(() {
        _generatedToken = token;
        _isGenerating = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _generateError = e.toString();
        _isGenerating = false;
      });
    }
  }

  /// Scans a client's code and imports it as if it had been pasted (#31).
  Future<void> _onScan() async {
    final uri = await ref.read(nip46QrScannerProvider).scan(context);
    if (uri == null || !mounted) return;
    _importController.text = uri;
    await _onImport();
  }

  Future<void> _onImport() async {
    final uri = _importController.text.trim();
    if (uri.isEmpty) {
      setState(() => _importError = 'Paste a nostrconnect:// URI first');
      return;
    }
    if (!uri.startsWith('nostrconnect://')) {
      setState(() => _importError = 'URI must start with nostrconnect://');
      return;
    }
    setState(() {
      _isImporting = true;
      _importError = null;
    });
    try {
      await ref
          .read(nip46ControllerProvider.notifier)
          .importNostrconnectToken(uri);
      if (mounted) popIfCurrent(context);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _importError = e.toString();
        _isImporting = false;
      });
    }
  }
}

class _GenerateTab extends ConsumerWidget {
  final Nip46BunkerToken? token;
  final bool isGenerating;
  final String? error;
  final VoidCallback onGenerate;

  const _GenerateTab({
    required this.token,
    required this.isGenerating,
    required this.error,
    required this.onGenerate,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final relays = remoteSigningRelays(watchOwnRelays(ref) ?? const []);
    ref.watch(nip46ControllerProvider.select((s) => s.notifyAboutRequests));
    final notifyRelay = ref
        .read(nip46ControllerProvider.notifier)
        .relayForNewConnections;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Generate a bunker:// token and share it with a NIP-46 compatible '
            'client (e.g. Amethyst, Nostria). The client will initiate the connection.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 24),
          if (token == null) ...[
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Nip46OwnRelays(
              builder: (context, own) => relays.isEmpty
                  ? const Nip46RelayNote(
                      'Your relay list has no secure (wss://) relay to use.',
                      isError: true,
                    )
                  : Column(
                      children: [
                        Nip46RelayNote(
                          notifyRelay == null
                              ? 'The token will use the relays in your relay '
                                    'list:'
                              : "The token will use Diogel's relay, for "
                                    'notifications, and the relays in your '
                                    'relay list:',
                        ),
                        for (final relay in withRelayFirst(notifyRelay, relays))
                          Nip46RelayRow(relay),
                      ],
                    ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: isGenerating || relays.isEmpty ? null : onGenerate,
              child: isGenerating
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Generate bunker:// token'),
            ),
          ] else ...[
            Text(
              'Share this token with your NIP-46 client:',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            _TokenQrCode(uri: token!.toUri()),
            const SizedBox(height: 16),
            _TokenDisplay(uri: token!.toUri()),
            const SizedBox(height: 16),
            Text(
              'Waiting for client to connect…',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.outline,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }
}

class _ImportTab extends StatelessWidget {
  final TextEditingController controller;
  final bool isImporting;
  final String? error;
  final VoidCallback onImport;
  // Null with no camera: the button is hidden.
  final VoidCallback? onScan;

  const _ImportTab({
    required this.controller,
    required this.isImporting,
    required this.error,
    required this.onImport,
    required this.onScan,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Scan the nostrconnect:// code a client app shows, or paste its '
            'nostrconnect:// URI.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          if (onScan != null) ...[
            OutlinedButton.icon(
              key: const Key('nip46ScanQrCode'),
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan QR code'),
              onPressed: isImporting ? null : onScan,
            ),
            const SizedBox(height: 16),
          ],
          // No Copy or Cut: the URI carries the client's secret (#96).
          NoSelectionCopy(
            child: TextField(
              controller: controller,
              decoration: InputDecoration(
                labelText: 'nostrconnect:// URI',
                hintText: 'nostrconnect://…',
                border: const OutlineInputBorder(),
                errorText: error,
                suffixIcon: IconButton(
                  icon: const Icon(Icons.paste),
                  tooltip: 'Paste',
                  onPressed: () async {
                    final data =
                        await Clipboard.getData(Clipboard.kTextPlain);
                    if (data?.text != null) {
                      controller.text = data!.text!;
                    }
                  },
                ),
              ),
              maxLines: 3,
              keyboardType: TextInputType.url,
              contextMenuBuilder: noCopyContextMenuBuilder,
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: isImporting ? null : onImport,
            child: isImporting
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Import and connect'),
          ),
        ],
      ),
    );
  }
}

/// The bunker:// token as a QR code for a client to scan (#31). Dark on
/// white with a quiet zone, so it scans in the dark theme too. FLAG_SECURE
/// keeps it out of screenshots (SR-23).
class _TokenQrCode extends StatelessWidget {
  final String uri;
  const _TokenQrCode({required this.uri});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Semantics(
        label: 'bunker:// token QR code',
        child: QrImageView(
          key: const Key('nip46BunkerQrCode'),
          data: uri,
          size: 240,
          backgroundColor: Colors.white,
          padding: const EdgeInsets.all(16),
          errorCorrectionLevel: QrErrorCorrectLevel.M,
        ),
      ),
    );
  }
}

class _TokenDisplay extends StatelessWidget {
  final String uri;
  const _TokenDisplay({required this.uri});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            uri,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              icon: const Icon(Icons.copy, size: 16),
              label: const Text('Copy'),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                try {
                  // Marked sensitive: the URI carries the connection secret.
                  await copySensitiveText(uri, label: 'bunker URI');
                } catch (_) {
                  messenger.showSnackBar(
                    const SnackBar(content: Text('Could not copy the bunker:// token')),
                  );
                  return;
                }
                messenger.showSnackBar(
                  const SnackBar(
                    content: Text('bunker:// token copied'),
                    duration: Duration(seconds: 2),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
