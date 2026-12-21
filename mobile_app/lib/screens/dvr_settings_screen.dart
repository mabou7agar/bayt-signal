import 'package:flutter/material.dart';

import '../core/app_strings.dart';
import '../models/controller_admin_models.dart';
import '../services/system_controller.dart';
import '../widgets/admin_controls.dart';
import 'dvr_camera_editor.dart';
import 'dvr_options_editor.dart';

class DvrSettingsScreen extends StatefulWidget {
  const DvrSettingsScreen({super.key, required this.controller});

  final SystemController controller;

  @override
  State<DvrSettingsScreen> createState() => _DvrSettingsScreenState();
}

class _DvrSettingsScreenState extends State<DvrSettingsScreen> {
  late Future<DvrAdminConfig> _config = _load();

  Future<DvrAdminConfig> _load() async => widget.controller.fetchDvrConfig();
  void _reload() {
    if (!widget.controller.canManageDvr) return;
    final config = _load();
    setState(() {
      _config = config;
    });
  }

  Future<void> _edit(Widget page) async {
    final updated = await Navigator.of(
      context,
    ).push<DvrAdminConfig>(MaterialPageRoute(builder: (_) => page));
    if (!mounted || updated == null) return;
    setState(() {
      _config = Future.value(updated);
    });
    if (updated.restartResult == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          context.tr(
            updated.applied
                ? 'DVR settings applied.'
                : 'DVR settings saved. Restart the DVR listener from the Pi to apply them.',
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.tr('DVR settings')),
      actions: [
        IconButton(
          onPressed: _reload,
          tooltip: context.tr('Refresh'),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: AdminAccess(
      controller: widget.controller,
      allowed: () => widget.controller.canManageDvr,
      child: AdminRequest<DvrAdminConfig>(
        future: _config,
        retry: _reload,
        builder:
            (config) => ListView(
              padding: const EdgeInsets.all(16),
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.settings_input_component_outlined),
                  title: Text(context.tr('Connection and audio')),
                  subtitle: Text(
                    '${config.options.ip}:${config.options.port}',
                    textDirection: TextDirection.ltr,
                  ),
                  trailing: const Icon(Icons.navigate_next),
                  onTap:
                      () => _edit(
                        DvrOptionsEditor(
                          controller: widget.controller,
                          config: config,
                        ),
                      ),
                ),
                const SizedBox(height: 12),
                Text(
                  context.tr('Cameras'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                Text(
                  context.tr(
                    config.options.bridgeEnabled
                        ? 'Motion relay routing is enabled.'
                        : 'Motion relay routing is off.',
                  ),
                ),
                const SizedBox(height: 8),
                for (final camera in config.cameras) ...[
                  const Divider(height: 1),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.videocam_outlined),
                    title: Text(camera.name),
                    subtitle: Text(
                      context.tr(
                        camera.triggersAlarm
                            ? 'Motion relay {0}'
                            : 'Voice alerts {0}',
                        [
                          camera.triggersAlarm
                              ? camera.relayId
                              : context.tr(camera.voiceEnabled ? 'On' : 'Off'),
                        ],
                      ),
                    ),
                    trailing: const Icon(Icons.navigate_next),
                    onTap:
                        () => _edit(
                          DvrCameraEditor(
                            controller: widget.controller,
                            camera: camera,
                          ),
                        ),
                  ),
                ],
              ],
            ),
      ),
    ),
  );
}
