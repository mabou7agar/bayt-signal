import 'package:flutter/material.dart';

import '../core/app_strings.dart';
import '../core/theme.dart';
import '../models/system_models.dart';
import '../services/system_controller.dart';
import '../widgets/alarm_banner.dart';
import '../widgets/relay_card.dart';
import 'alarm_overlay_screen.dart';
import 'history_screen.dart';
import 'sensors_screen.dart';
import 'pairing_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  final SystemController controller;

  const HomeScreen({super.key, required this.controller});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tabIndex = 0;
  bool _overlayOpen = false;
  AlarmPhase _lastObservedPhase = AlarmPhase.idle;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    final currentPhase = widget.controller.alarm.phase;
    // Automatically pop up the full-screen alarm screen when transitioning into TRIGGERED
    if (currentPhase == AlarmPhase.triggered &&
        _lastObservedPhase != AlarmPhase.triggered &&
        !_overlayOpen) {
      _openAlarmOverlay();
    }
    _lastObservedPhase = currentPhase;
    setState(() {});
  }

  Future<void> _openAlarmOverlay() async {
    if (_overlayOpen || !mounted || !widget.controller.phoneAccess.canControlAlarm) return;
    _overlayOpen = true;
    await Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder:
            (_) => AlarmOverlayScreen(
              alarm: widget.controller.alarm,
              onSnooze: (mins) => widget.controller.snoozeAlarm(minutes: mins),
              onDismiss: () => widget.controller.dismissAlarm(),
            ),
      ),
    );
    _overlayOpen = false;
  }

  Future<void> _showRenameDialog(RelayItem relay) async {
    final textCtrl = TextEditingController(text: relay.name);
    final result = await showDialog<String>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            backgroundColor: AppTheme.surfaceDark,
            title: Text(context.tr('Rename Relay {0}', [relay.id])),
            content: TextField(
              controller: textCtrl,
              autofocus: true,
              decoration: InputDecoration(labelText: context.tr('Relay Name')),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(context.tr('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, textCtrl.text.trim()),
                child: Text(context.tr('Save')),
              ),
            ],
          ),
    );
    if (result != null && result.isNotEmpty) {
      await widget.controller.renameRelay(relay.id, result);
    }
  }

  Widget _buildConnectionPill() {
    final status = widget.controller.connectionStatus;
    Color dotColor;
    String label;
    switch (status) {
      case ConnectionStatus.connected:
        dotColor = AppTheme.activeGreen;
        label =
            widget.controller.isMockMode
                ? context.tr('Live (Simulation)')
                : context.tr('Controller online');
        break;
      case ConnectionStatus.connecting:
      case ConnectionStatus.reconnecting:
        dotColor = AppTheme.snoozeAmber;
        label = context.tr('Connecting...');
        break;
      case ConnectionStatus.unconfigured:
        dotColor = Colors.white38;
        label = context.tr('Setup Needed');
        break;
      case ConnectionStatus.error:
        dotColor = AppTheme.alarmRed;
        label = context.tr('Offline');
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: dotColor.withOpacity(0.14),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: dotColor.withOpacity(0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: dotColor,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDashboardTab() {
    final ctrl = widget.controller;

    if (ctrl.connectionStatus == ConnectionStatus.unconfigured) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.qr_code_scanner_rounded,
                size: 56,
                color: AppTheme.accentCyan,
              ),
              const SizedBox(height: 16),
              Text(
                context.tr('Connect to your controller'),
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                context.tr(
                  'Choose Pair phone on the controller display, then scan the setup QR.',
                ),
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white60, fontSize: 13.5),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () => openPairingScreen(context, ctrl),
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: Text(context.tr('Scan setup QR')),
              ),
              TextButton(
                onPressed: () => setState(() => _tabIndex = 3),
                child: Text(context.tr('Open Connection Settings')),
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: ctrl.refresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (ctrl.lastError != null) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.alarmRed.withOpacity(0.14),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppTheme.alarmRed.withOpacity(0.5)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.warning_amber_rounded,
                    color: AppTheme.alarmRed,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      context.tr(ctrl.lastError!),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          AlarmBanner(
            alarm: ctrl.alarm,
            defaultSnoozeMinutes: ctrl.config.defaultSnoozeMinutes,
            onSnooze: ctrl.phoneAccess.canControlAlarm ? () => ctrl.snoozeAlarm() : null,
            onDismiss: ctrl.phoneAccess.canControlAlarm ? () => ctrl.dismissAlarm() : null,
            onOpenOverlay: ctrl.phoneAccess.canControlAlarm ? _openAlarmOverlay : null,
            onManualTrigger: ctrl.phoneAccess.canControlAlarm ? () => ctrl.triggerManualAlarm() : null,
          ),
          if (ctrl.config.isPaired)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(context.tr(ctrl.phoneAccess.label),
                  style: Theme.of(context).textTheme.labelLarge),
            ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                context.tr('4-Channel Relay Module'),
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (ctrl.phoneAccess.canChangeSettings) Text(
                context.tr('Long-press to rename'),
                style: TextStyle(
                  color: Colors.white.withOpacity(0.45),
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (ctrl.relays.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: ctrl.relays.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                mainAxisExtent:
                    MediaQuery.textScalerOf(context).scale(55) + 122,
              ),
              itemBuilder: (context, idx) {
                final relay = ctrl.relays[idx];
                return RelayCard(
                  relay: relay,
                  onToggle: ctrl.phoneAccess.canControlRelay(relay.id)
                      ? () => ctrl.toggleRelay(relay)
                      : null,
                  onRename: ctrl.phoneAccess.canChangeSettings
                      ? () => _showRenameDialog(relay)
                      : null,
                );
              },
            ),
          const SizedBox(height: 18),
          _buildAuxAudioAlarmCard(ctrl),
        ],
      ),
    );
  }

  Widget _buildAuxAudioAlarmCard(SystemController ctrl) {
    final aux = ctrl.auxAlarm;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: (aux.isPlaying
                            ? AppTheme.alarmRed
                            : AppTheme.accentCyan)
                        .withOpacity(0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    aux.isPlaying
                        ? Icons.volume_up_rounded
                        : Icons.speaker_rounded,
                    color:
                        aux.isPlaying ? AppTheme.alarmRed : AppTheme.accentCyan,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            context.tr('AUX alarm speaker'),
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                          if (aux.isPlaying) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.alarmRed.withOpacity(0.22),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                context.tr('PLAYING'),
                                style: TextStyle(
                                  color: AppTheme.alarmRed,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        context.tr('Plays {0} on AUX out when alarm triggers', [
                          aux.soundFile,
                        ]),
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: aux.enabled,
                  onChanged: ctrl.phoneAccess.canChangeSettings
                      ? (val) => ctrl.setAuxAlarmEnabled(val)
                      : null,
                  activeColor: AppTheme.accentCyan,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(
                  Icons.volume_down_rounded,
                  size: 18,
                  color: Colors.white54,
                ),
                Expanded(
                  child: Slider(
                    value: aux.volumePercent.toDouble(),
                    min: 10,
                    max: 100,
                    divisions: 9,
                    label: '${aux.volumePercent}%',
                    onChanged:
                        aux.enabled && ctrl.phoneAccess.canChangeSettings
                            ? (v) => ctrl.setAuxAlarmVolume(v.round())
                            : null,
                  ),
                ),
                TextButton.icon(
                  onPressed: aux.enabled && ctrl.phoneAccess.canControlAlarm
                      ? () => ctrl.testAuxAlarm()
                      : null,
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: Text(context.tr('Test AUX')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final titles = [
      context.tr('Bayt Signal'),
      context.tr('GPIO Sensors'),
      context.tr('Activity Log'),
      context.tr('Settings'),
    ];

    return Scaffold(
      appBar: AppBar(
        title:
            _tabIndex == 0
                ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.asset(
                        'assets/bayt-signal.png',
                        width: 28,
                        height: 28,
                        cacheWidth: 112,
                        excludeFromSemantics: true,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(titles[0], overflow: TextOverflow.ellipsis),
                    ),
                  ],
                )
                : Text(titles[_tabIndex]),
        actions: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 14),
            child: Center(child: _buildConnectionPill()),
          ),
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          _buildDashboardTab(),
          SensorsScreen(controller: widget.controller),
          HistoryScreen(controller: widget.controller),
          SettingsScreen(controller: widget.controller),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        backgroundColor: AppTheme.surfaceDark,
        indicatorColor: AppTheme.accentCyan.withOpacity(0.18),
        selectedIndex: _tabIndex,
        onDestinationSelected: (idx) => setState(() => _tabIndex = idx),
        destinations: [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard_rounded),
            label: context.tr('Relays'),
          ),
          NavigationDestination(
            icon: Icon(Icons.sensors_outlined),
            selectedIcon: Icon(Icons.sensors_rounded),
            label: context.tr('Sensors'),
          ),
          NavigationDestination(
            icon: Icon(Icons.history_rounded),
            label: context.tr('Activity'),
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings_rounded),
            label: context.tr('Settings'),
          ),
        ],
      ),
    );
  }
}
