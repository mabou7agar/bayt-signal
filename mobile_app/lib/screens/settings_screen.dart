import 'package:flutter/material.dart';

import '../core/config_storage.dart';
import '../core/app_strings.dart';
import '../core/theme.dart';
import '../services/notification_service.dart';
import '../services/system_controller.dart';
import 'pairing_screen.dart';
import 'paired_phones_screen.dart';
import 'dvr_settings_screen.dart';
import 'add_relay_screen.dart';

class SettingsScreen extends StatefulWidget {
  final SystemController controller;

  const SettingsScreen({super.key, required this.controller});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _apiKeyCtrl;
  late final TextEditingController _cfIdCtrl;
  late final TextEditingController _cfSecretCtrl;
  late final TextEditingController _deviceNameCtrl;
  late int _snoozeMinutes;

  bool _testing = false;
  bool _manualExpanded = false;
  bool _expandedWhilePaired = false;
  String? _statusMessage;
  bool _statusSuccess = false;

  @override
  void initState() {
    super.initState();
    final cfg = widget.controller.config;
    _urlCtrl = TextEditingController(text: cfg.isPaired ? '' : cfg.baseUrl);
    _apiKeyCtrl = TextEditingController(text: cfg.isPaired ? '' : cfg.apiKey);
    _cfIdCtrl = TextEditingController(text: cfg.cfAccessClientId);
    _cfSecretCtrl = TextEditingController(text: cfg.cfAccessClientSecret);
    _deviceNameCtrl = TextEditingController(text: cfg.deviceName);
    _snoozeMinutes = cfg.defaultSnoozeMinutes;
    if (cfg.isPaired) _loadManualConnection();
  }

  Future<void> _loadManualConnection() async {
    final saved = await widget.controller.loadManualConnection();
    if (!mounted || _urlCtrl.text.isNotEmpty) return;
    _urlCtrl.text = saved.baseUrl;
    _apiKeyCtrl.text = saved.apiKey;
    _cfIdCtrl.text = saved.cfAccessClientId;
    _cfSecretCtrl.text = saved.cfAccessClientSecret;
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _cfIdCtrl.dispose();
    _cfSecretCtrl.dispose();
    _deviceNameCtrl.dispose();
    super.dispose();
  }

