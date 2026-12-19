import 'package:core_networking/gateway_client.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Settings > Gateway: the tile that opens [GatewayScreen].
List<Widget> gatewaySettingsTiles(BuildContext context) => <Widget>[
      ListTile(
        leading: const Icon(Icons.devices_outlined),
        title: const Text('Gateway and devices'),
        subtitle: const Text('Devices with access, add a device, sign out'),
        onTap: () => pushScreen<void>(context, const GatewayScreen()),
      ),
    ];

/// The devices enrolled with the Atrium Gateway: list, revoke, make a code
/// to enrol another device, and sign this one out.
class GatewayScreen extends StatefulWidget {
  const GatewayScreen({super.key, this.client});

  final GatewayClient? client;

  @override
  State<GatewayScreen> createState() => _GatewayScreenState();
}

class _GatewayScreenState extends State<GatewayScreen> {
  late final GatewayClient _client = widget.client ?? GatewayClient();
  Future<List<GatewayDevice>>? _devices;
  Future<List<Map<String, dynamic>>>? _tokens;
  String? _code;
  String? _newToken;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() => setState(() {
        _devices = _client.devices();
        _tokens = _client.shareTokens();
      });

  Future<void> _createToken() async {
    try {
      final String t = await _client.createShareToken('iOS Shortcut');
      setState(() => _newToken = t);
      _load();
    } on GatewayClientException catch (e) {
      _snack('Could not make a token (${e.code}).');
    }
  }

  Future<void> _revokeToken(String id) async {
    try {
      await _client.revokeShareToken(id);
      _load();
    } on GatewayClientException catch (e) {
      _snack('Could not remove it (${e.code}).');
    }
  }

  Widget _copyable(String label, String value) => ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        subtitle: SelectableText(value),
        trailing: IconButton(
          tooltip: 'Copy $label',
          icon: const Icon(Icons.copy),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: value));
            _snack('$label copied');
          },
        ),
      );

  void _snack(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _revoke(GatewayDevice d) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext c) => AlertDialog(
        title: Text('Remove ${d.name}?'),
        content: Text(
          d.current
              ? 'This device will be signed out and need a code to come back.'
              : 'It is signed out at once and needs a new code to come back.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _client.revoke(d.id);
      _load();
    } on GatewayClientException catch (e) {
      _snack(
        e.code == 'last-device'
            ? 'The last device cannot be removed.'
            : 'Could not remove it (${e.code}).',
      );
    }
  }

  Future<void> _newCode() async {
    try {
      final String code = await _client.newEnrolmentCode();
      setState(() => _code = code);
    } on GatewayClientException catch (e) {
      _snack('Could not make a code (${e.code}).');
    }
  }

  Future<void> _signOut() async {
    try {
      await _client.logout();
    } on Object {
      // Signed out either way: the next request asks for the passkey.
    }
    gatewayUnauthenticated.add(null);
    if (mounted) Navigator.of(context).pop();
  }

  String _date(DateTime? d) => d == null
      ? '-'
      : '${d.toLocal().year}-${d.toLocal().month.toString().padLeft(2, '0')}-'
          '${d.toLocal().day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Gateway and devices')),
      body: ListView(
        padding: Insets.page,
        children: <Widget>[
          Text('Devices', style: theme.textTheme.titleMedium),
          const SizedBox(height: Insets.sm),
          FutureBuilder<List<GatewayDevice>>(
            future: _devices,
            builder: (BuildContext c, AsyncSnapshot<List<GatewayDevice>> s) {
              if (s.hasError) {
                return const Text('Could not load the devices.');
              }
              if (!s.hasData) {
                return const Padding(
                  padding: EdgeInsets.all(Insets.lg),
                  child: Center(child: ExpressiveProgressIndicator()),
                );
              }
              return Column(
                children: <Widget>[
                  for (final GatewayDevice d in s.data!)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        d.current ? Icons.smartphone : Icons.devices_other,
                      ),
                      title: Text(d.current ? '${d.name} (this device)' : d.name),
                      subtitle: Text(
                        'Added ${_date(d.created)} · last used ${_date(d.lastUsed)}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Remove ${d.name}',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _revoke(d),
                      ),
                    ),
                ],
              );
            },
          ),
          const Divider(height: Insets.xl),
          Text('Add a device', style: theme.textTheme.titleMedium),
          const SizedBox(height: Insets.sm),
          const Text(
            'Make a code, open Atrium on the new device, choose "Set up this '
            'device with a code" and enter it. It works once, for 15 minutes.',
          ),
          const SizedBox(height: Insets.md),
          if (_code != null)
            Card(
              child: ListTile(
                title: SelectableText(
                  _code!,
                  style: theme.textTheme.headlineSmall
                      ?.copyWith(fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],),
                ),
                trailing: IconButton(
                  tooltip: 'Copy code',
                  icon: const Icon(Icons.copy),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _code!));
                    _snack('Code copied');
                  },
                ),
              ),
            ),
          FilledButton.tonalIcon(
            onPressed: _newCode,
            icon: const Icon(Icons.add_link),
            label: Text(_code == null ? 'Make a code' : 'Make another code'),
          ),
          const Divider(height: Insets.xl),
          Text('Share to Atrium from iPhone', style: theme.textTheme.titleMedium),
          const SizedBox(height: Insets.sm),
          const Text(
            'iOS lets web apps receive shares only through a Shortcut. Make a '
            'share token, then build the Shortcut below. What you share waits '
            'at the gateway (up to a day) and opens here the next time you '
            'open Atrium. A token can only send shares: it cannot read '
            'anything or reach your services.',
          ),
          const SizedBox(height: Insets.md),
          if (_newToken != null) ...<Widget>[
            _copyable('Address', '${Uri.base.origin}/gw/share'),
            _copyable('Authorization header', 'Bearer $_newToken'),
            const Text(
              'Shown once. In the Shortcuts app: new Shortcut, turn on "Show '
              'in Share Sheet" (URLs, Text, Files). Add "Get Contents of URL" '
              'with the address above, Method POST, a header "Authorization" '
              'with the value above, and Request Body JSON with a key "text" '
              'set to Shortcut Input. For .torrent files, add a second '
              'Shortcut: "Base64 Encode" the Shortcut Input, then send JSON '
              'with "file" set to the encoded text and "name" set to the '
              "input's name.",
            ),
            const SizedBox(height: Insets.md),
          ],
          FutureBuilder<List<Map<String, dynamic>>>(
            future: _tokens,
            builder: (BuildContext c, AsyncSnapshot<List<Map<String, dynamic>>> s) {
              final List<Map<String, dynamic>> list =
                  s.data ?? const <Map<String, dynamic>>[];
              return Column(
                children: <Widget>[
                  for (final Map<String, dynamic> t in list)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.ios_share),
                      title: Text('${t['name']}'),
                      subtitle: Text(
                        'Made ${_date(DateTime.tryParse('${t['created']}'))}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Remove token',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _revokeToken('${t['id']}'),
                      ),
                    ),
                ],
              );
            },
          ),
          FilledButton.tonalIcon(
            onPressed: _createToken,
            icon: const Icon(Icons.key),
            label: const Text('Make a share token'),
          ),
          const Divider(height: Insets.xl),
          OutlinedButton.icon(
            onPressed: _signOut,
            icon: const Icon(Icons.logout),
            label: const Text('Sign out of this device'),
          ),
        ],
      ),
    );
  }
}
