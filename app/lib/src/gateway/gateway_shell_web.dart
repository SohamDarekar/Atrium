import 'dart:async';
import 'dart:convert';

import 'package:core_models/core_models.dart';
import 'package:core_networking/core_networking.dart';
import 'package:core_networking/gateway_client.dart';
import 'package:core_profile/core_profile.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:web/web.dart' as web;

import '../client_certificate.dart';
import '../preferences.dart';
import '../share_intake/share_intake.dart';
import 'passkey_unlock_web.dart';

enum _Stage { checking, unreachable, setup, signIn, ready }

/// The web build's gate in front of the app.
///
/// The app is only usable through the Atrium Gateway, which forwards
/// nothing for a browser without a session. This gate:
///
/// * on first use, takes the setup code from the gateway's logs and creates
///   this device's passkey;
/// * on a device that was already enrolled, signs in with the passkey
///   (Face ID);
/// * on another device, enrols it with a code from an enrolled one;
/// * once signed in, registers every profile's instances with the gateway,
///   which forwards only to those;
/// * comes back over the app when the gateway says the session is gone,
///   keeping the app's state underneath.
class GatewayShell extends ConsumerStatefulWidget {
  const GatewayShell({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<GatewayShell> createState() => _GatewayShellState();
}

class _GatewayShellState extends ConsumerState<GatewayShell> {
  final GatewayClient _client = GatewayClient();
  _Stage _stage = _Stage.checking;
  bool _enrolled = false;
  bool _everReady = false;
  StreamSubscription<void>? _lost;
  AppLifecycleListener? _lifecycle;

  @override
  void initState() {
    super.initState();
    _lost = gatewayUnauthenticated.stream.listen((_) {
      if (mounted && _stage == _Stage.ready) {
        GatewayAllowList.reset();
        PasskeyUnlock.instance.prefetch();
        setState(() => _stage = _Stage.signIn);
      }
    });
    _check();
    // Shares sent from the iOS Shortcut while Atrium was closed arrive when
    // it comes back to the front.
    _lifecycle = AppLifecycleListener(onResume: _collectShares);
  }

  @override
  void dispose() {
    _lost?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    try {
      await _checkInner();
    } on Object {
      if (mounted) setState(() => _stage = _Stage.unreachable);
    }
  }

  Future<void> _checkInner() async {
    setState(() => _stage = _Stage.checking);
    final GatewayHealth health = await _client.health();
    if (!mounted) return;
    if (!health.reachable) {
      setState(() => _stage = _Stage.unreachable);
      return;
    }
    if (await _client.hasSession()) {
      await _ready();
      return;
    }
    if (!mounted) return;
    _enrolled = health.enrolled;
    if (health.enrolled) PasskeyUnlock.instance.prefetch();
    setState(() => _stage = health.enrolled ? _Stage.signIn : _Stage.setup);
  }

  Future<void> _ready() async {
    try {
      await GatewayAllowList.setAll(_allInstances());
    } on Object {
      // A request to an instance retries the registration on its own.
    }
    // The gateway holds the client certificate; only now can it be asked.
    unawaited(ref.read(clientCertificateProvider.notifier).reload());
    if (!mounted) return;
    setState(() {
      _stage = _Stage.ready;
      _everReady = true;
    });
    // After the app is built, so the share listener is subscribed.
    WidgetsBinding.instance.addPostFrameCallback((_) => _collectShares());
  }

  /// `https://<gateway>/link/<rest>` is the web form of `atrium://<rest>`
  /// (iOS gives home-screen web apps no custom URL scheme). Read once, then
  /// the address bar goes back to the app's root.
  String? _pendingLink = _readLink();

  static String? _readLink() {
    final web.Location loc = web.window.location;
    const String prefix = '/link/';
    if (!loc.pathname.startsWith(prefix)) return null;
    final String rest = loc.pathname.substring(prefix.length);
    final String query = loc.search;
    web.window.history.replaceState(null, '', '/${loc.hash}');
    if (rest.isEmpty) return null;
    return 'atrium://$rest$query';
  }

  Future<void> _collectShares() async {
    if (_stage != _Stage.ready) return;
    final String? link = _pendingLink;
    _pendingLink = null;
    if (link != null) {
      ref.read(shareIntakeProvider).inject(<String, Object?>{'kind': 'link', 'uri': link});
    }
    final List<Map<String, dynamic>> items;
    try {
      items = await _client.takeShares();
    } on Object {
      return;
    }
    if (!mounted) return;
    final ShareIntake intake = ref.read(shareIntakeProvider);
    for (final Map<String, dynamic> item in items) {
      if (item['kind'] == 'file') {
        try {
          intake.inject(<String, Object?>{
            'kind': 'file',
            'bytes': base64.decode('${item['bytes']}'),
            'name': item['name'],
          });
        } on FormatException {
          continue;
        }
      } else {
        intake.inject(<String, Object?>{'kind': 'text', 'value': item['value']});
      }
    }
  }

  List<Instance> _allInstances() {
    final List<Profile> profiles =
        ref.read(profileListProvider).value ?? const <Profile>[];
    return <Instance>[
      for (final Profile p in profiles) ...p.instances,
    ];
  }

  bool get _persist => !ref.read(preferencesProvider).biometricEnabled;

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<List<Profile>>>(profileListProvider,
        (AsyncValue<List<Profile>>? _, AsyncValue<List<Profile>> next) {
      if (_stage == _Stage.ready && next.hasValue) {
        unawaited(
          GatewayAllowList.setAll(_allInstances()).catchError((Object _) {}),
        );
      }
    });
    final Widget? gate = switch (_stage) {
      _Stage.ready => null,
      _Stage.checking => const _Centered(child: ExpressiveProgressIndicator()),
      _Stage.unreachable => _Unreachable(onRetry: _check),
      _Stage.setup => _SetupView(
          client: _client,
          persist: _persist,
          onDone: _ready,
          onSignIn: _enrolled
              ? () => setState(() => _stage = _Stage.signIn)
              : null,
        ),
      _Stage.signIn => _SignInView(
          client: _client,
          persist: _persist,
          onDone: _ready,
          onEnrol: () => setState(() => _stage = _Stage.setup),
        ),
    };
    return Stack(
      children: <Widget>[
        if (_everReady) widget.child,
        if (gate != null)
          Positioned.fill(
            // Above the router, so it brings its own Overlay for text
            // fields and its own Material. Keyed by stage: an Overlay reads
            // its entries once.
            child: Overlay(
              key: ValueKey<_Stage>(_stage),
              initialEntries: <OverlayEntry>[
                OverlayEntry(builder: (BuildContext _) => _Page(child: gate)),
              ],
            ),
          ),
      ],
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Insets.lg),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.all(48), child: Center(child: child));
}

class _Header extends StatelessWidget {
  const _Header({required this.icon, required this.title, required this.body});
  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      children: <Widget>[
        Icon(icon, size: 64, color: theme.colorScheme.primary),
        const SizedBox(height: Insets.md),
        Text(title,
            style: theme.textTheme.headlineSmall, textAlign: TextAlign.center),
        const SizedBox(height: Insets.sm),
        Text(
          body,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: Insets.lg),
      ],
    );
  }
}

