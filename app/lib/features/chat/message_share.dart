import 'package:flutter/services.dart';

import 'message_text.dart';

const _channel = MethodChannel('rift/share');

/// Opens the system share sheet with a message written in Markdown. The native side gives each app
/// the richest form it takes: HTML (Mail, Notes, Gmail), chat marks (WhatsApp), else plain text.
/// [from] is the button on screen, where iPads anchor the sheet.
Future<void> shareMessage(String source, Rect from) => _channel.invokeMethod<void>('message', {
      'plain': plainMessage(source),
      'chat': chatMessage(source),
      'html': htmlMessage(source),
      'x': from.left,
      'y': from.top,
      'width': from.width,
      'height': from.height,
    });