  ConnectionConfig _buildCandidate() {
    final current = widget.controller.config;
    final deviceName =
        _deviceNameCtrl.text.trim().isEmpty
            ? 'Father Mobile'
            : _deviceNameCtrl.text.trim();
    if (current.isPaired && !(_manualExpanded && _expandedWhilePaired)) {
      return current.copyWith(
        defaultSnoozeMinutes: _snoozeMinutes,
        deviceName: deviceName,
      );
    }
    return ConnectionConfig(
      baseUrl: _urlCtrl.text.trim(),
      apiKey: _apiKeyCtrl.text.trim(),
      cfAccessClientId: _cfIdCtrl.text.trim(),
      cfAccessClientSecret: _cfSecretCtrl.text.trim(),
      defaultSnoozeMinutes: _snoozeMinutes,
      deviceName: deviceName,
    );
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _statusMessage = null;
    });
    try {
      await widget.controller.testConnection(_buildCandidate());
      if (!mounted) return;
      setState(() {
        _statusSuccess = true;
        _statusMessage = context.tr('Connected to the controller.');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusSuccess = false;
        _statusMessage = context.tr('Connection failed: {0}', [e]);
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _saveSettings() async {
    final candidate = _buildCandidate();
    await widget.controller.updateConfig(candidate);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.tr('Settings saved & reconnecting...'))),
    );
  }

  Future<void> _openPairing() async {
    if (await openPairingScreen(context, widget.controller) != true || !mounted)
      return;
    setState(() {
      _manualExpanded = false;
      _statusSuccess =
          widget.controller.connectionStatus == ConnectionStatus.connected;
      _statusMessage = context.tr(
        _statusSuccess
            ? 'Connected to the controller.'
            : widget.controller.config.remotePairing == null
            ? 'Pairing saved. Reconnect on the same network.'
            : 'Pairing saved. Check your internet or join the home network.',
      );
    });
  }

  Future<void> _changeLanguage(String? value) async {
    if (value == null) return;
    try {
      await widget.controller.updateLanguage(value.isEmpty ? null : value);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('Could not save language.'))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        InputDecorator(
          decoration: InputDecoration(
            labelText: context.tr('Language'),
            prefixIcon: const Icon(Icons.language),
          ),
          child: DropdownButtonHideUnderline(
            child: ValueListenableBuilder<String?>(
              valueListenable: widget.controller.language,
              builder:
                  (context, language, _) => DropdownButton<String>(
                    key: const ValueKey('app-language'),
                    value: language ?? '',
                    isExpanded: true,
                    isDense: true,
                    items: [
                      DropdownMenuItem(
                        value: '',
                        child: Text(context.tr('System language')),
                      ),
                      const DropdownMenuItem(
                        value: 'en',
                        child: Text('English'),
                      ),
                      const DropdownMenuItem(
                        value: 'ar',
                        child: Text('العربية'),
                      ),
                    ],
                    onChanged: _changeLanguage,
                  ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        OutlinedButton.icon(
          onPressed: _openPairing,
          icon: const Icon(Icons.qr_code_scanner_rounded),
          label: Text(context.tr('Scan setup QR')),
        ),
        if (widget.controller.canManagePairedPhones)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.manage_accounts_outlined),
            title: Text(context.tr('Paired phones')),
            trailing: const Icon(Icons.navigate_next),
            onTap:
                () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder:
                        (_) =>
                            PairedPhonesScreen(controller: widget.controller),
                  ),
                ),
          ),
        if (widget.controller.canManageDvr)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.videocam_outlined),
            title: Text(context.tr('DVR settings')),
            trailing: const Icon(Icons.navigate_next),
            onTap:
                () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder:
                        (_) => DvrSettingsScreen(controller: widget.controller),
                  ),
                ),
          ),
        if (widget.controller.canAddRelay)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.add_box_outlined),
            title: Text(context.tr('Add relay')),
            trailing: const Icon(Icons.navigate_next),
            onTap: () async {
              final added = await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => AddRelayScreen(controller: widget.controller),
                ),
              );
              if (!context.mounted || added != true) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(context.tr('Relay added.'))),
              );
            },
          ),
        const SizedBox(height: 8),
        ExpansionTile(
          key: ValueKey(widget.controller.config.isPaired),
          tilePadding: EdgeInsets.zero,
          title: Text(context.tr('Manual connection')),
          onExpansionChanged:
              (value) => setState(() {
                _manualExpanded = value;
                _expandedWhilePaired = widget.controller.config.isPaired;
              }),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                context.tr(
                  widget.controller.config.isPaired
                      ? 'Saving manual settings switches away from the paired connection.'
                      : 'Use your existing network or remote access credentials.',
                ),
              ),
            ),
            TextField(
              controller: _urlCtrl,
              keyboardType: TextInputType.url,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: context.tr('Controller address'),
                hintText: 'https://home.yourdomain.com',
                prefixIcon: Icon(Icons.cloud_outlined),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _apiKeyCtrl,
              obscureText: true,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: context.tr('App API Key (X-API-Key)'),
                prefixIcon: Icon(Icons.key_rounded),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _cfIdCtrl,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: context.tr('CF-Access-Client-Id (Optional for LAN)'),
                prefixIcon: Icon(Icons.verified_user_outlined),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _cfSecretCtrl,
              obscureText: true,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: context.tr(
                  'CF-Access-Client-Secret (Optional for LAN)',
                ),
                prefixIcon: Icon(Icons.lock_outline_rounded),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Text(
          context.tr('Alarm & Device Preferences'),
          style: TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _deviceNameCtrl,
          decoration: InputDecoration(
            labelText: context.tr('Device Name (shown in activity logs)'),
            prefixIcon: Icon(Icons.smartphone_rounded),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    context.tr('Default Snooze Duration'),
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ),
                DropdownButton<int>(
                  value: _snoozeMinutes,
                  dropdownColor: AppTheme.surfaceDark,
                  items:
                      const [1, 3, 5, 10, 15, 30]
                          .map(
                            (m) => DropdownMenuItem<int>(
                              value: m,
                              child: Text(context.tr('{0} min', [m])),
                            ),
                          )
                          .toList(),
                  onChanged: (val) {
                    if (val != null) setState(() => _snoozeMinutes = val);
                  },
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Card(
          child: ListTile(
            leading: const Icon(
              Icons.system_update_alt_rounded,
              color: AppTheme.accentCyan,
            ),
            title: Text(
              context.tr('Controller software version {0}', [
                widget.controller.snapshot?.version ?? "—",
              ]),
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Card(
          child: ListTile(
            leading: Icon(
              NotificationService.firebaseAvailable
                  ? Icons.notifications_active_rounded
                  : Icons.notifications_paused_rounded,
              color:
                  NotificationService.firebaseAvailable
                      ? AppTheme.activeGreen
                      : AppTheme.snoozeAmber,
            ),
            title: Text(
              NotificationService.firebaseAvailable
                  ? context.tr('Firebase Push (FCM) Active')
                  : context.tr('Firebase Push Not Configured'),
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
            subtitle: Text(
              NotificationService.firebaseAvailable
                  ? context.tr('Background & lock-screen alarms enabled')
                  : context.tr(
                    'Add google-services.json / GoogleService-Info.plist to enable background push',
                  ),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
        ),
        if (_statusMessage != null) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: (_statusSuccess ? AppTheme.activeGreen : AppTheme.alarmRed)
                  .withOpacity(0.14),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color:
                    _statusSuccess ? AppTheme.activeGreen : AppTheme.alarmRed,
              ),
            ),
            child: Text(
              _statusMessage!,
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
        ],
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _testing ? null : _testConnection,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon:
                    _testing
                        ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                        : const Icon(Icons.wifi_tethering_rounded),
                label: Text(context.tr('Test')),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: FilledButton.icon(
                onPressed: _saveSettings,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(Icons.save_rounded),
                label: Text(context.tr('Save & Connect')),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