class _ErrorText extends StatelessWidget {
  const _ErrorText(this.message);
  final String? message;
  @override
  Widget build(BuildContext context) {
    if (message == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: Insets.md),
      child: Text(
        message!,
        textAlign: TextAlign.center,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}

class _Unreachable extends StatelessWidget {
  const _Unreachable({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        const _Header(
          icon: Icons.cloud_off_outlined,
          title: "Can't reach the gateway",
          body: 'Atrium needs its gateway to reach your services. '
              'Check your connection and that the gateway is running.',
        ),
        FilledButton.icon(
          onPressed: onRetry,
          icon: const Icon(Icons.refresh),
          label: const Text('Try again'),
        ),
      ],
    );
  }
}

String _message(Object e) {
  if (e is GatewayClientException) {
    return switch (e.code) {
      'bad-code' => 'That code is not valid. After 5 wrong tries a code '
          'stops working: restart the gateway for a new setup code, or make '
          'a new one on a device that is set up.',
      'bad-ticket' || 'bad-challenge' => 'That took too long. Start again.',
      'unknown-credential' => 'This passkey is no longer enrolled. Set this '
          'device up again with a code.',
      'NotAllowedError' || 'AbortError' || 'cancelled' => 'Cancelled.',
      'InvalidStateError' => 'This device already has a passkey for Atrium. '
          'Sign in instead.',
      'NotSupportedError' ||
      'SecurityError' =>
        'This browser cannot make a passkey here. On iPhone, open Atrium '
            'in Safari over https.',
      'rate-limited' || 'busy' => 'Too many tries. Wait a minute.',
      final String c when c.startsWith('webauthn:') =>
        'The passkey was not accepted ($c).',
      _ => 'The gateway refused (${e.code}).',
    };
  }
  return 'Something went wrong. Try again.';
}

class _SetupView extends StatefulWidget {
  const _SetupView({
    required this.client,
    required this.persist,
    required this.onDone,
    required this.onSignIn,
  });

