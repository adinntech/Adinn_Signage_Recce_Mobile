import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/network/api_config.dart';
import '../../../core/theme/app_theme.dart';
import '../../../l10n/l10n.dart';
import '../../live_auth/presentation/live_auth_controller.dart';
import '../data/live_services.dart';

/// Result of asking a server whether it is the Adinn backend. [error] null = reachable and healthy.
typedef ServerCheck = Future<String?> Function(String apiBase);
/// Test hook: replaces the real network check.
ServerCheck? serverCheckOverride;

/// GET `<api>/health` with a plain client: no interceptors, so NO token of any server is ever sent to the address being tested.
Future<String?> checkServer(String apiBase) async {
  final check = serverCheckOverride;
  if (check != null) return check(apiBase);
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 8), receiveTimeout: const Duration(seconds: 8), validateStatus: (_) => true, followRedirects: false));
  try {
    final r = await dio.get<dynamic>('$apiBase/health');
    final d = r.data;
    if (r.statusCode == 200 && d is Map && d['success'] == true && d['data'] is Map && (d['data'] as Map)['status'] == 'ok') return null;
    if (r.statusCode == 404) return 'The server answered, but this is not the Adinn backend address (health check not found).';
    return 'The server answered with an unexpected response. Check the address.';
  } on DioException catch (e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.sendTimeout:
        return 'The server did not answer in time. Check the address, network and that the server is running.';
      case DioExceptionType.badCertificate:
        return 'The server certificate is not trusted. Use a server with a valid HTTPS certificate.';
      default:
        return 'Unable to connect to this server. Please check the IP address, network and server status.';
    }
  } catch (_) {
    return 'Unable to connect to this server. Please check the IP address, network and server status.';
  } finally {
    dio.close();
  }
}

/// The one Change Server popup (login and Profile). Returns true when a new server was applied.
Future<bool> showChangeServerSheet(BuildContext context) async {
  final r = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (_) => const _ChangeServerSheet(),
  );
  return r == true;
}

/// Server icon of the login screen and of the Profile header.
class ServerIconButton extends StatelessWidget {
  const ServerIconButton({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
        key: const ValueKey('server-icon'),
        tooltip: context.ui('Change Server'),
        icon: const Icon(Icons.dns_outlined, color: AdinnColors.red),
        onPressed: () => showChangeServerSheet(context),
      );
}

enum _Status { idle, checking, failed }

class _ChangeServerSheet extends StatefulWidget {
  const _ChangeServerSheet();
  @override
  State<_ChangeServerSheet> createState() => _ChangeServerSheetState();
}

class _ChangeServerSheetState extends State<_ChangeServerSheet> {
  late final _url = TextEditingController(text: ApiConfig.displayUrl);
  var _status = _Status.idle;
  String? _error;
  var _busy = false;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return; // double tap
    final problem = serverUrlProblem(_url.text);
    if (problem != null) return setState(() { _error = problem; _status = _Status.failed; });
    final base = normalizeServerUrl(_url.text)!;
    if (base == ApiConfig.baseUrl) return Navigator.pop(context, false); // nothing changes
    _busy = true;
    setState(() { _error = null; _status = _Status.checking; });
    try {
      final bad = await checkServer(base);
      if (!mounted) return;
      if (bad != null) return setState(() { _error = bad; _status = _Status.failed; });
      final services = context.read<LiveServices?>();
      final signedIn = context.read<LiveAuthController?>()?.user != null;
      if (signedIn && services != null) {
        // Another server is another sign-in authority: the old tokens are never sent there. Work in progress blocks the switch.
        final codes = services.lifecycle.activeProjects.map((p) => p.projectCode.isEmpty ? p.projectId : p.projectCode).toList();
        if (services.lifecycle.hasActive) return setState(() { _error = '${context.ui('You have active project sessions. End them before logging out.')}${codes.isEmpty ? '' : '\n${codes.join(', ')}'}'; _status = _Status.failed; });
        if (services.queue.totalPending > 0 || (services.tracking?.pending ?? 0) > 0) {
          return setState(() { _error = context.ui('Photos or location points are still waiting to upload. Let them upload before changing the server.'); _status = _Status.failed; });
        }
        final ok = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text(ctx.ui('Change server?')),
                content: Text(ctx.ui('You will be signed out and must sign in again on the new server.')),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.ui('Cancel'))),
                  FilledButton(key: const ValueKey('server-switch-confirm'), onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.ui('Continue'))),
                ],
              ),
            ) ??
            false;
        if (!ok || !mounted) return setState(() => _status = _Status.idle);
        try {
          await services.signOut(); // on the OLD server, while its token still works
        } on ActiveSessionsBlock {
          if (mounted) setState(() { _error = context.ui('You have active project sessions. End them before logging out.'); _status = _Status.failed; });
          return;
        } catch (_) {
          if (mounted) setState(() { _error = context.ui('Could not sign out from the current server. The server was not changed.'); _status = _Status.failed; });
          return;
        }
      }
      await ApiConfig.apply(base);
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.pop(context, true);
      messenger?.showSnackBar(SnackBar(content: Text(context.ui('Server configuration updated successfully.'))));
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final checking = _status == _Status.checking;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Stack(alignment: Alignment.center, children: [
              Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(2)))),
            ]),
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(key: const ValueKey('server-close'), tooltip: context.ui('Cancel'), icon: const Icon(Icons.close), onPressed: checking ? null : () => Navigator.pop(context, false)),
            ),
            Center(child: CircleAvatar(radius: 30, backgroundColor: AdinnColors.red.withValues(alpha: 0.1), child: const Icon(Icons.dns_outlined, color: AdinnColors.red, size: 30))),
            const SizedBox(height: 10),
            Text(context.ui('Change Server'), textAlign: TextAlign.center, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(context.ui('Update the backend server address (IP / Domain).'), textAlign: TextAlign.center, style: const TextStyle(color: AdinnColors.muted)),
            const SizedBox(height: 16),
            Text(context.ui('Server URL / IP Address'), style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            TextField(
              key: const ValueKey('server-url'),
              controller: _url,
              enabled: !checking,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() { _error = null; _status = _Status.idle; }),
              onSubmitted: (_) => _save(),
              decoration: const InputDecoration(prefixIcon: Icon(Icons.link), hintText: 'http://192.168.1.57:4000/'),
            ),
            const SizedBox(height: 10),
            if (_error != null)
              _note(Icons.error_outline, _error!, Colors.red.shade50, Colors.red.shade800, const ValueKey('server-error'))
            else
              _note(Icons.info_outline, context.ui('Enter the backend IP or base URL to connect the app.'), const Color(0xFFEFF6FF), Colors.black87, const ValueKey('server-info')),
            const SizedBox(height: 14),
            FilledButton(
              key: const ValueKey('server-save'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              onPressed: checking ? null : _save,
              child: checking ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white)) : Text(context.ui('Save & Apply')),
            ),
            const SizedBox(height: 8),
            TextButton(key: const ValueKey('server-cancel'), onPressed: checking ? null : () => Navigator.pop(context, false), child: Text(context.ui('Cancel'))),
          ]),
        ),
      ),
    );
  }

  Widget _note(IconData icon, String text, Color bg, Color fg, Key key) => Container(
        key: key,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: fg, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(color: fg))),
        ]),
      );
}
