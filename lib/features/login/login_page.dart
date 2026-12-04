import 'dart:async';

// The new API (nativeapi) of window_manager 0.7 is still recent; we use the legacy bridge.
// ignore_for_file: deprecated_member_use
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/legacy.dart';

import '../../api/discovery.dart';
import '../../api/jellyfin.dart' show serverErrorMessage;
import '../../api/server_address.dart';
import '../../state/session.dart';
import '../../l10n/l10n.dart';
import '../../ui/responsive.dart';
import '../../ui/theme.dart';

/// Sign in with the Jellyfin account. The password only goes to the server;
/// the app stores only the token.
class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key});
  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  late final TextEditingController _lan;
  late final TextEditingController _wan;
  late final TextEditingController _extras;
  bool _busy = false;
  bool _showServer = false;
  bool _obscure = true;
  String? _error;

  /// Jellyfin servers found on the local network (UDP discovery).
  List<DiscoveredServer> _found = const [];
  bool _discovering = false;
  StreamSubscription<List<DiscoveredServer>>? _discovery;

  @override
  void initState() {
    super.initState();
    final u = ref.read(sessionProvider.notifier).urls;
    _lan = TextEditingController(text: u.lan);
    _wan = TextEditingController(text: u.wan);
    _extras = TextEditingController(text: ref.read(extrasUrlProvider));
    // No saved address nor one embedded in the build: the server field already shows open.
    _showServer =
        (u.wan.isEmpty && u.lan.isEmpty) ||
        ref.read(sessionProvider.notifier).adding;
    _user.text = ref.read(prefsProvider).getString('lastUser') ?? '';
    if (_showServer) _discover();
  }

  @override
  void dispose() {
    _discovery?.cancel();
    for (final c in [_user, _pass, _lan, _wan, _extras]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Looks for Jellyfin servers on the local network (a few seconds; quiet when it finds none).
  void _discover() {
    if (!discoveryAvailable) return;
    _discovery?.cancel();
    setState(() => _discovering = true);
    _discovery = discoverServers().listen(
      (list) {
        if (mounted) setState(() => _found = list);
      },
      onDone: () {
        if (mounted) setState(() => _discovering = false);
      },
    );
  }

  /// A found server goes into the main address when it is empty, otherwise into the local one.
  void _useFound(DiscoveredServer s) {
    setState(() {
      if (_wan.text.trim().isEmpty || _wan.text.trim() == s.address) {
        _wan.text = s.address;
      } else {
        _lan.text = s.address;
      }
      _error = null;
    });
  }

  /// Checks the typed addresses and completes them (scheme, Jellyfin's port, base path), so the
  /// person learns what is wrong before typing a password for nothing. The local address may fail
  /// (away from home) as long as the main one works, and vice versa. Null = error shown.
  Future<ServerUrls?> _checkServers() async {
    final wanRaw = _wan.text.trim();
    final lanRaw = _lan.text.trim();
    if (wanRaw.isEmpty && lanRaw.isEmpty) {
      setState(() {
        _showServer = true;
        _error = context.l10n.loginServerRequired;
      });
      return null;
    }
    Future<Object?> check(String raw, Duration t) => raw.isEmpty
        ? Future.value(null)
        : resolveServer(
            raw,
            timeout: t,
          ).then<Object?>((v) => v, onError: (Object e) => e);
    final res = await Future.wait([
      check(wanRaw, const Duration(seconds: 8)),
      check(lanRaw, const Duration(seconds: 3)),
    ]);
    if (!mounted) return null;
    String pick(String raw, Object? r) => r is ServerInfo
        ? r.url
        : raw.isEmpty
        ? ''
        : (serverCandidates(raw)?.first ?? '');
    ServerError? err(Object? r) => r is ServerError
        ? r
        : r == null || r is ServerInfo
        ? null
        : const ServerError(ServerFailure.unreachable);
    final wanErr = err(res[0]), lanErr = err(res[1]);
    // A malformed address is always reported; otherwise one working address is enough.
    final ok = res.any((r) => r is ServerInfo);
    final shown = wanErr?.kind == ServerFailure.badAddress
        ? wanErr
        : lanErr?.kind == ServerFailure.badAddress
        ? lanErr
        : ok
        ? null
        : (wanErr ?? lanErr);
    if (shown != null) {
      setState(() {
        _showServer = true;
        _error = serverErrorMessage(shown);
      });
      return null;
    }
    final wan = pick(wanRaw, res[0]), lan = pick(lanRaw, res[1]);
    _wan.text = wan;
    _lan.text = lan;
    return ServerUrls(lan, wan);
  }

  Future<void> _submit() async {
    if (_wan.text.trim().isEmpty && _lan.text.trim().isEmpty) {
      setState(() {
        _showServer = true;
        _error = context.l10n.loginServerRequired;
      });
      return;
    }
    if (_user.text.trim().isEmpty) {
      setState(() => _error = context.l10n.loginUserRequired);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final urls = await _checkServers();
      if (urls == null) return;
      await ref.read(prefsProvider).setString('lastUser', _user.text.trim());
      await ref.read(extrasUrlProvider.notifier).set(_extras.text);
      await ref
          .read(sessionProvider.notifier)
          .login(urls, _user.text.trim(), _pass.text);
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      _pass.clear();
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Sign in without typing the password: shows a code to approve in Jellyfin on an already
  /// signed-in device.
  Future<void> _quickConnect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final ServerUrls? checked;
    try {
      checked = await _checkServers();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (checked == null || !mounted) return;
    final urls = checked;
    await ref.read(extrasUrlProvider.notifier).set(_extras.text);
    if (!mounted) return;
    final err = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _QuickConnectDialog(urls),
    );
    if (err != null && mounted) setState(() => _error = err);
  }

  InputDecoration _dec(String label, {Widget? suffix}) => InputDecoration(
    labelText: label,
    filled: true,
    fillColor: Pm.elevated,
    suffixIcon: suffix,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(6),
      borderSide: BorderSide(color: Pm.muted),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(6),
      borderSide: BorderSide(color: Pm.muted),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(6),
      borderSide: const BorderSide(color: Colors.white, width: 2),
    ),
  );

  /// "Servers on your network": tap one to use its address. Hidden when nothing answers (it is
  /// only a shortcut), except for the small search line while looking.
  Widget _discoveredList() {
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l.loginDiscovered,
                  style: TextStyle(
                    color: Pm.subdued,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (_discovering)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                IconButton(
                  icon: Icon(Icons.refresh, color: Pm.subdued, size: 20),
                  tooltip: l.loginDiscoverRefresh,
                  onPressed: _busy ? null : _discover,
                ),
            ],
          ),
          // Announced when it changes ("Looking…", "None found").
          if (_found.isEmpty)
            Semantics(
              liveRegion: true,
              container: true,
              child: Text(
                _discovering ? l.loginDiscovering : l.loginDiscoverNone,
                style: TextStyle(color: Pm.muted, fontSize: 12),
              ),
            ),
          for (final s in _found)
            Material(
              color: Colors.transparent,
              child: ListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                ),
                leading: ExcludeSemantics(
                  child: Icon(Icons.dns_outlined, color: Pm.accent),
                ),
                title: Text(
                  s.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  s.hostLabel,
                  style: TextStyle(color: Pm.subdued, fontSize: 12),
                ),
                trailing: ExcludeSemantics(
                  child: Icon(Icons.north_west, color: Pm.subdued, size: 18),
                ),
                onTap: _busy ? null : () => _useFound(s),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Pm.black,
      body: SafeArea(
        child: Column(
          children: [
            // Draggable title bar (the window has no frame).
            if (isDesktop)
              SizedBox(
                height: 40,
                child: Row(
                  children: [
                    // Not const: the test compiler rejects DragToMoveArea in a const
                    // expression ("A const constructor can't have a body") once it rebuilds.
                    // ignore: prefer_const_constructors
                    // Mouse only: screen readers move the window with the system's own controls.
                    Expanded(
                      child: ExcludeSemantics(
                        child: DragToMoveArea(child: const SizedBox.expand()),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close, size: 18, color: Pm.subdued),
                      tooltip: context.l10n.commonClose,
                      onPressed: () => windowManager.close(),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  child: Container(
                    width: 440,
                    padding: EdgeInsets.all(isCompact(context) ? 24 : 40),
                    decoration: BoxDecoration(
                      color: Pm.base,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: AutofillGroup(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Center(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(20),
                              child: Image.asset(
                                'assets/icon/pudim_256.png',
                                width: 96,
                                height: 96,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            context.l10n.loginTitle,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            context.l10n.loginSubtitle,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Pm.subdued),
                          ),
                          const SizedBox(height: 32),
                          if (_error != null) ...[
                            // Read out as soon as it appears.
                            Semantics(
                              liveRegion: true,
                              container: true,
                              child: Container(
                                padding: const EdgeInsets.all(12),
                                color: const Color(0xFFE91429),
                                child: Row(
                                  children: [
                                    const ExcludeSemantics(
                                      child: Icon(
                                        Icons.error_outline,
                                        size: 20,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _error!,
                                        style: const TextStyle(
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                          ],
                          TextField(
                            controller: _user,
                            autofocus: _user.text.isEmpty,
                            autofillHints: const [AutofillHints.username],
                            decoration: _dec(context.l10n.loginUsername),
                            textInputAction: TextInputAction.next,
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _pass,
                            autofocus: _user.text.isNotEmpty,
                            obscureText: _obscure,
                            autofillHints: const [AutofillHints.password],
                            decoration: _dec(
                              context.l10n.loginPassword,
                              suffix: IconButton(
                                icon: Icon(
                                  _obscure
                                      ? Icons.visibility_off
                                      : Icons.visibility,
                                  color: Pm.subdued,
                                ),
                                tooltip: _obscure
                                    ? context.l10n.loginShowPassword
                                    : context.l10n.loginHidePassword,
                                onPressed: () =>
                                    setState(() => _obscure = !_obscure),
                              ),
                            ),
                            onSubmitted: (_) => _busy ? null : _submit(),
                          ),
                          const SizedBox(height: 24),
                          ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: Pm.accent,
                                foregroundColor: Pm.onAccent,
                              ),
                              onPressed: _busy ? null : _submit,
                              child: _busy
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.black,
                                      ),
                                    )
                                  : Text(
                                      context.l10n.loginSubmit,
                                      // Large text (18, bold): readable on every theme's accent.
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 18,
                                      ),
                                    ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Pm.text,
                                side: BorderSide(color: Pm.muted),
                              ),
                              icon: const Icon(Icons.qr_code_2, size: 20),
                              label: Text(
                                context.l10n.loginQuickConnect,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              onPressed: _busy ? null : _quickConnect,
                            ),
                          ),
                          if (ref.read(sessionProvider.notifier).adding) ...[
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: _busy
                                  ? null
                                  : () => ref
                                        .read(sessionProvider.notifier)
                                        .cancelAdd(),
                              child: Text(
                                context.l10n.loginBackToAccount,
                                style: TextStyle(color: Pm.text),
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          TextButton(
                            onPressed: () {
                              setState(() => _showServer = !_showServer);
                              if (_showServer && _found.isEmpty) _discover();
                            },
                            child: Text(
                              _showServer
                                  ? context.l10n.loginHideAddresses
                                  : context.l10n.loginServerAddress,
                              style: TextStyle(color: Pm.subdued),
                            ),
                          ),
                          if (_showServer) ...[
                            if (discoveryAvailable) _discoveredList(),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _wan,
                              keyboardType: TextInputType.url,
                              decoration: _dec(
                                context.l10n.loginJellyfinServer,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              context.l10n.loginJellyfinServerExample,
                              style: TextStyle(color: Pm.muted, fontSize: 12),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _lan,
                              keyboardType: TextInputType.url,
                              decoration: _dec(context.l10n.loginLocalNetwork),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              context.l10n.loginLocalNetworkExample,
                              style: TextStyle(color: Pm.muted, fontSize: 12),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _extras,
                              keyboardType: TextInputType.url,
                              decoration: _dec(context.l10n.loginExtrasServer),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              context.l10n.loginExtrasServerHint,
                              style: TextStyle(color: Pm.muted, fontSize: 12),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shows the Quick Connect code and waits for someone to approve (closes itself on sign-in).
/// Returns the error message, or null when signed in or the user cancelled.
class _QuickConnectDialog extends ConsumerStatefulWidget {
  final ServerUrls urls;
  const _QuickConnectDialog(this.urls);
  @override
  ConsumerState<_QuickConnectDialog> createState() =>
      _QuickConnectDialogState();
}

class _QuickConnectDialogState extends ConsumerState<_QuickConnectDialog> {
  String? _code;
  Timer? _timer;
  bool _checking = false;
  final _started = DateTime.now();

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    final s = ref.read(sessionProvider.notifier);
    try {
      final (api, secret, code) = await s.quickConnectStart(widget.urls);
      if (!mounted) return;
      setState(() => _code = code);
      _timer = Timer.periodic(const Duration(seconds: 3), (_) async {
        if (_checking) return;
        if (DateTime.now().difference(_started) > const Duration(minutes: 5)) {
          _timer?.cancel();
          if (mounted) {
            Navigator.pop(context, appL10n.loginQcExpired);
          }
          return;
        }
        _checking = true;
        try {
          if (await s.quickConnectPoll(widget.urls, api, secret)) {
            _timer?.cancel();
            if (mounted) Navigator.pop(context);
          }
        } catch (_) {
          // no response yet: retry in 3 s
        } finally {
          _checking = false;
        }
      });
    } catch (e) {
      if (mounted) {
        Navigator.pop(context, e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    return AlertDialog(
      title: const Text('Quick Connect'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.loginQcInstructions,
              style: TextStyle(color: Pm.subdued),
            ),
            const SizedBox(height: 20),
            Center(
              child: code == null
                  ? SizedBox(
                      height: 48,
                      child: Center(
                        child: CircularProgressIndicator(color: Pm.accent),
                      ),
                    )
                  : SelectableText(
                      code,
                      style: const TextStyle(
                        fontSize: 40,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 8,
                      ),
                    ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    context.l10n.loginQcWaiting,
                    style: TextStyle(color: Pm.subdued, fontSize: 13),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.commonCancel),
        ),
      ],
    );
  }
}