  final GatewayClient client;
  final bool persist;
  final Future<void> Function() onDone;
  final VoidCallback? onSignIn;

  @override
  State<_SetupView> createState() => _SetupViewState();
}

class _SetupViewState extends State<_SetupView> {
  final TextEditingController _code = TextEditingController();
  late final TextEditingController _name = TextEditingController(
    text: isIOSDevice ? 'iPhone' : 'Browser',
  );
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final String ticket =
          await widget.client.redeemCode(_code.text.trim().toUpperCase());
      await widget.client.enrol(
        ticket: ticket,
        deviceName: _name.text.trim(),
        persist: widget.persist,
      );
      PasskeyUnlock.instance.noteSignedIn();
      await widget.onDone();
    } on Object catch (e) {
      if (mounted) setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _Header(
          icon: Icons.key_outlined,
          title: 'Set up this device',
          body: 'Enter the setup code from the gateway logs, or a code made '
              'on a device that is already set up (Settings, Gateway). '
              'This device then gets a passkey, unlocked with Face ID.',
        ),
        TextField(
          controller: _code,
          enabled: !_busy,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          autocorrect: false,
          enableSuggestions: false,
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.allow(RegExp('[A-Za-z0-9-]')),
          ],
          decoration: const InputDecoration(
            labelText: 'Code',
            hintText: 'XXXXX-XXXXX',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: Insets.md),
        TextField(
          controller: _name,
          enabled: !_busy,
          maxLength: 60,
          decoration: const InputDecoration(
            labelText: 'Device name',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: Insets.sm),
        FilledButton.icon(
          onPressed: _busy ? null : _submit,
          icon: _busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.face_outlined),
          label: const Text('Create passkey'),
        ),
        _ErrorText(_error),
        if (widget.onSignIn != null) ...<Widget>[
          const SizedBox(height: Insets.md),
          TextButton(
            onPressed: _busy ? null : widget.onSignIn,
            child: const Text('This device is already set up'),
          ),
        ],
      ],
    );
  }
}

class _SignInView extends StatefulWidget {
  const _SignInView({
    required this.client,
    required this.persist,
    required this.onDone,
    required this.onEnrol,
  });

  final GatewayClient client;
  final bool persist;
  final Future<void> Function() onDone;
  final VoidCallback onEnrol;

  @override
  State<_SignInView> createState() => _SignInViewState();
}

class _SignInViewState extends State<_SignInView> {
  Future<PreparedLogin>? _prepared;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  void _prepare() {
    _prepared = widget.client.prepareLogin()
      ..then((_) {}, onError: (Object _) {});
  }

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      PreparedLogin p = await _prepared!;
      if (!p.fresh) p = await widget.client.prepareLogin();
      final bool ok = await widget.client.login(p, persist: widget.persist);
      if (ok) {
        PasskeyUnlock.instance.noteSignedIn();
        await widget.onDone();
        return;
      }
      if (mounted) setState(() => _error = 'Cancelled.');
    } on Object catch (e) {
      if (mounted) setState(() => _error = _message(e));
    } finally {
      _prepare();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _Header(
          icon: Icons.lock_outline,
          title: 'Sign in to Atrium',
          body: 'Use the passkey on this device.',
        ),
        FilledButton.icon(
          onPressed: _busy ? null : _signIn,
          icon: _busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.face_outlined),
          label: const Text('Sign in with passkey'),
        ),
        _ErrorText(_error),
        const SizedBox(height: Insets.md),
        TextButton(
          onPressed: _busy ? null : widget.onEnrol,
          child: const Text('Set up this device with a code'),
        ),
      ],
    );
  }
}
