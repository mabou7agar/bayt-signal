import 'package:flutter/material.dart';

import '../core/api_client.dart';
import '../core/app_strings.dart';
import '../services/system_controller.dart';

String adminError(BuildContext context, Object error) =>
    context.tr(switch (error) {
      ApiException(statusCode: 401) ||
      ApiException(statusCode: 403) => 'This action requires Full access.',
      ApiException(statusCode: 409) =>
        'Re-enter the DVR password when changing its connection.',
      ApiException(statusCode: 422) => 'Check the values you entered.',
      ApiException(message: 'Controller is offline') => 'Controller is offline',
      _ => 'The controller could not complete the request. Try again.',
    });

class AdminStatus extends StatelessWidget {
  const AdminStatus(this.message, {super.key, this.isError = false});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      message,
      style: TextStyle(
        color: isError ? Theme.of(context).colorScheme.error : null,
      ),
    ),
  );
}

Future<bool> confirmAdminAction(
  BuildContext context, {
  required String title,
  required String description,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder:
          (context) => AlertDialog(
            title: Text(context.tr(title)),
            content: Text(context.tr(description)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(context.tr('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.tr(action)),
              ),
            ],
          ),
    ) ??
    false;

class AdminAccess extends StatelessWidget {
  const AdminAccess({
    super.key,
    required this.controller,
    required this.allowed,
    required this.child,
  });

  final SystemController controller;
  final bool Function() allowed;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    child: child,
    builder:
        (context, child) =>
            allowed()
                ? child!
                : Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      context.tr('This action requires Full access.'),
                    ),
                  ),
                ),
  );
}

class AdminRequest<T> extends StatelessWidget {
  const AdminRequest({
    super.key,
    required this.future,
    required this.retry,
    required this.builder,
  });

  final Future<T> future;
  final VoidCallback retry;
  final Widget Function(T) builder;

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: future,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      if (snapshot.hasError) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(adminError(context, snapshot.error!)),
                TextButton(onPressed: retry, child: Text(context.tr('Retry'))),
              ],
            ),
          ),
        );
      }
      return builder(snapshot.data as T);
    },
  );
}
